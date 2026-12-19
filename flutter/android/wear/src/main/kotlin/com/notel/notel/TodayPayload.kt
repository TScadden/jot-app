package com.notel.notel

import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZonedDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.time.format.DateTimeParseException
import kotlin.math.roundToInt

internal const val EMPTY_METRIC = "––"
internal const val SCORE_ARC_DEGREES = 120f
internal val TODAY_FRESHNESS = Duration.ofHours(3)

/**
 * The day's pull state (payload schema v2, founder data rule Dec 9, 2026).
 * PENDING: inputs still arriving / not yet pulled — no score may render.
 * FINAL_DATA: pull complete, the score stands.
 * FINAL_NO_DATA: pull complete, the day is genuinely empty — settled,
 * never rendered as still-waiting.
 */
internal enum class DayState {
    PENDING,
    FINAL_DATA,
    FINAL_NO_DATA;

    companion object {
        /** v2 wire value; null for anything unrecognized. */
        fun fromWire(value: String?): DayState? = when (value) {
            "pending" -> PENDING
            "finalData" -> FINAL_DATA
            "finalNoData" -> FINAL_NO_DATA
            else -> null
        }

        /** The v1 fallback: a carried score means the day finalized with data. */
        fun fallback(score: Int?): DayState =
            if (score != null) FINAL_DATA else PENDING
    }
}

internal data class TodayPayload(
    val date: LocalDate,
    val generatedAtMs: Long,
    val score: Int?,
    val spikes: Int?,
    val scoreComputedAtMs: Long?,
    val generatedUtcOffsetMinutes: Int? = null,
    val dayState: DayState = DayState.fallback(score),
) {
    companion object {
        fun parse(fields: Map<String, Any?>): TodayPayload? {
            val version = fields["v"] as? Int ?: return null
            if (version != 1 && version != 2) return null
            val rawDate = fields["date"] as? String ?: return null
            val date = try {
                LocalDate.parse(rawDate)
            } catch (_: DateTimeParseException) {
                return null
            }
            val score = fields["score"] as? Int
            // v1 payloads carry no dayState key, and a v2 payload with a
            // missing or unrecognized value falls back the same way: the
            // score's presence is the only honest signal left.
            val dayState = if (version == 2) {
                DayState.fromWire(fields["dayState"] as? String) ?: DayState.fallback(score)
            } else {
                DayState.fallback(score)
            }
            return TodayPayload(
                date = date,
                generatedAtMs = fields["generatedAtMs"] as? Long ?: return null,
                score = score,
                spikes = fields["spikes"] as? Int,
                scoreComputedAtMs = fields["scoreComputedAtMs"] as? Long,
                generatedUtcOffsetMinutes = (fields["generatedUtcOffsetMinutes"] as? Int)
                    ?.takeIf { it in -1080..1080 },
                dayState = dayState,
            )
        }
    }
}

internal enum class PayloadStatus { LIVE, STALE_TODAY, WRONG_DAY, NO_PAYLOAD }

/** How the score arc renders: a sweep, the waiting track, or the settled track. */
internal enum class ScoreArcMode { SWEEP, FAINT_TRACK, SETTLED_TRACK }

