package com.notel.notel

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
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
import android.os.SystemClock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableFloatStateOf
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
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
    onRefresh: () -> Unit = {},
    refreshInProgress: Boolean = false,
    animated: Boolean = false,
) {
    val format = if (DateFormat.is24HourFormat(LocalContext.current)) Clock24Hour else Clock12Hour
    BoxWithConstraints(
        modifier = Modifier.fillMaxSize().background(TabsNight).pointerInput(onDictate) {
            detectTapGestures(onDoubleTap = { onDictate() })
        },
    ) {
        WatchLavaGlow(animated, Modifier.fillMaxSize())
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(horizontal = 18.dp, vertical = 8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(now.format(format), color = ClockWhite, fontSize = 11.sp)
            Text(stringResource(R.string.watch_today), color = TabsLilac, fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold, letterSpacing = 1.5.sp)
            Box(Modifier.size(54.dp), contentAlignment = Alignment.Center) {
                Canvas(Modifier.fillMaxSize().padding(3.dp)) {
                    drawArc(GlowViolet, 141f, 258f, false,
                        style = Stroke(3.dp.toPx(), cap = StrokeCap.Round))
                    state.score?.let {
                        drawArc(Brush.sweepGradient(GAUGE_GRADIENT_STOPS.map { stop -> stop.second }),
                            141f, 258f * it.coerceIn(0, 100) / 100f, false,
                            style = Stroke(3.dp.toPx(), cap = StrokeCap.Round))
                    }
                }
                Text(state.scoreText, color = Color.White, fontSize = 31.sp,
                    fontWeight = FontWeight.Bold)
            }
            Text(stringResource(R.string.watch_daily_score), color = TabsLilac, fontSize = 11.sp)
            Text(
                if (heartRate.text != EMPTY_METRIC) stringResource(R.string.watch_live_bpm, heartRate.text)
                else if (heartRate.permissionDenied) stringResource(R.string.watch_bpm_permission)
                else stringResource(R.string.watch_no_live_bpm),
                color = Color.White, fontSize = 12.sp, textAlign = TextAlign.Center,
            )
            Row(Modifier.padding(top = 4.dp), horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.CenterVertically) {
                WatchAction(stringResource(R.string.watch_quick_log), onDictate)
                val refreshLabel = stringResource(
                    if (refreshInProgress) R.string.watch_refreshing else R.string.watch_refresh,
                )
                Box(Modifier.size(48.dp).clip(RoundedCornerShape(50))
                    .background(Color(0xFF281E43))
                    .clickable(enabled = !refreshInProgress, role = Role.Button, onClick = onRefresh)
                    .semantics { contentDescription = refreshLabel },
                    contentAlignment = Alignment.Center) {
                    Canvas(Modifier.size(18.dp)) {
                        val w = size.width
                        drawArc(TabsLilac, 20f, 290f, false,
                            style = Stroke(1.8.dp.toPx(), cap = StrokeCap.Round))
                        drawLine(TabsLilac, Offset(w * .91f, w * .23f), Offset(w * .86f, w * .02f),
                            strokeWidth = 1.8.dp.toPx(), cap = StrokeCap.Round)
                        drawLine(TabsLilac, Offset(w * .91f, w * .23f), Offset(w * .69f, w * .22f),
                            strokeWidth = 1.8.dp.toPx(), cap = StrokeCap.Round)
                    }
                }
            }
            val captions = faceCaptions(state, heartRate, noteCount, signedIn)
            for (caption in captions) {
                val line = when (caption) {
                    WatchCaption.AS_OF -> state.staleClock(now)?.let { stringResource(R.string.stale_today, it) }
                    WatchCaption.NOT_SYNCED_TODAY -> stringResource(R.string.wrong_day)
                    WatchCaption.PERMISSION_DENIED -> null // Described alongside live heart rate.
                    WatchCaption.NOTE_SAVED -> stringResource(R.string.note_queued)
                    WatchCaption.SERVER_AS_OF -> state.asOfLine
                    WatchCaption.REFRESH_FAILED -> state.refreshFailedLine
                    WatchCaption.NOTE_QUEUED_COUNT -> queuedNotesLine(noteCount)
                }
                if (line != null) Text(line, color = TabsLilac, fontSize = 10.sp,
                    textAlign = TextAlign.Center)
            }
            if (refreshInProgress) Text(stringResource(R.string.watch_refreshing),
                color = TabsLilac, fontSize = 10.sp, textAlign = TextAlign.Center)
            if (state.status != PayloadStatus.WRONG_DAY && state.spikes != null) {
                Text(stringResource(R.string.watch_spikes_today, state.spikesText),
                    color = TabsLilac, fontSize = 10.sp)
            }
        }
    }
}

@Composable
internal fun WatchAction(label: String, action: () -> Unit, modifier: Modifier = Modifier,
    secondary: Boolean = false, enabled: Boolean = true) {
    Box(
        modifier.heightIn(min = 48.dp).widthIn(min = 100.dp, max = 156.dp)
            .clip(RoundedCornerShape(50))
            .background(if (secondary) Color(0xFF241A3C) else Color(0xFFB6A2FF))
            .clickable(enabled = enabled, role = Role.Button, onClick = action)
            .padding(horizontal = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(label, fontSize = 13.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center,
            color = if (secondary) TabsLilac else Color(0xFF18102B))
    }
}

internal val TabsNight = Color(0xFF110D1C)
internal val TabsLilac = Color(0xFFE1D7FA)

@Composable
private fun WatchLavaGlow(animated: Boolean, modifier: Modifier = Modifier) {
    // ~20 Hz is enough for an 18-second drift. Stop emitting any frames
    // in ambient, outside the resumed window or when motion is disabled.
    val phase = remember { mutableFloatStateOf(0f) }
    LaunchedEffect(animated) {
        if (!animated) return@LaunchedEffect
        val start = SystemClock.uptimeMillis()
        val startPhase = phase.floatValue
        val circle = (2 * PI).toFloat()
        while (isActive) {
            val elapsed = (SystemClock.uptimeMillis() - start) % 18_000
            phase.floatValue = (startPhase + circle * elapsed / 18_000f) % circle
            delay(50)
        }
    }
    Canvas(modifier) {
        val p = phase.floatValue
        val a = Offset(size.width * (.34f + .20f * sin(p)),
            size.height * (.31f + .12f * cos(p)))
        val b = Offset(size.width * (.65f + .18f * cos(p)),
            size.height * (.64f + .13f * sin(p)))
        drawRect(Brush.radialGradient(listOf(Color(0xFF523097), Color.Transparent),
            center = a, radius = size.minDimension * .57f))
        drawRect(Brush.radialGradient(listOf(Color(0xB84B2A87), Color.Transparent),
            center = b, radius = size.minDimension * .50f))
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
