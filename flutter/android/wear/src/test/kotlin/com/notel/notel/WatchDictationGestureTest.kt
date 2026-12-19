package com.notel.notel

import androidx.compose.ui.test.click
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.performTouchInput
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WatchDictationGestureTest {
    @get:Rule val compose = createComposeRule()

    @Test fun singleTapOnScoreSurfaceDoesNothingAndDoubleTapStartsDictationOnce() {
        var launches = 0
        compose.setContent {
            TabsWatchView(
                now = ZonedDateTime.parse("2026-12-08T18:00:00Z"),
                state = WatchViewState(PayloadStatus.NO_PAYLOAD),
                heartRate = HeartRateState.from(null, false),
                noteQueued = false,
                onDictate = { launches++ },
            )
        }

        compose.onNodeWithText("TODAY").performTouchInput { click() }
        compose.mainClock.advanceTimeBy(500)
        compose.runOnIdle { assertEquals(0, launches) }
        compose.onNodeWithText("TODAY").performTouchInput { doubleClick() }
        compose.runOnIdle { assertEquals(1, launches) }
    }

    @Test fun quickLogHasAnAccessibleSingleTapEntryPoint() {
        var launches = 0
        compose.setContent {
            TabsWatchView(
                now = ZonedDateTime.parse("2026-12-08T18:00:00Z"),
                state = WatchViewState(PayloadStatus.NO_PAYLOAD),
                heartRate = HeartRateState.from(null, false),
                noteQueued = false,
                onDictate = { launches++ },
            )
        }
        compose.onNodeWithText("Quick Log").assertIsDisplayed().performClick()
        compose.runOnIdle { assertEquals(1, launches) }
    }

    @Test fun offlineReceiptNeverSaysSynced() {
        compose.setContent { WatchLogView(WatchLogStage.SAVED, pending = true, {}, {}) }
        compose.onNodeWithText("Saved on watch").assertIsDisplayed()
        compose.onNodeWithText("Waiting to sync").assertIsDisplayed()
        compose.onNodeWithText("Synced").assertDoesNotExist()
    }

    @Test fun staleCaptionUsesPhoneLocalTime() {
        val now = ZonedDateTime.parse("2026-12-08T23:00:00-05:00")
        val payload = TodayPayload(
            date = now.toLocalDate(),
            generatedAtMs = ZonedDateTime.parse("2026-12-08T14:41:00-07:00")
                .toInstant().toEpochMilli(),
            score = 86,
            spikes = 3,
            scoreComputedAtMs = null,
            generatedUtcOffsetMinutes = -420,
        )
        assertEquals("2:41 PM", WatchViewState.from(payload, now).staleClock(now))
    }
}
