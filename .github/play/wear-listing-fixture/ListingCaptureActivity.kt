package com.notel.notel

import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import java.time.ZonedDateTime

// Runner-only fixture. Never shipped, no account, network, or live health data.
class ListingCaptureActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val scene = intent.getStringExtra("scene") ?: "today"
        val now = ZonedDateTime.parse("2026-12-01T10:08:00-06:00[America/Chicago]")
        setContent {
            if (scene == "saved") {
                WatchLogView(WatchLogStage.SAVED, false, {}, {})
            } else {
                TabsWatchView(
                    now = now,
                    state = WatchViewState(PayloadStatus.LIVE, score = 82, spikes = 5,
                        dayState = DayState.FINAL_DATA, asOfLine = "Data as of 10:06 AM"),
                    heartRate = HeartRateState.from(73.0, false),
                    noteQueued = false, onDictate = {}, signedIn = true, animated = false,
                )
            }
        }
    }
}