internal data class WatchViewState(
    val status: PayloadStatus,
    val score: Int? = null,
    val spikes: Int? = null,
    val staleSince: Instant? = null,
    val generatedUtcOffsetMinutes: Int? = null,
    val dayState: DayState = DayState.PENDING,
    /** Server path only (PKG-4): the Juno §3.3 as-of line, precomputed
     *  from the summary's serverAsOfMs. Null on the DataItem path. */
    val asOfLine: String? = null,
    /** Server path only: the Juno §3.5 line that replaces the as-of
     *  line after a failed refresh. Null unless the last fetch failed. */
    val refreshFailedLine: String? = null,
) {
    val scoreText: String get() = score?.toString() ?: EMPTY_METRIC
    val spikesText: String get() = spikes?.toString() ?: EMPTY_METRIC
    val scoreLabel: String get() = "Daily Score $scoreText"

    /** Settled empty: pull complete, day genuinely empty. Never waiting. */
    val isSettledEmpty: Boolean
        get() = dayState == DayState.FINAL_NO_DATA &&
            (status == PayloadStatus.LIVE || status == PayloadStatus.STALE_TODAY)

    val scoreArcMode: ScoreArcMode
        get() = when {
            score != null -> ScoreArcMode.SWEEP
            isSettledEmpty -> ScoreArcMode.SETTLED_TRACK
            else -> ScoreArcMode.FAINT_TRACK
        }

    fun staleClock(now: ZonedDateTime): String? {
        val zone = generatedUtcOffsetMinutes?.let { ZoneOffset.ofTotalSeconds(it * 60) } ?: now.zone
        return staleSince?.atZone(zone)?.format(CaptionTime)
    }

    companion object {
        private val CaptionTime = DateTimeFormatter.ofPattern("h:mm a", Locale.US)

        fun from(payload: TodayPayload?, now: ZonedDateTime): WatchViewState {
            if (payload == null) return WatchViewState(PayloadStatus.NO_PAYLOAD)
            if (payload.date != now.toLocalDate()) {
                return WatchViewState(PayloadStatus.WRONG_DAY, dayState = payload.dayState)
            }

            val generatedAt = Instant.ofEpochMilli(payload.generatedAtMs)
            val stale = Duration.between(generatedAt, now.toInstant()) > TODAY_FRESHNESS
            // Founder rule: no score before the pull, and a settled-empty
            // day presents no number. Only FINAL_DATA may surface a score.
            val visibleScore = payload.score.takeIf { payload.dayState == DayState.FINAL_DATA }
            return WatchViewState(
                status = if (stale) PayloadStatus.STALE_TODAY else PayloadStatus.LIVE,
                score = visibleScore,
                spikes = payload.spikes,
                staleSince = generatedAt.takeIf { stale },
                generatedUtcOffsetMinutes = payload.generatedUtcOffsetMinutes,
                dayState = payload.dayState,
            )
        }

        /**
         * The server path (PKG-4): the persisted summary is the render
         * source while signed in. The score rule is the founder's, same
         * as the payload path: only FINAL_DATA surfaces a number (a
         * proven provisional today score carries finalData from the
         * server, per PKG-1). Staleness is not a status here: the
         * as-of line names when the data is from, in every state.
         */
        fun fromSummary(summary: WatchSummary, now: ZonedDateTime, lastFetchFailed: Boolean): WatchViewState {
            val today = now.toLocalDate()
            if (summary.date != today) return WatchViewState(PayloadStatus.WRONG_DAY)
            val visibleScore = summary.scoreValue.takeIf { summary.dayState == DayState.FINAL_DATA }
            return WatchViewState(
                status = PayloadStatus.LIVE,
                score = visibleScore,
                spikes = summary.spikes,
                dayState = summary.dayState,
                asOfLine = asOfLine(summary.serverAsOfMs, now.zone, now.toLocalDate()),
                refreshFailedLine = if (lastFetchFailed) {
                    refreshFailedLine(summary.serverAsOfMs, now.zone)
                } else {
                    null
                },
            )
        }
    }
}

internal enum class WatchCaption {
    AS_OF, NOT_SYNCED_TODAY, PERMISSION_DENIED, NOTE_SAVED,
    /** Server path (PKG-4): the Juno §3.3 as-of line. */
    SERVER_AS_OF,
    /** Server path: the Juno §3.5 failed-refresh line; replaces the
     *  as-of line while the persisted data stays on the face. */
    REFRESH_FAILED,
    /** Signed in: the Juno §3.4 queued-notes count. The legacy
     *  NOTE_SAVED caption is retired for signed-in watches (§3.4). */
    NOTE_QUEUED_COUNT,
}

// The caption lines under the vitals, in display order. The unpaired
// resting face (NO_PAYLOAD) carries none: the "Open Tabs on your
// phone" line was trimmed so that state shows the vitals only. Paired
// states keep their ruled captions, and the transient permission and
// note captions ride along in every payload state.
internal fun faceCaptions(
    state: WatchViewState,
    heartRate: HeartRateState,
    noteQueued: Boolean,
): List<WatchCaption> = faceCaptions(
    state, heartRate,
    noteCount = if (noteQueued) 1 else 0,
    signedIn = false,
)

/**
 * PKG-4: the caption set with the server path's lines. A state built
 * from a summary carries its as-of (or failed-refresh) line and takes
 * that caption instead of the DataItem path's status captions; a
 * signed-in watch shows the queued-notes count and never the legacy
 * "sends when your phone connects" caption.
 */
