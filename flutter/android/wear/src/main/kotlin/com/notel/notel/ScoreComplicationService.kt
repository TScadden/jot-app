package com.notel.notel

import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.PlainComplicationText
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import androidx.wear.watchface.complications.datasource.SuspendingComplicationDataSourceService
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.Wearable
import java.time.LocalDate

/**
 * SHORT_TEXT complication for today's Daily Score.
 *
 * PROPOSED title "SCORE": this exact label is a proposal pending a
 * Juno ruling (Dec 9, 2026). Do not ship other copy from here.
 *
 * Every request reads the persisted /tabs/today DataItem directly via
 * DataClient, so the complication works when the watch app has never
 * been opened since install — nothing here depends on WatchActivity
 * or its while-visible listener.
 */
class ScoreComplicationService : SuspendingComplicationDataSourceService() {

    override suspend fun onComplicationRequest(request: ComplicationRequest): ComplicationData? {
        if (request.complicationType != ComplicationType.SHORT_TEXT) return null
        // PKG-4 precedence (PLAN §4): signed in, the persisted server
        // summary is the source; signed out, the DataItem, exactly as
        // shipped. Updates ride fetch completions and DataItem
        // arrivals — still no polling of its own.
        val today = LocalDate.now()
        val signedInNow = EncryptedWatchTokenStore(applicationContext).read() != null
        val summary = if (signedInNow) {
            PrefsWatchSummaryStore(applicationContext).state().summary
        } else {
            null
        }
        val payload = if (signedInNow) null else readTodayPayload()
        return shortText(complicationTextPrecedence(signedInNow, summary, payload, today))
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? {
        if (type != ComplicationType.SHORT_TEXT) return null
        // Preview carries no real day data; the placeholder is the only
        // honest preview (a sample number would fabricate a score).
        return shortText(EMPTY_METRIC)
    }

    private fun readTodayPayload(): TodayPayload? = try {
        val item = Tasks.await(
            Wearable.getDataClient(applicationContext)
                .getDataItem(Uri.parse("wear:///tabs/today")),
        )
        item?.toTodayPayload()
    } catch (_: Exception) {
        null
    }

    private fun shortText(text: String): ComplicationData =
        ShortTextComplicationData.Builder(
            text = PlainComplicationText.Builder(text).build(),
            contentDescription = PlainComplicationText.Builder(text).build(),
        )
            // PROPOSED label "SCORE" — pending Juno ruling.
            .setTitle(PlainComplicationText.Builder(COMPLICATION_TITLE).build())
            .setTapAction(openAppIntent())
            .build()

    private fun openAppIntent(): PendingIntent {
        val intent = Intent(this, WatchActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        // PROPOSED label — pending Juno ruling. Byte-exact proposal: SCORE
        const val COMPLICATION_TITLE = "SCORE"
    }
}
