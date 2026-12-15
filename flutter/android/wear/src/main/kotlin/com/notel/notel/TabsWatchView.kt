package com.notel.notel

import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.text.format.DateFormat
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

internal val Navy = Color(0xFF080E1A)
private val Violet = Color(0xFF7C6EFF)
private val MutedWhite = Color.White.copy(alpha = 0.7f)
private val ClockWhite = Color.White.copy(alpha = 0.85f)
private val GlowViolet = Color(0xFF231354)
private val GaugeLabelColor = Color(0xFFC9BFFF)
private val Clock12Hour = DateTimeFormatter.ofPattern("h:mm")
private val Clock24Hour = DateTimeFormatter.ofPattern("HH:mm")

// The gauge gradient, as stops of a clockwise turn from 3 o'clock. The
// gauge spans 30 degrees (right end) through 90 (bottom) to 150 (left
// end): deep violet at the right end, mid violet at the bottom, light
// lavender at the left end. The fill grows from the left end, so a
// rising score reveals more of the deep end, as on the ad face.
internal val GaugeGradientLight = Color(0xFFC0AFFF)
internal val GaugeGradientMid = Color(0xFF8A63FF)
internal val GaugeGradientDeep = Color(0xFF6A3DF0)
internal val GAUGE_GRADIENT_STOPS: List<Pair<Float, Color>> = listOf(
    0f to GaugeGradientDeep,
    30f / 360f to GaugeGradientDeep,
    90f / 360f to GaugeGradientMid,
    150f / 360f to GaugeGradientLight,
    1f to GaugeGradientDeep,
)
private const val GAUGE_END_DEGREES = 30f
private const val GAUGE_START_DEGREES = GAUGE_END_DEGREES + SCORE_ARC_DEGREES

// Each accent segment hugs its gauge end and reaches this far along
// the accent circle toward the label. Kept short so a clear gap of
// air separates the segment's inner end from the nearest label glyph
// on both sides, as on the ad face, where the thin lines float beside
// the text instead of running up against it.
private const val ACCENT_SWEEP_DEGREES = 14f

// The curved label's baseline sits this fraction of the label text
// size outside the accent-line circle. Text drawn on the path rises
// from its baseline toward the circle's center by roughly half the
// cap height, so this lift puts the glyphs' vertical center on the
// accent circle itself: the segments flanking the label bisect the
// text height instead of passing underneath it.
private const val LABEL_BASELINE_LIFT = 0.36f