internal fun faceCaptions(
    state: WatchViewState,
    heartRate: HeartRateState,
    noteCount: Int,
    signedIn: Boolean,
): List<WatchCaption> = buildList {
    when {
        state.refreshFailedLine != null -> add(WatchCaption.REFRESH_FAILED)
        state.asOfLine != null -> add(WatchCaption.SERVER_AS_OF)
        else -> when (state.status) {
            PayloadStatus.STALE_TODAY -> add(WatchCaption.AS_OF)
            PayloadStatus.WRONG_DAY -> add(WatchCaption.NOT_SYNCED_TODAY)
            PayloadStatus.LIVE, PayloadStatus.NO_PAYLOAD -> Unit
        }
    }
    if (heartRate.permissionDenied) add(WatchCaption.PERMISSION_DENIED)
    if (signedIn) {
        if (noteCount > 0) add(WatchCaption.NOTE_QUEUED_COUNT)
    } else if (noteCount > 0) {
        add(WatchCaption.NOTE_SAVED)
    }
}

internal fun ringSweepDegrees(score: Int?): Float? =
    score?.let { SCORE_ARC_DEGREES * it.coerceIn(0, 100) / 100f }

/**
 * The complication's text rule: the score only for a finalData payload
 * dated today; the placeholder otherwise. Pending and finalNoData both
 * render the placeholder — no-data must not imply a coming score, and
 * no state may fabricate a number.
 */
internal fun complicationScoreText(payload: TodayPayload?, today: LocalDate): String {
    if (payload == null || payload.date != today) return EMPTY_METRIC
    if (payload.dayState != DayState.FINAL_DATA) return EMPTY_METRIC
    return payload.score?.toString() ?: EMPTY_METRIC
}

/**
 * The complication's server mapping (PKG-4, PLAN §4): final and
 * provisional show the score, matching the face; pending and
 * finalNoData show the placeholder. A summary for another date never
 * presents as today's — the complication has no room for an as-of
 * line, so the placeholder is the only honest render.
 */
internal fun complicationServerScoreText(summary: WatchSummary?, today: LocalDate): String {
    if (summary == null || summary.date != today) return EMPTY_METRIC
    if (summary.dayState == DayState.FINAL_NO_DATA) return EMPTY_METRIC
    return when (summary.scoreState) {
        "final", "provisional" -> summary.scoreValue?.toString() ?: EMPTY_METRIC
        else -> EMPTY_METRIC
    }
}

/** Signed in, the persisted server summary is the complication's
 *  source; signed out, the shipped DataItem mapping, byte-identical. */
internal fun complicationTextPrecedence(
    signedIn: Boolean,
    summary: WatchSummary?,
    payload: TodayPayload?,
    today: LocalDate,
): String = if (signedIn) {
    complicationServerScoreText(summary, today)
} else {
    complicationScoreText(payload, today)
}

// Same monotonic clock as Health Services readings. Never render a replayed
// sensor sample as live while a new measurement is unavailable.
internal const val LIVE_HR_MAX_AGE_MS = 30_000L

internal fun liveHeartRateRemainingMs(sampleElapsedMs: Long, nowElapsedMs: Long): Long {
    if (sampleElapsedMs <= 0L || sampleElapsedMs > nowElapsedMs) return 0L
    return (LIVE_HR_MAX_AGE_MS - (nowElapsedMs - sampleElapsedMs)).coerceAtLeast(0L)
}

internal data class HeartRateState(val text: String, val permissionDenied: Boolean) {
    companion object {
        fun from(reading: Double?, permissionDenied: Boolean): HeartRateState {
            val bpm = reading?.takeIf { it.isFinite() }?.roundToInt()
            val text = bpm?.takeIf { it > 0 && !permissionDenied }?.toString() ?: EMPTY_METRIC
            return HeartRateState(text, permissionDenied)
        }
    }
}

internal enum class HeartRatePermissionAction { LIVE, REQUEST_PROMPT, SHOW_SETTINGS_CAPTION }

/**
 * Heart-rate permission flow: prompt unless the system has stopped offering the dialog. A prior request only
 * becomes terminal (Settings caption) once the system reports no rationale, i.e. the user denied twice
 * or chose "don't ask again".
 */
internal fun heartRatePermissionAction(
    granted: Boolean,
    requestedBefore: Boolean,
    shouldShowRationale: Boolean,
): HeartRatePermissionAction = when {
    granted -> HeartRatePermissionAction.LIVE
    !requestedBefore || shouldShowRationale -> HeartRatePermissionAction.REQUEST_PROMPT
    else -> HeartRatePermissionAction.SHOW_SETTINGS_CAPTION
}

