package com.notel.notel.playground.flutter.health_connect_bridge

import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SleepHistoryWindowTest {
    private val zone = ZoneId.of("America/Denver")
    private val windowStart = LocalDate.of(2026, 12, 26).atStartOfDay(zone).toInstant()

    private fun at(d: LocalDateTime) = d.atZone(zone).toInstant()

    @Test
    fun readStartsOneDayBeforeTheWindow() {
        assertEquals(
            LocalDate.of(2026, 12, 25).atStartOfDay(zone).toInstant(),
            SleepHistoryWindow.readStart(windowStart)
        )
    }

    @Test
    fun theNightWakingOnTheFirstDateIsInTheRead() {
        // Dec 25 10:30 PM → Dec 26 6:30 AM: starts before the window,
        // wakes on its first date, so it belongs to Dec 26.
        val start = at(LocalDateTime.of(2026, 12, 25, 22, 30))
        val end = at(LocalDateTime.of(2026, 12, 26, 6, 30))
        assertTrue(start.isBefore(windowStart))
        assertTrue(SleepHistoryWindow.readStart(windowStart).isBefore(start))
        assertTrue(SleepHistoryWindow.keepsWakeDate(end, windowStart, zone))
    }

    @Test
    fun anAfternoonNapOnTheFirstDateIsKept() {
        val end = at(LocalDateTime.of(2026, 12, 26, 15, 36))
        assertTrue(SleepHistoryWindow.keepsWakeDate(end, windowStart, zone))
    }

    @Test
    fun theExtraDaysOwnNightIsDropped() {
        // Dec 24 11:00 PM → Dec 25 7:00 AM wakes before the window.
        val end = at(LocalDateTime.of(2026, 12, 25, 7, 0))
        assertFalse(SleepHistoryWindow.keepsWakeDate(end, windowStart, zone))
    }
}
