package com.notel.notel

import android.animation.ValueAnimator
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.speech.RecognizerIntent
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.health.services.client.HealthServices
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.wear.ambient.AmbientLifecycleObserver
import androidx.health.services.client.MeasureCallback
import androidx.health.services.client.data.Availability
import androidx.health.services.client.data.DataPointContainer
import androidx.health.services.client.data.DataType
import androidx.health.services.client.data.DataTypeAvailability
import androidx.health.services.client.data.DeltaDataType
import com.google.android.gms.wearable.DataClient
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.Wearable
import java.time.Instant
import java.time.LocalDate
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors

open class WatchActivity : ComponentActivity() {
    protected open val allowTileLog = false
    private val noteStore by lazy { StoredWatchNotes(this) }
    private var noteQueued by mutableStateOf(false)
    private var noteCount by mutableStateOf(0)
    private var logStage by mutableStateOf(WatchLogStage.IDLE)
    private var receiptId by mutableStateOf<String?>(null)
    private var receiptPending by mutableStateOf(false)
    private var refreshing by mutableStateOf(false)
    private var foreground by mutableStateOf(false)
    private var hasFocus by mutableStateOf(false)
    private var ambient by mutableStateOf(false)
    private var motionEnabled by mutableStateOf(false)
    private val noteIo = Executors.newSingleThreadExecutor()
    private val noteListener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        noteCount = noteStore.preferences.all.size
        noteQueued = noteCount > 0
        receiptPending = receiptId?.let(noteStore.preferences::contains) == true
    }

    // PKG-4 (signed-in watch): the server session. All network work
    // runs on this single background thread; results return through
    // the main handler. The phone-push DataItem path below is
    // untouched and remains the signed-out fallback.
    private val serverApi by lazy { HttpWatchServerApi() }
    private val tokenStore by lazy { EncryptedWatchTokenStore(this) }
    private val summaryStore by lazy { PrefsWatchSummaryStore(this) }
    private val pairingController by lazy {
        PairingController(serverApi, tokenStore) { System.currentTimeMillis() }
    }
    private val summaryFetcher by lazy {
        WatchSummaryFetcher(serverApi, tokenStore, summaryStore) { System.currentTimeMillis() }
    }
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var signedIn by mutableStateOf(false)
    private var pairingUi by mutableStateOf<PairingUiState>(PairingUiState.Starting)
    private var serverSummary by mutableStateOf<WatchSummary?>(null)
    private var summaryFailed by mutableStateOf(false)
    private var pairingActive = false
    private var pairingStarting = false
    private var pairingPollIntervalMs = 3_000L
    private var pairingPoll: Runnable? = null
    private val dictate = { openDictation() }
    private val dictationResult = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val text = if (it.resultCode == Activity.RESULT_OK) {
            it.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                ?.firstOrNull()?.trim()?.takeIf(String::isNotEmpty)
        } else null
        if (text == null) {
            logStage = if (it.resultCode == Activity.RESULT_OK) WatchLogStage.NO_TEXT else WatchLogStage.IDLE
        } else {
            logStage = WatchLogStage.SAVING
            val capturedAt = System.currentTimeMillis()
            noteIo.execute {
                val id = WatchNoteQueue(noteStore).confirmId(text, capturedAt)
                runOnMain {
                    if (!isDestroyed) {
                        receiptId = id
                        receiptPending = id?.let(noteStore.preferences::contains) == true
                        logStage = if (id != null) WatchLogStage.SAVED else WatchLogStage.NOT_SAVED
                    }
                }
                // The saved note belongs to the queue, not the Activity lifecycle.
                if (id != null) WatchNoteWorker.schedule(applicationContext)
            }
        }
    }

    private fun openDictation() {
        if (logStage == WatchLogStage.LISTENING || logStage == WatchLogStage.SAVING) return
        logStage = WatchLogStage.LISTENING
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).putExtra(
            RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
        )
        try {
            dictationResult.launch(intent)
        } catch (_: ActivityNotFoundException) {
            logStage = WatchLogStage.UNAVAILABLE
        }
    }

    private fun openTileAction(intent: Intent?) {
        if (!allowTileLog || intent?.action != QUICK_LOG_ACTION) return
        intent.action = Intent.ACTION_MAIN // consume once, including across recreation
        clockHandler.post { if (foreground && !isDestroyed) openDictation() else tileLogPending = true }
    }

    private var tileLogPending = false

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        openTileAction(intent)
    }

    private val dataClient by lazy { Wearable.getDataClient(this) }
    private val measureClient by lazy { HealthServices.getClient(this).measureClient }
    private val permissionPreferences by lazy { getPreferences(MODE_PRIVATE) }
    private val clockHandler = Handler(Looper.getMainLooper())

    // Watch-initiated refresh (DESIGN.md §2.2): one ask to the phone
    // immediately on open/resume, then every ten minutes while this
    // activity is resumed. Keep the Play services wait off the summary
    // and pairing worker; the timer lives on the main handler and stops
    // in onPause. Ambient/doze is covered by the 15-minute periodic
    // ask (WatchRefreshWorker), not by this timer.
    private val refreshAsk = object : Runnable {
        override fun run() {
            WatchRefreshDelivery.requestAsk(applicationContext)
            clockHandler.postDelayed(this, WatchRefreshDelivery.IN_APP_ASK_INTERVAL_MS)
        }
    }

    // An ack's summary refresh lands in the summary store from the
    // listener service; re-read it so the open face advances in the
    // same beat (same render path as refreshSummary's result).
    private val summaryPreferences by lazy { getSharedPreferences("watch_summary", MODE_PRIVATE) }
    private val summaryListener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        val state = summaryStore.state()
        serverSummary = state.summary
        summaryFailed = state.lastFetchFailed
    }
    private val clockTick = Runnable { updateClock() }
    private var now by mutableStateOf(ZonedDateTime.now())
    private var payload by mutableStateOf<TodayPayload?>(null)
    private var heartRate by mutableStateOf<Double?>(null)
    private val expireHeartRate = Runnable { heartRate = null }

    private fun clearLiveHeartRate() {
        clockHandler.removeCallbacks(expireHeartRate)
        heartRate = null
    }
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
        if (permissionResultSettles(
                triggerIsDelivery = true,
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
        if (hasHeartRatePermission()) {
            permissionDenied = false
            if (dataListener != null) startHeartRate()
        } else {
            // Denied: caption only if the live state is the terminal mapping outcome.
            permissionDenied = settingsCaptionAction() == HeartRatePermissionAction.SHOW_SETTINGS_CAPTION
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lifecycle.addObserver(AmbientLifecycleObserver(this,
            object : AmbientLifecycleObserver.AmbientLifecycleCallback {
                override fun onEnterAmbient(ambientDetails: AmbientLifecycleObserver.AmbientDetails) {
                    ambient = true
                }
                override fun onExitAmbient() { ambient = false }
            },
        ))
        openTileAction(intent)
        // ComponentActivity reaches RESUMED only after onResume() returns (post-resume dispatch), so the
        // prompt decided in onResume launches from this ON_RESUME event, still inside the resume call.
        lifecycle.addObserver(LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME && promptOnResume) {
                promptOnResume = false
                launchBodySensorsPrompt()
            }
        })
        signedIn = pairingController.isSignedIn()
        val persisted = summaryStore.state()
        serverSummary = persisted.summary
        summaryFailed = persisted.lastFetchFailed
        setContent {
            BackHandler(logStage != WatchLogStage.IDLE) {
                if (logStage != WatchLogStage.SAVING) logStage = WatchLogStage.IDLE
            }
            if (logStage != WatchLogStage.IDLE) {
                WatchLogView(logStage, receiptPending, dictate,
                    onDone = { logStage = WatchLogStage.IDLE })
            } else if (!signedIn) {
                // The signed-out surface is the pairing screen, in full
                // (Juno §3.1). The fallback DataItem payload keeps
                // rendering on the complication while signed out.
                PairingView(state = pairingUi, onNewCode = { beginPairing() }, onDictate = dictate)
            } else {
                TabsWatchView(
                    now = now,
                    state = serverSummary?.let { WatchViewState.fromSummary(it, now, summaryFailed) }
                        ?: if (summaryFailed) {
                            WatchViewState(PayloadStatus.NO_PAYLOAD,
                                refreshFailedLine = getString(R.string.load_failed_title))
                        } else WatchViewState.from(payload, now),
                    heartRate = HeartRateState.from(heartRate, permissionDenied),
                    noteQueued = noteQueued,
                    onDictate = dictate,
                    noteCount = noteCount,
                    signedIn = true,
                    onRefresh = ::manualRefresh,
                    refreshInProgress = refreshing,
                    animated = foreground && hasFocus && !ambient && motionEnabled,
                )
            }
        }
    }

    override fun onStart() {
        super.onStart()
        noteStore.preferences.registerOnSharedPreferenceChangeListener(noteListener)
        noteCount = noteStore.preferences.all.size
        noteQueued = noteCount > 0
        receiptPending = receiptId?.let(noteStore.preferences::contains) == true
        WatchNoteWorker.schedule(this)
        WatchRefreshDelivery.schedulePeriodic(this)
        summaryPreferences.registerOnSharedPreferenceChangeListener(summaryListener)
        if (signedIn) {
            WatchSummaryWorker.schedule(this)
            refreshSummary()
        }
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
        foreground = true
        updateMotionEnabled()
        if (tileLogPending) {
            tileLogPending = false
            clockHandler.post { if (foreground && !isDestroyed) openDictation() }
        }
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
        // PKG-4 fetch triggers: app open/resume (signed in), and the
        // pairing surface with its poll while signed out.
        if (signedIn) {
            refreshSummary()
        } else {
            ensurePairing()
        }
        clockHandler.removeCallbacks(refreshAsk)
        clockHandler.post(refreshAsk)
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        hasFocus = hasWindowFocus
        if (hasWindowFocus) updateMotionEnabled()
    }

    private fun updateMotionEnabled() {
        motionEnabled = ValueAnimator.areAnimatorsEnabled() &&
            getSystemService(PowerManager::class.java)?.isPowerSaveMode != true
    }

    override fun onPause() {
        foreground = false
        clockHandler.removeCallbacks(refreshAsk)
        stopPairingPoll()
        val listener = dataListener
        dataListener = null
        if (listener != null) dataClient.removeListener(listener)
        clockHandler.removeCallbacks(clockTick)

        val callback = heartRateCallback
        heartRateCallback = null
        if (callback != null) measureClient.unregisterMeasureCallbackAsync(DataType.HEART_RATE_BPM, callback)
        clearLiveHeartRate()
        super.onPause()
    }

    override fun onStop() {
        noteStore.preferences.unregisterOnSharedPreferenceChangeListener(noteListener)
        summaryPreferences.unregisterOnSharedPreferenceChangeListener(summaryListener)
        dataReadId++
        if (permissionRequestInFlight) permissionAttemptStoppedAtMs = SystemClock.uptimeMillis()
        // The permission dialog itself can stop this activity; only a real exit ends the open.
        if (!permissionRequestInFlight) {
            promptedThisOpen = false
            permissionRecoveryAttemptedThisOpen = false
        }
        super.onStop()
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            if (!isDestroyed) block()
        } else {
            clockHandler.post { if (!isDestroyed) block() }
        }
    }

    /** Signed out: make sure a pairing attempt is live and polling.
     *  An attempt already in flight just resumes its poll. */
    private fun ensurePairing() {
        if (signedIn) return
        if (pairingActive) {
            schedulePairingPoll()
        } else {
            beginPairing()
        }
    }

    private fun beginPairing() {
        if (pairingStarting || pairingActive) return
        pairingStarting = true
        pairingUi = PairingUiState.Starting
        ioExecutor.execute {
            val startedAtMs = System.currentTimeMillis()
            when (val result = pairingController.beginPairing(Build.MODEL)) {
                is PairingBeginResult.Started -> runOnMain {
                    pairingStarting = false
                    pairingActive = true
                    pairingPollIntervalMs = result.pollIntervalMs
                    pairingUi = PairingUiState.ShowingCode(
                        result.code,
                        pairingLifetimeMinutes(startedAtMs, result.expiresAtMs),
                    )
                    schedulePairingPoll()
                }
                PairingBeginResult.Failed -> runOnMain {
                    pairingStarting = false
                    // No ruled string covers a failed start; the surface
                    // holds its title and instruction and retries quietly.
                    if (!signedIn) {
                        clockHandler.postDelayed({ if (!signedIn) beginPairing() }, PAIRING_START_RETRY_MS)
                    }
                }
            }
        }
    }

    private fun schedulePairingPoll() {
        stopPairingPoll()
        if (!pairingActive) return
        val poll = object : Runnable {
            override fun run() {
                // Polling lives only while the activity is resumed
                // (dataListener is its marker); the next resume
                // restarts the chain for the still-live attempt.
                if (dataListener == null) {
                    stopPairingPoll()
                    return
                }
                ioExecutor.execute {
                    val event = pairingController.poll()
                    runOnMain {
                        when (event) {
                            PairingPollEvent.Pending, PairingPollEvent.Failed ->
                                clockHandler.postDelayed(this, pairingPollIntervalMs)
                            PairingPollEvent.Approved -> {
                                pairingActive = false
                                stopPairingPoll()
                                signedIn = true
                                WatchSummaryWorker.schedule(this@WatchActivity)
                                refreshSummary()
                            }
                            PairingPollEvent.Denied -> {
                                pairingActive = false
                                stopPairingPoll()
                                pairingUi = PairingUiState.Denied
                            }
                            PairingPollEvent.Expired -> {
                                pairingActive = false
                                stopPairingPoll()
                                pairingUi = PairingUiState.Expired
                            }
                            PairingPollEvent.NotPairing -> stopPairingPoll()
                        }
                    }
                }
            }
        }
        pairingPoll = poll
        clockHandler.postDelayed(poll, pairingPollIntervalMs)
    }

    private fun stopPairingPoll() {
        pairingPoll?.let { clockHandler.removeCallbacks(it) }
        pairingPoll = null
    }

    /** One summary refresh; the outcome lands back in the persisted
     *  store state. A 401 drops to the pairing surface (Juno §3.2:
     *  byte-identical to any other signed-out render). */
    private fun manualRefresh() {
        if (refreshing) return
        refreshSummary()
        WatchRefreshDelivery.requestAsk(applicationContext)
    }

    private fun refreshSummary() {
        if (refreshing || !pairingController.isSignedIn()) return
        refreshing = true
        ioExecutor.execute {
            val outcome = summaryFetcher.refresh(LocalDate.now())
            runOnMain {
                refreshing = false
                if (outcome == FetchOutcome.TOKEN_INVALID) {
                    signedIn = false
                    pairingActive = false
                    beginPairing()
                    return@runOnMain
                }
                val state = summaryStore.state()
                serverSummary = state.summary
                summaryFailed = state.lastFetchFailed
                if (outcome == FetchOutcome.SUCCESS) pokeScoreComplication(this@WatchActivity)
            }
        }
    }

    private fun readToday() {
        val readId = ++dataReadId
        dataClient.getDataItems(TODAY_URI, DataClient.FILTER_LITERAL).addOnSuccessListener { items ->
            try {
                if (readId == dataReadId) {
                    payload = items.mapNotNull { it.toTodayPayload() }.maxByOrNull { it.generatedAtMs }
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

    /** The permission that gates heart rate on this device: READ_HEART_RATE from API 36, BODY_SENSORS below. */
    private fun heartRatePermission(): String = heartRatePermissionForSdk(Build.VERSION.SDK_INT)

    private fun hasHeartRatePermission(): Boolean =
        checkSelfPermission(heartRatePermission()) == PackageManager.PERMISSION_GRANTED

    private fun bodySensorsPermissionAction(): HeartRatePermissionAction = heartRateResumeAction(
        granted = hasHeartRatePermission(),
        requestedBefore = permissionPreferences.getBoolean(heartRateRequestedKey(heartRatePermission()), false),
        shouldShowRationale = shouldShowRequestPermissionRationale(heartRatePermission()),
    )

    private fun settingsCaptionAction(): HeartRatePermissionAction = heartRatePermissionAction(
        granted = hasHeartRatePermission(),
        requestedBefore = permissionPreferences.getBoolean(heartRateRequestedKey(heartRatePermission()), false),
        shouldShowRationale = shouldShowRequestPermissionRationale(heartRatePermission()),
    )

    private fun launchBodySensorsPrompt() {
        if (permissionRequestInFlight || promptedThisOpen || hasHeartRatePermission()) return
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
        val permission = heartRatePermission()
        permissionPreferences.edit().putBoolean(heartRateRequestedKey(permission), true).apply()
        requestBodySensors.launch(permission)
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
        if (heartRateCallback != null || permissionRequestInFlight || !hasHeartRatePermission()) return

        val capabilities = measureClient.getCapabilitiesAsync()
        capabilities.addListener({
            if (dataListener !== session || heartRateCallback != null) return@addListener
            val supported = try {
                DataType.HEART_RATE_BPM in capabilities.get().supportedDataTypesMeasure
            } catch (_: ExecutionException) {
                false
            }
            if (supported && hasHeartRatePermission()) registerHeartRate()
        }, mainExecutor)
    }

    private fun registerHeartRate() {
        val callback = object : MeasureCallback {
            override fun onDataReceived(data: DataPointContainer) {
                if (heartRateCallback !== this) return
                val latest = data.getData(DataType.HEART_RATE_BPM).maxByOrNull { it.timeDurationFromBoot }
                if (latest != null) {
                    val remaining = liveHeartRateRemainingMs(
                        latest.timeDurationFromBoot.toMillis(), SystemClock.elapsedRealtime(),
                    )
                    if (remaining == 0L || !latest.value.isFinite() || latest.value <= 0.0) {
                        clearLiveHeartRate()
                    } else {
                        clockHandler.removeCallbacks(expireHeartRate)
                        heartRate = latest.value
                        clockHandler.postDelayed(expireHeartRate, remaining)
                    }
                }
            }

            override fun onAvailabilityChanged(dataType: DeltaDataType<*, *>, availability: Availability) {
                if (heartRateCallback === this && (availability == DataTypeAvailability.UNAVAILABLE ||
                        availability == DataTypeAvailability.UNAVAILABLE_DEVICE_OFF_BODY)
                ) {
                    clearLiveHeartRate()
                }
            }

            override fun onRegistrationFailed(throwable: Throwable) {
                if (heartRateCallback === this) clearLiveHeartRate()
            }
        }
        heartRateCallback = callback
        measureClient.registerMeasureCallback(DataType.HEART_RATE_BPM, mainExecutor, callback)
    }

    override fun onDestroy() {
        clockHandler.removeCallbacksAndMessages(null)
        // Let accepted writes finish; discard subsequent UI callbacks.
        noteIo.shutdown()
        ioExecutor.shutdown()
        super.onDestroy()
    }

    internal companion object {
        const val QUICK_LOG_ACTION = "com.notel.notel.QUICK_LOG"
        val TODAY_URI: Uri = Uri.parse("wear://*/tabs/today")
        const val PAIRING_START_RETRY_MS = 15_000L
    }
}
