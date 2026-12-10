package com.notel.notel.playground.flutter.health_connect_bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime

/// JVM tests for the DST-safe per-day segmentation used by the four
/// Health Connect aggregate history readers.
class HistoryDaySegmentsTest {
    private val denver = ZoneId.of("America/Denver")

    private fun at(zone: ZoneId, local: String, offset: String): Instant =
        ZonedDateTime.ofStrict(LocalDateTime.parse(local), ZoneOffset.of(offset), zone).toInstant()

    /// Mirrors what Health Connect does with the plugin's requests:
    /// an ordinary segment is sliced by fixed Duration.ofDays(1) from
    /// its start; a transition-day segment is one aggregate. Returns
    /// (sliceStart, sliceEnd, label) per bucket.
    private fun simulatedBuckets(segments: List<HistoryDaySegment>): List<Triple<Instant, Instant, LocalDate>> {
        val out = mutableListOf<Triple<Instant, Instant, LocalDate>>()
        for (s in segments) {
            if (s.isTransitionDay) {
                out += Triple(s.start, s.end, s.firstDate)
            } else {
                var sliceStart = s.start
                while (sliceStart.isBefore(s.end)) {
                    val next = sliceStart.plus(Duration.ofDays(1))
                    val sliceEnd = if (next.isAfter(s.end)) s.end else next
                    out += Triple(sliceStart, sliceEnd, s.dateForBucketStart(sliceStart)!!)
                    sliceStart = sliceEnd
                }
            }
        }
        return out
    }

    /// Every bucket is exactly one local day, labeled with that day,
    /// buckets are contiguous, and the window dates each appear once.
    private fun assertExactCoverage(zone: ZoneId, endDate: LocalDate, days: Int) {
        val segments = HistoryDaySegments.segments(zone, endDate, days)
        val firstDate = endDate.plusDays(1).minusDays(days.toLong())
        val windowStart = firstDate.atStartOfDay(zone).toInstant()
        val windowEnd = endDate.plusDays(1).atStartOfDay(zone).toInstant()

        assertEquals("first segment starts at window start", windowStart, segments.first().start)
        assertEquals("last segment ends at window end", windowEnd, segments.last().end)
        segments.zipWithNext().forEach { (a, b) ->
            assertEquals("segments contiguous (no gap/overlap)", a.end, b.start)
            assertEquals("segment dates contiguous", a.lastDate.plusDays(1), b.firstDate)
        }
        assertEquals("segment day counts sum to N", days, segments.sumOf { it.dayCount })

        val buckets = simulatedBuckets(segments)
        val expectedDates = (0 until days).map { firstDate.plusDays(it.toLong()) }
        assertEquals("bucket labels == window dates, each exactly once", expectedDates, buckets.map { it.third })
        buckets.forEach { (s, e, label) ->
            assertEquals("bucket for $label starts at its local midnight", label.atStartOfDay(zone).toInstant(), s)
            assertEquals("bucket for $label ends at next local midnight", label.plusDays(1).atStartOfDay(zone).toInstant(), e)
        }
    }

    /// Every 30-minute sample in the window attributes to its true
    /// local date.
    private fun assertSampleAttribution(zone: ZoneId, endDate: LocalDate, days: Int) {
        val segments = HistoryDaySegments.segments(zone, endDate, days)
        val windowStart = endDate.plusDays(1).minusDays(days.toLong()).atStartOfDay(zone).toInstant()
        val windowEnd = endDate.plusDays(1).atStartOfDay(zone).toInstant()
        var t = windowStart
        while (t.isBefore(windowEnd)) {
            assertEquals("sample at $t", ZonedDateTime.ofInstant(t, zone).toLocalDate(), HistoryDaySegments.dateOf(segments, t))
            t = t.plus(Duration.ofMinutes(30))
        }
    }

    // --- Fall back: America/Denver, N=2 ending Nov 2, 2026 (Nov 1 is 25 h).

    @Test
    fun fallBack_firstHourOfNov1_attributesToNov1() {
        val segments = HistoryDaySegments.segments(denver, LocalDate.of(2026, 11, 2), 2)
        val sample = at(denver, "2026-11-01T00:30", "-06:00") // 00:30 MDT
        assertEquals(LocalDate.of(2026, 11, 1), HistoryDaySegments.dateOf(segments, sample))
    }

