package com.notel.notel.playground.flutter.health_connect_bridge

import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Environment
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import android.provider.MediaStore
import androidx.activity.result.ActivityResultLauncher
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.aggregate.AggregateMetric
import androidx.health.connect.client.aggregate.AggregationResult
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ActiveCaloriesBurnedRecord
import androidx.health.connect.client.records.BasalMetabolicRateRecord
import androidx.health.connect.client.records.BloodPressureRecord
import androidx.health.connect.client.records.BoneMassRecord
import androidx.health.connect.client.records.BodyFatRecord
import androidx.health.connect.client.records.BodyTemperatureRecord
import androidx.health.connect.client.records.LeanBodyMassRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.HeartRateVariabilityRmssdRecord
import androidx.health.connect.client.records.HeightRecord
import androidx.health.connect.client.records.OxygenSaturationRecord
import androidx.health.connect.client.records.PowerRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.metadata.DataOrigin
import kotlin.reflect.KClass
import androidx.health.connect.client.records.RespiratoryRateRecord
import androidx.health.connect.client.records.RestingHeartRateRecord
import androidx.health.connect.client.records.DistanceRecord
import androidx.health.connect.client.records.ExerciseRoute
import androidx.health.connect.client.records.ExerciseRouteResult
import androidx.health.connect.client.records.ElevationGainedRecord
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.TotalCaloriesBurnedRecord
import androidx.health.connect.client.records.WeightRecord
import androidx.health.connect.client.request.AggregateGroupByDurationRequest
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import androidx.work.WorkInfo
import androidx.work.WorkManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import kotlin.math.roundToInt

/// Health Connect bridge as a proper FlutterPlugin (extracted from
/// MainActivity, where it previously lived as a hand-wired
/// MethodChannel).
///
/// Why a plugin: GeneratedPluginRegistrant registers this plugin on
/// EVERY FlutterEngine created in the app process — the main engine
/// AND the WorkManager background engine (the same mechanism that
/// registers WorkmanagerPlugin itself). The Daily Score background
/// runner (daily_score_background.dart) calls this exact channel
/// from the background isolate; before the extraction those calls hit
/// MissingPluginException because the handlers existed only in
/// MainActivity's engine. The channel name, method names, argument
/// shapes, result shapes, error codes/details, permission set,
/// timeouts, chunking and partial-result contracts are unchanged —
/// this is a transplant, not a rewrite. No Dart change was needed.
///
/// Seam decisions (see the package report for the full reasoning):
/// - Permission launcher: the launcher stays ACTIVITY-OWNED. It is
///   registered in MainActivity.onCreate via activityResultRegistry
///   (team lesson: registration in configureFlutterEngine can throw
///   or silently never fire, and a plugin has no onCreate). The
///   Activity publishes the registered launcher to
///   [activityPermissionLauncher] and forwards its result callback to
///   [deliverPermissionResult]; the plugin instance that launched a
///   request claims the result route at launch time
///   ([claimPendingPermissionResult]). Grant results, the
///   timeout/supersede/cancel semantics and the NO_LAUNCHER /
///   IN_FLIGHT / LAUNCH_FAILED error vocabulary are exactly as they
///   were in MainActivity. In a background engine (no Activity, or
///   none live) the published launcher is null and requestPermissions
///   fails with NO_LAUNCHER — the pre-existing code for exactly that
///   state.
/// - Coroutine scope: reads previously ran in the Activity's
///   lifecycleScope. They now run in [engineScope], a
///   SupervisorJob + Dispatchers.Main scope created when the plugin
///   attaches to an engine and cancelled when it detaches from that
///   engine ("detached from engine" ⇒ in-flight reads are
///   cancelled). Difference vs lifecycleScope: lifecycleScope also
///   cancels when the Activity is destroyed while its engine lives
///   on; engineScope does not — it is bound to the engine, which is
///   the only lifecycle a background engine has.
/// - Activity-bound methods: requestPermissions (see above),
///   openHealthConnectSettings and exportCsvFile's share sheet need
///   a foreground Activity. With none attached they fail fast with
///   the method's existing error code (NO_LAUNCHER / NO_SETTINGS /
///   CSV_EXPORT_FAILED) instead of crashing or hanging. The current
///   Dart background runner never calls them.
/// - Context: HealthConnectClient and all file/content operations
///   use the application context from the plugin binding — the same
///   client and providers the Activity context resolved to.
// BEGIN PURE ENRICHMENT (kotlinc harness extraction — keep this
// block free of Android / Health Connect types so the harness can
// compile it standalone with only the Kotlin stdlib).

/// One heart-rate sample flattened out of its record: the sample
/// time (epoch ms) and its beats per minute.
data class HrSamplePoint(val timeMs: Long, val bpm: Int)

/// One calorie record flattened to its interval + energy: the
/// record's [startMs, endMs) span and its FULL energy in kcal.
data class CalorieRecordSpan(val startMs: Long, val endMs: Long, val kcal: Double)

/// The enrichment computed for one session window. Null = data
/// absent (the zero rule: a computed 0 is missing data, never a
/// shipped number).
data class EnrichmentResult(
    val kcalActive: Int?,
    val kcalTotal: Int?,
    val hrAvg: Int?,
    val hrMax: Int?
)

/// ROUND 4 (workout sync F2) — the per-window enrichment
/// bucketer. PURE: no client calls, no Android types — the record
/// sets are read ONCE over the sessions span by the caller and
/// bucketed here per unique [startMs, endMs) window.
///
/// Rules (DIAGNOSIS-ROUND4 §F2):
/// - hrAvg = rounded mean of the samples with
///   startMs ≤ t < endMs (a sample exactly at endMs is excluded,
///   exactly at startMs included); hrMax = max such sample.
/// - kcalTotal / kcalActive = sum of the FULL energy of every
///   record whose [startMs, endMs) interval INTERSECTS the
///   window (writers align calorie records to their sessions;
///   a record straddling a window boundary counts once, in
///   full), summed as doubles and rounded once at the end.
/// - Zero rule (founder standing rule): any computed value ≤ 0
///   ships null — an empty window yields all nulls, never 0.
fun computeEnrichmentFromRecords(
    startMs: Long,
    endMs: Long,
    hrSamples: List<HrSamplePoint>,
    totalCalories: List<CalorieRecordSpan>,
    activeCalories: List<CalorieRecordSpan>,
    hrSamplesSorted: Boolean = false
): EnrichmentResult {
    var hrSum = 0L
    var hrCount = 0
    var hrMax: Int? = null
    var index = 0
    if (hrSamplesSorted) {
        var upper = hrSamples.size
        while (index < upper) {
            val middle = (index + upper) ushr 1
            if (hrSamples[middle].timeMs < startMs) index = middle + 1
            else upper = middle
        }
    }
    while (index < hrSamples.size) {
        val sample = hrSamples[index++]
        if (hrSamplesSorted && sample.timeMs >= endMs) break
        if (sample.timeMs >= startMs && sample.timeMs < endMs) {
            hrSum += sample.bpm
            hrCount++
            if (hrMax == null || sample.bpm > hrMax) hrMax = sample.bpm
        }
    }
    val hrAvg: Int? = if (hrCount > 0) {
        (hrSum.toDouble() / hrCount).roundToInt().takeIf { it > 0 }
    } else {
        null
    }
    val hrMaxOut: Int? = hrMax?.takeIf { it > 0 }

    fun kcalInWindow(records: List<CalorieRecordSpan>): Int? {
        var sum = 0.0
        var any = false
        for (record in records) {
            // [record.start, record.end) intersects
            // [startMs, endMs) — full energy counts.
            if (record.startMs < endMs && record.endMs > startMs) {
                sum += record.kcal
                any = true
            }
        }
        if (!any) return null
        return sum.roundToInt().takeIf { it > 0 }
    }

    return EnrichmentResult(
        kcalActive = kcalInWindow(activeCalories),
        kcalTotal = kcalInWindow(totalCalories),
        hrAvg = hrAvg,
        hrMax = hrMaxOut
    )
}

// END PURE ENRICHMENT

class HealthConnectBridgePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {

    companion object {
        private val captureClaims = HealthCaptureClaims()
        private val workoutRefreshClaims = HealthCaptureClaims()
        const val HC_CHANNEL = "com.notel.notel.playground.flutter/health_connect"
        const val HC_PROVIDER_PACKAGE = "com.google.android.apps.healthdata"
        // Must stay in sync with DailyScoreBackgroundScheduler.uniqueName
        // (Dart): the unique-work name whose scheduled state the
        // HEART RIDER 3 read-back (`getDailyScoreWorkState`) reports.
        const val DAILY_SCORE_UNIQUE_WORK = "tabs-daily-score-background"
        const val SETTINGS_ACTION = "android.health.connect.action.HEALTH_HOME_SETTINGS"
        // Aligned with the Dart side's request timeout
        // (HealthConnectService.requestTimeout, 4m30s): a pending
        // request older than this has no live Dart caller left —
        // Dart has already thrown REQUEST_TIMEOUT and attempted
        // cancelRequest (which clears the pending natively). If
        // that cancel never landed, the next launch SUPERSEDES the
        // dead pending instead of answering IN_FLIGHT. A younger
        // pending may still have a live caller at the HC UI, so it
        // is never superseded early. (Was 5 minutes: up to 30s of
        // IN_FLIGHT answers past the death of any possible caller.)
        private const val REQUEST_TIMEOUT_MS = 4 * 60 * 1000L + 30 * 1000L

        // ── Activity-owned permission-launcher bridge ─────────────
        // MainActivity registers the HC permission launcher in its
        // onCreate (unchanged) and publishes it here; it clears the
        // reference in onDestroy. Null whenever no Activity with a
        // registered launcher is alive — always the case in the
        // WorkManager background engine.
        @Volatile
        var activityPermissionLauncher: ActivityResultLauncher<Set<String>>? = null

        // The plugin instance with a permission request in flight.
        // Claimed at launch time (never at attach time), so when two
        // engines coexist in one process the result is routed to the
        // instance that actually launched — in practice only the
        // foreground instance can launch at all.
        @Volatile
        private var pendingPermissionPlugin: HealthConnectBridgePlugin? = null

        /// MainActivity's launcher callback forwards the granted set
        /// here. A delivery with no claimed instance is stale (timed
        /// out / cancelled / superseded) and is dropped — the exact
        /// semantics of the old `pendingResult == null` early return.
        fun deliverPermissionResult(granted: Set<String>) {
            pendingPermissionPlugin?.onPermissionResult(granted)
        }

        @Volatile
        var activityRouteLauncher: ActivityResultLauncher<String>? = null
        private var pendingRoutePlugin: HealthConnectBridgePlugin? = null

        fun deliverRouteResult(owner: Activity, route: ExerciseRoute?) {
            pendingRoutePlugin?.onExerciseRouteResult(owner, route)
        }

        // ── Refresh keep-alive tap bridge (Oct 20, 2026) ─────────
        // Namespaced intent-extra key carrying the refresh date on
        // the keep-alive notification's tap intent (built by
        // RefreshKeepAliveService) and on any MainActivity intent
        // that delivers that tap.
        const val SCORE_TAP_DATE_EXTRA =
            "com.notel.notel.playground.flutter.health_connect_bridge.SCORE_TAP_DATE"

        // The date from a keep-alive notification tap, held until
        // Dart takes it via takePendingScoreTap (consume-once).
        // Static like the permission-launcher bridge: the tap can
        // land on an Activity whose engine's plugin instance is a
        // different object than the one that started the service,
        // and a cold start may publish before any Dart calls in.
        @Volatile
        private var pendingScoreTapDate: String? = null

        /// MainActivity forwards its intent from BOTH onCreate and
        /// onNewIntent (singleTop reuse delivers taps to a live
        /// Activity through onNewIntent only). A missing / blank
        /// extra publishes nothing and never clears a held date.
        fun publishScoreTapFromIntent(intent: Intent?) {
            val date = intent?.getStringExtra(SCORE_TAP_DATE_EXTRA)
            if (!date.isNullOrBlank()) {
                pendingScoreTapDate = date
            }
        }

        /// Consume-once read for the plugin instance Dart calls.
        fun takePendingScoreTapDate(): String? {
            val date = pendingScoreTapDate
            pendingScoreTapDate = null
            return date
        }
    }

    private lateinit var applicationContext: Context
    private lateinit var engineScope: CoroutineScope
    private var channel: MethodChannel? = null
    private var activity: Activity? = null

