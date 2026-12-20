package com.notel.notel

import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.WearableListenerService

/**
 * Push-refresh for the score complications: when a new /tabs/today
 * payload lands, request updates for every active complication of both
 * [ScoreComplicationService] and [ScoreIconComplicationService]. Each
 * complication then re-reads the local cache. If paired and stale,
 * the arrival can also request the shared server refresh without the app.
 * (The activity's visible listener is separate.)
 */
class TodayDataListenerService : WearableListenerService() {

    override fun onDataChanged(events: DataEventBuffer) {
        // Only booleans are read here; the system releases the buffer
        // after this method returns.
        var todayChanged = false
        val paired = EncryptedWatchTokenStore(this).read() != null
        for (event in events) {
            if (event.type != DataEvent.TYPE_CHANGED) continue
            when (event.dataItem.uri.path) {
                TODAY_PATH -> todayChanged = true
                SUMMARY_CHANGED_PATH -> runCatching {
                    val data = DataMapItem.fromDataItem(event.dataItem).dataMap
                    WatchScoreAutoRefresh.requestAfterPhonePost(
                        this, paired, data.getString("date"), data.getLong("postedAtMs"),
                    )
                }
            }
        }
        if (!todayChanged) return
        WatchScoreAutoRefresh.request(this, paired = EncryptedWatchTokenStore(this).read() != null)
        pokeScoreComplication(this)
    }

    private companion object {
        const val TODAY_PATH = "/tabs/today"
        const val SUMMARY_CHANGED_PATH = "/tabs/summary-changed"
    }
}