@Composable
internal fun TabsWatchView(
    now: ZonedDateTime,
    state: WatchViewState,
    heartRate: HeartRateState,
    noteQueued: Boolean,
    onDictate: () -> Unit,
    noteCount: Int = if (noteQueued) 1 else 0,
    signedIn: Boolean = false,
) {
    val clockFormat = if (DateFormat.is24HourFormat(LocalContext.current)) Clock24Hour else Clock12Hour
    BoxWithConstraints(
        modifier = Modifier.fillMaxSize().background(Navy).pointerInput(onDictate) {
            detectTapGestures(onDoubleTap = { onDictate() })
        },
    ) {
        // Shrink the stack when the long captions need extra lines, so
        // the captions stay inside the gauge's bowl.
        val captions = faceCaptions(state, heartRate, noteCount, signedIn)
        val captionLines = captions.sumOf { caption ->
            when (caption) {
                WatchCaption.AS_OF, WatchCaption.NOT_SYNCED_TODAY,
                WatchCaption.SERVER_AS_OF, WatchCaption.NOTE_QUEUED_COUNT -> 1
                WatchCaption.PERMISSION_DENIED, WatchCaption.NOTE_SAVED,
                WatchCaption.REFRESH_FAILED -> 2
            }
        }
        val captionFit = when {
            captionLines >= 5 -> 0.75f
            captionLines >= 3 -> 0.85f
            else -> 1f
        }
        val scale = minOf(maxWidth, maxHeight).value / 192f * captionFit
        ScoreGauge(
            sweep = ringSweepDegrees(state.score),
            settled = state.scoreArcMode == ScoreArcMode.SETTLED_TRACK,
            label = state.scoreLabel,
            labelTextSizePx = with(LocalDensity.current) { (11.5.sp * scale).toPx() },
            modifier = Modifier.fillMaxSize(),
        )
        Column(
            modifier = Modifier.fillMaxWidth(0.84f).align(Alignment.TopCenter)
                .padding(top = maxHeight * 0.049f),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(5.dp * scale),
        ) {
            Text(now.format(clockFormat), color = ClockWhite, fontSize = 12.sp * scale)
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp * scale),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    heartRate.text,
                    color = Color.White,
                    fontSize = 49.sp * scale,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
                Text("♥︎", color = Color.White, fontSize = 16.sp * scale)
            }
            Text("Spikes ${state.spikesText}", color = Color.White, fontSize = 15.sp * scale)

            Column(
                // The captions ride high in the bowl: a two-line caption
                // kept lower would cross the accent segments where they
                // rise toward the gauge ends.
                modifier = Modifier.padding(top = 2.dp * scale),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                for (caption in captions) {
                    when (caption) {
                        WatchCaption.AS_OF -> state.staleClock(now)?.let {
                            Caption(stringResource(R.string.stale_today, it), scale)
                        }
                        WatchCaption.NOT_SYNCED_TODAY ->
                            Caption(stringResource(R.string.wrong_day), scale)
                        WatchCaption.PERMISSION_DENIED ->
                            Caption(stringResource(R.string.heart_rate_permission_denied), scale)
                        WatchCaption.NOTE_SAVED ->
                            Caption(stringResource(R.string.note_queued), scale)
                        WatchCaption.SERVER_AS_OF -> state.asOfLine?.let {
                            Caption(it, scale)
                        }
                        WatchCaption.REFRESH_FAILED -> state.refreshFailedLine?.let {
                            Caption(it, scale)
                        }
                        WatchCaption.NOTE_QUEUED_COUNT -> queuedNotesLine(noteCount)?.let {
                            Caption(it, scale)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ScoreGauge(sweep: Float?, settled: Boolean, label: String, labelTextSizePx: Float, modifier: Modifier) {
    val labelPaint = remember {
        Paint().apply {
            isAntiAlias = true
            typeface = Typeface.DEFAULT
            color = GaugeLabelColor.toArgb()
        }
    }
    Canvas(modifier) {
        val center = Offset(size.width / 2f, size.height / 2f)
        // Soft violet glow behind the numbers, over the navy face.
        val glowCenter = Offset(center.x, size.height * 0.38f)
        val glowRadius = size.minDimension * 0.58f
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(GlowViolet.copy(alpha = 0.55f), GlowViolet.copy(alpha = 0f)),
                center = glowCenter,
                radius = glowRadius,
            ),
            radius = glowRadius,
            center = glowCenter,
        )
        val gaugeCenter = Offset(center.x, size.height * 0.575f)
        val strokeWidth = size.minDimension * 0.052f
        val radius = size.minDimension * 0.38f
        val topLeft = Offset(gaugeCenter.x - radius, gaugeCenter.y - radius)
        val bounds = Size(radius * 2f, radius * 2f)
        val stroke = Stroke(width = strokeWidth, cap = StrokeCap.Round)
        // The ad face's thin inner accent line, in two short segments
        // inside the gauge at its ends, ending well clear of the label.
        val accentRadius = radius - strokeWidth * 1.45f
        val accentTopLeft = Offset(gaugeCenter.x - accentRadius, gaugeCenter.y - accentRadius)
        val accentBounds = Size(accentRadius * 2f, accentRadius * 2f)
        val accent = Stroke(width = size.minDimension * 0.008f, cap = StrokeCap.Round)
        drawArc(
            Violet.copy(alpha = 0.35f), GAUGE_END_DEGREES, ACCENT_SWEEP_DEGREES,
            false, accentTopLeft, accentBounds, style = accent,
        )
        drawArc(
            Violet.copy(alpha = 0.35f), GAUGE_START_DEGREES - ACCENT_SWEEP_DEGREES,
            ACCENT_SWEEP_DEGREES,
            false, accentTopLeft, accentBounds, style = accent,
        )
        // Track, then the gradient fill growing from the left end.
        // A settled-empty day (finalNoData) draws the track solid pale
        // instead of the pending violet — visually closed, no number,
        // no new words (ported from the v2 ScoreArc settled treatment;
        // v2's resting dot is omitted: it never rendered in v2's own
        // geometry).
        val trackColor = if (settled) Color.White.copy(alpha = 0.45f) else Violet.copy(alpha = 0.20f)
        drawArc(
            trackColor, GAUGE_END_DEGREES, SCORE_ARC_DEGREES,
            false, topLeft, bounds, style = stroke,
        )
        if (sweep != null && sweep > 0f) {
            drawArc(
                brush = Brush.sweepGradient(*GAUGE_GRADIENT_STOPS.toTypedArray(), center = gaugeCenter),
                startAngle = GAUGE_START_DEGREES - sweep,
                sweepAngle = sweep,
                useCenter = false,
                topLeft = topLeft,
                size = bounds,
                style = stroke,
            )
        }
        drawGaugeLabel(
            label, gaugeCenter,
            pathRadius = accentRadius + labelTextSizePx * LABEL_BASELINE_LIFT,
            textSizePx = labelTextSizePx,
            paint = labelPaint,
        )
    }
}

// The score label rides the gauge's curve, inside the arc, centered on
// the bottom. The path runs from the left end through the bottom to the
// right end, so the text reads upright along the curve.
private fun DrawScope.drawGaugeLabel(
    text: String,
    center: Offset,
    pathRadius: Float,
    textSizePx: Float,
    paint: Paint,
) {
    paint.textSize = textSizePx
    val rect = RectF(
        center.x - pathRadius, center.y - pathRadius,
        center.x + pathRadius, center.y + pathRadius,
    )
    val path = Path().apply { addArc(rect, GAUGE_START_DEGREES, -SCORE_ARC_DEGREES) }
    val length = PathMeasure(path, false).length
    // Center the label's ink, not its advance box: the trailing
    // dashes carry right side bearing, so centering on the measured
    // advance leaves the glyphs sitting left of the gauge's bottom
    // center. Centering on the text bounds puts the midpoint of the
    // rendered text on the bottom-center angle, with equal arc (and
    // equal accent gaps) on both sides.
    val bounds = Rect()
    paint.getTextBounds(text, 0, text.length, bounds)
    val start = (length / 2f - (bounds.left + bounds.right) / 2f).coerceAtLeast(0f)
    drawContext.canvas.nativeCanvas.drawTextOnPath(text, path, start, 0f, paint)
}

@Composable
private fun Caption(text: String, scale: Float) {
    Text(
        text,
        color = MutedWhite,
        fontSize = 10.sp * scale,
        lineHeight = 12.5.sp * scale,
        textAlign = TextAlign.Center,
    )
}
