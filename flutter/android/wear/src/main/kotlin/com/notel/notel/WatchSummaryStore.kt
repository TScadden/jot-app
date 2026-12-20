package com.notel.notel

import android.content.Context
import java.time.LocalDate
import org.json.JSONObject

/**
 * PKG-4 (signed-in watch): the persisted summary store and the fetch
 * that fills it. The face and the complication render from this store,
 * never from the network directly; the fetch log state (last outcome,
 * the no-regression flag) rides alongside the summary itself.
 */

internal data class WatchSummaryState(
    val summary: WatchSummary?,
    val fetchedAtMs: Long,
    val lastFetchFailed: Boolean,
    val spikesRegression: Boolean,
)

internal interface WatchSummaryStore {
    fun state(): WatchSummaryState
    fun saveSuccess(summary: WatchSummary, fetchedAtMs: Long, regression: Boolean)
    fun saveFailure()
}

internal class PrefsWatchSummaryStore(context: Context) : WatchSummaryStore {
    private val preferences = context.getSharedPreferences("watch_summary", Context.MODE_PRIVATE)

    override fun state(): WatchSummaryState {
        val summary = preferences.getString(KEY_SUMMARY, null)?.let { raw ->
            runCatching { WatchSummary.parse(JSONObject(raw)) }.getOrNull()
        }
        return WatchSummaryState(
            summary = summary,
            fetchedAtMs = preferences.getLong(KEY_FETCHED_AT, 0L),
            lastFetchFailed = preferences.getBoolean(KEY_FETCH_FAILED, false),
            spikesRegression = preferences.getBoolean(KEY_REGRESSION, false),
        )
    }

    override fun saveSuccess(summary: WatchSummary, fetchedAtMs: Long, regression: Boolean) {
        preferences.edit()
            .putString(KEY_SUMMARY, summary.toJson().toString())
            .putLong(KEY_FETCHED_AT, fetchedAtMs)
            .putBoolean(KEY_FETCH_FAILED, false)
            .putBoolean(KEY_REGRESSION, regression)
            .commit()
    }

    override fun saveFailure() {
        preferences.edit().putBoolean(KEY_FETCH_FAILED, true).commit()
    }

    private companion object {
        const val KEY_SUMMARY = "summary_json"
        const val KEY_FETCHED_AT = "fetched_at_ms"
        const val KEY_FETCH_FAILED = "fetch_failed"
        const val KEY_REGRESSION = "spikes_regression"
    }
}

internal data class MergeResult(val summary: WatchSummary, val regression: Boolean)

/**
 * The no-regression floor (PLAN §5, from the Dec 11 diagnosis): a
 * successful fetch whose spikes is null never replaces a persisted
 * count for the same date. The regression is flagged in the fetch
 * state; a new date starts clean.
 */
internal object SummaryMerge {
    fun merge(persisted: WatchSummary?, incoming: WatchSummary): MergeResult {
        if (persisted == null || persisted.date != incoming.date) return MergeResult(incoming, false)
        if (incoming.spikes == null && persisted.spikes != null) {
            return MergeResult(incoming.copy(spikes = persisted.spikes), regression = true)
        }
        return MergeResult(incoming, regression = false)
    }
}

internal enum class FetchOutcome { SUCCESS, FAILED, TOKEN_INVALID, SIGNED_OUT }

internal class WatchSummaryFetcher(
    private val api: WatchServerApi,
    private val tokenStore: WatchTokenStore,
    private val summaryStore: WatchSummaryStore,
    private val nowMs: () -> Long,
) {
    // A new receipt competes with the manual and periodic paths. Serialize
    // authenticated fetch/save across instances so an older response cannot
    // overwrite a later one. A sign-out or re-pair during HTTP discards it.
    fun refresh(date: LocalDate): FetchOutcome = synchronized(fetchFlight) {
        val token = tokenStore.read() ?: return@synchronized FetchOutcome.SIGNED_OUT
        val result = api.fetchSummary(token, date)
        if (tokenStore.read() != token) return@synchronized FetchOutcome.SIGNED_OUT
        when (result) {
            is ApiResult.Ok -> {
                if (result.value.date != date) {
                    summaryStore.saveFailure()
                    return@synchronized FetchOutcome.FAILED
                }
                val merged = SummaryMerge.merge(summaryStore.state().summary, result.value)
                summaryStore.saveSuccess(merged.summary, nowMs(), merged.regression)
                FetchOutcome.SUCCESS
            }
            ApiResult.TokenInvalid -> {
                tokenStore.clear()
                FetchOutcome.TOKEN_INVALID
            }
            ApiResult.Failed -> {
                summaryStore.saveFailure()
                FetchOutcome.FAILED
            }
        }
    }

    private companion object {
        val fetchFlight = Any()
    }
}
