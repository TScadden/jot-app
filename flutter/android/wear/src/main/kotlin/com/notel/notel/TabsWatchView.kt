package com.notel.notel

import android.text.format.DateFormat
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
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
import java.util.Locale
import kotlin.math.sqrt

private val Navy = Color(0xFF080E1A)
private val Violet = Color(0xFF7C6EFF)
private val MutedWhite = Color.White.copy(alpha = 0.7f)
private val Clock12Hour = DateTimeFormatter.ofPattern("h:mm")
private val Clock24Hour = DateTimeFormatter.ofPattern("HH:mm")
private val CaptionTime = DateTimeFormatter.ofPattern("h:mm a", Locale.US)

@Composable
internal fun TabsWatchView(now: ZonedDateTime, state: WatchViewState, heartRate: HeartRateState) {
    val clockFormat = if (DateFormat.is24HourFormat(LocalContext.current)) Clock24Hour else Clock12Hour
    BoxWithConstraints(
        modifier = Modifier.fillMaxSize().background(Navy),
        contentAlignment = Alignment.Center,
    ) {
        val scale = minOf(maxWidth, maxHeight).value / 192f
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
                modifier = Modifier.fillMaxWidth().height(30.dp * scale),
                strokeWidth = 3.dp * scale,
            )
            Text("Daily Score ${state.scoreText}", color = Color.White, fontSize = 13.sp * scale)

            Column(
                modifier = Modifier.height(25.dp * scale),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                val dataCaption = when (state.status) {
                    // PROPOSED — awaiting crew Juno ruling
                    PayloadStatus.STALE_TODAY -> state.staleSince?.let {
                        "as of ${CaptionTime.format(it.atZone(now.zone))}"
                    }
                    // PROPOSED — awaiting crew Juno ruling
                    PayloadStatus.NO_PAYLOAD -> "Open Tabs on your phone"
                    else -> null
                }
                if (dataCaption != null) Caption(dataCaption, scale)
                if (heartRate.permissionDenied) {
                    // PROPOSED — awaiting crew Juno ruling
                    Caption("Heart rate access denied", scale)
                }
            }
        }
    }
}

@Composable
private fun ScoreArc(sweep: Float?, modifier: Modifier, strokeWidth: Dp) {
    Canvas(modifier) {
        val stroke = Stroke(width = strokeWidth.toPx(), cap = StrokeCap.Round)
        // A 120-degree arc occupies half the radius vertically and sqrt(3) radii across.
        val radius = minOf(2 * (size.height - stroke.width), (size.width - stroke.width) / sqrt(3f))
        val topLeft = Offset((size.width / 2) - radius, size.height - (stroke.width / 2) - (2 * radius))
        val bounds = Size(2 * radius, 2 * radius)
        drawArc(Violet.copy(alpha = 0.22f), 30f, SCORE_ARC_DEGREES, false, topLeft, bounds, style = stroke)
        if (sweep != null && sweep > 0f) {
            drawArc(Violet, 150f - sweep, sweep, false, topLeft, bounds, style = stroke)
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
