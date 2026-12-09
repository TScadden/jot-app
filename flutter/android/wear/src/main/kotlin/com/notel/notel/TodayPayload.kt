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

internal data class TodayPayload(
    val date: LocalDate,
    val generatedAtMs: Long,
    val score: Int?,
    val spikes: Int?,
    val scoreComputedAtMs: Long?,
    val generatedUtcOffsetMinutes: Int? = null,
) {
    companion object {
        fun parse(fields: Map<String, Any?>): TodayPayload? {
            if (fields["v"] != 1) return null
            val rawDate = fields["date"] as? String ?: return null
            val date = try {
                LocalDate.parse(rawDate)
            } catch (_: DateTimeParseException) {
                return null
            }
            return TodayPayload(
                date = date,
                generatedAtMs = fields["generatedAtMs"] as? Long ?: return null,
                score = fields["score"] as? Int,
                spikes = fields["spikes"] as? Int,
                scoreComputedAtMs = fields["scoreComputedAtMs"] as? Long,
                generatedUtcOffsetMinutes = (fields["generatedUtcOffsetMinutes"] as? Int)
                    ?.takeIf { it in -1080..1080 },
            )
        }
    }
}

internal enum class PayloadStatus { LIVE, STALE_TODAY, WRONG_DAY, NO_PAYLOAD }

internal data class WatchViewState(
    val status: PayloadStatus,
    val score: Int? = null,
    val spikes: Int? = null,
    val staleSince: Instant? = null,
    val generatedUtcOffsetMinutes: Int? = null,
) {
    val scoreText: String get() = score?.toString() ?: EMPTY_METRIC
    val spikesText: String get() = spikes?.toString() ?: EMPTY_METRIC
    val scoreLabel: String get() = "Daily Score $scoreText"

    fun staleClock(now: ZonedDateTime): String? {
        val zone = generatedUtcOffsetMinutes?.let { ZoneOffset.ofTotalSeconds(it * 60) } ?: now.zone
        return staleSince?.atZone(zone)?.format(CaptionTime)
    }

    companion object {
        private val CaptionTime = DateTimeFormatter.ofPattern("h:mm a", Locale.US)

        fun from(payload: TodayPayload?, now: ZonedDateTime): WatchViewState {
            if (payload == null) return WatchViewState(PayloadStatus.NO_PAYLOAD)
            if (payload.date != now.toLocalDate()) return WatchViewState(PayloadStatus.WRONG_DAY)

            val generatedAt = Instant.ofEpochMilli(payload.generatedAtMs)
            val stale = Duration.between(generatedAt, now.toInstant()) > TODAY_FRESHNESS
            return WatchViewState(
                status = if (stale) PayloadStatus.STALE_TODAY else PayloadStatus.LIVE,
                score = payload.score,
                spikes = payload.spikes,
                staleSince = generatedAt.takeIf { stale },
                generatedUtcOffsetMinutes = payload.generatedUtcOffsetMinutes,
            )
        }
    }
}

internal enum class WatchCaption { AS_OF, NOT_SYNCED_TODAY, PERMISSION_DENIED, NOTE_SAVED }

// The caption lines under the vitals, in display order. The unpaired
// resting face (NO_PAYLOAD) carries none: the "Open Tabs on your
// phone" line was trimmed so that state shows the vitals only. Paired
// states keep their ruled captions, and the transient permission and
// note captions ride along in every payload state.
internal fun faceCaptions(
    state: WatchViewState,
    heartRate: HeartRateState,
    noteQueued: Boolean,
): List<WatchCaption> = buildList {
    when (state.status) {
        PayloadStatus.STALE_TODAY -> add(WatchCaption.AS_OF)
        PayloadStatus.WRONG_DAY -> add(WatchCaption.NOT_SYNCED_TODAY)
        PayloadStatus.LIVE, PayloadStatus.NO_PAYLOAD -> Unit
    }
    if (heartRate.permissionDenied) add(WatchCaption.PERMISSION_DENIED)
    if (noteQueued) add(WatchCaption.NOTE_SAVED)
}

internal fun ringSweepDegrees(score: Int?): Float? =
    score?.let { SCORE_ARC_DEGREES * it.coerceIn(0, 100) / 100f }

internal data class HeartRateState(val text: String, val permissionDenied: Boolean) {
    companion object {
        fun from(reading: Double?, permissionDenied: Boolean): HeartRateState {
            val bpm = reading?.takeIf { it.isFinite() }?.roundToInt()
            val text = bpm?.takeIf { it > 0 && !permissionDenied }?.toString() ?: EMPTY_METRIC
            return HeartRateState(text, permissionDenied)
        }
    }
}
