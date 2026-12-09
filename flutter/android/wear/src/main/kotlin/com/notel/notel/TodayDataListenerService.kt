package com.notel.notel

import android.content.ComponentName
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.WearableListenerService

/**
 * Push-refresh for the score complication: when a new /tabs/today
 * payload lands, request updates for every active complication of
 * [ScoreComplicationService]. The complication then re-reads the
 * persisted DataItem itself. No polling anywhere — the arrival is
 * the only trigger. (The activity's own while-visible listener is
 * separate and unchanged.)
 */
class TodayDataListenerService : WearableListenerService() {

    override fun onDataChanged(events: DataEventBuffer) {
        // Only booleans are read here; the system releases the buffer
        // after this method returns.
        var todayChanged = false
        for (event in events) {
            if (event.type == DataEvent.TYPE_CHANGED &&
                event.dataItem.uri.path == TODAY_PATH
            ) {
                todayChanged = true
            }
        }
        if (!todayChanged) return
        ComplicationDataSourceUpdateRequester.create(
            this,
            ComponentName(this, ScoreComplicationService::class.java),
        ).requestUpdateAll()
    }

    private companion object {
        const val TODAY_PATH = "/tabs/today"
    }
}
