package com.notel.notel

import androidx.compose.foundation.Image
import androidx.compose.foundation.border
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
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import android.text.format.DateFormat
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import android.os.SystemClock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableFloatStateOf
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

internal val Navy = Color(0xFF080E1A)
private val MutedWhite = Color.White.copy(alpha = 0.7f)
private val ClockWhite = Color.White.copy(alpha = 0.85f)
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
    val dictate by rememberUpdatedState(onDictate)
    Box(
        modifier = Modifier.fillMaxSize().background(TabsNight).pointerInput(Unit) {
            // Child buttons consume their own taps. Double-tapping the card or
            // other non-interactive space still opens the same dictation flow.
            detectTapGestures(onDoubleTap = { dictate() })
        },
    ) {
        WatchLavaGlow(animated, Modifier.fillMaxSize())
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                .padding(top = 7.dp, bottom = 18.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(now.format(format), color = ClockWhite, fontSize = 10.sp, lineHeight = 12.sp)
            val pill = RoundedCornerShape(50)
            Row(
                Modifier.padding(top = 2.dp, bottom = 4.dp).background(Color(0xFF24232D), pill)
                    .border(1.dp, Color(0xFF353342), pill)
                    .padding(horizontal = 8.dp, vertical = 1.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Image(painterResource(R.drawable.watch_home_bandit), null, Modifier.size(16.dp))
                Text(stringResource(R.string.watch_home_today), color = Color.White, fontSize = 11.sp,
                    fontWeight = FontWeight.Bold)
            }
            Row(
                Modifier.fillMaxWidth(.79f).widthIn(max = 196.dp)
                    .watchHomeCard().padding(horizontal = 9.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(stringResource(R.string.watch_today_summary), color = Color.White,
                        fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis)
                    Text(stringResource(R.string.watch_daily_score), color = MutedWhite,
                        fontSize = 10.sp, maxLines = 1)
                }
                Box(Modifier.size(34.dp), contentAlignment = Alignment.Center) {
                    Canvas(Modifier.fillMaxSize().padding(2.dp)) {
                        val stroke = Stroke(2.5.dp.toPx(), cap = StrokeCap.Round)
                        val start = Offset(stroke.width / 2f, stroke.width / 2f)
                        val inner = Size(size.width - stroke.width, size.height - stroke.width)
                        val track = if (state.isSettledEmpty) Color(0xFF616268) else Color(0xFF304033)
                        drawArc(track, -90f, 360f, false, start, inner, style = stroke)
                        state.score?.takeIf { it > 0 }?.let {
                            drawArc(Color(0xFF4EC768), -90f, 360f * it.coerceIn(0, 100) / 100f,
                                false, start, inner, style = stroke)
                        }
                    }
                    Text(state.scoreText, color = Color.White, fontSize = 15.sp,
                        fontWeight = FontWeight.Bold)
                }
            }
            Row(
                Modifier.padding(top = 4.dp).fillMaxWidth(.73f).widthIn(max = 185.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                val hrAvailable = heartRate.text != EMPTY_METRIC
                WatchMetricCard(
                    label = stringResource(R.string.watch_live_hr_label),
                    value = if (hrAvailable) stringResource(R.string.watch_sensor_bpm, heartRate.text)
                        else EMPTY_METRIC,
                    accent = Color(0xFF63D57C),
                    modifier = Modifier.weight(1f),
                )
                WatchMetricCard(
                    label = stringResource(R.string.watch_spikes_label),
                    value = state.spikes.takeUnless { state.status == PayloadStatus.WRONG_DAY }
                        ?.toString() ?: EMPTY_METRIC,
                    accent = Color(0xFFAB91FF),
                    modifier = Modifier.weight(1f),
                )
            }
            val quickShape = RoundedCornerShape(50)
            Box(Modifier.padding(top = 2.dp).heightIn(min = 48.dp)
                .widthIn(min = 106.dp).clip(quickShape)
                .clickable(role = Role.Button, onClick = { dictate() }),
                contentAlignment = Alignment.Center) {
                Row(
                    Modifier.background(
                        Brush.verticalGradient(listOf(Color(0xFFA48AFF), Color(0xFF7559E4))),
                        quickShape,
                    ).border(1.dp, Color(0xFFB29BFF), quickShape)
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Canvas(Modifier.size(12.dp)) {
                        val fg = Color(0xFF160E29)
                        val w = size.width; val h = size.height
                        val mic = androidx.compose.ui.geometry.CornerRadius(w * .18f)
                        drawRoundRect(fg, Offset(w * .34f, 0f), Size(w * .32f, h * .59f), mic)
                        drawArc(fg, 0f, 180f, false, Offset(w * .2f, h * .26f),
                            Size(w * .6f, h * .52f), style = Stroke(1.dp.toPx(), cap = StrokeCap.Round))
                        drawLine(fg, Offset(w * .5f, h * .8f), Offset(w * .5f, h * .97f),
                            1.dp.toPx(), StrokeCap.Round)
                    }
                    Text(stringResource(R.string.watch_quick_log), color = Color(0xFF160E29),
                        fontSize = 12.sp, fontWeight = FontWeight.Bold)
                }
            }
            Column(
                Modifier.fillMaxWidth(.75f).widthIn(max = 196.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (heartRate.permissionDenied) Caption(stringResource(R.string.watch_bpm_permission), 1f)
                for (caption in faceCaptions(state, heartRate, noteCount, signedIn)) {
                    val line = when (caption) {
                        WatchCaption.AS_OF -> state.staleClock(now)
                            ?.let { stringResource(R.string.stale_today, it) }
                        WatchCaption.NOT_SYNCED_TODAY -> stringResource(R.string.wrong_day)
                        WatchCaption.PERMISSION_DENIED -> null
                        WatchCaption.NOTE_SAVED -> stringResource(R.string.note_queued)
                        WatchCaption.SERVER_AS_OF -> state.asOfLine
                        WatchCaption.REFRESH_FAILED -> state.refreshFailedLine
                        WatchCaption.NOTE_QUEUED_COUNT -> queuedNotesLine(noteCount)
                    }
                    if (line != null) Caption(line, 1f)
                }
                WatchAction(
                    stringResource(if (refreshInProgress) R.string.watch_refreshing else R.string.watch_refresh),
                    onRefresh, secondary = true, enabled = !refreshInProgress,
                )
            }
        }
    }
}

private fun Modifier.watchHomeCard(): Modifier {
    val shape = RoundedCornerShape(13.dp)
    return background(Brush.verticalGradient(listOf(Color(0xFF24232E), Color(0xFF171720))), shape)
        .border(1.dp, Color(0xFF393645), shape)
}

@Composable
private fun WatchMetricCard(label: String, value: String, accent: Color, modifier: Modifier) {
    Column(modifier.watchHomeCard().padding(horizontal = 7.dp, vertical = 3.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(3.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(3.dp).background(accent, RoundedCornerShape(50)))
            Text(label, color = MutedWhite, fontSize = 9.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
        }
        Text(value, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold, maxLines = 1)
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
        drawRect(Brush.radialGradient(listOf(Color(0x90523097), Color.Transparent),
            center = a, radius = size.minDimension * .57f))
        drawRect(Brush.radialGradient(listOf(Color(0x784B2A87), Color.Transparent),
            center = b, radius = size.minDimension * .50f))
    }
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
