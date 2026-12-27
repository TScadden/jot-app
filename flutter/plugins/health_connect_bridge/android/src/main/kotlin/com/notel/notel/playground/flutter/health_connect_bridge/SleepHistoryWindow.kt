package com.notel.notel.playground.flutter.health_connect_bridge

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

/// Read bounds for the sleep-history range read.
///
/// Sleep sessions are attributed to their WAKE date (the local date
/// of the session's endTime), but Health Connect filters records by
/// their own time span. A read over [windowStart, windowEnd) therefore
/// MISSES the night that belongs to the window's first date, because
/// that night starts the evening before — while an afternoon nap on
/// that same date, which starts inside the window, is returned. The
/// day's total then came back as the nap alone, and the fresh value
/// replaced the stored night (founder report, Dec 27, 2026: a 1.1 h
/// Saturday that was really a nap plus a full night).
///
/// The single-day read (`readSleepMinutes`) already reads from one day
/// before the day it wants, for exactly this reason. This is the same
/// rule for the range read.
object SleepHistoryWindow {
    /// The instant the range read must start at: one day before
    /// [windowStart], so a night whose wake date is the window's
    /// first date is inside the read.
    fun readStart(windowStart: Instant): Instant =
        windowStart.minus(1, ChronoUnit.DAYS)

    /// Whether a session with this [endTime] belongs to the requested
    /// window: its wake date must be on or after [windowStart]'s local
    /// date. Keeps the extra day of records read by [readStart] from
    /// adding a date the caller did not ask for.
    fun keepsWakeDate(endTime: Instant, windowStart: Instant, zone: ZoneId): Boolean {
        val firstDate: LocalDate = ZonedDateTime.ofInstant(windowStart, zone).toLocalDate()
        val wakeDate: LocalDate = ZonedDateTime.ofInstant(endTime, zone).toLocalDate()
        return !wakeDate.isBefore(firstDate)
    }
}