    @Test
    fun fallBack_nov2Noon_attributesToNov2() {
        val segments = HistoryDaySegments.segments(denver, LocalDate.of(2026, 11, 2), 2)
        val sample = at(denver, "2026-11-02T12:00", "-07:00") // noon MST
        assertEquals(LocalDate.of(2026, 11, 2), HistoryDaySegments.dateOf(segments, sample))
    }

    @Test
    fun fallBack_nov2NeverOmitted_andBucketsExact() {
        val buckets = simulatedBuckets(HistoryDaySegments.segments(denver, LocalDate.of(2026, 11, 2), 2))
        assertEquals(listOf(LocalDate.of(2026, 11, 1), LocalDate.of(2026, 11, 2)), buckets.map { it.third })
        // Nov 2's sparse last hour still lands in the Nov 2 bucket.
        val lateNov2 = at(denver, "2026-11-02T23:30", "-07:00")
        val segments = HistoryDaySegments.segments(denver, LocalDate.of(2026, 11, 2), 2)
        assertEquals(LocalDate.of(2026, 11, 2), HistoryDaySegments.dateOf(segments, lateNov2))
        assertExactCoverage(denver, LocalDate.of(2026, 11, 2), 2)
        assertSampleAttribution(denver, LocalDate.of(2026, 11, 2), 2)
    }

    // --- Spring forward: America/Denver, N=2 ending Mar 9, 2026 (Mar 8 is 23 h).

    @Test
    fun springForward_firstHourOfMar9_attributesToMar9() {
        val segments = HistoryDaySegments.segments(denver, LocalDate.of(2026, 3, 9), 2)
        val sample = at(denver, "2026-03-09T00:30", "-06:00") // 00:30 MDT
        assertEquals(LocalDate.of(2026, 3, 9), HistoryDaySegments.dateOf(segments, sample))
    }

    @Test
    fun springForward_bucketsExact() {
        assertExactCoverage(denver, LocalDate.of(2026, 3, 9), 2)
        assertSampleAttribution(denver, LocalDate.of(2026, 3, 9), 2)
    }

    // --- Ordinary window (no transition).

    @Test
    fun ordinaryWindow_singleRunAlignedToLocalMidnights() {
        val end = LocalDate.of(2026, 6, 15)
        val segments = HistoryDaySegments.segments(denver, end, 7)
        assertEquals(1, segments.size)
        assertEquals(false, segments.single().isTransitionDay)
        assertEquals(LocalDate.of(2026, 6, 9), segments.single().firstDate)
        assertExactCoverage(denver, end, 7)
        assertSampleAttribution(denver, end, 7)
    }

    @Test
    fun ordinaryWindow_utcSingleDay() {
        assertExactCoverage(ZoneId.of("UTC"), LocalDate.of(2026, 12, 9), 1)
    }

    // --- Long windows spanning several transitions (reader max N=400).

    @Test
    fun longWindows_coverEveryDateExactlyOnce() {
        val zones = listOf(
            "America/Denver",
            "Europe/London",
            "Australia/Lord_Howe", // 30-minute DST shift
            "America/Havana", // transitions at local midnight
            "America/Santiago",
            "Asia/Kolkata", // no DST
        ).map(ZoneId::of)
        for (zone in zones) {
            assertExactCoverage(zone, LocalDate.of(2026, 12, 9), 400)
            assertSampleAttribution(zone, LocalDate.of(2026, 12, 9), 400)
        }
    }

    @Test
    fun transitionDaysAreTheirOwnSegments() {
        val segments = HistoryDaySegments.segments(denver, LocalDate.of(2026, 12, 9), 400)
        val transitionDates = segments.filter { it.isTransitionDay }.map { it.firstDate }
        assertEquals(
            listOf(LocalDate.of(2026, 3, 8), LocalDate.of(2026, 11, 1)),
            transitionDates
        )
        segments.filter { it.isTransitionDay }.forEach { assertEquals(1, it.dayCount) }
        assertTrue(segments.none { !it.isTransitionDay && Duration.between(it.start, it.end) != Duration.ofDays(it.dayCount.toLong()) })
    }
}
