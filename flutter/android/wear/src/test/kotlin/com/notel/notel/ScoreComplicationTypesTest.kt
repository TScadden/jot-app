package com.notel.notel

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import org.robolectric.RuntimeEnvironment
import androidx.wear.watchface.complications.data.ComplicationData
import androidx.wear.watchface.complications.data.ComplicationText
import androidx.wear.watchface.complications.data.ComplicationType
import androidx.wear.watchface.complications.data.LongTextComplicationData
import androidx.wear.watchface.complications.data.MonochromaticImage
import androidx.wear.watchface.complications.data.RangedValueComplicationData
import androidx.wear.watchface.complications.data.ShortTextComplicationData
import java.time.Instant
import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Larger complication formats on the labeled SCORE provider, and the
 * SCORE ICON variant (Juno ruling, Dec 11, 2026). Every text below
 * comes from the existing precedence rule; these tests pin only the
 * per-type / per-variant data decisions built on top of it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ScoreComplicationTypesTest {
    private val context: Context = RuntimeEnvironment.getApplication()
    private val today: LocalDate = LocalDate.parse("2026-12-07")
    private val tap: PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, WatchActivity::class.java),
        PendingIntent.FLAG_IMMUTABLE,
    )
    private val glyph: MonochromaticImage = noteGlyphImage(context)

    private fun payload(
        dayState: String? = "finalData",
        score: Int? = 87,
        date: LocalDate = today,
    ): TodayPayload? = TodayPayload.parse(buildMap {
        put("v", 2)
        put("date", date.toString())
        put("generatedAtMs", 1_765_000_000_000L)
        if (score != null) put("score", score)
        if (dayState != null) put("dayState", dayState)
    })

    /** The shipped rule, signed-out path: the only text source. */
    private fun textFor(p: TodayPayload?) = complicationTextPrecedence(false, null, p, today)

    private val provenText get() = textFor(payload())

    /** pending, finalNoData, wrong-day, no payload. */
    private val placeholderTexts get() = listOf(
        textFor(payload(dayState = "pending")),
        textFor(payload(dayState = "finalNoData", score = null)),
        textFor(payload(date = today.minusDays(1))),
        textFor(null),
    )

    private fun ComplicationText?.str(): String? =
        this?.getTextAt(context.resources, Instant.now())?.toString()

    // ---------- labeled provider ----------

    @Test
    fun `labeled SHORT_TEXT is unchanged`() {
        for (text in listOf(provenText) + placeholderTexts) {
            val data = labeledComplicationData(ComplicationType.SHORT_TEXT, text, tap)
                as ShortTextComplicationData
            assertEquals(text, data.text.str())
            assertEquals("SCORE", data.title.str())
            assertEquals(text, data.contentDescription.str())
            assertSame(tap, data.tapAction)
            assertNull(data.monochromaticImage)
        }
        assertEquals("87", provenText)
        placeholderTexts.forEach { assertEquals("––", it) }
    }

    @Test
    fun `labeled LONG_TEXT carries the short text and SCORE title`() {
        for (text in listOf(provenText) + placeholderTexts) {
            val data = labeledComplicationData(ComplicationType.LONG_TEXT, text, tap)
                as LongTextComplicationData
            assertEquals(text, data.text.str())
            assertEquals("SCORE", data.title.str())
            assertEquals(text, data.contentDescription.str())
            assertSame(tap, data.tapAction)
        }
    }

    @Test
    fun `labeled RANGED_VALUE carries a proven score on 0 to 100`() {
        val data = labeledComplicationData(ComplicationType.RANGED_VALUE, provenText, tap)
            as RangedValueComplicationData
        assertEquals(87f, data.value, 0f)
        assertEquals(0f, data.min, 0f)
        assertEquals(100f, data.max, 0f)
        assertEquals("87", data.text.str())
        assertEquals("SCORE", data.title.str())
        assertSame(tap, data.tapAction)
    }

    @Test
    fun `labeled RANGED_VALUE yields no data without a proven score`() {
        for (text in placeholderTexts) {
            assertNull(labeledComplicationData(ComplicationType.RANGED_VALUE, text, tap))
        }
    }

    @Test
    fun `labeled provider declines other types`() {
        for (type in listOf(
            ComplicationType.SMALL_IMAGE,
            ComplicationType.MONOCHROMATIC_IMAGE,
            ComplicationType.PHOTO_IMAGE,
            ComplicationType.NO_DATA,
        )) {
            assertNull(labeledComplicationData(type, provenText, tap))
        }
    }

    @Test
    fun `labeled previews show only the placeholder and never a score`() {
        val short = labeledPreviewData(ComplicationType.SHORT_TEXT, tap) as ShortTextComplicationData
        assertEquals("––", short.text.str())
        assertEquals("SCORE", short.title.str())
        val long = labeledPreviewData(ComplicationType.LONG_TEXT, tap) as LongTextComplicationData
        assertEquals("––", long.text.str())
        assertEquals("SCORE", long.title.str())
        assertNull(labeledPreviewData(ComplicationType.RANGED_VALUE, tap))
    }

    // ---------- icon variant ----------

    @Test
    fun `icon variant with a proven score carries number, glyph, no title`() {
        val data = iconComplicationData(ComplicationType.SHORT_TEXT, provenText, glyph, tap)
            as ShortTextComplicationData
        assertEquals("87", data.text.str())
        assertNull(data.title)
        assertNotNull(data.monochromaticImage)
        assertSame(glyph, data.monochromaticImage)
        assertEquals("Daily Score 87", data.contentDescription.str())
        assertSame(tap, data.tapAction)
    }

    @Test
    fun `icon variant placeholder keeps the glyph`() {
        for (text in placeholderTexts) {
            val data = iconComplicationData(ComplicationType.SHORT_TEXT, text, glyph, tap)
                as ShortTextComplicationData
            assertEquals("––", data.text.str())
            assertNull(data.title)
            assertSame(glyph, data.monochromaticImage)
            assertEquals("No Daily Score yet today", data.contentDescription.str())
            assertSame(tap, data.tapAction)
        }
    }

    @Test
    fun `icon variant spoken text uses the same digits`() {
        for (n in listOf(0, 7, 42, 100)) {
            assertEquals("Daily Score $n", iconContentDescription(n.toString()))
        }
        assertEquals("No Daily Score yet today", iconContentDescription("––"))
    }

    @Test
    fun `icon variant declines every type but SHORT_TEXT`() {
        for (type in ComplicationType.values().filter { it != ComplicationType.SHORT_TEXT }) {
            assertNull(iconComplicationData(type, provenText, glyph, tap))
            assertNull(iconPreviewData(type, glyph, tap))
        }
    }

    @Test
    fun `icon variant preview is the glyph over the placeholder`() {
        val data = iconPreviewData(ComplicationType.SHORT_TEXT, glyph, tap) as ShortTextComplicationData
        assertEquals("––", data.text.str())
        assertNull(data.title)
        assertSame(glyph, data.monochromaticImage)
        assertEquals("No Daily Score yet today", data.contentDescription.str())
    }

    @Test
    fun `every icon variant data object carries the glyph`() {
        val all: List<ComplicationData?> =
            (listOf(provenText) + placeholderTexts).map {
                iconComplicationData(ComplicationType.SHORT_TEXT, it, glyph, tap)
            } + iconPreviewData(ComplicationType.SHORT_TEXT, glyph, tap)
        for (data in all) {
            assertTrue((data as ShortTextComplicationData).monochromaticImage != null)
        }
    }

    // ---------- picker strings (Juno, byte-exact) ----------

    @Test
    fun `picker strings are byte exact`() {
        assertEquals("SCORE", context.getString(R.string.complication_score_label))
        assertEquals("SCORE", context.getString(R.string.complication_score_description))
        assertEquals("SCORE ICON", context.getString(R.string.complication_score_icon_label))
        assertEquals("SCORE ICON", context.getString(R.string.complication_score_icon_description))
    }
}
