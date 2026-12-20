package com.notel.notel

import androidx.work.Configuration
import androidx.work.NetworkType
import androidx.work.WorkManager
import androidx.work.testing.SynchronousExecutor
import androidx.work.testing.WorkManagerTestInitHelper
import java.time.LocalDate
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WatchScoreSurfaceSchedulingTest {
    @Test fun newServerReceiptSchedulesAuthenticatedRefreshWithoutWaitingForCooldown() {
        val context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(
            context,
            Configuration.Builder().setExecutor(SynchronousExecutor())
                .setTaskExecutor(SynchronousExecutor()).build(),
        )
        val manager = WorkManager.getInstance(context)
        fun pending() = manager.getWorkInfosForUniqueWork("watch_summary_phone_post")
            .get(5, TimeUnit.SECONDS).filterNot { it.state.isFinished }
        val today = LocalDate.now()
        val now = System.currentTimeMillis()
        WatchScoreAutoRefresh.recordAttempt(context, today, now)
        WatchScoreAutoRefresh.requestAfterPhonePost(context, false, today.toString(), now)
        WatchScoreAutoRefresh.requestAfterPhonePost(context, true, today.minusDays(1).toString(), now)
        assertTrue(pending().isEmpty())
        WatchScoreAutoRefresh.requestAfterPhonePost(context, true, today.toString(), now)
        assertEquals(1, pending().size)
        assertEquals(NetworkType.CONNECTED, pending().single().constraints.requiredNetworkType)
        WatchScoreAutoRefresh.requestAfterPhonePost(context, true, today.toString(), now)
        assertEquals(1, pending().size)
        // A second distinct server receipt queues a follow-up, even though
        // the first one is still pending.
        WatchScoreAutoRefresh.requestAfterPhonePost(context, true, today.toString(), now + 1)
        assertEquals(2, pending().size)
    }

    @Test fun signedOutIsQuietAndPairedSurfacesShareOneColdStartRefresh() {
        // Application context only. No Activity, pairing dialog, or app UI
        // is created. The tested gateway is the one the widget surfaces call.
        val context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(
            context,
            Configuration.Builder().setExecutor(SynchronousExecutor())
                .setTaskExecutor(SynchronousExecutor()).build(),
        )
        val manager = WorkManager.getInstance(context)
        fun pending(name: String) = manager.getWorkInfosForUniqueWork(name)
            .get(5, TimeUnit.SECONDS).filterNot { it.state.isFinished }
        val missing = WatchSummaryState(null, 0L, false, false)

        WatchScoreAutoRefresh.request(context, paired = false, state = missing)
        assertTrue(pending("watch_summary_refresh").isEmpty())
        assertTrue(pending("watch_score_glance_refresh").isEmpty())

        val today = LocalDate.now()
        val fresh = WatchSummaryState(
            WatchSummary(today, null, 75, "provisional", emptyList(), null,
                DayState.FINAL_DATA, null, System.currentTimeMillis()),
            System.currentTimeMillis(), false, false)
        WatchScoreAutoRefresh.request(context, paired = true, state = fresh)
        assertEquals(1, pending("watch_summary_refresh").size)
        assertTrue(pending("watch_score_glance_refresh").isEmpty())

        // Tile request, Tile entry and complication request can all arrive
        // close together. The underlying work must still be unique.
        repeat(3) { WatchScoreAutoRefresh.request(context, paired = true, state = missing) }
        assertEquals(1, pending("watch_summary_refresh").size)
        val glance = pending("watch_score_glance_refresh")
        assertEquals(1, glance.size)
        assertEquals(NetworkType.CONNECTED, glance.single().constraints.requiredNetworkType)
    }
}
