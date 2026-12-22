package com.notel.notel.playground.flutter.health_connect_bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WorkoutEnrichmentPerformanceTest {
    @Test
    fun sortedWindowPreservesLegacyExactMetrics() {
        val samples = (0 until 100_000).map { i ->
            HrSamplePoint(i * 1_000L, 65 + (i % 51))
        }
        val calories = listOf(
            CalorieRecordSpan(91_000_000L, 92_000_000L, 100.0),
            CalorieRecordSpan(92_000_000L, 93_000_000L, 51.3)
        )
        val start = 91_500_000L
        val end = 92_500_000L
        val ordinary = computeEnrichmentFromRecords(
            start, end, samples, calories, calories)
        val indexed = computeEnrichmentFromRecords(
            start, end, samples, calories, calories, hrSamplesSorted = true)
        assertEquals(ordinary, indexed)
        assertEquals(151, indexed.kcalTotal)
    }

    @Test
    fun sortedWindowUsesExclusiveEndAndDoesNotShowUnmeasuredZero() {
        val samples = listOf(HrSamplePoint(1L, 80), HrSamplePoint(2L, 90), HrSamplePoint(3L, 120))
        val indexed = computeEnrichmentFromRecords(
            1L, 3L, samples, emptyList(), emptyList(), hrSamplesSorted = true)
        assertEquals(85, indexed.hrAvg)
        assertEquals(90, indexed.hrMax)
        assertNull(indexed.kcalTotal)
    }
}
