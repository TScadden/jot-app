package com.notel.notel.playground.flutter.health_connect_bridge

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Test

class LiveDayWindowTest {
    private val zone = ZoneId.of("America/Denver")
    private val start = LocalDate.of(2026, 12, 19).atStartOfDay(zone).toInstant()
    private val end = LocalDate.of(2026, 12, 20).atStartOfDay(zone).toInstant()

    @Test
    fun todayEndsAtNow() {
        // 12:30 AM: only the first half hour of today counts.
        val now = start.plusSeconds(30 * 60)
        assertEquals(start to now, LiveDayWindow.capAtNow(start, end, now))
    }

    @Test
    fun pastDayIsUnchanged() {
        val now = end.plusSeconds(5)
        assertEquals(start to end, LiveDayWindow.capAtNow(start, end, now))
    }

    @Test
    fun futureDayIsEmpty() {
        val now = start.minusSeconds(60)
        val (s, e) = LiveDayWindow.capAtNow(start, end, now)
        assertEquals(s, e)
    }
}
