package com.notel.notel

import java.time.LocalDate
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WatchScoreAutoRefreshTest {
    private val today = LocalDate.of(2026, 12, 19)
    private val now = 2_000_000_000L

    private fun state(age: Long, value: Int? = 75, date: LocalDate = today, failed: Boolean = false) =
        WatchSummaryState(
            summary = WatchSummary(date, null, value,
                if (value == null) "pending" else "provisional",
                if (value == null) listOf("hrv") else emptyList(), null,
                if (value == null) DayState.PENDING else DayState.FINAL_DATA,
                null, now - age),
            fetchedAtMs = now - age, lastFetchFailed = failed, spikesRegression = false,
        )

    @Test fun cachedScoreServesWithoutAnotherFetchUntilStale() {
        val limit = WatchScoreAutoRefresh.SCORE_REFRESH_MS
        assertFalse(WatchScoreAutoRefresh.shouldRefresh(state(limit - 1), today, now, null))
        assertTrue(WatchScoreAutoRefresh.shouldRefresh(state(limit), today, now, null))
    }

    @Test fun missingOrPreviousDayScoreIsEligibleWithoutOpeningTheActivity() {
        val noSummary = WatchSummaryState(null, 0, false, false)
        assertTrue(WatchScoreAutoRefresh.shouldRefresh(noSummary, today, now, null))
        assertTrue(WatchScoreAutoRefresh.shouldRefresh(state(10, date = today.minusDays(1)), today, now, null))
    }

    @Test fun pendingScoreGetsABoundedRetryRatherThanBusyLooping() {
        val limit = WatchScoreAutoRefresh.PENDING_REFRESH_MS
        assertFalse(WatchScoreAutoRefresh.shouldRefresh(state(limit - 1, value = null), today, now, null))
        assertTrue(WatchScoreAutoRefresh.shouldRefresh(state(limit, value = null), today, now, null))
    }

    @Test fun failedRefreshCannotTriggerAnotherNetworkReadUntilCooldown() {
        val state = state(WatchScoreAutoRefresh.SCORE_REFRESH_MS, failed = true)
        val cooldown = WatchScoreAutoRefresh.PENDING_REFRESH_MS
        assertFalse(WatchScoreAutoRefresh.shouldRefresh(state, today, now, now - cooldown + 1))
        assertTrue(WatchScoreAutoRefresh.shouldRefresh(state, today, now, now - cooldown))
    }

    @Test fun backwardsClockCorrectionDoesNotBlockRefreshForever() {
        val futureCache = state(-60_000)
        assertTrue(WatchScoreAutoRefresh.shouldRefresh(futureCache, today, now, now + 60_000))
    }
}
