package com.notel.notel.playground.flutter.health_connect_bridge

import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/// One aggregation segment of a trailing local-calendar window.
///
/// - Ordinary run (`isTransitionDay == false`): [dayCount] consecutive
///   local days, each exactly 24 h with no UTC-offset change, so a
///   fixed `Duration.ofDays(1)` slicer anchored at [start] lands every
///   bucket start on a local midnight; bucket i is [firstDate] + i.
/// - Transition day (`isTransitionDay == true`): exactly one local day
///   that contains an offset change (23 h / 25 h / other). Bounds are
///   that day's own `[local midnight, next local midnight)`; it is
///   queried as ONE aggregate whose result belongs to [firstDate].
///
/// Pure java.time — no Android imports — so it is JVM unit-testable.
internal data class HistoryDaySegment(
    val firstDate: LocalDate,
    val dayCount: Int,
    val start: Instant,
    val end: Instant,
    val isTransitionDay: Boolean,
) {
    val lastDate: LocalDate get() = firstDate.plusDays((dayCount - 1).toLong())

    fun contains(instant: Instant): Boolean = !instant.isBefore(start) && instant.isBefore(end)

    /// Local date of [instant] inside this segment (null when outside).
    /// For an ordinary run this is the fixed-24h index from [start]
    /// (exact because every day in the run is 24 h); a transition-day
    /// segment is a single date.
    fun dateOf(instant: Instant): LocalDate? {
        if (!contains(instant)) return null
        if (isTransitionDay) return firstDate
        val index = Duration.between(start, instant).toDays()
        return firstDate.plusDays(index)
    }

    /// Label for an aggregate bucket that starts at [bucketStart]
    /// (bucket start must lie inside the segment).
    fun dateForBucketStart(bucketStart: Instant): LocalDate? = dateOf(bucketStart)
}

internal object HistoryDaySegments {
    private val DAY: Duration = Duration.ofDays(1)

    /// Segments covering the trailing window of [days] local calendar
    /// days ending with [endDate] (inclusive): window =
    /// `[startOfDay(endDate + 1 - days), startOfDay(endDate + 1))` —
    /// the same bounds as the plugin's trailingCalendarWindow. Segments
    /// are returned in ascending order, contiguous (each start == the
    /// previous end), and cover every date exactly once.
    fun segments(zone: ZoneId, endDate: LocalDate, days: Int): List<HistoryDaySegment> {
        require(days >= 1) { "days must be >= 1" }
        val firstDate = endDate.plusDays(1).minusDays(days.toLong())
        val out = mutableListOf<HistoryDaySegment>()
        var runFirst: LocalDate? = null
        var runStart: Instant? = null
        var runCount = 0

        fun flushRun(runEnd: Instant) {
            val f = runFirst ?: return
            out += HistoryDaySegment(f, runCount, runStart!!, runEnd, isTransitionDay = false)
            runFirst = null
            runStart = null
            runCount = 0
        }

        var date = firstDate
        for (i in 0 until days) {
            val dayStart = date.atStartOfDay(zone).toInstant()
            val dayEnd = date.plusDays(1).atStartOfDay(zone).toInstant()
            if (isOrdinaryDay(zone, dayStart, dayEnd)) {
                if (runFirst == null) {
                    runFirst = date
                    runStart = dayStart
                }
                runCount++
            } else {
                flushRun(dayStart)
                out += HistoryDaySegment(date, 1, dayStart, dayEnd, isTransitionDay = true)
            }
            date = date.plusDays(1)
        }
        flushRun(endDate.plusDays(1).atStartOfDay(zone).toInstant())
        return out
    }

    /// Local date a sample at [instant] is attributed to by [segments]
    /// (null when outside the window).
    fun dateOf(segments: List<HistoryDaySegment>, instant: Instant): LocalDate? =
        segments.firstOrNull { it.contains(instant) }?.dateOf(instant)

    /// A day is ordinary when it is exactly 24 h long and no zone
    /// offset transition falls strictly inside it.
    private fun isOrdinaryDay(zone: ZoneId, dayStart: Instant, dayEnd: Instant): Boolean {
        if (Duration.between(dayStart, dayEnd) != DAY) return false
        val rules = zone.rules
        if (rules.getOffset(dayStart) != rules.getOffset(dayEnd)) return false
        val next = rules.nextTransition(dayStart) ?: return true
        return !next.instant.isBefore(dayEnd)
    }
}
