package com.notel.notel

import android.content.ComponentName
import android.content.Context
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester
import androidx.wear.tiles.TileService
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.time.LocalDate
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Fetch completions and DataItem arrivals poke both score complication
 *  providers plus the Today Tile. The renderers read the local store. */
internal fun pokeScoreComplication(context: Context) {
    TileService.getUpdater(context).requestUpdate(TabsTodayTileService::class.java)
    ComplicationDataSourceUpdateRequester.create(
        context,
        ComponentName(context, ScoreComplicationService::class.java),
    ).requestUpdateAll()
    ComplicationDataSourceUpdateRequester.create(
        context,
        ComponentName(context, ScoreIconComplicationService::class.java),
    ).requestUpdateAll()
}

private const val GLANCE_REQUEST = "watch_score_glance_refresh"
private const val PERIODIC_REQUEST = "watch_summary_refresh"
private val NETWORK_REQUIRED = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

/** A successful or failed fetch never publishes a score from another date.
 * View requests only enqueue work; nothing on the rendering path blocks on HTTP. */
internal object WatchScoreAutoRefresh {
    internal const val PENDING_REFRESH_MS = 5L * 60_000L
    internal const val SCORE_REFRESH_MS = 15L * 60_000L
    private val periodicScheduled = AtomicBoolean(false)

    private fun prefs(context: Context) =
        context.getSharedPreferences("watch_score_refresh", Context.MODE_PRIVATE)

    internal fun shouldRefresh(
        state: WatchSummaryState, today: LocalDate, nowMs: Long, lastAttemptMs: Long?,
    ): Boolean {
        if (lastAttemptMs != null && nowMs - lastAttemptMs in 0 until PENDING_REFRESH_MS) {
            return false
        }
        if (state.summary?.date != today || state.lastFetchFailed) return true
        val hasScore = complicationServerScoreText(state.summary, today) != EMPTY_METRIC
        val freshFor = if (hasScore || state.summary.dayState == DayState.FINAL_NO_DATA) {
            SCORE_REFRESH_MS
        } else {
            PENDING_REFRESH_MS
        }
        return nowMs - state.fetchedAtMs !in 0 until freshFor
    }

    internal fun attemptedAt(context: Context, today: LocalDate): Long? {
        val prefs = prefs(context)
        return prefs.getLong("lastAttemptMs", 0L).takeIf {
            it > 0L && prefs.getString("lastAttemptDate", null) == today.toString()
        }
    }

    internal fun recordAttempt(context: Context, today: LocalDate, nowMs: Long) {
        prefs(context).edit().putLong("lastAttemptMs", nowMs)
            .putString("lastAttemptDate", today.toString()).apply()
    }

    internal fun request(context: Context, paired: Boolean, state: WatchSummaryState? = null) {
        if (!paired) return
        val app = context.applicationContext
        runCatching {
            // The surfaces can establish ongoing refresh without starting WatchActivity.
            if (periodicScheduled.compareAndSet(false, true)) {
                try {
                    WatchSummaryWorker.schedule(app)
                } catch (e: Exception) {
                    periodicScheduled.set(false)
                    throw e
                }
            }
            val today = LocalDate.now()
            if (shouldRefresh(state ?: PrefsWatchSummaryStore(app).state(),
                    today, System.currentTimeMillis(), attemptedAt(app, today))) {
                WorkManager.getInstance(app).enqueueUniqueWork(
                    GLANCE_REQUEST, ExistingWorkPolicy.KEEP,
                    OneTimeWorkRequestBuilder<WatchSummaryWorker>()
                        .addTag(GLANCE_REQUEST).setConstraints(NETWORK_REQUIRED).build(),
                )
            }
        }
    }
}

/** The same refresh worker serves the existing hourly job and immediate
 * requests from the Tile, complications, or phone. Their redraw uses the
 * stored result, never a direct network call. */
class WatchSummaryWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result = synchronized(workerFlight) {
        val tokenStore = EncryptedWatchTokenStore(applicationContext)
        if (tokenStore.read() == null) return@synchronized Result.success()
        val clock = System.currentTimeMillis()
        val today = LocalDate.now()
        val store = PrefsWatchSummaryStore(applicationContext)
        val glance = GLANCE_REQUEST in tags
        // Both automatic entry points obey the attempt cooldown. An already
        // completed app/phone refresh makes a queued glance read unnecessary.
        val lastAttempt = WatchScoreAutoRefresh.attemptedAt(applicationContext, today)
        if ((!glance && lastAttempt != null &&
                clock - lastAttempt in 0 until WatchScoreAutoRefresh.PENDING_REFRESH_MS) ||
            (glance && !WatchScoreAutoRefresh.shouldRefresh(store.state(), today, clock, lastAttempt))) {
            return@synchronized Result.success()
        }
        WatchScoreAutoRefresh.recordAttempt(applicationContext, today, clock)
        val fetcher = WatchSummaryFetcher(HttpWatchServerApi(), tokenStore, store) {
            System.currentTimeMillis()
        }
        when (fetcher.refresh(today)) {
            FetchOutcome.SUCCESS -> {
                pokeScoreComplication(applicationContext)
                Result.success()
            }
            FetchOutcome.FAILED -> if (glance) Result.success() else Result.retry()
            // Redraw when a paired device became unpaired, so the complication
            // can use its existing phone fallback rather than a cached old score.
            FetchOutcome.TOKEN_INVALID -> {
                pokeScoreComplication(applicationContext)
                Result.success()
            }
            FetchOutcome.SIGNED_OUT -> Result.success()
        }
    }

    companion object {
        private val workerFlight = Any()
        internal fun schedule(context: Context) {
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                PERIODIC_REQUEST,
                ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<WatchSummaryWorker>(60, TimeUnit.MINUTES)
                    .setConstraints(NETWORK_REQUIRED).build(),
            )
        }
    }
}