/**
 * The resume-time decision: prompt unless already granted. A prior request with no
 * rationale is NOT treated as terminal here: that state follows both a terminal
 * denial and a dismissal or silent resolution with no user decision, and the two
 * cannot be told apart from inside the app (measured on API 34: the permission
 * activity pauses and stops this activity in both outcomes, and result timing
 * overlaps). The Settings caption is decided only from a completed request's
 * outcome within the open (the result callback), never persisted as suppression,
 * so an undecided user is re-offered the dialog on the next open.
 */
internal fun heartRateResumeAction(
    granted: Boolean,
    requestedBefore: Boolean,
    shouldShowRationale: Boolean,
): HeartRatePermissionAction =
    if (granted) HeartRatePermissionAction.LIVE else HeartRatePermissionAction.REQUEST_PROMPT

internal const val PERMISSION_REQUEST_TIMEOUT_MS = 30_000L

/**
 * A permission request whose result has not arrived within
 * [PERMISSION_REQUEST_TIMEOUT_MS] is treated as undelivered: the pending state must not
 * wedge the flow for the life of the activity.
 */
internal fun permissionRequestExpired(inFlight: Boolean, launchedAtMs: Long, nowMs: Long): Boolean =
    inFlight && launchedAtMs > 0L && nowMs - launchedAtMs >= PERMISSION_REQUEST_TIMEOUT_MS

/**
 * Whether every launched permission request has had a result delivered. The activity
 * result registry dispatches by request code and key with no attempt identity, so a
 * late result belonging to an earlier attempt can be delivered while a newer attempt
 * is still outstanding; only a delivery that balances the books (results catch up
 * with launches) may clear the outstanding attempt's state or be acted on.
 */
internal fun permissionRequestsSettled(launches: Int, results: Int): Boolean = results >= launches

/**
 * Whether a delivered permission result settles the outstanding attempt at this
 * trigger. A balancing delivery settles immediately. A pending result is attributable
 * to the current attempt when delivered at or after its launch and either the attempt
 * never stopped the activity (a terminal request is answered without a dialog, so no
 * stop watermark exists) or the delivery is at or after the stop watermark. An
 * attributable result settles at resume or at expiry. A predecessor's
 * late delivery lands before the stop watermark and cannot settle, cancel the watchdog,
 * or produce a caption for an attempt whose own result never arrived. Settling derives
 * the outcome from the live grant state, never from the delivered value.
 */
internal fun permissionResultSettles(
    triggerIsDelivery: Boolean,
    launches: Int,
    results: Int,
    resultPending: Boolean,
    deliveredAtMs: Long,
    launchedAtMs: Long,
    attemptStoppedAtMs: Long,
): Boolean = if (triggerIsDelivery) {
    resultPending && permissionRequestsSettled(launches, results)
} else {
    resultPending && deliveredAtMs > 0L && deliveredAtMs >= launchedAtMs &&
        (attemptStoppedAtMs == 0L || deliveredAtMs >= attemptStoppedAtMs)
}

internal const val HEART_RATE_PERMISSION_BODY_SENSORS = "android.permission.BODY_SENSORS"
internal const val HEART_RATE_PERMISSION_READ_HEART_RATE = "android.permission.health.READ_HEART_RATE"

/**
 * The runtime permission that gates heart rate on a device at [sdkInt]. Android 16 (API 36)
 * replaced BODY_SENSORS with the granular health permission for apps targeting 36, and Health
 * Services' HEART_RATE_BPM requires READ_HEART_RATE there; on API 35 and below BODY_SENSORS
 * remains the gate. (Android 16 behavior changes; Health Services "Declare appropriate
 * permissions" migration steps.)
 */
internal fun heartRatePermissionForSdk(sdkInt: Int): String =
    if (sdkInt >= 36) HEART_RATE_PERMISSION_READ_HEART_RATE else HEART_RATE_PERMISSION_BODY_SENSORS

/**
 * SharedPreferences key recording that [permission] has been requested. Tracked per permission:
 * a legacy BODY_SENSORS attempt (which on API 36 could resolve without any dialog ever being
 * presented) must not mark READ_HEART_RATE as requested, or the state mapping would open on
 * the Settings caption and never present the new permission's dialog.
 */
internal fun heartRateRequestedKey(permission: String): String =
    if (permission == HEART_RATE_PERMISSION_READ_HEART_RATE) {
        "requested_read_heart_rate"
    } else {
        "requested_body_sensors"
    }
