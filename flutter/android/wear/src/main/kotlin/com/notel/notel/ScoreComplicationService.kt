package com.notel.notel

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.LongTextComplicationData
import androidx.wear.watchface.complications.data.PlainComplicationText
import androidx.wear.watchface.complications.data.RangedValueComplicationData
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import androidx.wear.watchface.complications.datasource.SuspendingComplicationDataSourceService
import com.google.android.gms.tasks.Tasks
import com.google.android.gms.wearable.Wearable
import java.time.LocalDate

private val LABELED_SUPPORTED_TYPES = setOf(
    ComplicationType.SHORT_TEXT,
    ComplicationType.LONG_TEXT,
    ComplicationType.RANGED_VALUE,
)

/**
 * Shared score-text resolution for both complication providers: reads the
 * persisted server summary when signed in, or the /tabs/today DataItem
 * when signed out, and delegates to [complicationTextPrecedence].
 */
internal fun resolveComplicationScoreText(context: Context): String {
    val today = LocalDate.now()
    val signedInNow = EncryptedWatchTokenStore(context).read() != null
    val state = if (signedInNow) PrefsWatchSummaryStore(context).state() else null
    WatchScoreAutoRefresh.request(context, signedInNow, state)
    val summary = state?.summary
    val payload = if (signedInNow) null else readTodayPayload(context)
    return complicationTextPrecedence(signedInNow, summary, payload, today)
}

private fun readTodayPayload(context: Context): TodayPayload? = try {
    val item = Tasks.await(
        Wearable.getDataClient(context)
            .getDataItem(Uri.parse("wear:///tabs/today")),
    )
    item?.toTodayPayload()
} catch (_: Exception) {
    null
}

internal fun openWatchActivityIntent(context: Context): PendingIntent {
    val intent = Intent(context, WatchActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
    return PendingIntent.getActivity(
        context,
        0,
        intent,
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
}

/**
 * Pure per-type builder for the labeled SCORE complication.
 *
 * [text] comes from [complicationTextPrecedence] — never forked here.
 * SHORT_TEXT and LONG_TEXT carry [text] and the "SCORE" title in every
 * state; RANGED_VALUE renders on 0..100 only when [text] is a proven
 * score and returns null in every placeholder state (0 is never a real
 * reading in this app).
 */
internal fun labeledComplicationData(
    type: ComplicationType,
    text: String,
    tapAction: PendingIntent,
): ComplicationData? = when (type) {
    ComplicationType.SHORT_TEXT -> ShortTextComplicationData.Builder(
        text = PlainComplicationText.Builder(text).build(),
        contentDescription = PlainComplicationText.Builder(text).build(),
    )
        .setTitle(PlainComplicationText.Builder(ScoreComplicationService.COMPLICATION_TITLE).build())
        .setTapAction(tapAction)
        .build()

    ComplicationType.LONG_TEXT -> LongTextComplicationData.Builder(
        text = PlainComplicationText.Builder(text).build(),
        contentDescription = PlainComplicationText.Builder(text).build(),
    )
        .setTitle(PlainComplicationText.Builder(ScoreComplicationService.COMPLICATION_TITLE).build())
        .setTapAction(tapAction)
        .build()

    ComplicationType.RANGED_VALUE -> {
        val score = text.toIntOrNull()?.takeIf { it in 0..100 } ?: return null
        RangedValueComplicationData.Builder(
            value = score.toFloat(),
            min = 0f,
            max = 100f,
            contentDescription = PlainComplicationText.Builder(text).build(),
        )
            .setText(PlainComplicationText.Builder(text).build())
            .setTitle(PlainComplicationText.Builder(ScoreComplicationService.COMPLICATION_TITLE).build())
            .setTapAction(tapAction)
            .build()
    }

    else -> null
}

/**
 * Preview carries no real day data: SHORT_TEXT and LONG_TEXT show the
 * placeholder; RANGED_VALUE returns null (no honest non-numeric preview
 * exists).
 */
internal fun labeledPreviewData(
    type: ComplicationType,
    tapAction: PendingIntent,
): ComplicationData? = labeledComplicationData(type, EMPTY_METRIC, tapAction)

/**
 * Labeled SCORE complication (SHORT_TEXT, LONG_TEXT, RANGED_VALUE) for
 * today's Daily Score.
 *
 * Every request reads the persisted /tabs/today DataItem directly via
 * DataClient (or the persisted server summary when signed in), so the
 * complication works when the watch app has never been opened since
 * install — nothing here depends on WatchActivity or its while-visible
 * listener.
 */
class ScoreComplicationService : SuspendingComplicationDataSourceService() {

    override suspend fun onComplicationRequest(request: ComplicationRequest): ComplicationData? {
        if (request.complicationType !in LABELED_SUPPORTED_TYPES) return null
        // PKG-4 precedence (PLAN §4): signed in, the persisted server
        // summary is the source; signed out, the DataItem, exactly as
        // shipped. Updates ride fetch completions and DataItem
        // arrivals — still no polling of its own.
        val text = resolveComplicationScoreText(applicationContext)
        return labeledComplicationData(
            request.complicationType,
            text,
            openWatchActivityIntent(this),
        )
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? =
        labeledPreviewData(type, openWatchActivityIntent(this))

    companion object {
        const val COMPLICATION_TITLE = "SCORE"
    }
}
