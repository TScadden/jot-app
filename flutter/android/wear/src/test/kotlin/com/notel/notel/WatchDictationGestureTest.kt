package com.notel.notel

import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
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

        compose.onNodeWithText("Today Summary").performTouchInput { click() }
        compose.mainClock.advanceTimeBy(500)
        compose.runOnIdle { assertEquals(0, launches) }
        compose.onNodeWithText("Today Summary").performTouchInput { doubleClick() }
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

    @Test fun liveHeartRateUsesTheWristSensorIndependentlyOfSummary() {
        var hr by androidx.compose.runtime.mutableStateOf(HeartRateState.from(null, false))
        compose.setContent {
            TabsWatchView(
                now = ZonedDateTime.parse("2026-12-08T18:00:00Z"),
                state = WatchViewState(PayloadStatus.LIVE, score = 73, spikes = 2),
                heartRate = hr,
                noteQueued = false,
                onDictate = {},
            )
        }
        compose.onNodeWithText("Live HR").assertIsDisplayed()
        compose.onNodeWithText("73").assertIsDisplayed()
        compose.onNodeWithText("68 bpm").assertDoesNotExist()
        compose.runOnIdle { hr = HeartRateState.from(68.0, false) }
        compose.onNodeWithText("68 bpm").assertIsDisplayed()
        compose.runOnIdle { hr = HeartRateState.from(68.0, true) }
        compose.onNodeWithText("68 bpm").assertDoesNotExist()
    }

    @Test
    @Config(qualifiers = "en-rUS-w192dp-h192dp-round-watch-xhdpi")
    fun bothQuickLogEntryPointsAreVisibleAndWorkOnSmallWatch() {
        var launches = 0
        compose.setContent {
            TabsWatchView(
                now = ZonedDateTime.parse("2026-12-08T18:00:00Z"),
                state = WatchViewState(PayloadStatus.LIVE, score = 73, spikes = 2),
                heartRate = HeartRateState.from(64.0, false),
                noteQueued = false,
                onDictate = { launches++ },
            )
        }
        compose.onNodeWithText("Quick Log").assertIsDisplayed().performTouchInput { click() }
        compose.runOnIdle { assertEquals(1, launches) }
        compose.onNodeWithText("Today Summary").performTouchInput { doubleClick() }
        compose.runOnIdle { assertEquals(2, launches) }
    }

    @Test fun oldOrInvalidSensorSamplesAreNeverLive() {
        assertEquals(30_000L, liveHeartRateRemainingMs(15_000L, 15_000L))
        assertEquals(1L, liveHeartRateRemainingMs(15_000L, 44_999L))
        assertEquals(0L, liveHeartRateRemainingMs(15_000L, 45_000L))
        assertEquals(0L, liveHeartRateRemainingMs(15_001L, 15_000L))
        assertEquals(0L, liveHeartRateRemainingMs(0L, 5_000L))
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
