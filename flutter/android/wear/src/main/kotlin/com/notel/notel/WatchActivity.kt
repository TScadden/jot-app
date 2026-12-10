package com.notel.notel

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.RecognizerIntent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.health.services.client.HealthServices
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.health.services.client.MeasureCallback
import androidx.health.services.client.data.Availability
import androidx.health.services.client.data.DataPointContainer
import androidx.health.services.client.data.DataType
import androidx.health.services.client.data.DataTypeAvailability
import androidx.health.services.client.data.DeltaDataType
import com.google.android.gms.wearable.DataClient
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataItem
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.Wearable
import java.time.Instant
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import java.util.concurrent.ExecutionException

class WatchActivity : ComponentActivity() {
    private val noteStore by lazy { StoredWatchNotes(this) }
    private var noteQueued by mutableStateOf(false)
    private val noteListener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        noteQueued = noteStore.preferences.all.isNotEmpty()
    }
    private val dictate = { openDictation() }
    private val dictationResult = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        if (it.resultCode == Activity.RESULT_OK) {
            val text = it.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                ?.firstOrNull()?.trim()
            if (!text.isNullOrEmpty()) {
                if (WatchNoteQueue(noteStore).confirm(text, System.currentTimeMillis())) {
                    WatchNoteWorker.schedule(this)
                } else {
                    android.util.Log.e("TabsWatch", "Could not persist watch note")
                }
            }
        }
    }

    private fun openDictation() {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).putExtra(
            RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
        )
        try {
            dictationResult.launch(intent)
        } catch (_: ActivityNotFoundException) {
            android.util.Log.w("TabsWatch", "Wear speech input unavailable")
        }
    }

    private val dataClient by lazy { Wearable.getDataClient(this) }
    private val measureClient by lazy { HealthServices.getClient(this).measureClient }
    private val permissionPreferences by lazy { getPreferences(MODE_PRIVATE) }
    private val clockHandler = Handler(Looper.getMainLooper())
    private val clockTick = Runnable { updateClock() }
    private var now by mutableStateOf(ZonedDateTime.now())
    private var payload by mutableStateOf<TodayPayload?>(null)
    private var heartRate by mutableStateOf<Double?>(null)
    private var permissionDenied by mutableStateOf(false)
    private var permissionLaunches = 0
    private var permissionResults = 0
    private var permissionResultPending = false
    private var permissionResultDeliveredAtMs = 0L
    private var permissionAttemptStoppedAtMs = 0L
    private var permissionRequestInFlight = false
    private var permissionRequestLaunchedAtMs = 0L
    private var permissionRecoveryAttemptedThisOpen = false
    private var permissionRequestGeneration = 0
    private var permissionRecoveryCheck: Runnable? = null
    private var permissionPromptDeferred = false
    private var promptOnResume = false
    private var promptedThisOpen = false
    private var dataListener: DataClient.OnDataChangedListener? = null
    private var dataReadId = 0L
    private var heartRateCallback: MeasureCallback? = null

    private val requestBodySensors = registerForActivityResult(ActivityResultContracts.RequestPermission()) { _ ->
        permissionResults++
        permissionResultPending = true
        permissionResultDeliveredAtMs = SystemClock.uptimeMillis()
        val delivered = permissionResultSettles(
            triggerIsDelivery = true,
            permissionLaunches,
            permissionResults,
            permissionResultPending,
            deliveredAtMs = permissionResultDeliveredAtMs,
            launchedAtMs = permissionRequestLaunchedAtMs,
            attemptStoppedAtMs = permissionAttemptStoppedAtMs,
        )
        val attributableWhileResumed = lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
            permissionResultSettles(
                triggerIsDelivery = false,
                permissionLaunches,
                permissionResults,
                permissionResultPending,
                deliveredAtMs = permissionResultDeliveredAtMs,
                launchedAtMs = permissionRequestLaunchedAtMs,
                attemptStoppedAtMs = permissionAttemptStoppedAtMs,
            )
        if (delivered || attributableWhileResumed) {
            settlePermissionResult()
        }
    }

    private fun settlePermissionResult() {
        permissionResultPending = false
        permissionResultDeliveredAtMs = 0L
        permissionAttemptStoppedAtMs = 0L
        permissionResults = permissionLaunches   // retire any deficit: lost results are superseded
        permissionRecoveryCheck?.let { clockHandler.removeCallbacks(it) }
        permissionRecoveryCheck = null
        permissionRequestLaunchedAtMs = 0L
        permissionRequestInFlight = false
        if (hasBodySensorsPermission()) {
            permissionDenied = false
            if (dataListener != null) startHeartRate()
        } else {
            // Denied: caption only if the live state is the terminal mapping outcome.
            permissionDenied = settingsCaptionAction() == HeartRatePermissionAction.SHOW_SETTINGS_CAPTION
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // ComponentActivity reaches RESUMED only after onResume() returns (post-resume dispatch), so the
        // prompt decided in onResume launches from this ON_RESUME event, still inside the resume call.
        lifecycle.addObserver(LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME && promptOnResume) {
                promptOnResume = false
                launchBodySensorsPrompt()
            }
        })
        setContent {
            TabsWatchView(
                now = now,
                state = WatchViewState.from(payload, now),
                heartRate = HeartRateState.from(heartRate, permissionDenied),
                noteQueued = noteQueued,
                onDictate = dictate,
            )
        }
    }

    override fun onStart() {
        super.onStart()
        noteStore.preferences.registerOnSharedPreferenceChangeListener(noteListener)
        noteQueued = noteStore.preferences.all.isNotEmpty()
        WatchNoteWorker.schedule(this)
        readToday()
    }

    override fun onResume() {
        if (permissionResultSettles(
                triggerIsDelivery = false,
                permissionLaunches,
                permissionResults,
                permissionResultPending,
                deliveredAtMs = permissionResultDeliveredAtMs,
                launchedAtMs = permissionRequestLaunchedAtMs,
                attemptStoppedAtMs = permissionAttemptStoppedAtMs,
            )
        ) {
            settlePermissionResult()
        }
        expireStalePermissionRequest()
        super.onResume()
        val listener = object : DataClient.OnDataChangedListener {
            override fun onDataChanged(events: DataEventBuffer) {
                if (dataListener === this) readToday()
            }
        }
        dataListener = listener
        dataClient.addListener(listener, TODAY_URI, DataClient.FILTER_LITERAL).addOnCompleteListener {
            if (dataListener === listener) readToday()
        }
        updateClock()
        val action = bodySensorsPermissionAction()
        if (action == HeartRatePermissionAction.LIVE) permissionDenied = false
        promptOnResume = action == HeartRatePermissionAction.REQUEST_PROMPT ||
            (permissionPromptDeferred && action != HeartRatePermissionAction.LIVE)
        startHeartRate()
    }

    override fun onPause() {
        val listener = dataListener
        dataListener = null
        if (listener != null) dataClient.removeListener(listener)
        clockHandler.removeCallbacks(clockTick)

        val callback = heartRateCallback
        heartRateCallback = null
        if (callback != null) measureClient.unregisterMeasureCallbackAsync(DataType.HEART_RATE_BPM, callback)
        heartRate = null
        super.onPause()
    }

    override fun onStop() {
        noteStore.preferences.unregisterOnSharedPreferenceChangeListener(noteListener)
        dataReadId++
        if (permissionRequestInFlight) permissionAttemptStoppedAtMs = SystemClock.uptimeMillis()
        // The permission dialog itself can stop this activity; only a real exit ends the open.
        if (!permissionRequestInFlight) {
            promptedThisOpen = false
            permissionRecoveryAttemptedThisOpen = false
        }
        super.onStop()
    }

    private fun readToday() {
        val readId = ++dataReadId
        dataClient.getDataItems(TODAY_URI, DataClient.FILTER_LITERAL).addOnSuccessListener { items ->
            try {
                if (readId == dataReadId) {
                    payload = items.mapNotNull { it.todayPayload() }.maxByOrNull { it.generatedAtMs }
                    updateClock()
                }
            } finally {
                items.release()
            }
        }
    }

    private fun updateClock() {
        clockHandler.removeCallbacks(clockTick)
        now = ZonedDateTime.now()
        if (dataListener == null) return

        val instant = now.toInstant()
        val nextMinute = now.truncatedTo(ChronoUnit.MINUTES).plusMinutes(1).toInstant()
        val staleAt = payload?.let {
            Instant.ofEpochMilli(it.generatedAtMs).plus(TODAY_FRESHNESS).plusMillis(1)
        }
        val nextTick = staleAt?.takeIf { it > instant && it < nextMinute } ?: nextMinute
        clockHandler.postDelayed(clockTick, nextTick.toEpochMilli() - instant.toEpochMilli())
    }

    private fun hasBodySensorsPermission(): Boolean =
        checkSelfPermission(Manifest.permission.BODY_SENSORS) == PackageManager.PERMISSION_GRANTED

    private fun bodySensorsPermissionAction(): HeartRatePermissionAction = heartRateResumeAction(
        granted = hasBodySensorsPermission(),
        requestedBefore = permissionPreferences.getBoolean(REQUESTED_BODY_SENSORS, false),
        shouldShowRationale = shouldShowRequestPermissionRationale(Manifest.permission.BODY_SENSORS),
    )

    private fun settingsCaptionAction(): HeartRatePermissionAction = heartRatePermissionAction(
        granted = hasBodySensorsPermission(),
        requestedBefore = permissionPreferences.getBoolean(REQUESTED_BODY_SENSORS, false),
        shouldShowRationale = shouldShowRequestPermissionRationale(Manifest.permission.BODY_SENSORS),
    )

    private fun launchBodySensorsPrompt() {
        if (permissionRequestInFlight || promptedThisOpen || hasBodySensorsPermission()) return
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
            permissionPromptDeferred = true
            return
        }
        permissionPromptDeferred = false
        promptedThisOpen = true
        permissionRequestInFlight = true
        permissionResultPending = false
        permissionResultDeliveredAtMs = 0L
        permissionAttemptStoppedAtMs = 0L
        permissionLaunches++
        permissionRequestLaunchedAtMs = SystemClock.uptimeMillis()
        permissionRecoveryCheck?.let { clockHandler.removeCallbacks(it) }
        val generation = ++permissionRequestGeneration
        val recoveryCheck = Runnable { recoverUndeliveredPermissionRequest(generation) }
        permissionRecoveryCheck = recoveryCheck
        clockHandler.postDelayed(recoveryCheck, PERMISSION_REQUEST_TIMEOUT_MS)
        permissionPreferences.edit().putBoolean(REQUESTED_BODY_SENSORS, true).apply()
        requestBodySensors.launch(Manifest.permission.BODY_SENSORS)
    }

    private fun expireStalePermissionRequest() {
        if (permissionRequestExpired(permissionRequestInFlight, permissionRequestLaunchedAtMs, SystemClock.uptimeMillis())) {
            permissionRequestInFlight = false
            permissionRequestLaunchedAtMs = 0L
            promptedThisOpen = false
            permissionRecoveryCheck?.let { clockHandler.removeCallbacks(it) }
            permissionRecoveryCheck = null
        }
    }

    private fun recoverUndeliveredPermissionRequest(generation: Int) {
        if (generation != permissionRequestGeneration) return
        if (!permissionRequestExpired(permissionRequestInFlight, permissionRequestLaunchedAtMs, SystemClock.uptimeMillis())) return
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return

        if (permissionResultSettles(
                triggerIsDelivery = false,
                permissionLaunches,
                permissionResults,
                permissionResultPending,
                deliveredAtMs = permissionResultDeliveredAtMs,
                launchedAtMs = permissionRequestLaunchedAtMs,
                attemptStoppedAtMs = permissionAttemptStoppedAtMs,
            )
        ) {
            settlePermissionResult()
            return
        }

        permissionRequestInFlight = false
        permissionRequestLaunchedAtMs = 0L
        val action = bodySensorsPermissionAction()
        if (action == HeartRatePermissionAction.LIVE) {
            permissionDenied = false
            if (dataListener != null) startHeartRate()
            return
        }
        if (action == HeartRatePermissionAction.REQUEST_PROMPT) {
            promptedThisOpen = false
            if (!permissionRecoveryAttemptedThisOpen) {
                permissionRecoveryAttemptedThisOpen = true
                launchBodySensorsPrompt()
            }
        }
    }

    private fun startHeartRate() {
        val session = dataListener ?: return
        if (heartRateCallback != null || permissionRequestInFlight || !hasBodySensorsPermission()) return

        val capabilities = measureClient.getCapabilitiesAsync()
        capabilities.addListener({
            if (dataListener !== session || heartRateCallback != null) return@addListener
            val supported = try {
                DataType.HEART_RATE_BPM in capabilities.get().supportedDataTypesMeasure
            } catch (_: ExecutionException) {
                false
            }
            if (supported && hasBodySensorsPermission()) registerHeartRate()
        }, mainExecutor)
    }

    private fun registerHeartRate() {
        val callback = object : MeasureCallback {
            override fun onDataReceived(data: DataPointContainer) {
                if (heartRateCallback !== this) return
                val latest = data.getData(DataType.HEART_RATE_BPM).maxByOrNull { it.timeDurationFromBoot }
                if (latest != null) heartRate = latest.value
            }

            override fun onAvailabilityChanged(dataType: DeltaDataType<*, *>, availability: Availability) {
                if (heartRateCallback === this && (availability == DataTypeAvailability.UNAVAILABLE ||
                        availability == DataTypeAvailability.UNAVAILABLE_DEVICE_OFF_BODY)
                ) {
                    heartRate = null
                }
            }

            override fun onRegistrationFailed(throwable: Throwable) {
                if (heartRateCallback === this) heartRate = null
            }
        }
        heartRateCallback = callback
        measureClient.registerMeasureCallback(DataType.HEART_RATE_BPM, mainExecutor, callback)
    }

    private companion object {
        val TODAY_URI: Uri = Uri.parse("wear://*/tabs/today")
        const val REQUESTED_BODY_SENSORS = "requested_body_sensors"
    }
}

private fun DataItem.todayPayload(): TodayPayload? {
    val data = try {
        DataMapItem.fromDataItem(this).dataMap
    } catch (_: IllegalArgumentException) {
        return null
    }
    // Read optional keys only when present. DataMap primitive getters otherwise return zero.
    return TodayPayload.parse(buildMap {
        put("v", data.getInt("v"))
        put("date", data.getString("date"))
        if (data.containsKey("generatedAtMs")) put("generatedAtMs", data.getLong("generatedAtMs"))
        if (data.containsKey("score")) put("score", data.getInt("score"))
        if (data.containsKey("spikes")) put("spikes", data.getInt("spikes"))
        if (data.containsKey("scoreComputedAtMs")) put("scoreComputedAtMs", data.getLong("scoreComputedAtMs"))
    })
}
