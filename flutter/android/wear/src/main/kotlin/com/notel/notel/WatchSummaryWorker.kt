package com.notel.notel

import android.content.ComponentName
import android.content.Context
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester
import androidx.wear.tiles.TileService
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.time.LocalDate
import java.util.concurrent.TimeUnit

/** Fetch completions and DataItem arrivals poke both score complication
 *  providers (PLAN §4): neither complication ever polls. */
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

/**
 * PKG-4 (PLAN §3): the periodic summary refresh. Requested period 60
 * minutes, platform-deferred, charging-agnostic; no tighter polling
 * anywhere and no wake locks. A failed fetch retries through
 * WorkManager's backoff; a dropped token simply ends the run — the
 * next app open shows the pairing surface.
 */
class WatchSummaryWorker(context: Context, parameters: WorkerParameters) : Worker(context, parameters) {
    override fun doWork(): Result {
        val api = HttpWatchServerApi()
        val tokenStore = EncryptedWatchTokenStore(applicationContext)
        if (tokenStore.read() == null) return Result.success()
        val fetcher = WatchSummaryFetcher(
            api, tokenStore, PrefsWatchSummaryStore(applicationContext),
        ) { System.currentTimeMillis() }
        return when (fetcher.refresh(LocalDate.now())) {
            FetchOutcome.SUCCESS -> {
                pokeScoreComplication(applicationContext)
                Result.success()
            }
            FetchOutcome.FAILED -> Result.retry()
            else -> Result.success()
        }
    }

    companion object {
        internal fun schedule(context: Context) {
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                "watch_summary_refresh",
                ExistingPeriodicWorkPolicy.KEEP,
                PeriodicWorkRequestBuilder<WatchSummaryWorker>(60, TimeUnit.MINUTES).build(),
            )
        }
    }
}
