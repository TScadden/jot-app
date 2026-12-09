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
) {
    val scoreText: String get() = score?.toString() ?: EMPTY_METRIC
    val spikesText: String get() = spikes?.toString() ?: EMPTY_METRIC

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

internal data class HeartRateState(val text: String, val permissionDenied: Boolean) {
    companion object {
        fun from(reading: Double?, permissionDenied: Boolean): HeartRateState {
            val bpm = reading?.takeIf { it.isFinite() }?.roundToInt()
            val text = bpm?.takeIf { it > 0 && !permissionDenied }?.toString() ?: EMPTY_METRIC
            return HeartRateState(text, permissionDenied)
        }
    }
}