    // Must stay in sync with HealthConnectService.requiredPermissions (Dart).
    private val hcPermissions: Set<String> by lazy {
        setOf(
            HealthPermission.getReadPermission(HeartRateRecord::class),
            HealthPermission.getReadPermission(SleepSessionRecord::class),
            HealthPermission.getReadPermission(StepsRecord::class),
            HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class),
            HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class),
            HealthPermission.getReadPermission(BasalMetabolicRateRecord::class),
            HealthPermission.getReadPermission(WeightRecord::class),
            HealthPermission.getReadPermission(HeightRecord::class),
            HealthPermission.getReadPermission(HeartRateVariabilityRmssdRecord::class),
            HealthPermission.getReadPermission(RespiratoryRateRecord::class),
            HealthPermission.getReadPermission(OxygenSaturationRecord::class),
            HealthPermission.getReadPermission(RestingHeartRateRecord::class),
            HealthPermission.getReadPermission(PowerRecord::class),
            HealthPermission.getReadPermission(BloodPressureRecord::class),
            "android.permission.health.READ_HEALTH_DATA_HISTORY"
        )
    }

    private var pendingResult: MethodChannel.Result? = null
    private var pendingSince: Long = 0L

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        engineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        channel = MethodChannel(binding.binaryMessenger, HC_CHANNEL)
        channel?.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        // Named cancellation semantics: detached-from-engine ⇒ the
        // engine scope is cancelled and every in-flight read with it.
        engineScope.cancel()
        captureClaims.detach(this)
        workoutRefreshClaims.detach(this)
        releasePendingPermissionResult()
        clearRouteRequest()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        clearRouteRequest()
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        clearRouteRequest()
        activity = null
    }

    private fun claimPendingPermissionResult() {
        pendingPermissionPlugin = this
    }

    private fun releasePendingPermissionResult() {
        if (pendingPermissionPlugin === this) {
            pendingPermissionPlugin = null
        }
    }

    /// The Activity-owned launcher's callback, routed here by
    /// [deliverPermissionResult]. Body is the old MainActivity
    /// callback verbatim, against this instance's pending state.
    fun onPermissionResult(granted: Set<String>) {
        val r = pendingResult
        pendingResult = null
        releasePendingPermissionResult()
        if (r == null) return // stale (timed out / cancelled / superseded)
        try {
            r.success(granted.toList())
        } catch (_: Exception) {
            // Result already consumed — nothing to do.
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        // Staging has a separate package and synthetic-only data. This
        // guard covers every engine, including WorkManager, even if a
        // future plugin manifest accidentally adds a health permission.
        if (applicationContext.packageName == "com.notel.notel.staging") {
            when (call.method) {
                "isAvailable" -> { result.success(false); return }
                "getGrantedPermissions" -> { result.success(emptyList<String>()); return }
                "exportCsvFile", "savePdfToDownloads" -> {} // synthetic file output only
                else -> { result.error("STAGING_DISABLED", "Health Connect is disabled in Tabs Staging.", null); return }
            }
        }
        when (call.method) {
            "acquireWorkoutRefreshClaim" -> workoutRefreshClaims.acquire(this) { result.success(it) }
            "releaseWorkoutRefreshClaim" -> {
                (call.arguments as? Number)?.let { workoutRefreshClaims.release(this, it.toLong()) }
                result.success(null)
            }
            "acquireHealthCaptureClaim" -> captureClaims.acquire(this) { result.success(it) }
            "releaseHealthCaptureClaim" -> {
                (call.arguments as? Number)?.let { captureClaims.release(this, it.toLong()) }
                result.success(null)
            }
            // Refresh keep-alive (Oct 20, 2026): foreground-service
            // keep-alive for a manual Daily Score refresh + its
            // notification-tap seam. See RefreshKeepAliveService.
            "startRefreshKeepAlive" -> startRefreshKeepAlive(
                call.argument<String>("date"), result
            )
            "stopRefreshKeepAlive" -> stopRefreshKeepAlive(result)
            "takePendingScoreTap" -> result.success(takePendingScoreTapDate())
            // HEART RIDER 3 (Dec 5, 2026, F5): scheduled-state
            // read-back for the Daily Score periodic work.
            "getDailyScoreWorkState" -> getDailyScoreWorkState(result)
            "isAvailable" -> checkAvailability(result)
            "requestPermissions" -> requestHcPermissions(result)
            "requestWorkoutPermissions" -> {
                if (activity == null) {
                    result.error("NO_ACTIVITY", "Open Tabs to connect workouts.", null)
                } else {
                    requestHcPermissions(result, setOf(
                        HealthPermission.getReadPermission(ExerciseSessionRecord::class),
                        HealthPermission.getReadPermission(DistanceRecord::class),
                        HealthPermission.getReadPermission(ElevationGainedRecord::class),
                    ))
                }
            }
            "readExerciseRoute" -> readExerciseRoute(call.argument<String>("recordId"), result)
            "cancelRequest" -> cancelPendingRequest(result)
            "getGrantedPermissions" -> getGrantedPermissions(result)
            "probeReadAccess" -> probeReadAccess(result)
            "readRecentTrackerEvidence" -> readRecentTrackerEvidence(call.argument<String>("source"), result)
            "readWithingsMeasurements" -> readWithingsMeasurements(
                call.argument<String>("metric"), call.argument<Int>("days"),
                call.argument<Boolean>("latestPerDay") == true, result
            )
            "requestWithingsMeasurementPermission" -> {
                // Optional body-only grants do NOT alter the generic required
                // set, background capture or post-grant sync.
                val permission = when (call.argument<String>("metric")) {
                    "boneMass" -> HealthPermission.getReadPermission(BoneMassRecord::class)
                    "leanBodyMass" -> HealthPermission.getReadPermission(LeanBodyMassRecord::class)
                    "bodyFat" -> HealthPermission.getReadPermission(BodyFatRecord::class)
                    "bodyTemperature" -> HealthPermission.getReadPermission(BodyTemperatureRecord::class)
                    else -> null
                }
                if (permission == null || activity?.hasWindowFocus() != true) {
                    result.error("UNAVAILABLE", "Open the Withings readings screen to request access.", null)
                } else {
                    requestHcPermissions(result, setOf(permission))
                }
            }
            "openHealthConnectSettings" -> openSettings(result)
            // Round 13: typed Health Connect reads.
            "readHeartRateSamples" -> readHeartRateSamples(call.argument<String>("dateStr"), result)
            "readActiveCalories" -> readActiveCalories(call.argument<String>("dateStr"), result)
            "readTotalCalories" -> readTotalCalories(call.argument<String>("dateStr"), result)
            "readSleepMinutes" -> readSleepMinutes(call.argument<String>("dateStr"), result)
            "readSleepStages" -> readSleepStages(call.argument<String>("dateStr"), result)
            "readRestingHeartRate" -> readRestingHeartRate(call.argument<String>("dateStr"), result)
            "readRestingHrHistory" -> readRestingHrHistory(call.argument<Int>("days"), result)
            "readCaloriesHistory" -> readCaloriesHistory(
                call.argument<Int>("days"), result, call.argument<Int>("endOffsetDays") ?: 0)
            "readStepsHistory" -> readStepsHistory(call.argument<Int>("days"), result)
            "readTotalCaloriesHistory" -> readTotalCaloriesHistory(call.argument<Int>("days"), result)
            "readExerciseSessions" -> readExerciseSessions(call.argument<Int>("days"), result)
            "readExerciseSessionsRich" -> readExerciseSessionsRich(call.argument<Int>("days"), result)
            "readBloodPressure" -> readBloodPressure(call.argument<Int>("days"), result)
            "readSteps" -> readSteps(call.argument<String>("dateStr"), result)
            // Round 30: profile Auto-Fill reads (native
            // HealthConnectManager.readLatestWeight/readLatestHeight).
            "readLatestWeightKg" -> readLatestWeightKg(result)
            "readLatestHeightCm" -> readLatestHeightCm(result)
            // Round 48: Key Metrics reads (native
            // HealthConnectManager.readRespiratoryRate /
            // readOxygenSaturation / readHeartRateVariability),
            // range reads for the Sleep picker + CSV export
            // (readHistoricalSleepWithDeep /
            // readHistoricalHeartRateWithSpikes), and the CSV
            // export file hand-off (native exportMetricsCsvAsync:
            // Downloads copy + share sheet).
            "readRespiratoryRate" -> readRespiratoryRate(call.argument<String>("dateStr"), result)
            "readOxygenSaturation" -> readOxygenSaturation(call.argument<String>("dateStr"), result)
            "readHrvRmssd" -> readHrvRmssd(call.argument<String>("dateStr"), result)
            "readHrvSamples" -> readHrvSamples(call.argument<Int>("days"), result)
            "readSleepHistory" -> readSleepHistory(call.argument<Int>("days"), result)
            "readWrappedYearAggregates" -> readWrappedYearAggregates(call.argument<Int>("year"), result)
            "readSpikeCounts" -> readSpikeCounts(call.argument<Int>("days"), result)
            "readHrSamples" -> readHrSamples(call.argument<Int>("days"), result)
            "readHrSamplesRange" -> readHrSamplesRange(
                call.argument<Number>("startMs")?.toLong(),
                call.argument<Number>("endMs")?.toLong(),
                result
            )
            "readHrMinuteAggregates" -> readHrMinuteAggregates(
                call.argument<Number>("startMs")?.toLong(),
                call.argument<Number>("endMs")?.toLong(),
                result
            )
            "exportCsvFile" -> exportCsvFile(
                call.argument<String>("fileName"),
                call.argument<String>("content"),
                result
            )
            // Report Downloads copy (report-pdf fix): the byte
            // sibling of exportCsvFile's Downloads hand-off — same
            // channel, MediaStore Downloads write, but no share
            // sheet and no cache file: the PDF bytes arrive from
            // Dart exactly as generated/shared.
            "savePdfToDownloads" -> savePdfToDownloads(
                call.argument<String>("fileName"),
                call.argument<ByteArray>("bytes"),
                result
            )
            else -> result.notImplemented()
        }
    }

    // ── Daily Score schedule read-back (HEART RIDER 3, F5) ──────
    // Reports the WorkManager state of the Daily Score periodic
    // work as ONE coarse code (ACCEPTANCE D1: no payloads, no
    // timestamps): ENQUEUED / RUNNING / BLOCKED / CANCELLED /
    // FAILED / NONE / UNKNOWN. The future is awaited off the main
    // thread with a short bound; any failure (WorkManager not
    // initialized in this process, a wedged future) answers
    // UNKNOWN — the Dart side records UNKNOWN and startup never
    // blocks on this (D3). A unique-work query normally returns
    // the one live periodic entry; when several infos exist the
    // most "alive" state wins (RUNNING > BLOCKED > ENQUEUED >
    // FAILED > CANCELLED). SUCCEEDED-only infos mean the periodic
    // chain is gone (periodic work never terminates in SUCCEEDED
    // while scheduled), so they read as NONE — which makes the
    // Dart verify re-register.
    private fun getDailyScoreWorkState(result: MethodChannel.Result) {
        engineScope.launch {
            val code = try {
                val infos = withContext(Dispatchers.IO) {
                    WorkManager.getInstance(applicationContext)
                        .getWorkInfosForUniqueWork(DAILY_SCORE_UNIQUE_WORK)
                        .get(5, java.util.concurrent.TimeUnit.SECONDS)
                }
                workStateCode(infos)
            } catch (e: Exception) {
                "UNKNOWN"
            }
            try {
                result.success(code)
            } catch (_: Exception) {
                // Result already consumed / engine gone — the
                // read-back is best-effort by design.
            }
        }
    }

    private fun workStateCode(infos: List<WorkInfo>): String {
        if (infos.isEmpty()) return "NONE"
        val states = infos.map { it.state }
        return when {
            WorkInfo.State.RUNNING in states -> "RUNNING"
            WorkInfo.State.BLOCKED in states -> "BLOCKED"
            WorkInfo.State.ENQUEUED in states -> "ENQUEUED"
            WorkInfo.State.FAILED in states -> "FAILED"
            WorkInfo.State.CANCELLED in states -> "CANCELLED"
            else -> "NONE" // SUCCEEDED-only: periodic chain is gone
        }
    }

    // ── Refresh keep-alive ───────────────────────────────────────
    // No silent failures (team lesson): every failure returns a
    // structured channel error Dart can catch. Start failures map
    // on the Dart side to the single code FGS_START_FAILED (Juno
    // Ruling 3); the native exception CLASS ONLY goes to logcat
    // and to the error details slot — never a message, never any
    // health value (this path carries none anyway: the only
    // argument is the refresh date).

    private fun startRefreshKeepAlive(date: String?, result: MethodChannel.Result) {
        if (date.isNullOrBlank()) {
            result.error(
                "FGS_START_FAILED",
                "Refresh keep-alive start needs a date.",
                "IllegalArgumentException"
            )
            return
        }
        try {
            val intent = Intent(
                applicationContext,
                RefreshKeepAliveService::class.java
            ).apply {
                action = RefreshKeepAliveService.ACTION_START
                putExtra(SCORE_TAP_DATE_EXTRA, date)
            }
            // A second start while running re-delivers to the same
            // service (idempotent: it rebuilds its one notification
            // with the newest date extra).
            ContextCompat.startForegroundService(applicationContext, intent)
            result.success(true)
        } catch (e: Exception) {
            // Includes SecurityException (e.g. foreground-service
            // start restrictions): Juno Ruling 3 — Dart proceeds
            // in-process and surfaces the failure on the outcome.
            Log.e("RefreshKeepAlive", "start failed: ${e.javaClass.simpleName}")
            result.error("FGS_START_FAILED", "Refresh keep-alive could not start.", e.javaClass.simpleName)
        }
    }

    private fun stopRefreshKeepAlive(result: MethodChannel.Result) {
        try {
            // stopService is a no-op when the service is not
            // running, which makes stop idempotent by construction.
            applicationContext.stopService(
                Intent(applicationContext, RefreshKeepAliveService::class.java)
            )
            result.success(true)
        } catch (e: Exception) {
            Log.e("RefreshKeepAlive", "stop failed: ${e.javaClass.simpleName}")
            result.error("FGS_STOP_FAILED", "Refresh keep-alive could not stop.", e.javaClass.simpleName)
        }
    }

    private fun checkAvailability(result: MethodChannel.Result) {
        try {
            val status = HealthConnectClient.getSdkStatus(applicationContext, HC_PROVIDER_PACKAGE)
            result.success(status == HealthConnectClient.SDK_AVAILABLE)
        } catch (e: Exception) {
            result.error("AVAILABILITY_CHECK_FAILED", e.message, null)
        }
    }

    private fun requestHcPermissions(
        result: MethodChannel.Result,
        permissions: Set<String> = hcPermissions
    ) {
        val now = SystemClock.elapsedRealtime()
        val pending = pendingResult
        if (pending != null) {
            if (now - pendingSince < REQUEST_TIMEOUT_MS) {
                result.error(
                    "IN_FLIGHT",
                    "A Health Connect permission request is already in progress.",
                    null
                )
                return
            }
            // Stale: supersede so a wedged request never blocks future ones.
            try {
                pending.error("SUPERSEDED", "Superseded by a newer request.", null)
            } catch (_: Exception) {
            }
            pendingResult = null
        }
        // The launcher itself stays Activity-owned (registered in
        // MainActivity.onCreate — see the class doc); this bridge
        // reference is null until that registration publishes it, and
        // always in a background engine with no live Activity.
        val launcher = activityPermissionLauncher
        if (launcher == null) {
            result.error("NO_LAUNCHER", "Permission launcher is not registered.", null)
            return
        }
        // Round 12b: never launch with an empty set — Health Connect closes
        // immediately with an empty result, which is indistinguishable from a
        // user deny. Fail visibly instead.
        if (permissions.isEmpty()) {
            result.error(
                "EMPTY_PERMISSION_SET",
                "No Health Connect permissions configured to request.",
                null
            )
            return
        }
        try {
            val status = HealthConnectClient.getSdkStatus(applicationContext, HC_PROVIDER_PACKAGE)
            if (status != HealthConnectClient.SDK_AVAILABLE) {
                result.error(
                    "HC_UNAVAILABLE",
                    "Health Connect is not available on this device.",
                    null
                )
                return
            }
        } catch (e: Exception) {
            result.error("AVAILABILITY_CHECK_FAILED", e.message, null)
            return
        }
        pendingResult = result
        pendingSince = now
        claimPendingPermissionResult()
        try {
            launcher.launch(permissions)
        } catch (e: Exception) {
            pendingResult = null
            releasePendingPermissionResult()
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private data class PendingRoute(val owner: Activity, val result: MethodChannel.Result)
    private var pendingRoute: PendingRoute? = null

    private fun clearRouteRequest() {
        val pending = pendingRoute
        pendingRoute = null
        if (pendingRoutePlugin === this) pendingRoutePlugin = null
        pending?.result?.success(null)
    }

    private fun onExerciseRouteResult(owner: Activity, route: ExerciseRoute?) {
        val pending = pendingRoute ?: return
        if (owner !== pending.owner) return
        pendingRoute = null
        if (pendingRoutePlugin === this) pendingRoutePlugin = null
        finishRoute(owner, route, pending.result)
    }

    private fun finishRoute(
        owner: Activity,
        route: ExerciseRoute?,
        result: MethodChannel.Result
    ) {
        engineScope.launch {
            val points = withContext(Dispatchers.Default) {
                val locations = route?.route.orEmpty()
                    .asSequence()
                    .filter { it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0 }
                    .sortedBy { it.time }
                    .toList()
                val count = minOf(512, locations.size)
                if (count < 2) null else (0 until count).map { index ->
                    val location = locations[index.toLong().times(locations.lastIndex)
                        .div(count - 1).toInt()]
                    listOf(location.latitude, location.longitude)
                }
            }
            result.success(if (activity === owner) points else null)
        }
    }

    /// Invoked only by an explicit tap on the selected activity's detail.
    /// Third-party routes needing consent use the OS one-time contract, not
    /// a persistent grant or a background location read.
    private fun readExerciseRoute(recordId: String?, result: MethodChannel.Result) {
        val owner = activity
        if (recordId.isNullOrBlank() || owner == null || !owner.hasWindowFocus() ||
            pendingRoutePlugin != null
        ) {
            result.success(null)
            return
        }
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val granted = client.permissionController.getGrantedPermissions()
                if (!granted.contains(HealthPermission.getReadPermission(ExerciseSessionRecord::class))) {
                    result.success(null)
                    return@launch
                }
                val session = client.readRecord(ExerciseSessionRecord::class, recordId).record
                if (activity !== owner || !owner.hasWindowFocus()) {
                    result.success(null)
                    return@launch
                }
                when (val route = session.exerciseRouteResult) {
                    is ExerciseRouteResult.Data -> finishRoute(owner, route.exerciseRoute, result)
                    is ExerciseRouteResult.ConsentRequired -> {
                        val launcher = activityRouteLauncher
                        if (launcher == null || pendingRoutePlugin != null) {
                            result.success(null)
                            return@launch
                        }
                        pendingRoute = PendingRoute(owner, result)
                        pendingRoutePlugin = this@HealthConnectBridgePlugin
                        launcher.launch(recordId)
                    }
                    else -> result.success(null)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (pendingRoute?.result === result) clearRouteRequest()
                else result.success(null)
            }
        }
    }

    private fun cancelPendingRequest(result: MethodChannel.Result) {
        val pending = pendingResult
        pendingResult = null
        releasePendingPermissionResult()
        if (pending != null) {
            try {
                pending.error("CANCELLED", "Request cancelled.", null)
            } catch (_: Exception) {
            }
        }
        result.success(true)
    }

    private fun getGrantedPermissions(result: MethodChannel.Result) {
        val client = try {
            HealthConnectClient.getOrCreate(applicationContext)
        } catch (e: Exception) {
            result.error("CLIENT_UNAVAILABLE", e.message, hcErrorDetails(e))
            return
        }
        engineScope.launch {
            try {
                val granted = client.permissionController.getGrantedPermissions()
                result.success(granted.toList())
            } catch (e: Exception) {
                result.error("GRANTED_CHECK_FAILED", e.message, hcErrorDetails(e))
            }
        }
    }

    private fun openSettings(result: MethodChannel.Result) {
        // Activity-bound: with no Activity attached (background
        // engine) there is nothing to open — fail with this method's
        // existing error code instead of crashing or hanging.
        val act = activity
        if (act == null) {
            result.error("NO_SETTINGS", "No foreground activity is available.", null)
            return
        }
        try {
            act.startActivity(Intent(SETTINGS_ACTION))
            result.success(true)
        } catch (e: Exception) {
            result.error("NO_SETTINGS", e.message, null)
        }
    }

    // ── Round 13: typed Health Connect reads ──────────────────────────────────
    // Ports of the native app's `data/healthconnect/HealthConnectManager.kt`
    // query patterns, exposed to Dart on the same channel.
    //
    // Rules (same as round 12 + the founder's data rules):
    // - Every suspend call runs in engineScope.launch (the plugin's
    // engine-scoped coroutine scope — see the plugin class doc).
    // - Every failure returns result.error with a distinct visible code.
    // - "No data" is a successful null/empty result — never a fabricated
    //   number. Health VALUES are never logged.
    // - Mock/self records (package priority ≤ -100) are dropped everywhere,
    //   verbatim from the native app.

    private fun hcClientOrError(result: MethodChannel.Result): HealthConnectClient? {
        return try {
            HealthConnectClient.getOrCreate(applicationContext)
        } catch (e: Exception) {
            result.error("CLIENT_UNAVAILABLE", e.message, hcErrorDetails(e))
            null
        }
    }

    /// HC read hardening — instrument, don't swallow: the exception
    /// CLASS ONLY travels to Dart in the channel error DETAILS slot,
    /// so the surfaced UI error identifies the real failure type
    /// (e.g. "SecurityException", "IllegalStateException") without
    /// exposing raw exception text. Codes stay stable for UI
    /// pattern-matching. Class name only — never the message, never
    /// health values (Juno J1).
    private fun hcErrorDetails(e: Exception): String {
        return e.javaClass.simpleName.takeIf { it.isNotBlank() } ?: "Exception"
    }

    private fun packagePriority(packageName: String): Int = when (packageName) {
        "com.fitbit.FitbitMobile" -> 100
        "com.ouraring.oura" -> 90
        "com.google.android.apps.fitness" -> 80
        "com.sec.android.app.shealth" -> 80
        "com.urbandroid.sleep" -> 70
        "com.sleepcycle.android" -> 70
        "com.notel.notel" -> -100
        else -> 0
    }

    private fun <T : Record> nonMock(records: List<T>): List<T> =
        records.filter { packagePriority(it.metadata.dataOrigin.packageName) > -100 }

    private fun localDateOf(dateStr: String?): LocalDate = try {
        if (dateStr == "today" || dateStr.isNullOrBlank()) LocalDate.now()
        else LocalDate.parse(dateStr)
    } catch (_: Exception) {
        LocalDate.now()
    }

    private fun dayRange(dateStr: String?): Pair<Instant, Instant> {
        val start = localDateOf(dateStr).atStartOfDay(ZoneId.systemDefault()).toInstant()
        return start to start.plus(1, ChronoUnit.DAYS)
    }

    private fun mergeIntervals(intervals: List<Pair<Instant, Instant>>): List<Pair<Instant, Instant>> {
        if (intervals.isEmpty()) return emptyList()
        val sorted = intervals.sortedBy { it.first }
        val result = mutableListOf<Pair<Instant, Instant>>()
        var current = sorted[0]
        for (i in 1 until sorted.size) {
            val next = sorted[i]
            if (next.first.isBefore(current.second) || next.first == current.second) {
                if (next.second.isAfter(current.second)) {
                    current = current.first to next.second
                }
            } else {
                result.add(current)
                current = next
            }
        }
        result.add(current)
        return result
    }

    /// Genuinely-asleep pieces of one session: the session interval
    /// minus its awake-stage intervals. Awake intervals are merged
    /// (via [mergeIntervals]) and clamped to the session interval
    /// first, so awake time outside the session never subtracts and
    /// overlapping awake stages never double-subtract. Returns the
    /// remaining asleep pieces in ascending order; empty when the
    /// session interval is empty or fully awake.
    private fun subtractAwake(
        sessionStart: Instant,
        sessionEnd: Instant,
        awakeIntervals: List<Pair<Instant, Instant>>
    ): List<Pair<Instant, Instant>> {
        if (!sessionEnd.isAfter(sessionStart)) return emptyList()
        val clampedAwake = mergeIntervals(awakeIntervals)
            .map { (awakeStart, awakeEnd) ->
                maxOf(awakeStart, sessionStart) to minOf(awakeEnd, sessionEnd)
            }
            .filter { it.first.isBefore(it.second) }
        if (clampedAwake.isEmpty()) return listOf(sessionStart to sessionEnd)
        val asleep = mutableListOf<Pair<Instant, Instant>>()
        var cursor = sessionStart
        for ((awakeStart, awakeEnd) in clampedAwake) {
            if (awakeStart.isAfter(cursor)) {
                asleep.add(cursor to awakeStart)
            }
            if (awakeEnd.isAfter(cursor)) {
                cursor = awakeEnd
            }
        }
        if (cursor.isBefore(sessionEnd)) {
            asleep.add(cursor to sessionEnd)
        }
        return asleep
    }

    /// Intraday HR read, chunked: the day is read in 4 × 6-hour
    /// windows, each paginated independently and each in its own
    /// try/catch, so one failing window or record set cannot zero
    /// the whole day (hardening: chunk + isolate). Samples flattened,
    /// mock records dropped, distinct by time, sorted ascending —
    /// semantics unchanged. Dart shapes:
    /// - all chunks OK: [{t: epochMs, bpm}] (legacy bare list)
    /// - some chunks failed, some samples read:
    ///   {samples: [...], partialError: details}
    /// - some chunks failed and NO samples were collected (B-01):
    ///   HR_SAMPLES_READ_FAILED — a partial success carrying an
    ///   empty series is indistinguishable on the Dart side from a
    ///   genuinely empty day and was cached as one, wiping the
    ///   previously cached series for the date; with nothing read,
    ///   the honest outcome is the failure shape below.
    /// - every chunk failed: HR_SAMPLES_READ_FAILED with the first
    ///   chunk's exception details, PLUS the outcome of an aggregate
    ///   probe (BPM_AVG over the day, a different HC service path):
    ///   if aggregates answer while record reads throw, the failure
    ///   is isolated to the record-level read path; if the probe
    ///   also throws, its exception is named too. Diagnostic only —
    ///   aggregate values never substitute for samples.
    private fun readHeartRateSamples(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        // Pagination, grouping and channel encoding can process many samples.
        // Keep it off the Android UI thread; MethodChannel.Result is thread-safe.
        engineScope.launch(Dispatchers.Default) {
            val (dayStart, dayEnd) = dayRange(dateStr)
            val records = mutableListOf<HeartRateRecord>()
            val chunkErrors = mutableListOf<String>()
            // Heart store-first fix (Nov 24, 2026) — bounded,
            // cancellable pagination. Previously this loop had NO
            // page cap, NO deadline and NO cancellation check: when
            // Health Connect's record reads crawled under the
            // capture pipeline's concurrent load, the coroutine
            // simply never answered, the Dart caller's 30 s timeout
            // fired — and the native coroutine KEPT RUNNING as a
            // zombie, so every retry added another one and the
            // wedge reinforced itself. Now: a whole-read deadline
            // just inside the Dart bound (25 s), a generous per-
            // chunk page cap, and a cooperative cancellation check
            // per page (engine detach cancels engineScope; the
            // check also stops the loop at the deadline). A chunk
            // stopped by the bound records a chunk error, so the
            // existing shapes below apply unchanged: all chunks
            // stopped → HR_SAMPLES_READ_FAILED; some stopped with
            // samples → the partial envelope; some stopped with NO
            // samples → B-01 failure.
            val deadlineMs = SystemClock.elapsedRealtime() + 25_000L
            val maxPagesPerChunk = 200
            var chunkStart = dayStart
            repeat(4) {
                val chunkEnd = minOf(chunkStart.plus(6, ChronoUnit.HOURS), dayEnd)
                try {
                    var pageToken: String? = null
                    var pages = 0
                    do {
                        if (!currentCoroutineContext().isActive ||
                            SystemClock.elapsedRealtime() > deadlineMs ||
                            pages >= maxPagesPerChunk
                        ) {
                            throw IllegalStateException(
                                "readHeartRateSamples pagination bound exceeded"
                            )
                        }
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = HeartRateRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        records.addAll(response.records)
                        pageToken = response.pageToken
                        pages++
                    } while (pageToken != null)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e: Exception) {
                    chunkErrors.add(hcErrorDetails(e))
                }
                chunkStart = chunkEnd
            }
            if (chunkErrors.size == 4) {
                // Total failure: discriminate the failing layer with
                // one aggregate call before reporting.
                val probe = try {
                    client.aggregate(
                        AggregateRequest(
                            metrics = setOf(HeartRateRecord.BPM_AVG),
                            timeRangeFilter = TimeRangeFilter.between(dayStart, dayEnd)
                        )
                    )
                    "aggregate probe: OK"
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e2: Exception) {
                    "aggregate probe: failed (${hcErrorDetails(e2)})"
                }
                result.error(
                    "HR_SAMPLES_READ_FAILED",
                    "Could not read heart rate samples.",
                    "${chunkErrors.first()} | $probe"
                )
                return@launch
            }
            val samples = nonMock(records)
                .flatMap { record ->
                    record.samples.map { sample ->
                        sample.time.toEpochMilli() to sample.beatsPerMinute.toInt()
                    }
                }
                .distinctBy { it.first }
                .sortedBy { it.first }
                .map { mapOf("t" to it.first, "bpm" to it.second) }
            if (chunkErrors.isNotEmpty() && samples.isEmpty()) {
                // B-01: partial failure with nothing collected is a
                // failure, not a partial success — see the shape
                // table in this function's header comment.
                result.error(
                    "HR_SAMPLES_READ_FAILED",
                    "Could not read heart rate samples.",
                    chunkErrors.first()
                )
                return@launch
            }
            if (chunkErrors.isEmpty()) {
                result.success(samples)
            } else {
                result.success(
                    mapOf(
                        "samples" to samples,
                        "partialError" to chunkErrors.first()
                    )
                )
            }
        }
    }

    // A real, recent, readable record from this writer is evidence of
    // data availability, not of complete import or all permissions.
    // Only a small status string leaves native; no values or identifiers.
    private fun readRecentTrackerEvidence(source: String?, result: MethodChannel.Result) {
        val origins = when (source) {
            "phone" -> emptySet()
            "oura" -> setOf(DataOrigin("com.ouraring.oura"))
            "googleHealth" -> setOf(DataOrigin("com.fitbit.FitbitMobile"))
            "garmin" -> setOf(DataOrigin("com.garmin.android.apps.connectmobile"))
            "galaxy" -> setOf(DataOrigin("com.sec.android.app.shealth"))
            "withings" -> setOf(DataOrigin(withingsPackage))
            else -> {
                result.success("unverified")
                return
            }
        }
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val granted = client.permissionController.getGrantedPermissions()
                val end = Instant.now()
                val window = TimeRangeFilter.between(end.minusSeconds(7 * 86_400L), end)
                var attempted = false
                var failed = false
                suspend fun <T : Record> found(type: KClass<T>): Boolean {
                    if (HealthPermission.getReadPermission(type) !in granted) return false
                    attempted = true
                    return try {
                        client.readRecords(
                            ReadRecordsRequest(
                                recordType = type,
                                timeRangeFilter = window,
                                dataOriginFilter = origins,
                                pageSize = 1
                            )
                        ).records.any {
                            source != "withings" || it.metadata.dataOrigin.packageName == withingsPackage
                        }
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        failed = true
                        false
                    }
                }
                val detected = found(StepsRecord::class) ||
                    found(SleepSessionRecord::class) ||
                    found(HeartRateRecord::class) ||
                    found(RestingHeartRateRecord::class) ||
                    found(ActiveCaloriesBurnedRecord::class) ||
                    found(HeartRateVariabilityRmssdRecord::class) ||
                    found(BloodPressureRecord::class) ||
                    (source == "withings" && (
                        found(WeightRecord::class) ||
                        found(HeightRecord::class) ||
                        found(BasalMetabolicRateRecord::class) ||
                        found(BoneMassRecord::class) ||
                        found(LeanBodyMassRecord::class) ||
                        found(BodyFatRecord::class) ||
                        found(BodyTemperatureRecord::class) ||
                        found(RespiratoryRateRecord::class)
                    ))
                result.success(when {
                    detected -> "detected"
                    attempted && !failed -> "noData"
                    else -> "unverified"
                })
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (_: Exception) {
                result.success("unverified")
            }
        }
    }

    // Official Withings Play package. Source label means writer app, not
    // proof of a particular sensor or a linked Withings cloud account.
    private val withingsPackage = "com.withings.wiscale2"
    // A screen can close while provider calls are still suspended. Bound
    // the engine-wide workload across route reopens as well as the UI.
    private val withingsReadSlots = Semaphore(2)

    // The new read-only owner-facing display uses a bounded, selected-type
    // foreground read only. It never goes through HistorySync/Bandit/upload.
    // No partial or capped query can be mistaken for an empty/complete set.
    private fun readWithingsMeasurements(metric: String?, days: Int?, latestPerDay: Boolean, result: MethodChannel.Result) {
        val act = activity
        if (act == null || !act.hasWindowFocus() || (days != 7 && days != 30)) {
            result.success(mapOf("status" to "unavailable"))
            return
        }
        val n = days ?: return result.success(mapOf("status" to "unavailable"))
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            val payload = withContext(Dispatchers.Default) {
                try {
                withTimeoutOrNull(12_000L) {
                    withingsReadSlots.withPermit {
                    val end = Instant.now()
                    val start = end.minus(n.toLong(), ChronoUnit.DAYS)
                    val granted = client.permissionController.getGrantedPermissions()
                    fun point(t: Instant, value: Double, second: Double? = null): Map<String, Any?> =
                        mapOf("t" to t.toEpochMilli(), "value" to value, "second" to second)
                    suspend fun <T : Record> read(
                        type: KClass<T>, transform: (T) -> Map<String, Any?>
                    ): Map<String, Any?> {
                        val permission = HealthPermission.getReadPermission(type)
                        if (permission !in granted) return mapOf("status" to "permission")
                        val seenTokens = mutableSetOf<String>()
                        var token: String? = null
                        val rows = linkedSetOf<Map<String, Any?>>()
                        var pages = 0
                        do {
                            val response = client.readRecords(ReadRecordsRequest(
                                recordType = type,
                                timeRangeFilter = TimeRangeFilter.between(start, end),
                                dataOriginFilter = setOf(DataOrigin(withingsPackage)),
                                pageSize = 250,
                                pageToken = token
                            ))
                            for (record in response.records) {
                                // Defensive source check in addition to request filter.
                                if (record.metadata.dataOrigin.packageName != withingsPackage) continue
                                val row = transform(record)
                                val t = row["t"] as Long
                                val value = row["value"] as Double
                                val second = row["second"] as Double?
                                if (t < start.toEpochMilli() || t >= end.toEpochMilli()) continue
                                if (!value.isFinite() || value < 0 ||
                                    (second != null && (!second.isFinite() || second < 0))) {
                                    return mapOf("status" to "unavailable")
                                }
                                // Exact same timestamp and values are one reading.
                                // Distinct values on the same timestamp are preserved.
                                rows.add(row)
                            }
                            pages++
                            token = response.pageToken?.takeIf { it.isNotEmpty() }
                            if (token != null && (pages >= 16 || !seenTokens.add(token))) {
                                return mapOf("status" to "limit")
                            }
                        } while (token != null)
                        // Permission could be revoked whilst paging.
                        if (permission !in client.permissionController.getGrantedPermissions()) {
                            return mapOf("status" to "permission")
                        }
                        val sorted = rows.sortedWith(
                            compareByDescending<Map<String, Any?>> { it["t"] as Long }
                                .thenByDescending { it["value"] as Double }
                                .thenByDescending { it["second"] as? Double ?: 0.0 }
                        )
                        // Key Metrics only renders the newest point per local
                        // calendar day. Do not send thousands of unused rows
                        // across the channel; the detail route still has all.
                        val records = if (latestPerDay) {
                            val zone = ZoneId.systemDefault()
                            sorted.distinctBy {
                                Instant.ofEpochMilli(it["t"] as Long).atZone(zone).toLocalDate()
                            }
                        } else sorted
                        return mapOf(
                            "status" to "ready",
                            "source" to withingsPackage,
                            "metric" to metric,
                            "records" to records
                        )
                    }
                    when (metric) {
                        "weight" -> read(WeightRecord::class) { point(it.time, it.weight.inKilograms) }
                        "height" -> read(HeightRecord::class) { point(it.time, it.height.inMeters * 100.0) }
                        "boneMass" -> read(BoneMassRecord::class) { point(it.time, it.mass.inKilograms) }
                        "leanBodyMass" -> read(LeanBodyMassRecord::class) { point(it.time, it.mass.inKilograms) }
                        "bodyFat" -> read(BodyFatRecord::class) { point(it.time, it.percentage.value) }
                        "bodyTemperature" -> read(BodyTemperatureRecord::class) { point(it.time, it.temperature.inCelsius) }
                        "bloodPressure" -> read(BloodPressureRecord::class) {
                            point(it.time, it.systolic.inMillimetersOfMercury, it.diastolic.inMillimetersOfMercury)
                        }
                        "restingHeartRate" -> read(RestingHeartRateRecord::class) { point(it.time, it.beatsPerMinute.toDouble()) }
                        "hrv" -> read(HeartRateVariabilityRmssdRecord::class) { point(it.time, it.heartRateVariabilityMillis) }
                        "respiratoryRate" -> read(RespiratoryRateRecord::class) { point(it.time, it.rate) }
                        "bmr" -> read(BasalMetabolicRateRecord::class) { point(it.time, it.basalMetabolicRate.inKilocaloriesPerDay) }
                        else -> mapOf("status" to "unavailable")
                    }
                    }
                } ?: mapOf("status" to "unavailable")
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Never log, upload or expose the provider's exception details.
                mapOf("status" to "unavailable")
            }
            }
            val visible = activity === act && act.hasWindowFocus()
            withContext(Dispatchers.Default) {
                result.success(if (visible) payload else mapOf("status" to "unavailable"))
            }
        }
    }

    /// Grant-state probe (Dart `probeReadAccess`): one tiny real
    /// RECORD-PATH read — StepsRecord over today, first page only,
    /// results discarded (Vera F6: the defect lives in the record
    /// path; aggregates answer even when readRecords throws, so an
    /// aggregate probe could pass over a dead record layer). A
    /// SecurityException here while the grant list reports complete
    /// is the stale-grant signature. Success means THIS record read
    /// worked — it is not proof every read works. No health values
    /// cross the channel in either direction (success is a boolean;
    /// failure carries the exception class only).
    private fun probeReadAccess(result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val (start, end) = dayRange("today")
                client.readRecords(
                    ReadRecordsRequest(
                        recordType = StepsRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(start, end),
                        pageSize = 1
                    )
                )
                result.success(true)
            } catch (e: Exception) {
                result.error("PROBE_READ_FAILED", "Probe read failed.", hcErrorDetails(e))
            }
        }
    }

    /// `active ?: total` kcal (native rule); null when both are null.
    private fun readActiveCalories(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                // End at "now" for today: ENERGY_TOTAL pads the rest of
                // the day with BMR otherwise (see LiveDayWindow).
                val (dayStart, dayEnd) = dayRange(dateStr)
                val (start, end) = LiveDayWindow.capAtNow(dayStart, dayEnd, Instant.now())
                if (!end.isAfter(start)) {
                    result.success(null)
                    return@launch
                }
                val response = client.aggregate(
                    AggregateRequest(
                        metrics = setOf(
                            ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL,
                            TotalCaloriesBurnedRecord.ENERGY_TOTAL
                        ),
                        timeRangeFilter = TimeRangeFilter.between(start, end)
                    )
                )
                val active = response[ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL]?.inKilocalories?.toInt()
                val total = response[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.toInt()
                result.success(active ?: total)
            } catch (e: Exception) {
                result.error("CALORIES_READ_FAILED", "Could not read active calories.", hcErrorDetails(e))
            }
        }
    }

    // Home's calorie ring shows total energy burned, not active energy.
    // Aggregate only this metric, with only its own read permission.
    private fun readTotalCalories(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val (dayStart, dayEnd) = dayRange(dateStr)
                val (start, end) = LiveDayWindow.capAtNow(dayStart, dayEnd, Instant.now())
                if (!end.isAfter(start)) {
                    result.success(null)
                    return@launch
                }
                val metric = TotalCaloriesBurnedRecord.ENERGY_TOTAL
                val response = client.aggregate(
                    AggregateRequest(
                        metrics = setOf(metric),
                        timeRangeFilter = TimeRangeFilter.between(start, end)
                    )
                )
                result.success(response[metric]?.inKilocalories?.toInt())
            } catch (e: Exception) {
                result.error("TOTAL_CALORIES_READ_FAILED", "Could not read total calories.", hcErrorDetails(e))
            }
        }
    }

    /// Single-day sleep minutes for Home's today vitals, under the
    /// founder's summed-bouts rule (Oct 28, 2026) — the same rule
    /// readSleepHistory's Dart summarizer applies: a night's sleep
    /// is ALL its bouts added up. Candidate sessions are the
    /// nonMock sessions attributed to the requested date by the
    /// WAKE-DATE rule: the local date of a session's endTime must
    /// equal the requested date (read over [startOfDay-1day,
    /// endOfDay]) — the identical attribution readSleepHistory
    /// uses (its dateOf() helper), so a session is counted for
    /// exactly one date and the following night is never folded
    /// into a past date's read. For each candidate, its
    /// genuinely-asleep intervals are the
    /// session interval minus its merged awake-stage intervals
    /// (AWAKE, AWAKE_IN_BED, OUT_OF_BED — see [subtractAwake]);
    /// those asleep intervals are unioned across ALL candidate
    /// sessions (via [mergeIntervals], so overlapping bouts never
    /// double-count) and the result is the union's total whole
    /// minutes. Null when there are no candidate sessions; a union
    /// totalling 0 returns 0 (Dart applies the zero rule).
    private fun readSleepMinutes(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val (startOfDay, endOfDay) = dayRange(dateStr)
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = SleepSessionRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(
                            startOfDay.minus(1, ChronoUnit.DAYS), endOfDay
                        )
                    )
                )
                // Wake-date attribution (same rule as
                // readSleepHistory's dateOf()): a session counts
                // for the requested date only when the LOCAL DATE
                // of its endTime equals that date.
                val requestedDate = localDateOf(dateStr)
                val zone = ZoneId.systemDefault()
                val candidates = nonMock(response.records).filter { session ->
                    ZonedDateTime.ofInstant(session.endTime, zone)
                        .toLocalDate() == requestedDate
                }
                if (candidates.isEmpty()) {
                    result.success(null)
                    return@launch
                }
                val asleepIntervals = mutableListOf<Pair<Instant, Instant>>()
                for (session in candidates) {
                    val awakeIntervals = session.stages
                        .filter {
                            it.stage == SleepSessionRecord.STAGE_TYPE_AWAKE ||
                                it.stage == SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED ||
                                it.stage == SleepSessionRecord.STAGE_TYPE_OUT_OF_BED
                        }
                        .map { it.startTime to it.endTime }
                    asleepIntervals.addAll(
                        subtractAwake(session.startTime, session.endTime, awakeIntervals)
                    )
                }
                // Total the union in milliseconds and convert ONCE
                // (Vera C-1): per-piece toMinutes() would discard
                // each piece's sub-minute remainder and could
                // disagree with the Dart summarizer's whole-night
                // total by up to (pieces - 1) minutes.
                val minutesAsleep = mergeIntervals(asleepIntervals)
                    .sumOf { Duration.between(it.first, it.second).toMillis() }
                    .div(60000).toInt()
                result.success(minutesAsleep)
            } catch (e: Exception) {
                result.error("SLEEP_READ_FAILED", "Could not read sleep session.", hcErrorDetails(e))
            }
        }
    }

    /// Round 18b — per-stage sleep breakdown for the Sleep Profile screen.
    /// Ports native `HealthConnectManager.readSleepSession` stage logic:
    /// best session (priority + duration), per-type merged intervals,
    /// `efficiency = totalAsleep / timeInBed * 100`.
    /// Returns a map {minutesAsleep, deepMinutes, lightMinutes,
    /// remMinutes, efficiency}, or null when no session. Never throws
    /// across the channel.
    private fun readSleepStages(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val (startOfDay, endOfDay) = dayRange(dateStr)
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = SleepSessionRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(
                            startOfDay.minus(1, ChronoUnit.DAYS), endOfDay
                        )
                    )
                )
                var target: SleepSessionRecord? = null
                var maxPriority = -999
                var maxDuration = -1L
                for (session in nonMock(response.records)) {
                    if (session.endTime.isAfter(startOfDay) &&
                        session.endTime.isBefore(endOfDay.plus(12, ChronoUnit.HOURS))
                    ) {
                        val priority = packagePriority(session.metadata.dataOrigin.packageName)
                        val duration = ChronoUnit.MINUTES.between(session.startTime, session.endTime)
                        if (priority > maxPriority || (priority == maxPriority && duration > maxDuration)) {
                            maxPriority = priority
                            maxDuration = duration
                            target = session
                        }
                    }
                }
                val session = target
                if (session == null) {
                    result.success(null)
                    return@launch
                }
                fun stageMinutes(vararg types: Int): Int {
                    val intervals = session.stages
                        .filter { it.stage in types }
                        .map { it.startTime to it.endTime }
                    return mergeIntervals(intervals)
                        .sumOf { Duration.between(it.first, it.second).toMinutes().toInt() }
                }
                val deep = stageMinutes(SleepSessionRecord.STAGE_TYPE_DEEP)
                val light = stageMinutes(SleepSessionRecord.STAGE_TYPE_LIGHT)
                val rem = stageMinutes(SleepSessionRecord.STAGE_TYPE_REM)
                val awake = stageMinutes(
                    SleepSessionRecord.STAGE_TYPE_AWAKE,
                    SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED,
                    SleepSessionRecord.STAGE_TYPE_OUT_OF_BED
                )
                val timeInBed =
                    ChronoUnit.MINUTES.between(session.startTime, session.endTime).toInt()
                val totalAsleep = timeInBed - awake
                val efficiency =
                    if (timeInBed > 0) ((totalAsleep.toFloat() / timeInBed.toFloat()) * 100).toInt() else 0
                result.success(
                    mapOf(
                        "minutesAsleep" to totalAsleep,
                        "deepMinutes" to deep,
                        "lightMinutes" to light,
                        "remMinutes" to rem,
                        "efficiency" to efficiency
                    )
                )
            } catch (e: Exception) {
                result.error("SLEEP_STAGES_READ_FAILED", "Could not read sleep stages.", hcErrorDetails(e))
            }
        }
    }

    /// Non-mock records of the day, highest package priority, latest by
    /// time. Null when none.
    private fun readRestingHeartRate(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch(Dispatchers.Default) {
            try {
                val (start, end) = dayRange(dateStr)
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = RestingHeartRateRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(start, end)
                    )
                )
                val candidates = nonMock(response.records)
                if (candidates.isEmpty()) {
                    result.success(null)
                    return@launch
                }
                val maxPriority = candidates.maxOf { packagePriority(it.metadata.dataOrigin.packageName) }
                val best = candidates
                    .filter { packagePriority(it.metadata.dataOrigin.packageName) == maxPriority }
                    .maxByOrNull { it.time }
                result.success(best?.beatsPerMinute?.toInt())
            } catch (e: Exception) {
                result.error("RHR_READ_FAILED", "Could not read resting heart rate.", hcErrorDetails(e))
            }
        }
    }

    private fun trailingCalendarWindow(today: LocalDate, days: Int, zone: ZoneId): Pair<Instant, Instant> {
        val tomorrow = today.plusDays(1)
        val start = tomorrow.minusDays(days.toLong()).atStartOfDay(zone).toInstant()
        val end = tomorrow.atStartOfDay(zone).toInstant()
        return start to end
    }

    /// Per-local-date aggregate over the trailing [days] calendar days
    /// ending [today], DST-safe (HistoryDaySegments): ordinary 24 h
    /// runs use one fixed-24h aggregateGroupByDuration anchored at the
    /// run's first local midnight (buckets labeled by index from the
    /// run start); each offset-transition day is its own aggregate
    /// over [local midnight, next local midnight) labeled with that
    /// day's date. Ascending by date; a date appears at most once.
    private suspend fun aggregateByLocalDay(
        client: HealthConnectClient,
        metrics: Set<AggregateMetric<*>>,
        today: LocalDate,
        days: Int,
        zone: ZoneId,
        capTodayAt: Instant? = null
    ): List<Pair<LocalDate, AggregationResult>> {
        val out = mutableListOf<Pair<LocalDate, AggregationResult>>()
        for (segment in HistoryDaySegments.segments(zone, today, days)) {
            if (segment.isTransitionDay) {
                val agg = client.aggregate(
                    AggregateRequest(
                        metrics = metrics,
                        timeRangeFilter = TimeRangeFilter.between(segment.start, segment.end)
                    )
                )
                out += segment.firstDate to agg
            } else {
                val buckets = client.aggregateGroupByDuration(
                    AggregateGroupByDurationRequest(
                        metrics = metrics,
                        timeRangeFilter = TimeRangeFilter.between(segment.start, segment.end),
                        timeRangeSlicer = Duration.ofDays(1)
                    )
                )
                buckets.forEach { bucket ->
                    segment.dateForBucketStart(bucket.startTime)?.let { out += it to bucket.result }
                }
            }
        }
        if (capTodayAt != null) {
            // Re-read [today]'s bucket over [midnight, now) so the
            // unfinished part of the day isn't padded (LiveDayWindow).
            val (todayStart, todayEnd) = LiveDayWindow.capAtNow(
                today.atStartOfDay(zone).toInstant(),
                today.plusDays(1).atStartOfDay(zone).toInstant(),
                capTodayAt
            )
            out.removeAll { it.first == today }
            if (todayEnd.isAfter(todayStart)) {
                out += today to client.aggregate(
                    AggregateRequest(
                        metrics = metrics,
                        timeRangeFilter = TimeRangeFilter.between(todayStart, todayEnd)
                    )
                )
            }
        }
        return out.sortedBy { it.first }.distinctBy { it.first }
    }

    /// Per-day resting HR over the trailing local calendar days: per-day
    /// priority-filtered, distinct by date. Days with no record fall back
    /// to the aggregate BPM_AVG slice when avg > 0 (native rule).
    /// Dart shape: [{date: "YYYY-MM-DD", bpm}].
    private fun readRestingHrHistory(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 7).coerceIn(1, 180)
        engineScope.launch {
            try {
                val zone = ZoneId.systemDefault()
                val today = LocalDate.now(zone)
                val (start, end) = trailingCalendarWindow(today, n, zone)
                val records = mutableListOf<RestingHeartRateRecord>()
                var pageToken: String? = null
                do {
                    val response = client.readRecords(
                        ReadRecordsRequest(
                            recordType = RestingHeartRateRecord::class,
                            timeRangeFilter = TimeRangeFilter.between(start, end),
                            pageToken = pageToken
                        )
                    )
                    records.addAll(response.records)
                    pageToken = response.pageToken
                } while (pageToken != null)

                fun dateOf(instant: Instant): String =
                    ZonedDateTime.ofInstant(instant, zone).toLocalDate().toString()

                val bpmByDate = mutableMapOf<String, Int>()
                nonMock(records)
                    .groupBy { dateOf(it.time) }
                    .forEach { (date, dateRecords) ->
                        val maxPriority = dateRecords.maxOf {
                            packagePriority(it.metadata.dataOrigin.packageName)
                        }
                        val best = dateRecords
                            .filter { packagePriority(it.metadata.dataOrigin.packageName) == maxPriority }
                            .minByOrNull { it.time }
                        if (best != null) bpmByDate[date] = best.beatsPerMinute.toInt()
                    }

                // Per-day BPM_AVG fallback for days with no record.
                if (bpmByDate.size < n) {
                    val agg = aggregateByLocalDay(
                        client, setOf(HeartRateRecord.BPM_AVG), today, n, zone
                    )
                    val avgByDate = mutableMapOf<String, Double>()
                    agg.forEach { (date, aggResult) ->
                        val avg = aggResult[HeartRateRecord.BPM_AVG]
                        if (avg != null && avg > 0) {
                            avgByDate[date.toString()] = avg.toDouble()
                        }
                    }
                    val windowDates = (0 until n).map { i ->
                        today.minusDays((n - 1 - i).toLong()).toString()
                    }
                    windowDates.forEach { date ->
                        if (!bpmByDate.containsKey(date)) {
                            avgByDate[date]?.let { bpmByDate[date] = it.toInt() }
                        }
                    }
                }

                result.success(
                    bpmByDate.entries
                        .sortedBy { it.key }
                        .map { mapOf("date" to it.key, "bpm" to it.value) }
                )
            } catch (e: Exception) {
                result.error("RHR_HISTORY_READ_FAILED", "Could not read resting heart rate history.", hcErrorDetails(e))
            }
        }
    }

    /// Per-day calories over the trailing local calendar days: `active ?: total`
    /// per day (native rule, 0 when both null — Dart treats 0 as missing).
    /// Dart shape: [{date: "YYYY-MM-DD", kcal}].
    /// [endOffsetDays] (calorie salvage, Dec 28 2026) anchors the
    /// window [endOffsetDays] days before today instead of on today,
    /// so the capture can walk a wide window in bounded chunks when
    /// the whole-window read times out on a large dataset. Only the
    /// chunk that ends on today is capped at now (LiveDayWindow);
    /// an older chunk is whole days and takes no cap.
    private fun readCaloriesHistory(days: Int?, result: MethodChannel.Result, endOffsetDays: Int = 0) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 7).coerceIn(1, 180)
        val offset = endOffsetDays.coerceIn(0, 400)
        engineScope.launch {
            try {
                val zone = ZoneId.systemDefault()
                // A Dart Future timeout does not cancel the native coroutine.
                // Stop the actual Health Connect request before the Dart
                // 25s bound; never report a timed-out window as empty/clean.
                val agg = withTimeoutOrNull(20_000L) {
                    aggregateByLocalDay(
                        client,
                        setOf(
                            ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL,
                            TotalCaloriesBurnedRecord.ENERGY_TOTAL
                        ),
                        LocalDate.now(zone).minusDays(offset.toLong()), n, zone,
                        capTodayAt = if (offset == 0) Instant.now() else null
                    )
                }
                if (agg == null) {
                    result.error("CALORIES_HISTORY_TIMEOUT", "Calorie history read exceeded its deadline.", null)
                    return@launch
                }
                result.success(
                    agg.map { (localDate, aggResult) ->
                        val date = localDate.toString()
                        val active = aggResult[ActiveCaloriesBurnedRecord.ACTIVE_CALORIES_TOTAL]?.inKilocalories?.toInt()
                        val total = aggResult[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.toInt()
                        mapOf("date" to date, "kcal" to (active ?: total ?: 0))
                    }
                )
            } catch (e: Exception) {
                result.error("CALORIES_HISTORY_READ_FAILED", "Could not read calorie history.", hcErrorDetails(e))
            }
        }
    }

    /// Per-day step totals over [tomorrowStart - days, tomorrowStart),
    /// via aggregateGroupByDuration on StepsRecord.COUNT_TOTAL (the
    /// readCaloriesHistory mechanism). Dart shape: [{date, count}]
    /// sorted ascending; days with no data carry 0 and Dart applies
    /// the founder zero rule. (BADGES package.)
    private fun readStepsHistory(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 400)
        engineScope.launch {
            try {
                val zone = ZoneId.systemDefault()
                val agg = aggregateByLocalDay(
                    client, setOf(StepsRecord.COUNT_TOTAL), LocalDate.now(zone), n, zone
                )
                result.success(
                    agg.map { (localDate, aggResult) ->
                        val date = localDate.toString()
                        val count = aggResult[StepsRecord.COUNT_TOTAL] ?: 0L
                        mapOf("date" to date, "count" to count)
                    }.sortedBy { it["date"] as String }
                )
            } catch (e: Exception) {
                result.error("STEPS_HISTORY_READ_FAILED", "Could not read step history.", hcErrorDetails(e))
            }
        }
    }

    /// Per-day TOTAL calories over [tomorrowStart - days,
    /// tomorrowStart) — TotalCaloriesBurnedRecord.ENERGY_TOTAL ONLY
    /// (resting + active), unlike readCaloriesHistory's
    /// active-preferred figure: the badges Monthly calories ladder
    /// is calibrated on totals. Dart shape: [{date, kcal}] sorted
    /// ascending. (BADGES package.)
    private fun readTotalCaloriesHistory(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 400)
        engineScope.launch {
            try {
                val zone = ZoneId.systemDefault()
                val agg = aggregateByLocalDay(
                    client, setOf(TotalCaloriesBurnedRecord.ENERGY_TOTAL), LocalDate.now(zone), n, zone,
                    capTodayAt = Instant.now()
                )
                result.success(
                    agg.map { (localDate, aggResult) ->
                        val date = localDate.toString()
                        val total = aggResult[TotalCaloriesBurnedRecord.ENERGY_TOTAL]?.inKilocalories?.toInt() ?: 0
                        mapOf("date" to date, "kcal" to total)
                    }.sortedBy { it["date"] as String }
                )
            } catch (e: Exception) {
                result.error("TOTAL_CALORIES_HISTORY_READ_FAILED", "Could not read total calorie history.", hcErrorDetails(e))
            }
        }
    }

    /// Exercise sessions over [tomorrowStart - days, tomorrowStart),
    /// chunked + paginated like readSleepHistory, mock records
    /// dropped. Dart shape: [{startMs, endMs}] sorted ascending —
    /// day/week attribution happens in Dart (the badges engine's
    /// Tabs-day seam). (BADGES package: Active week minutes.)
    private fun readExerciseSessions(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 400)
        engineScope.launch {
            try {
                val zone = ZoneId.systemDefault()
                val (start, end) = trailingCalendarWindow(LocalDate.now(zone), n, zone)
                val records = mutableListOf<ExerciseSessionRecord>()
                var chunkEnd = end
                while (chunkEnd.isAfter(start)) {
                    val chunkStart = maxOf(start, chunkEnd.minus(31, ChronoUnit.DAYS))
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = ExerciseSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        records.addAll(response.records)
                        pageToken = response.pageToken
                    } while (pageToken != null)
                    chunkEnd = chunkStart
                }
                result.success(
                    nonMock(records)
                        .sortedBy { it.startTime.toEpochMilli() }
                        .map { session ->
                            mapOf(
                                "startMs" to session.startTime.toEpochMilli(),
                                "endMs" to session.endTime.toEpochMilli()
                            )
                        }
                )
            } catch (e: Exception) {
                result.error("EXERCISE_SESSIONS_READ_FAILED", "Could not read exercise sessions.", hcErrorDetails(e))
            }
        }
    }

    private data class RunMetrics(val distanceMeters: Double?, val elevationGainM: Double?)

    /// Exercise laps are explicitly part of the session. Use their distance
    /// only when they span the session without overlaps or substantial gaps.
    private fun completeLapDistance(session: ExerciseSessionRecord): Double? {
        val laps = session.laps.sortedBy { it.startTime }
        if (laps.isEmpty()) return null
        var cursor = session.startTime
        var total = 0.0
        for (lap in laps) {
            val distance = lap.length?.inMeters ?: return null
            if (!distance.isFinite() || distance <= 0 ||
                lap.startTime != cursor || !lap.endTime.isAfter(lap.startTime)
            ) return null
            total += distance
            cursor = lap.endTime
        }
        return total.takeIf { cursor == session.endTime && it.isFinite() && it > 0 }
    }

    /// Rich exercise sessions over [tomorrowStart - days,
    /// tomorrowStart) — the workout-sync sibling of
    /// [readExerciseSessions] (WORKOUT SYNC package, NATIVE.md §5).
    /// The session read itself is identical to the badges read
    /// (same window, 31-day chunking, pagination, nonMock filter,
    /// ascending sort) and the badges method above stays untouched;
    /// this method additionally ships the full per-session field
    /// set and enriches each session from RECORD READS bucketed
    /// per [start, end) window (ROUND 4 — see below).
    ///
    /// Enrichment discipline (ROUND 4, DIAGNOSIS-ROUND4 §F2 —
    /// aggregate() REMOVED from this path: on the founder's real
    /// data the combined per-window aggregate() shipped values
    /// for exactly 1 of 65 windows while every other shipped
    /// feature's HR/calories flow through record reads; the
    /// record layer is the proven seam):
    /// - After the sessions are collected, the three record sets
    ///   are read ONCE over the sessions span [first.startTime,
    ///   last.endTime): HeartRateRecord samples flattened to
    ///   (timeMs, bpm) sorted by time, TotalCaloriesBurnedRecord
    ///   and ActiveCaloriesBurnedRecord as (startMs, endMs,
    ///   kcal) spans — each read chunked at 31 days, paginated,
    ///   nonMock-filtered, exactly like the session read.
    /// - Gating comes from ONE getGrantedPermissions() snapshot
    ///   taken after the session read: HR only when
    ///   READ_HEART_RATE is granted, each calorie type only when
    ///   its own grant is present. A missing optional grant
    ///   degrades those fields to null — it never fails the read.
    /// - Each record type's read sits in its own try/catch: a
    ///   failure nulls THAT type for all windows and sets the
    ///   partial envelope (first exception class kept); it never
    ///   fails the session read and never poisons other types.
    ///   If ANY enrichment read failed (or the deadline below cut
    ///   the reads short, or the grant snapshot itself failed),
    ///   the result is the house partial envelope
    ///   {items: [...], partialError: "<exception class>"} — the
    ///   readHeartRateSamples contract — so a partial sync is
    ///   distinguishable from a complete one. A failure of the
    ///   session read itself fails the whole call with
    ///   EXERCISE_SESSIONS_RICH_READ_FAILED.
    /// - Per unique [start, end) window the enrichment is
    ///   computed by the PURE bucketer
    ///   [computeEnrichmentFromRecords] (no client calls inside
    ///   it): hrAvg = rounded mean of in-window samples, hrMax =
    ///   max in-window sample, kcal = sum of the FULL energy of
    ///   records whose intervals intersect the window. Identical
    ///   windows share one computed result (duplicate writers
    ///   describing one session).
    /// - The record reads carry the hardened-read discipline of
    ///   readHeartRateSamples (overall deadline + cooperative
    ///   isActive check between chunks). The deadline is 4
    ///   minutes — just inside the Dart side's 4m30s
    ///   requestTimeout — not the 25 s single-day bound: a
    ///   400-day window can hold ~1,200 sessions. Breach between
    ///   chunks returns the partial envelope with every session
    ///   present and whatever enrichment was computed from the
    ///   records read so far.
    /// - Zero rule (founder standing rule): a computed value of
    ///   0 for kcal or HR is a failed/absent read, never a
    ///   number — those fields ship null, exactly like the
    ///   history reads.
    /// - No data / no sessions is a successful empty list, never
    ///   an error. Health values (incl. title/notes text) are
    ///   never logged.
    ///
    /// Dart shape (success): [{startMs, endMs, exerciseType, title,
    /// notes, hcId, clientRecordId, clientRecordVersion, dataOrigin,
    /// lastModifiedMs, recordingMethod, startZoneOffsetSec,
    /// endZoneOffsetSec, kcalActive, kcalTotal, hrAvg, hrMax,
    /// distanceMeters, elevationGainM}]
    /// sorted ascending by startMs, ALL keys always present
    /// (null = data absent). Partial: {items: [...same maps...],
    /// partialError}.
    private fun readExerciseSessionsRich(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 400)
        // Binder reads, geometry and channel response encoding stay off Android's main thread.
        engineScope.launch(Dispatchers.IO) {
            try {
                val zone = ZoneId.systemDefault()
                val (start, end) = trailingCalendarWindow(LocalDate.now(zone), n, zone)
                val records = mutableListOf<ExerciseSessionRecord>()
                var chunkEnd = end
                var pages = 0
                val complete = withTimeoutOrNull(if (n <= 28) 15_000L else 40_000L) {
                    while (chunkEnd.isAfter(start)) {
                    val chunkStart = maxOf(start, chunkEnd.minus(31, ChronoUnit.DAYS))
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = ExerciseSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        if (++pages > 120) return@withTimeoutOrNull false
                        records.addAll(response.records)
                        pageToken = response.pageToken
                    } while (pageToken != null)
                    chunkEnd = chunkStart
                    }
                    true
                }
                if (complete != true) {
                    result.error("EXERCISE_SESSIONS_RICH_DEADLINE",
                        "Could not finish reading exercise sessions.", null)
                    return@launch
                }
                // nonMock BEFORE enrichment: never spend record
                // reads on mock sessions.
                val sessions = withContext(Dispatchers.Default) {
                    nonMock(records).sortedBy { it.startTime }
                }
                if (sessions.isEmpty()) {
                    result.success(emptyList<Map<String, Any?>>())
                    return@launch
                }

                // One grant snapshot for the whole read; the
                // per-type enrichment gates are built from it and
                // from nothing else.
                var partialError: String? = null
                val granted: Set<String> = try {
                    withTimeoutOrNull(4_000L) { client.permissionController.getGrantedPermissions() }
                        ?: throw IllegalStateException("WORKOUT_GRANT_DEADLINE")
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    // Snapshot failed: sessions still ship, with no
                    // enrichment attempted, flagged partial — an
                    // unknown grant layer must not fail the read.
                    partialError = hcErrorDetails(e)
                    emptySet()
                }
                val workoutGrantsKnown = partialError == null
                val includeHr = granted.contains(
                    HealthPermission.getReadPermission(HeartRateRecord::class)
                )
                val includeActiveCalories = granted.contains(
                    HealthPermission.getReadPermission(ActiveCaloriesBurnedRecord::class)
                )
                val includeTotalCalories = granted.contains(
                    HealthPermission.getReadPermission(TotalCaloriesBurnedRecord::class)
                )

                // ── ROUND 4 enrichment: record reads over the
                // sessions span, bucketed per window by the pure
                // computeEnrichmentFromRecords (see header). Each
                // type is gated by its own snapshot grant, read in
                // its own try/catch, and fails independently.
                val deadlineMs = SystemClock.elapsedRealtime() +
                    (if (n <= 28) 8_000L else 30_000L)
                var deadlineBreached = false
                suspend fun deadlineHit(): Boolean {
                    if (deadlineBreached) return true
                    if (!currentCoroutineContext().isActive ||
                        SystemClock.elapsedRealtime() > deadlineMs
                    ) {
                        deadlineBreached = true
                        if (partialError == null) {
                            partialError = hcErrorDetails(
                                IllegalStateException(
                                    "readExerciseSessionsRich enrichment deadline exceeded"
                                )
                            )
                        }
                        return true
                    }
                    return false
                }

                val spanStart = sessions.first().startTime
                val spanEnd = sessions.maxOf { it.endTime }
                val spanValid = spanEnd.isAfter(spanStart)

                // Heart-rate samples ONCE over the span, flattened
                // to (timeMs, bpm) and sorted by time. A deadline or failed
                // type read discards only that type; partial spans must not
                // look like complete per-workout metrics.
                // Keep only samples in the union of real workout windows.
                // This bounds working memory by exercise time, not by 400
                // days of all-day wear, without changing per-window mean/max.
                val workoutWindows = mutableListOf<Pair<Long, Long>>()
                for (session in sessions) {
                    val lo = session.startTime.toEpochMilli()
                    val hi = session.endTime.toEpochMilli()
                    val tail = workoutWindows.lastOrNull()
                    if (tail != null && lo <= tail.second) {
                        workoutWindows[workoutWindows.lastIndex] = tail.first to maxOf(hi, tail.second)
                    } else if (hi > lo) {
                        workoutWindows.add(lo to hi)
                    }
                }
                fun duringWorkout(ms: Long): Boolean {
                    var lo = 0
                    var hi = workoutWindows.size
                    while (lo < hi) {
                        val mid = (lo + hi) ushr 1
                        if (workoutWindows[mid].second <= ms) lo = mid + 1
                        else hi = mid
                    }
                    return lo < workoutWindows.size && workoutWindows[lo].first <= ms
                }

                val hrSamples: List<HrSamplePoint> =
                    if (includeHr && spanValid) {
                        try {
                            val samples = mutableListOf<HrSamplePoint>()
                            var chunkStart = spanStart
                            while (chunkStart.isBefore(spanEnd) &&
                                !deadlineHit()
                            ) {
                                val chunkEnd = minOf(
                                    chunkStart.plus(31, ChronoUnit.DAYS),
                                    spanEnd
                                )
                                var pageToken: String? = null
                                do {
                                    val response = withTimeoutOrNull(5_000L) { client.readRecords(
                                        ReadRecordsRequest(
                                            recordType =
                                                HeartRateRecord::class,
                                            timeRangeFilter =
                                                TimeRangeFilter.between(
                                                    chunkStart, chunkEnd
                                                ),
                                            pageToken = pageToken
                                        )
                                    ) } ?: throw IllegalStateException("WORKOUT_METRICS_READ_DEADLINE")
                                    for (record in nonMock(response.records)) {
                                        for (sample in record.samples) {
                                            val ms = sample.time.toEpochMilli()
                                            if (duringWorkout(ms)) {
                                                samples.add(HrSamplePoint(ms, sample.beatsPerMinute.toInt()))
                                            }
                                        }
                                    }
                                    pageToken = response.pageToken
                                } while (pageToken != null && !deadlineHit())
                                chunkStart = chunkEnd
                            }
                            if (deadlineHit()) throw IllegalStateException("WORKOUT_METRICS_DEADLINE")
                            samples.sortBy { it.timeMs }
                            samples
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            if (partialError == null) {
                                partialError = hcErrorDetails(e)
                            }
                            emptyList()
                        }
                    } else {
                        emptyList()
                    }

                // Total-calorie spans ONCE over the span.
                val totalCalorieSpans: List<CalorieRecordSpan> =
                    if (includeTotalCalories && spanValid &&
                        !deadlineBreached
                    ) {
                        try {
                            val recs =
                                mutableListOf<TotalCaloriesBurnedRecord>()
                            var chunkStart = spanStart
                            while (chunkStart.isBefore(spanEnd) &&
                                !deadlineHit()
                            ) {
                                val chunkEnd = minOf(
                                    chunkStart.plus(31, ChronoUnit.DAYS),
                                    spanEnd
                                )
                                var pageToken: String? = null
                                do {
                                    val response = withTimeoutOrNull(5_000L) { client.readRecords(
                                        ReadRecordsRequest(
                                            recordType =
                                                TotalCaloriesBurnedRecord::class,
                                            timeRangeFilter =
                                                TimeRangeFilter.between(
                                                    chunkStart, chunkEnd
                                                ),
                                            pageToken = pageToken
                                        )
                                    ) } ?: throw IllegalStateException("WORKOUT_METRICS_READ_DEADLINE")
                                    recs.addAll(response.records)
                                    pageToken = response.pageToken
                                } while (pageToken != null && !deadlineHit())
                                chunkStart = chunkEnd
                            }
                            if (deadlineHit()) throw IllegalStateException("WORKOUT_METRICS_DEADLINE")
                            nonMock(recs).map { record ->
                                CalorieRecordSpan(
                                    record.startTime.toEpochMilli(),
                                    record.endTime.toEpochMilli(),
                                    record.energy.inKilocalories
                                )
                            }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            if (partialError == null) {
                                partialError = hcErrorDetails(e)
                            }
                            emptyList()
                        }
                    } else {
                        emptyList()
                    }

                // Active-calorie spans ONCE over the span.
                val activeCalorieSpans: List<CalorieRecordSpan> =
                    if (includeActiveCalories && spanValid &&
                        !deadlineBreached
                    ) {
                        try {
                            val recs =
                                mutableListOf<ActiveCaloriesBurnedRecord>()
                            var chunkStart = spanStart
                            while (chunkStart.isBefore(spanEnd) &&
                                !deadlineHit()
                            ) {
                                val chunkEnd = minOf(
                                    chunkStart.plus(31, ChronoUnit.DAYS),
                                    spanEnd
                                )
                                var pageToken: String? = null
                                do {
                                    val response = withTimeoutOrNull(5_000L) { client.readRecords(
                                        ReadRecordsRequest(
                                            recordType =
                                                ActiveCaloriesBurnedRecord::class,
                                            timeRangeFilter =
                                                TimeRangeFilter.between(
                                                    chunkStart, chunkEnd
                                                ),
                                            pageToken = pageToken
                                        )
                                    ) } ?: throw IllegalStateException("WORKOUT_METRICS_READ_DEADLINE")
                                    recs.addAll(response.records)
                                    pageToken = response.pageToken
                                } while (pageToken != null && !deadlineHit())
                                chunkStart = chunkEnd
                            }
                            if (deadlineHit()) throw IllegalStateException("WORKOUT_METRICS_DEADLINE")
                            nonMock(recs).map { record ->
                                CalorieRecordSpan(
                                    record.startTime.toEpochMilli(),
                                    record.endTime.toEpochMilli(),
                                    record.energy.inKilocalories
                                )
                            }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            if (partialError == null) {
                                partialError = hcErrorDetails(e)
                            }
                            emptyList()
                        }
                    } else {
                        emptyList()
                    }

                // Per unique window: the PURE bucketer (no client
                // calls inside it); identical windows share one
                // computed result.
                val noEnrichment = EnrichmentResult(null, null, null, null)
                val enrichmentByWindow = withContext(Dispatchers.Default) {
                    val computed = mutableMapOf<Pair<Instant, Instant>, EnrichmentResult>()
                    for (session in sessions) {
                        val window = session.startTime to session.endTime
                        if (computed.containsKey(window)) continue
                        computed[window] = computeEnrichmentFromRecords(
                            startMs = session.startTime.toEpochMilli(),
                            endMs = session.endTime.toEpochMilli(),
                            hrSamples = hrSamples,
                            totalCalories = totalCalorieSpans,
                            activeCalories = activeCalorieSpans,
                            hrSamplesSorted = true
                        )
                    }
                    computed
                }

                // Only Runs-supported types. Same-source time-window reads
                // avoid adding a different device's workouts on top of this
                // session. No route is read here, even when route access exists.
                val runTypes = setOf(56, 57, 79)
                val recentRunSessions = sessions.asReversed().asSequence()
                    .filter { it.exerciseType in runTypes }
                    .take(if (n <= 28) 45 else 120).toList()
                val distanceGranted = granted.contains(
                    HealthPermission.getReadPermission(DistanceRecord::class)
                )
                val elevationGranted = granted.contains(
                    HealthPermission.getReadPermission(ElevationGainedRecord::class)
                )
                val runMetrics = mutableMapOf<String, RunMetrics>()
                val distanceStatus = mutableMapOf<String, String>()
                for (session in sessions) {
                    if (session.exerciseType !in runTypes) continue
                    val lapDistance = completeLapDistance(session)
                    if (lapDistance != null) {
                        runMetrics[session.metadata.id] = RunMetrics(lapDistance, null)
                    } else {
                        distanceStatus[session.metadata.id] = when {
                            !workoutGrantsKnown -> "readFailed"
                            !distanceGranted -> "notShared"
                            else -> "pending"
                        }
                    }
                }
                val completedRunMetrics = withTimeoutOrNull(if (n <= 28) 6_000L else 12_000L) {
                    for (session in recentRunSessions) {
                        val lapDistance = runMetrics[session.metadata.id]?.distanceMeters
                        val aggregateMetrics = buildSet<AggregateMetric<*>> {
                            if (distanceGranted && lapDistance == null) add(DistanceRecord.DISTANCE_TOTAL)
                            if (elevationGranted) add(ElevationGainedRecord.ELEVATION_GAINED_TOTAL)
                        }
                        if (aggregateMetrics.isEmpty() || !session.endTime.isAfter(session.startTime)) {
                            continue
                        }
                        try {
                            val rows = client.aggregate(AggregateRequest(
                                metrics = aggregateMetrics,
                                timeRangeFilter = TimeRangeFilter.between(
                                    session.startTime, session.endTime
                                ),
                                dataOriginFilter = setOf(session.metadata.dataOrigin)
                            ))
                            val distance = rows[DistanceRecord.DISTANCE_TOTAL]?.inMeters
                                ?.takeIf { it.isFinite() && it > 0 }
                            val elevation = rows[ElevationGainedRecord.ELEVATION_GAINED_TOTAL]?.inMeters
                                ?.takeIf { it.isFinite() && it >= 0 }
                            runMetrics[session.metadata.id] = RunMetrics(lapDistance ?: distance, elevation)
                            if (distanceGranted && lapDistance == null) {
                                if (distance == null) distanceStatus[session.metadata.id] = "notRecorded"
                                else distanceStatus.remove(session.metadata.id)
                            }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            // No provider diagnostics or workout identifiers here.
                            partialError = partialError ?: "RUN_METRICS_UNAVAILABLE"
                            if (distanceGranted && lapDistance == null) {
                                distanceStatus[session.metadata.id] = "readFailed"
                            }
                        }
                    }
                    true
                }
                if (completedRunMetrics == null) {
                    partialError = partialError ?: "RUN_METRICS_DEADLINE"
                }
                val items = sessions.map { session ->
                    val run = runMetrics[session.metadata.id]
                    val enrichment = enrichmentByWindow[
                        session.startTime to session.endTime
                    ] ?: noEnrichment
                    mapOf<String, Any?>(
                        "startMs" to session.startTime.toEpochMilli(),
                        "endMs" to session.endTime.toEpochMilli(),
                        "exerciseType" to session.exerciseType,
                        "title" to session.title,
                        "notes" to session.notes,
                        "hcId" to session.metadata.id,
                        "clientRecordId" to session.metadata.clientRecordId,
                        "clientRecordVersion" to session.metadata.clientRecordVersion,
                        "dataOrigin" to session.metadata.dataOrigin.packageName,
                        "lastModifiedMs" to session.metadata.lastModifiedTime.toEpochMilli(),
                        "recordingMethod" to session.metadata.recordingMethod,
                        "startZoneOffsetSec" to session.startZoneOffset?.totalSeconds,
                        "endZoneOffsetSec" to session.endZoneOffset?.totalSeconds,
                        "kcalActive" to enrichment.kcalActive,
                        "kcalTotal" to enrichment.kcalTotal,
                        "hrAvg" to enrichment.hrAvg,
                        "hrMax" to enrichment.hrMax,
                        "distanceMeters" to run?.distanceMeters,
                        "distanceStatus" to distanceStatus[session.metadata.id],
                        "elevationGainM" to run?.elevationGainM
                    )
                }
                val partial = partialError
                if (partial != null) {
                    result.success(
                        mapOf(
                            "items" to items,
                            "partialError" to partial
                        )
                    )
                } else {
                    result.success(items)
                }
            } catch (e: CancellationException) {
                // Engine detach cancelled the scope: no live caller
                // remains to answer — propagate, don't error.
                throw e
            } catch (e: Exception) {
                result.error(
                    "EXERCISE_SESSIONS_RICH_READ_FAILED",
                    "Could not read exercise sessions.",
                    hcErrorDetails(e)
                )
            }
        }
    }

    /// BP records over [now-days, now), mock-filtered, sorted desc.
    /// Dart shape: [{t: epochMs, sys, dia}].
    private fun readBloodPressure(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 7).coerceIn(1, 180)
        engineScope.launch {
            try {
                val end = Instant.now()
                val start = end.minus(n.toLong(), ChronoUnit.DAYS)
                val records = mutableListOf<BloodPressureRecord>()
                var pageToken: String? = null
                do {
                    val response = client.readRecords(
                        ReadRecordsRequest(
                            recordType = BloodPressureRecord::class,
                            timeRangeFilter = TimeRangeFilter.between(start, end),
                            pageToken = pageToken
                        )
                    )
                    records.addAll(response.records)
                    pageToken = response.pageToken
                } while (pageToken != null)
                result.success(
                    nonMock(records)
                        .map {
                            mapOf(
                                "t" to it.time.toEpochMilli(),
                                "sys" to it.systolic.inMillimetersOfMercury.toInt(),
                                "dia" to it.diastolic.inMillimetersOfMercury.toInt()
                            )
                        }
                        .sortedByDescending { (it["t"] as Long) }
                )
            } catch (e: Exception) {
                result.error("BP_READ_FAILED", "Could not read blood pressure records.", hcErrorDetails(e))
            }
        }
    }

    /// Native `selectBestRecord` (HealthConnectManager.kt:88-97):
    /// mock records dropped, highest package-priority tier wins,
    /// latest by time inside the tier. Null when nothing qualifies.
    private fun <T : Record> bestRecord(records: List<T>, time: (T) -> Instant): T? {
        val candidates = nonMock(records)
        if (candidates.isEmpty()) return null
        val maxPriority = candidates.maxOf { packagePriority(it.metadata.dataOrigin.packageName) }
        return candidates
            .filter { packagePriority(it.metadata.dataOrigin.packageName) == maxPriority }
            .maxByOrNull(time)
    }

    /// Round 30 — latest weight, native `readLatestWeight`
    /// (HealthConnectManager.kt:796-810): WeightRecords in
    /// [today − 90 days, end of today], best record wins. Returns
    /// kilograms (native returns pounds for its imperial DataStore;
    /// the Flutter profile is metric end-to-end). Null when none.
    private fun readLatestWeightKg(result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch(Dispatchers.Default) {
            try {
                val (startOfDay, endOfDay) = dayRange("today")
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = WeightRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(
                            startOfDay.minus(90, ChronoUnit.DAYS), endOfDay
                        )
                    )
                )
                val best = bestRecord(response.records) { it.time }
                result.success(best?.weight?.inKilograms)
            } catch (e: Exception) {
                result.error("WEIGHT_READ_FAILED", "Could not read weight records.", hcErrorDetails(e))
            }
        }
    }

    /// Round 30 — latest height, native `readLatestHeight`
    /// (HealthConnectManager.kt:812-824): HeightRecords in the last
    /// 365 days, best record wins. Returns centimetres. Null when none.
    private fun readLatestHeightCm(result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val end = Instant.now()
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = HeightRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(
                            end.minus(365, ChronoUnit.DAYS), end
                        )
                    )
                )
                val best = bestRecord(response.records) { it.time }
                result.success(best?.height?.inMeters?.times(100.0))
            } catch (e: Exception) {
                result.error("HEIGHT_READ_FAILED", "Could not read height records.", hcErrorDetails(e))
            }
        }
    }

    /// Step count for the day. Null when unavailable.
    private fun readSteps(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch {
            try {
                val (start, end) = dayRange(dateStr)
                val response = client.aggregate(
                    AggregateRequest(
                        metrics = setOf(StepsRecord.COUNT_TOTAL),
                        timeRangeFilter = TimeRangeFilter.between(start, end)
                    )
                )
                result.success(response[StepsRecord.COUNT_TOTAL]?.toInt())
            } catch (e: Exception) {
                result.error("STEPS_READ_FAILED", "Could not read steps.", hcErrorDetails(e))
            }
        }
    }

    // ── Round 48: Key Metrics + range reads + CSV export ─────────────────
    // Ports of native `HealthConnectManager.readRespiratoryRate`
    // (:872), `readOxygenSaturation` (:888), `readHeartRateVariability`
    // (:823), `readHistoricalSleepWithDeep` (:926) and the spike half of
    // `readHistoricalHeartRateWithSpikes` (:463), plus native
    // `FitbitViewModel.exportMetricsCsvAsync`'s file hand-off. Same
    // rules as the Round 13 reads: best-record = non-mock, highest
    // package priority, latest by time; failures return a visible error
    // code; "no data" is a successful null/empty — never fabricated.

    /// Respiratory rate: records in [startOfDay − 30 days, endOfDay],
    /// best record wins (native looks back 30 days for the "last daily
    /// reading"). Null when none.
    private fun readRespiratoryRate(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch(Dispatchers.Default) {
            try {
                val (startOfDay, endOfDay) = dayRange(dateStr)
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = RespiratoryRateRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(
                            startOfDay.minus(30, ChronoUnit.DAYS), endOfDay
                        )
                    )
                )
                val best = bestRecord(response.records) { it.time }
                result.success(best?.rate)
            } catch (e: Exception) {
                result.error("RESPIRATORY_READ_FAILED", "Could not read respiratory rate.", hcErrorDetails(e))
            }
        }
    }

    /// Oxygen saturation: same 30-day lookback + best record as native.
    /// A raw value ≤ 1.0 is a fraction and is scaled to percent (native
    /// rule). Null when none.
    private fun readOxygenSaturation(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch(Dispatchers.Default) {
            try {
                val (startOfDay, endOfDay) = dayRange(dateStr)
                val response = client.readRecords(
                    ReadRecordsRequest(
                        recordType = OxygenSaturationRecord::class,
                        timeRangeFilter = TimeRangeFilter.between(
                            startOfDay.minus(30, ChronoUnit.DAYS), endOfDay
                        )
                    )
                )
                val best = bestRecord(response.records) { it.time }
                val raw = best?.percentage?.value
                result.success(if (raw != null && raw <= 1.0) raw * 100.0 else raw)
            } catch (e: Exception) {
                result.error("OXYGEN_READ_FAILED", "Could not read oxygen saturation.", hcErrorDetails(e))
            }
        }
    }

    /// HRV (RMSSD) for one day: paginated read, mock records dropped,
    /// only the highest package-priority tier for the day counts, and
    /// the value is that tier's average — native
    /// `readHeartRateVariability(days = 1, targetDateStr = date)`
    /// daily-average rule. Null when no record.
    private fun readHrvRmssd(dateStr: String?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        engineScope.launch(Dispatchers.Default) {
            try {
                val (start, end) = dayRange(dateStr)
                val records = mutableListOf<HeartRateVariabilityRmssdRecord>()
                var pageToken: String? = null
                var pages = 0
                val seenTokens = mutableSetOf<String>()
                val deadline = SystemClock.elapsedRealtime() + 9_000L
                do {
                    if (!currentCoroutineContext().isActive || pages >= 200 ||
                        SystemClock.elapsedRealtime() >= deadline) {
                        throw IllegalStateException("HRV pagination bound exceeded")
                    }
                    val remaining = (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(1L)
                    val response = withTimeoutOrNull(remaining) {
                        client.readRecords(
                            ReadRecordsRequest(
                                recordType = HeartRateVariabilityRmssdRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(start, end),
                                pageToken = pageToken
                            )
                        )
                    } ?: throw IllegalStateException("HRV read deadline exceeded")
                    records.addAll(response.records)
                    pages++
                    pageToken = response.pageToken
                    if (pageToken != null && !seenTokens.add(pageToken!!)) {
                        throw IllegalStateException("HRV repeated page token")
                    }
                } while (pageToken != null)
                val candidates = nonMock(records)
                if (candidates.isEmpty()) {
                    result.success(null)
                    return@launch
                }
                val maxPriority = candidates.maxOf {
                    packagePriority(it.metadata.dataOrigin.packageName)
                }
                val tier = candidates.filter {
                    packagePriority(it.metadata.dataOrigin.packageName) == maxPriority
                }
                result.success(tier.map { it.heartRateVariabilityMillis }.average())
            } catch (e: Exception) {
                result.error("HRV_READ_FAILED", "Could not read heart rate variability.", hcErrorDetails(e))
            }
        }
    }

    /// Raw HRV (RMSSD) samples over [tomorrowStart − days,
    /// tomorrowStart), read in ≤31-day chunks newest→oldest with
    /// paginated reads — the native `readHeartRateVariability`
    /// range mechanism. Mock records are dropped; NO day attribution
    /// or tier averaging happens here (Dart owns that, where it is
    /// testable): each sample crosses as {t: epochMs, ms, tier},
    /// where tier is the record origin's package-priority VALUE (no
    /// package names cross the bridge). Dart shape:
    /// [{t, ms, tier}] sorted ascending by t.
    ///
    /// Chunk isolation + partial contract mirror readSleepHistory
    /// exactly (Defect 0 / the F11 class): each chunk reads in its
    /// own try/catch, so one failing window (one bad chunk in a
    /// 90-day first-capture backfill) can no longer zero the whole
    /// read. Partial failure returns the surviving chunks' samples
    /// in the sleep map shape {items, partialError}; if EVERY chunk
    /// fails, the read still errors with the real exception class.
    private fun readHrvSamples(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 3650)
        engineScope.launch {
            val zone = ZoneId.systemDefault()
            val (start, end) = trailingCalendarWindow(LocalDate.now(zone), n, zone)
            val records = mutableListOf<HeartRateVariabilityRmssdRecord>()
            val chunkErrors = mutableListOf<String>()
            var chunkCount = 0
            var chunkEnd = end
            while (chunkEnd.isAfter(start)) {
                val chunkStart = maxOf(start, chunkEnd.minus(31, ChronoUnit.DAYS))
                chunkCount++
                try {
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = HeartRateVariabilityRmssdRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        records.addAll(response.records)
                        pageToken = response.pageToken
                    } while (pageToken != null)
                } catch (e: Exception) {
                    chunkErrors.add(hcErrorDetails(e))
                }
                chunkEnd = chunkStart
            }
            if (chunkErrors.size == chunkCount) {
                result.error(
                    "HRV_SAMPLES_READ_FAILED",
                    "Could not read heart rate variability samples.",
                    chunkErrors.first()
                )
                return@launch
            }
            try {
                val samples = nonMock(records)
                    .sortedBy { it.time }
                    .map { record ->
                        mapOf(
                            "t" to record.time.toEpochMilli(),
                            "ms" to record.heartRateVariabilityMillis,
                            "tier" to packagePriority(record.metadata.dataOrigin.packageName)
                        )
                    }
                if (chunkErrors.isEmpty()) {
                    result.success(samples)
                } else {
                    result.success(
                        mapOf(
                            "items" to samples,
                            "partialError" to chunkErrors.first()
                        )
                    )
                }
            } catch (e: Exception) {
                result.error("HRV_SAMPLES_READ_FAILED", "Could not read heart rate variability samples.", hcErrorDetails(e))
            }
        }
    }

    /// Raw sleep sessions over [tomorrowStart − days, tomorrowStart),
    /// shipped faithfully for Dart to total (founder decision
    /// Oct 28, 2026: a night's sleep = ALL its bouts added up).
    /// The RECORDS are read from one day earlier than that window
    /// (SleepHistoryWindow) and then filtered back to it by wake
    /// date: a night that wakes on the window's first date starts
    /// the evening before, so a window-aligned read returned that
    /// date's nap alone (Dec 27, 2026).
    /// Kotlin no longer groups by date or picks a best session per
    /// date: EVERY nonMock session crosses the bridge as
    /// {date: "YYYY-MM-DD" (local date of the session's endTime —
    /// its wake-up date), startMs: epochMs, endMs: epochMs,
    /// awake: [[startMs, endMs], ...] for stages of type AWAKE,
    /// AWAKE_IN_BED and OUT_OF_BED, deep: [[startMs, endMs], ...]
    /// for stages of type DEEP}. Stage intervals ship RAW
    /// (unmerged, unclamped) — day attribution, interval merging /
    /// subtraction / union and the per-day totals live in Dart's
    /// summarizeSleepSessions in health_connect_service.dart, where
    /// they are testable (the codebase's attributeDailyHrv
    /// precedent: Dart owns that). Mirrors the readHrvSamples
    /// shipper pattern. NO package names cross the bridge.
    /// Sessions are sorted by date, then startMs. Partial contract
    /// is unchanged: a bare list when all chunks read OK,
    /// {items, partialError} when some chunks fail, and
    /// SLEEP_HISTORY_READ_FAILED only when every chunk fails.
    /// Tabs Wrapped device aggregates (DESIGN §6, Dec 2026) — the
    /// year-window source data the Dart side reduces into the
    /// wrapped-device-aggregates upload. Three sections, each in
    /// its own try/catch so one failing section degrades alone
    /// (its key ships empty/null and `partialError` names the
    /// exception class — the house partial contract):
    ///
    /// - sleepSessions: SleepSessionRecord reads (chunked at 31
    ///   days, paginated, nonMock) reduced PER SESSION to stage
    ///   totals: REM minutes, deep minutes (stage-interval sums,
    ///   the readSleepStages discipline), the awake-stage segment
    ///   count (awakenings), and asleep minutes (session span
    ///   minus merged awake intervals). Session RECORDS are read
    ///   because HC exposes no stage aggregate; no intraday
    ///   samples are read anywhere in this method (the R1 rule).
    /// - exerciseSessions: ExerciseSessionRecord spans only
    ///   ({startMs, endMs}). Separate on-device Runs distance grants do not
    ///   enable distance collection for the Wrapped upload.
    /// - hourlyHr: aggregateGroupByDuration on
    ///   HeartRateRecord.BPM_MAX with a 1-hour slicer, chunked
    ///   monthly — AGGREGATE buckets only, never raw HR samples.
    ///   Buckets with a null or 0 max are dropped (0 = failed
    ///   read, founder rule).
    ///
    /// Dart shape: {sleepSessions: [{startMs, endMs, remMinutes,
    /// deepMinutes, awakeCount, asleepMinutes}], exerciseSessions:
    /// [{startMs, endMs}], distanceMeters: Long?, hourlyHr:
    /// [{hourStartMs, maxBpm}], partialError: String?}.
    ///
    /// Wedge fix (Dec 4, 2026): this read previously carried NO
    /// deadline and NO cancellation check, so on a dense store it
    /// wedged unboundedly and the Dart caller (the Developer
    /// Terminal's Generate Wrapped tap) never returned. It now
    /// carries the hardened-read discipline of
    /// readHeartRateSamples / readExerciseSessionsRich: an overall
    /// deadline (75 s — below the Dart side's 90 s pre-step
    /// timeout, so this partial return normally wins) with a
    /// cooperative check between chunks and between pages. A
    /// breach keeps the data read so far, skips the remaining
    /// sections, sets `partialError`, and returns the partial
    /// result in the same shape — it never throws for a breach.
    private fun readWrappedYearAggregates(year: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val y = (year ?: LocalDate.now().year).coerceIn(2000, 2100)
        engineScope.launch {
            val zone = ZoneId.systemDefault()
            val start = LocalDate.of(y, 1, 1).atStartOfDay(zone).toInstant()
            val end = LocalDate.of(y + 1, 1, 1).atStartOfDay(zone).toInstant()
            var partialError: String? = null
            val deadlineMs = SystemClock.elapsedRealtime() + 75_000L
            var deadlineBreached = false
            suspend fun deadlineHit(): Boolean {
                if (deadlineBreached) return true
                if (!currentCoroutineContext().isActive ||
                    SystemClock.elapsedRealtime() > deadlineMs
                ) {
                    deadlineBreached = true
                    if (partialError == null) {
                        partialError = hcErrorDetails(
                            IllegalStateException(
                                "readWrappedYearAggregates deadline exceeded"
                            )
                        )
                    }
                    return true
                }
                return false
            }

            // ── Sleep sessions ──────────────────────────────────
            val sleepOut = mutableListOf<Map<String, Any?>>()
            try {
                val records = mutableListOf<SleepSessionRecord>()
                var chunkEnd = end
                while (chunkEnd.isAfter(start) && !deadlineHit()) {
                    val chunkStart = maxOf(
                        start,
                        chunkEnd.minus(31, ChronoUnit.DAYS)
                    )
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = SleepSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        records.addAll(response.records)
                        pageToken = response.pageToken
                    } while (pageToken != null && !deadlineHit())
                    chunkEnd = chunkStart
                }
                fun stageMinutes(session: SleepSessionRecord, vararg types: Int): Long {
                    var totalMs = 0L
                    for (stage in session.stages) {
                        if (stage.stage in types) {
                            totalMs += stage.endTime.toEpochMilli() -
                                stage.startTime.toEpochMilli()
                        }
                    }
                    return totalMs / 60000L
                }
                for (session in nonMock(records)) {
                    val awakeTypes = intArrayOf(
                        SleepSessionRecord.STAGE_TYPE_AWAKE,
                        SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED,
                        SleepSessionRecord.STAGE_TYPE_OUT_OF_BED
                    )
                    val awakeCount = session.stages.count { it.stage in awakeTypes }
                    val spanMinutes =
                        (session.endTime.toEpochMilli() - session.startTime.toEpochMilli()) / 60000L
                    val awakeMinutes = stageMinutes(session, *awakeTypes)
                    sleepOut.add(
                        mapOf(
                            "startMs" to session.startTime.toEpochMilli(),
                            "endMs" to session.endTime.toEpochMilli(),
                            "remMinutes" to stageMinutes(
                                session,
                                SleepSessionRecord.STAGE_TYPE_REM
                            ).toInt(),
                            "deepMinutes" to stageMinutes(
                                session,
                                SleepSessionRecord.STAGE_TYPE_DEEP
                            ).toInt(),
                            "awakeCount" to awakeCount,
                            "asleepMinutes" to maxOf(0L, spanMinutes - awakeMinutes).toInt()
                        )
                    )
                }
            } catch (e: Exception) {
                if (partialError == null) partialError = hcErrorDetails(e)
                sleepOut.clear()
            }

            // ── Exercise session spans ──────────────────────────
            val exerciseOut = mutableListOf<Map<String, Any?>>()
            try {
                val records = mutableListOf<ExerciseSessionRecord>()
                var chunkEnd = end
                while (chunkEnd.isAfter(start) && !deadlineHit()) {
                    val chunkStart = maxOf(
                        start,
                        chunkEnd.minus(31, ChronoUnit.DAYS)
                    )
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = ExerciseSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        records.addAll(response.records)
                        pageToken = response.pageToken
                    } while (pageToken != null && !deadlineHit())
                    chunkEnd = chunkStart
                }
                for (session in nonMock(records)) {
                    exerciseOut.add(
                        mapOf(
                            "startMs" to session.startTime.toEpochMilli(),
                            "endMs" to session.endTime.toEpochMilli()
                        )
                    )
                }
            } catch (e: Exception) {
                if (partialError == null) partialError = hcErrorDetails(e)
                exerciseOut.clear()
            }
            // Runs' optional distance grant is for on-device workout details.
            // Do not make it enable the separate Wrapped distance upload.
            // ── Hourly heart-rate maxima (aggregate only) ───────
            val hourlyOut = mutableListOf<Map<String, Any?>>()
            try {
                var chunkStart = start
                while (chunkStart.isBefore(end) && !deadlineHit()) {
                    val chunkEnd = minOf(
                        chunkStart.plus(31, ChronoUnit.DAYS),
                        end
                    )
                    val agg = client.aggregateGroupByDuration(
                        AggregateGroupByDurationRequest(
                            metrics = setOf(HeartRateRecord.BPM_MAX),
                            timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                            timeRangeSlicer = Duration.ofHours(1)
                        )
                    )
                    for (bucket in agg) {
                        val max = bucket.result[HeartRateRecord.BPM_MAX]
                        if (max != null && max > 0) {
                            hourlyOut.add(
                                mapOf(
                                    "hourStartMs" to bucket.startTime.toEpochMilli(),
                                    "maxBpm" to max.toInt()
                                )
                            )
                        }
                    }
                    chunkStart = chunkEnd
                }
            } catch (e: Exception) {
                if (partialError == null) partialError = hcErrorDetails(e)
                hourlyOut.clear()
            }

            result.success(
                mapOf(
                    "sleepSessions" to sleepOut,
                    "exerciseSessions" to exerciseOut,
                    "distanceMeters" to null,
                    "hourlyHr" to hourlyOut,
                    "partialError" to partialError
                )
            )
        }
    }

    private fun readSleepHistory(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 3650)
        engineScope.launch {
            // Chunked + isolated like the HRV range read (and the HR
            // day read): ≤31-day windows newest→oldest, each paginated
            // in its own try/catch. One failing window cannot zero
            // the whole history; partial failure returns the sessions
            // that read plus the error (Dart map shape). If EVERY
            // window fails, the read fails with the real exception.
            val zone = ZoneId.systemDefault()
            val (windowStart, end) = trailingCalendarWindow(LocalDate.now(zone), n, zone)
            // Wake-date attribution needs one extra day of records at
            // the back: the night that wakes on the window's first
            // date starts the evening BEFORE it (SleepHistoryWindow).
            val start = SleepHistoryWindow.readStart(windowStart)
            val records = mutableListOf<SleepSessionRecord>()
            val chunkErrors = mutableListOf<String>()
            var chunkCount = 0
            var chunkEnd = end
            while (chunkEnd.isAfter(start)) {
                val chunkStart = maxOf(start, chunkEnd.minus(31, ChronoUnit.DAYS))
                chunkCount++
                try {
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = SleepSessionRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        records.addAll(response.records)
                        pageToken = response.pageToken
                    } while (pageToken != null)
                } catch (e: Exception) {
                    chunkErrors.add(hcErrorDetails(e))
                }
                chunkEnd = chunkStart
            }
            if (chunkErrors.size == chunkCount) {
                result.error(
                    "SLEEP_HISTORY_READ_FAILED",
                    "Could not read sleep history.",
                    chunkErrors.first()
                )
                return@launch
            }
            try {
                fun dateOf(instant: Instant): String =
                    ZonedDateTime.ofInstant(instant, zone).toLocalDate().toString()

                fun stageIntervalsMs(
                    session: SleepSessionRecord,
                    vararg types: Int
                ): List<List<Long>> =
                    session.stages
                        .filter { it.stage in types }
                        .map {
                            listOf(
                                it.startTime.toEpochMilli(),
                                it.endTime.toEpochMilli()
                            )
                        }

                val out = nonMock(records)
                    // The extra read day may carry sessions that wake
                    // BEFORE the requested window; they are not ours.
                    .filter {
                        SleepHistoryWindow.keepsWakeDate(it.endTime, windowStart, zone)
                    }
                    .sortedWith(
                        compareBy<SleepSessionRecord> { dateOf(it.endTime) }
                            .thenBy { it.startTime.toEpochMilli() }
                    )
                    .map { session ->
                        mapOf(
                            "date" to dateOf(session.endTime),
                            "startMs" to session.startTime.toEpochMilli(),
                            "endMs" to session.endTime.toEpochMilli(),
                            "awake" to stageIntervalsMs(
                                session,
                                SleepSessionRecord.STAGE_TYPE_AWAKE,
                                SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED,
                                SleepSessionRecord.STAGE_TYPE_OUT_OF_BED
                            ),
                            "deep" to stageIntervalsMs(
                                session,
                                SleepSessionRecord.STAGE_TYPE_DEEP
                            )
                        )
                    }
                if (chunkErrors.isEmpty()) {
                    result.success(out)
                } else {
                    result.success(
                        mapOf(
                            "items" to out,
                            "partialError" to chunkErrors.first()
                        )
                    )
                }
            } catch (e: Exception) {
                result.error("SLEEP_HISTORY_READ_FAILED", "Could not read sleep history.", hcErrorDetails(e))
            }
        }
    }

    /// Per-day HR spike counts over [tomorrowStart − days,
    /// tomorrowStart), read in 30-day chunks like native
    /// `readHistoricalHeartRateWithSpikes`. A spike event starts at the
    /// first sample ≥ 100 bpm and absorbs subsequent ≥ 100 samples
    /// within 5 minutes of the previous one (native
    /// `computeDailyHeartRateSummary`). Zero-bpm samples are dropped
    /// first (founder rule: 0 is a failed read). Only days with at
    /// least one usable sample appear; a day's count may be 0 (real).
    /// Dart shape: [{date: "YYYY-MM-DD", count}] sorted ascending.
    ///
    /// Chunk isolation + partial contract mirror readHrvSamples
    /// exactly (perf-lag fix, Nov 23, 2026): each 30-day chunk
    /// reads in its own try/catch, so one failing chunk can no
    /// longer error the whole read. A failed chunk contributes
    /// NOTHING (its partially-read samples are discarded — its
    /// days keep their stored values on the Dart side). Partial
    /// failure returns the surviving chunks' counts in the map
    /// shape {items, partialError}; if EVERY chunk fails, the
    /// read still errors with SPIKE_COUNTS_READ_FAILED and the
    /// real exception class.
    private fun readSpikeCounts(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 365)
        // Pagination, grouping and channel encoding can process many samples.
        // Keep it off the Android UI thread; MethodChannel.Result is thread-safe.
        engineScope.launch(Dispatchers.Default) {
            val zone = ZoneId.systemDefault()
            val (start, end) = trailingCalendarWindow(LocalDate.now(zone), n, zone)
            val counts = mutableMapOf<String, Int>()
            val chunkErrors = mutableListOf<String>()
            var chunkCount = 0
            var chunkStart = start
            while (chunkStart.isBefore(end)) {
                val chunkEnd = minOf(chunkStart.plus(30, ChronoUnit.DAYS), end)
                chunkCount++
                try {
                    val byDay = mutableMapOf<String, MutableList<Pair<Long, Int>>>()
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = HeartRateRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        for (record in nonMock(response.records)) {
                            for (sample in record.samples) {
                                val bpm = sample.beatsPerMinute.toInt()
                                if (bpm <= 0) continue
                                val date = ZonedDateTime.ofInstant(sample.time, zone)
                                    .toLocalDate().toString()
                                byDay.getOrPut(date) { mutableListOf() }
                                    .add(sample.time.toEpochMilli() to bpm)
                            }
                        }
                        pageToken = response.pageToken
                    } while (pageToken != null)
                    // The chunk read fully: only now do its counts
                    // join the result (a chunk that throws above
                    // contributes nothing).
                    for ((date, samples) in byDay) {
                        val sorted = samples.sortedBy { it.first }
                        var count = 0
                        var inEvent = false
                        var eventEndMs = 0L
                        for ((t, bpm) in sorted) {
                            if (bpm >= 100) {
                                if (!inEvent || t > eventEndMs) {
                                    count++
                                    inEvent = true
                                }
                                eventEndMs = t + 300000L
                            }
                        }
                        counts[date] = count
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e: Exception) {
                    chunkErrors.add(hcErrorDetails(e))
                }
                chunkStart = chunkEnd
            }
            if (chunkCount > 0 && chunkErrors.size == chunkCount) {
                result.error(
                    "SPIKE_COUNTS_READ_FAILED",
                    "Could not read heart rate spikes.",
                    chunkErrors.first()
                )
                return@launch
            }
            try {
                val out = counts.entries.sortedBy { it.key }
                    .map { mapOf("date" to it.key, "count" to it.value) }
                if (chunkErrors.isEmpty()) {
                    result.success(out)
                } else {
                    result.success(
                        mapOf(
                            "items" to out,
                            "partialError" to chunkErrors.first()
                        )
                    )
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: Exception) {
                result.error("SPIKE_COUNTS_READ_FAILED", "Could not read heart rate spikes.", hcErrorDetails(e))
            }
        }
    }

    /// Raw intraday HR samples over [tomorrowStart − days,
    /// tomorrowStart), shipped faithfully for Dart to reduce
    /// (MCP spike-data package, Nov 23, 2026 — the range companion
    /// to readSpikeCounts, mirroring readHrvSamples' chunking and
    /// partial envelope: 31-day chunks, paginated; a chunk failure
    /// degrades to {items, partialError} unless EVERY chunk
    /// failed). Mock-origin records are excluded exactly as in
    /// readSpikeCounts (nonMock), so the Dart spike summary and
    /// the bridge spike count walk the SAME sample set and agree
    /// by construction. Samples ship RAW (bpm as recorded,
    /// including any ≤ 0 failed reads): the zero rule is Dart's
    /// (computeDailyHrSpikeSummary), like every other Dart-side
    /// reduction.
    private fun readHrSamples(days: Int?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        val n = (days ?: 30).coerceIn(1, 365)
        // Pagination, grouping and channel encoding can process many samples.
        // Keep it off the Android UI thread; MethodChannel.Result is thread-safe.
        engineScope.launch(Dispatchers.Default) {
            val zone = ZoneId.systemDefault()
            val (start, end) = trailingCalendarWindow(LocalDate.now(zone), n, zone)
            val samples = mutableListOf<Pair<Long, Int>>()
            val chunkErrors = mutableListOf<String>()
            var chunkCount = 0
            var chunkEnd = end
            while (chunkEnd.isAfter(start)) {
                val chunkStart = maxOf(start, chunkEnd.minus(31, ChronoUnit.DAYS))
                chunkCount++
                try {
                    var pageToken: String? = null
                    do {
                        val response = client.readRecords(
                            ReadRecordsRequest(
                                recordType = HeartRateRecord::class,
                                timeRangeFilter = TimeRangeFilter.between(chunkStart, chunkEnd),
                                pageToken = pageToken
                            )
                        )
                        for (record in nonMock(response.records)) {
                            for (sample in record.samples) {
                                samples.add(
                                    sample.time.toEpochMilli() to
                                        sample.beatsPerMinute.toInt()
                                )
                            }
                        }
                        pageToken = response.pageToken
                    } while (pageToken != null)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e: Exception) {
                    chunkErrors.add(hcErrorDetails(e))
                }
                chunkEnd = chunkStart
            }
            if (chunkErrors.size == chunkCount) {
                result.error(
                    "HR_SAMPLES_READ_FAILED",
                    "Could not read heart rate samples.",
                    chunkErrors.first()
                )
                return@launch
            }
            try {
                val sorted = samples.sortedBy { it.first }
                    .map { (t, bpm) -> mapOf("t" to t, "bpm" to bpm) }
                if (chunkErrors.isEmpty()) {
                    result.success(sorted)
                } else {
                    result.success(
                        mapOf(
                            "items" to sorted,
                            "partialError" to chunkErrors.first()
                        )
                    )
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: Exception) {
                result.error("HR_SAMPLES_READ_FAILED", "Could not read heart rate samples.", hcErrorDetails(e))
            }
        }
    }

    /// Raw intraday HR samples over an EXPLICIT epoch-ms range
    /// [startMs, endMs) (MCP HR-spike fix, Nov 23, 2026): the
    /// range-capable sibling of readHrSamples, with the identical
    /// discipline — mock-origin records excluded (nonMock, exactly
    /// as in readSpikeCounts), samples shipped RAW (the zero rule
    /// is Dart's), paginated, sorted ascending. The range is read
    /// as ONE native read: chunking the window is the Dart leg's
    /// job (7-day chunks, each its own bounded read), so a failure
    /// here fails exactly that chunk — result.error with
    /// HR_SAMPLES_READ_FAILED, never a partial envelope (there is
    /// nothing partial about a single bounded range).
    private fun readHrSamplesRange(startMs: Long?, endMs: Long?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        if (startMs == null || endMs == null || endMs <= startMs) {
            result.error("HR_SAMPLES_READ_FAILED", "Could not read heart rate samples.", "invalid range")
            return
        }
        // Pagination, grouping and channel encoding can process many samples.
        // Keep it off the Android UI thread; MethodChannel.Result is thread-safe.
        engineScope.launch(Dispatchers.Default) {
            try {
                val start = Instant.ofEpochMilli(startMs)
                val end = Instant.ofEpochMilli(endMs)
                val samples = mutableListOf<Pair<Long, Int>>()
                // Heart store-first fix — same pagination bound as
                // readHeartRateSamples: deadline just inside the
                // Dart per-read bound, page cap, cancellation check.
                // Exceeding the bound throws into the catch below,
                // failing exactly this chunk (the documented shape).
                val deadlineMs = SystemClock.elapsedRealtime() + 25_000L
                val maxPages = 1000
                var pages = 0
                var pageToken: String? = null
                do {
                    if (!currentCoroutineContext().isActive ||
                        SystemClock.elapsedRealtime() > deadlineMs ||
                        pages >= maxPages
                    ) {
                        throw IllegalStateException(
                            "readHrSamplesRange pagination bound exceeded"
                        )
                    }
                    val response = client.readRecords(
                        ReadRecordsRequest(
                            recordType = HeartRateRecord::class,
                            timeRangeFilter = TimeRangeFilter.between(start, end),
                            pageToken = pageToken
                        )
                    )
                    pages++
                    for (record in nonMock(response.records)) {
                        for (sample in record.samples) {
                            samples.add(
                                sample.time.toEpochMilli() to
                                    sample.beatsPerMinute.toInt()
                            )
                        }
                    }
                    pageToken = response.pageToken
                } while (pageToken != null)
                result.success(
                    samples.sortedBy { it.first }
                        .map { (t, bpm) -> mapOf("t" to t, "bpm" to bpm) }
                )
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: Exception) {
                result.error("HR_SAMPLES_READ_FAILED", "Could not read heart rate samples.", hcErrorDetails(e))
            }
        }
    }

    /// Heart Instant Load (Dec 6, 2026) — the query-layer
    /// aggregate sibling of [readHrSamplesRange]: Health
    /// Connect's own 1-minute BPM_AVG / BPM_MIN / BPM_MAX
    /// buckets for [startMs, endMs) via aggregateGroupByDuration
    /// (the readRestingHrHistory pattern), instead of every raw
    /// sample in the span. Dart shape: [{t, avg, min, max}] —
    /// buckets with no data are omitted. CHART-ONLY on the Dart
    /// side: no card value or spike figure is ever derived from
    /// these buckets. Aggregates span all data origins (the API
    /// offers no origin filter); the raw path's mock-record
    /// exclusion does not apply here, which is one more reason
    /// the buckets never feed a number the user reads as a
    /// measurement.
    private fun readHrMinuteAggregates(startMs: Long?, endMs: Long?, result: MethodChannel.Result) {
        val client = hcClientOrError(result) ?: return
        if (startMs == null || endMs == null || endMs <= startMs) {
            result.error("HR_AGGREGATES_READ_FAILED", "Could not read heart rate aggregates.", "invalid range")
            return
        }
        engineScope.launch {
            try {
                val start = Instant.ofEpochMilli(startMs)
                val end = Instant.ofEpochMilli(endMs)
                val agg = client.aggregateGroupByDuration(
                    AggregateGroupByDurationRequest(
                        metrics = setOf(
                            HeartRateRecord.BPM_AVG,
                            HeartRateRecord.BPM_MIN,
                            HeartRateRecord.BPM_MAX
                        ),
                        timeRangeFilter = TimeRangeFilter.between(start, end),
                        timeRangeSlicer = Duration.ofMinutes(1)
                    )
                )
                val buckets = mutableListOf<Map<String, Any>>()
                agg.forEach { bucket ->
                    val avg = bucket.result[HeartRateRecord.BPM_AVG]
                    val min = bucket.result[HeartRateRecord.BPM_MIN]
                    val max = bucket.result[HeartRateRecord.BPM_MAX]
                    if (avg != null && min != null && max != null &&
                        avg > 0 && min > 0 && max > 0
                    ) {
                        buckets.add(
                            mapOf(
                                "t" to bucket.startTime.toEpochMilli(),
                                "avg" to avg,
                                "min" to min,
                                "max" to max
                            )
                        )
                    }
                }
                result.success(buckets.sortedBy { it["t"] as Long })
            } catch (e: Exception) {
                result.error("HR_AGGREGATES_READ_FAILED", "Could not read heart rate aggregates.", hcErrorDetails(e))
            }
        }
    }

    /// Native `exportMetricsCsvAsync` file hand-off: writes the CSV to
    /// the cache dir, copies it into Downloads via MediaStore, then
    /// opens the share sheet (ACTION_SEND chooser, FileProvider URI,
    /// "Share Biometrics CSV"). Success = the chooser was launched.
    private fun exportCsvFile(fileName: String?, content: String?, result: MethodChannel.Result) {
        // Activity-bound (the share sheet): with no Activity
        // attached (background engine) fail with this method's
        // existing error code, before writing anything.
        val act = activity
        if (act == null) {
            result.error("CSV_EXPORT_FAILED", "Could not export the CSV file.", null)
            return
        }
        try {
            val name = fileName?.takeIf { it.isNotBlank() } ?: "jot_metrics.csv"
            val bytes = (content ?: "").toByteArray(Charsets.UTF_8)
            val cacheFile = java.io.File(applicationContext.cacheDir, name)
            cacheFile.writeBytes(bytes)

            val resolver = applicationContext.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "text/csv")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            if (uri != null) {
                resolver.openOutputStream(uri)?.use { it.write(bytes) }
            }

            val shareUri = androidx.core.content.FileProvider.getUriForFile(
                applicationContext, "${applicationContext.packageName}.provider", cacheFile
            )
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "text/csv"
                putExtra(Intent.EXTRA_STREAM, shareUri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            act.startActivity(Intent.createChooser(intent, "Share Biometrics CSV"))
            result.success(true)
        } catch (e: Exception) {
            result.error("CSV_EXPORT_FAILED", "Could not export the CSV file.", hcErrorDetails(e))
        }
    }

    /// Report PDF Downloads copy (report-pdf fix, Juno Ruling 2's
    /// native half): writes [bytes] — the exact bytes Dart generated
    /// and will share, never a regeneration — into the public
    /// Downloads collection via MediaStore, scoped-storage
    /// compliant, with NO storage permission requested. Not
    /// Activity-bound (no share sheet), so it also works whenever
    /// the plugin is attached. Success only when the bytes are
    /// fully written and the row is published (IS_PENDING cleared);
    /// a partial write deletes its row so Downloads never keeps a
    /// truncated copy. Pre-Android-10 devices have no permission-
    /// free Downloads path (MediaStore relative paths start at Q),
    /// so they fail honestly with DOWNLOADS_SAVE_FAILED instead of
    /// the app requesting a broad storage permission.
    private fun savePdfToDownloads(fileName: String?, bytes: ByteArray?, result: MethodChannel.Result) {
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.Q) {
            result.error("DOWNLOADS_SAVE_FAILED", "Could not save the PDF to Downloads.", null)
            return
        }
        val name = fileName?.takeIf { it.isNotBlank() }
        if (name == null || bytes == null || bytes.isEmpty()) {
            result.error("DOWNLOADS_SAVE_FAILED", "Could not save the PDF to Downloads.", null)
            return
        }
        val resolver = applicationContext.contentResolver
        var uri: android.net.Uri? = null
        try {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "application/pdf")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            if (uri == null) {
                result.error("DOWNLOADS_SAVE_FAILED", "Could not save the PDF to Downloads.", null)
                return
            }
            val stream = resolver.openOutputStream(uri)
            if (stream == null) {
                resolver.delete(uri, null, null)
                result.error("DOWNLOADS_SAVE_FAILED", "Could not save the PDF to Downloads.", null)
                return
            }
            stream.use { it.write(bytes) }
            val publish = ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }
            resolver.update(uri, publish, null, null)
            result.success(true)
        } catch (e: Exception) {
            // Never leave a partial/pending row behind on failure.
            if (uri != null) {
                try {
                    resolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
            }
            result.error("DOWNLOADS_SAVE_FAILED", "Could not save the PDF to Downloads.", hcErrorDetails(e))
        }
    }
}
