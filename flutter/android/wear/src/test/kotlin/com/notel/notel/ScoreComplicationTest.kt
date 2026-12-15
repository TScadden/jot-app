package com.notel.notel

import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The SHORT_TEXT complication text rule (payload v2 contract):
 * the score only when the day is finalData for today; "––" in every
 * other case — pending and finalNoData must never imply a coming
 * score, and no state may fabricate a number.
 */
class ScoreComplicationTest {
    private val today: LocalDate = LocalDate.parse("2026-12-07")
    private val generatedAtMs = 1_765_000_000_000L

    private fun payload(
        v: Int = 2,
        dayState: String? = "finalData",
        score: Int? = 86,
        date: LocalDate = today,
    ): TodayPayload? = TodayPayload.parse(buildMap {
        put("v", v)
        put("date", date.toString())
        put("generatedAtMs", generatedAtMs)
        if (score != null) put("score", score)
        if (dayState != null) put("dayState", dayState)
    })

    @Test
    fun `finalData for today shows the score`() {
        assertEquals("86", complicationScoreText(payload(), today))
    }

    @Test
    fun `pending shows the placeholder even with a carried score`() {
        assertEquals("––", complicationScoreText(payload(dayState = "pending"), today))
    }

    @Test
    fun `finalNoData shows the placeholder`() {
        assertEquals("––", complicationScoreText(payload(dayState = "finalNoData", score = null), today))
        assertEquals("––", complicationScoreText(payload(dayState = "finalNoData", score = 86), today))
    }

    @Test
    fun `finalData without a score shows the placeholder`() {
        assertEquals("––", complicationScoreText(payload(score = null), today))
    }

    @Test
    fun `wrong day never presents its score as today's`() {
        assertEquals(
            "––",
            complicationScoreText(payload(date = today.minusDays(1)), today),
        )
    }

    @Test
    fun `v1 payloads follow the fallback mapping`() {
        assertEquals("86", complicationScoreText(payload(v = 1, dayState = null), today))
        assertEquals("––", complicationScoreText(payload(v = 1, dayState = null, score = null), today))
    }

    @Test
    fun `no payload shows the placeholder`() {
        assertEquals("––", complicationScoreText(null, today))
    }
}
