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
import android.speech.RecognizerIntent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.health.services.client.HealthServices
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
    private var permissionRequestInFlight = false
    private var dataListener: DataClient.OnDataChangedListener? = null
    private var dataReadId = 0L
    private var heartRateCallback: MeasureCallback? = null

    private val requestBodySensors = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        permissionRequestInFlight = false
        permissionDenied = !it
        if (it && dataListener != null) startHeartRate()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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
        permissionDenied = !hasBodySensorsPermission() && !permissionRequestInFlight &&
            permissionPreferences.getBoolean(REQUESTED_BODY_SENSORS, false)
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

    private fun startHeartRate() {
        val session = dataListener ?: return
        if (heartRateCallback != null || permissionRequestInFlight) return

        val capabilities = measureClient.getCapabilitiesAsync()
        capabilities.addListener({
            if (dataListener !== session || heartRateCallback != null) return@addListener
            val supported = try {
                DataType.HEART_RATE_BPM in capabilities.get().supportedDataTypesMeasure
            } catch (_: ExecutionException) {
                false
            }
            if (!supported) return@addListener

            if (hasBodySensorsPermission()) {
                registerHeartRate()
            } else if (!permissionPreferences.getBoolean(REQUESTED_BODY_SENSORS, false)) {
                permissionPreferences.edit().putBoolean(REQUESTED_BODY_SENSORS, true).apply()
                permissionRequestInFlight = true
                requestBodySensors.launch(Manifest.permission.BODY_SENSORS)
            }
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
