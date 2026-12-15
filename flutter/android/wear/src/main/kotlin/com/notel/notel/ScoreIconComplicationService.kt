package com.notel.notel

import android.app.PendingIntent
import android.content.Context
import android.graphics.drawable.Icon
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.MonochromaticImage
import androidx.wear.watchface.complications.data.PlainComplicationText
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import androidx.wear.watchface.complications.datasource.ComplicationRequest
import androidx.wear.watchface.complications.datasource.SuspendingComplicationDataSourceService

/**
 * Monochromatic Tabs note glyph used on every state of the SCORE ICON
 * complication (proven score, placeholder, and picker preview).
 */
internal fun noteGlyphImage(context: Context): MonochromaticImage =
    MonochromaticImage.Builder(
        Icon.createWithResource(context, R.drawable.ic_complication_note),
    ).build()

/**
 * Accessibility description for the SCORE ICON complication:
 * "Daily Score {n}" for a proven score (0..100), and
 * "No Daily Score yet today" for every placeholder state (no trailing period).
 */
internal fun iconContentDescription(text: String): String {
    val score = text.toIntOrNull()?.takeIf { it in 0..100 }
    return if (score != null) {
        "Daily Score $score"
    } else {
        "No Daily Score yet today"
    }
}

/**
 * Pure per-type builder for the SCORE ICON complication (SHORT_TEXT only).
 *
 * [text] comes from [complicationTextPrecedence] — never forked here.
 * Carries [text], no title, [glyph] attached in every state including
 * placeholder, [iconContentDescription] for TalkBack, and [tapAction].
 */
internal fun iconComplicationData(
    type: ComplicationType,
    text: String,
    glyph: MonochromaticImage,
    tapAction: PendingIntent,
): ComplicationData? {
    if (type != ComplicationType.SHORT_TEXT) return null
    return ShortTextComplicationData.Builder(
        text = PlainComplicationText.Builder(text).build(),
        contentDescription = PlainComplicationText.Builder(iconContentDescription(text)).build(),
    )
        .setMonochromaticImage(glyph)
        .setTapAction(tapAction)
        .build()
}

/**
 * Preview for SCORE ICON: the Tabs note glyph over the placeholder,
 * with the placeholder contentDescription.
 */
internal fun iconPreviewData(
    type: ComplicationType,
    glyph: MonochromaticImage,
    tapAction: PendingIntent,
): ComplicationData? = iconComplicationData(type, EMPTY_METRIC, glyph, tapAction)

/**
 * Icon variant of the Daily Score complication (SHORT_TEXT only):
 * Tabs note glyph + today's Daily Score (or placeholder), no text title.
 *
 * Uses the exact same precedence rule and push-refresh triggers as
 * [ScoreComplicationService], with UPDATE_PERIOD_SECONDS = 0.
 */
class ScoreIconComplicationService : SuspendingComplicationDataSourceService() {

    override suspend fun onComplicationRequest(request: ComplicationRequest): ComplicationData? {
        if (request.complicationType != ComplicationType.SHORT_TEXT) return null
        val text = resolveComplicationScoreText(applicationContext)
        return iconComplicationData(
            type = request.complicationType,
            text = text,
            glyph = noteGlyphImage(this),
            tapAction = openWatchActivityIntent(this),
        )
    }

    override fun getPreviewData(type: ComplicationType): ComplicationData? =
        iconPreviewData(type, noteGlyphImage(this), openWatchActivityIntent(this))
}
