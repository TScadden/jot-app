package com.notel.notel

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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.wear.compose.material.Text
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import kotlin.math.sqrt

private val Navy = Color(0xFF080E1A)
private val Violet = Color(0xFF7C6EFF)
private val MutedWhite = Color.White.copy(alpha = 0.7f)
private val Clock12Hour = DateTimeFormatter.ofPattern("h:mm")
private val Clock24Hour = DateTimeFormatter.ofPattern("HH:mm")

@Composable
internal fun TabsWatchView(
    now: ZonedDateTime,
    state: WatchViewState,
    heartRate: HeartRateState,
    noteQueued: Boolean,
    onDictate: () -> Unit,
) {
    val clockFormat = if (DateFormat.is24HourFormat(LocalContext.current)) Clock24Hour else Clock12Hour
    BoxWithConstraints(
        modifier = Modifier.fillMaxSize().background(Navy).pointerInput(onDictate) {
            detectTapGestures(onDoubleTap = { onDictate() })
        },
        contentAlignment = Alignment.Center,
    ) {
        // Reserve two lines for each long caption. Keep the whole stack within
        // the round display when the usual caption area needs extra lines.
        val captionLines = (if (state.status == PayloadStatus.LIVE) 0 else 1) +
            (if (heartRate.permissionDenied) 2 else 0) + (if (noteQueued) 2 else 0)
        val captionFit = when {
            captionLines >= 5 -> 0.75f
            captionLines >= 3 -> 0.85f
            else -> 1f
        }
        val scale = minOf(maxWidth, maxHeight).value / 192f * captionFit
        Column(
            modifier = Modifier.fillMaxWidth(0.78f),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(2.dp * scale),
        ) {
            Text(now.format(clockFormat), color = MutedWhite, fontSize = 12.sp * scale)
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp * scale),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    heartRate.text,
                    color = Color.White,
                    fontSize = 44.sp * scale,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                )
                Text("♥︎", color = Violet, fontSize = 18.sp * scale)
            }
            Text("Spikes ${state.spikesText}", color = Color.White, fontSize = 15.sp * scale)
            ScoreArc(
                sweep = ringSweepDegrees(state.score),
                settled = state.scoreArcMode == ScoreArcMode.SETTLED_TRACK,
                modifier = Modifier.fillMaxWidth().height(30.dp * scale),
                strokeWidth = 3.dp * scale,
            )
            Text("Daily Score ${state.scoreText}", color = Color.White, fontSize = 13.sp * scale)

            Column(
                modifier = Modifier.heightIn(min = 25.dp * scale),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                val dataCaption = when (state.status) {
                    PayloadStatus.STALE_TODAY -> state.staleClock(now)?.let {
                        stringResource(R.string.stale_today, it)
                    }
                    PayloadStatus.WRONG_DAY -> stringResource(R.string.wrong_day)
                    PayloadStatus.NO_PAYLOAD -> stringResource(R.string.no_payload)
                    PayloadStatus.LIVE -> null
                }
                if (dataCaption != null) Caption(dataCaption, scale)
                if (heartRate.permissionDenied) {
                    Caption(stringResource(R.string.heart_rate_permission_denied), scale)
                }
                if (noteQueued) Caption(stringResource(R.string.note_queued), scale)
            }
        }
    }
}

@Composable
private fun ScoreArc(sweep: Float?, settled: Boolean, modifier: Modifier, strokeWidth: Dp) {
    Canvas(modifier) {
        val stroke = Stroke(width = strokeWidth.toPx(), cap = StrokeCap.Round)
        // A 120-degree arc occupies half the radius vertically and sqrt(3) radii across.
        val radius = minOf(2 * (size.height - stroke.width), (size.width - stroke.width) / sqrt(3f))
        val topLeft = Offset((size.width / 2) - radius, size.height - (stroke.width / 2) - (2 * radius))
        val bounds = Size(2 * radius, 2 * radius)
        // Pending waits on the faint violet track. A settled-empty day
        // (finalNoData) renders a solid pale track with a resting dot at
        // the arc's top — visually closed, no number, no new words.
        val trackColor = if (settled) Color.White.copy(alpha = 0.45f) else Violet.copy(alpha = 0.22f)
        drawArc(trackColor, 30f, SCORE_ARC_DEGREES, false, topLeft, bounds, style = stroke)
        if (sweep != null && sweep > 0f) {
            drawArc(Violet, 150f - sweep, sweep, false, topLeft, bounds, style = stroke)
        }
        if (settled) {
            drawCircle(
                Color.White.copy(alpha = 0.45f),
                radius = stroke.width,
                center = Offset(size.width / 2, topLeft.y),
            )
        }
    }
}

@Composable
private fun Caption(text: String, scale: Float) {
    Text(
        text,
        color = MutedWhite,
        fontSize = 10.sp * scale,
        lineHeight = 12.sp * scale,
        textAlign = TextAlign.Center,
    )
}
