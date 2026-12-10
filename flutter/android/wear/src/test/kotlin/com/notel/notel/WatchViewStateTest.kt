package com.notel.notel

import java.time.Instant
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WatchViewStateTest {
    private val now = ZonedDateTime.parse("2026-12-07T19:12:00-07:00[America/Denver]")
    private val payload = TodayPayload(
        date = now.toLocalDate(),
        generatedAtMs = now.minusHours(1).toInstant().toEpochMilli(),
        score = 86,
        spikes = 3,
        scoreComputedAtMs = null,
    )

    @Test
    fun `W1 live shows today's phone values`() {
        val state = WatchViewState.from(payload, now)

        assertEquals(PayloadStatus.LIVE, state.status)
        assertEquals("86", state.scoreText)
        assertEquals("3", state.spikesText)
        assertNull(state.staleSince)
    }

    @Test
    fun `W1 stale begins strictly after three hours and keeps phone values`() {
        val generatedAt = Instant.ofEpochMilli(payload.generatedAtMs)
        val boundary = generatedAt.atZone(now.zone).plusHours(3)

        assertEquals(PayloadStatus.LIVE, WatchViewState.from(payload, boundary.minusNanos(1_000_000)).status)
        assertEquals(PayloadStatus.LIVE, WatchViewState.from(payload, boundary).status)

        val stale = WatchViewState.from(payload, boundary.plusNanos(1_000_000))
        assertEquals(PayloadStatus.STALE_TODAY, stale.status)
        assertEquals(generatedAt, stale.staleSince)
        assertEquals("86", stale.scoreText)
        assertEquals("3", stale.spikesText)
    }

    @Test
    fun `W1 wrong day suppresses even a payload less than three hours old across midnight`() {
        val yesterdayEvening = now.withHour(23).withMinute(30)
        val afterMidnight = yesterdayEvening.plusHours(1)
        val previousDay = payload.copy(generatedAtMs = yesterdayEvening.toInstant().toEpochMilli())

        val state = WatchViewState.from(previousDay, afterMidnight)

        assertEquals(PayloadStatus.WRONG_DAY, state.status)
        assertEquals("––", state.scoreText)
        assertEquals("––", state.spikesText)
        assertNull(state.staleSince)
        assertEquals("72", HeartRateState.from(72.0, permissionDenied = false).text)
    }

    @Test
    fun `W1 payload date governs even when generation time falls on the previous local date`() {
        val yesterdayEvening = now.withHour(23).withMinute(30)
        val afterMidnight = yesterdayEvening.plusHours(1)
        val todaysDate = payload.copy(
            date = afterMidnight.toLocalDate(),
            generatedAtMs = yesterdayEvening.toInstant().toEpochMilli(),
        )

        assertEquals(PayloadStatus.LIVE, WatchViewState.from(todaysDate, afterMidnight).status)
    }

    @Test
    fun `W1 no payload shows both placeholders with no timestamp`() {
        val state = WatchViewState.from(null, now)

        assertEquals(PayloadStatus.NO_PAYLOAD, state.status)
        assertEquals("––", state.scoreText)
        assertEquals("––", state.spikesText)
        assertNull(state.staleSince)
    }

    @Test
    fun `W1 absent DataMap fields stay pending and explicit zeroes remain present`() {
        val required = mapOf("v" to 1, "date" to "2026-12-07", "generatedAtMs" to payload.generatedAtMs)
        val pending = TodayPayload.parse(required)
        val zeroFields = mapOf<String, Any>("score" to 0, "spikes" to 0, "scoreComputedAtMs" to 0L)
        val zeroes = TodayPayload.parse(required + zeroFields)

        assertNotNull(pending)
        assertEquals("––", WatchViewState.from(pending, now).scoreText)
        assertEquals("––", WatchViewState.from(pending, now).spikesText)
        assertNull(pending?.scoreComputedAtMs)
        assertEquals("0", WatchViewState.from(zeroes, now).scoreText)
        assertEquals("0", WatchViewState.from(zeroes, now).spikesText)
        assertEquals(0L, zeroes?.scoreComputedAtMs)
        assertNull(TodayPayload.parse(required - "generatedAtMs"))
        assertNull(TodayPayload.parse(required + ("v" to 2)))
    }

    @Test
    fun `W2 score arc shows the proportional sweep and clamps out of range scores`() {
        assertEquals(0f, ringSweepDegrees(0)!!, 0.001f)
        assertEquals(SCORE_ARC_DEGREES, ringSweepDegrees(100)!!, 0.001f)
        assertEquals(SCORE_ARC_DEGREES * 0.86f, ringSweepDegrees(86)!!, 0.001f)
        assertEquals(0f, ringSweepDegrees(-1)!!, 0.001f)
        assertEquals(SCORE_ARC_DEGREES, ringSweepDegrees(101)!!, 0.001f)
        assertNull(ringSweepDegrees(null))
    }

    @Test
    fun `W3 heart rate starts empty and then shows the reading`() {
        assertEquals("––", HeartRateState.from(null, permissionDenied = false).text)
        val state = HeartRateState.from(72.0, permissionDenied = false)
        assertEquals("72", state.text)
        assertFalse(state.permissionDenied)
    }

    @Test
    fun `W3 denied permission suppresses readings and marks the denied state`() {
        val state = HeartRateState.from(72.0, permissionDenied = true)

        assertEquals("––", state.text)
        assertTrue(state.permissionDenied)
    }

    @Test
    fun `W3 zero bpm is a failed reading and displays the placeholder`() {
        assertEquals("––", HeartRateState.from(0.0, permissionDenied = false).text)
    }

    @Test
    fun `W4 score label carries the value or the placeholder`() {
        assertEquals("Daily Score 86", WatchViewState.from(payload, now).scoreLabel)
        assertEquals("Daily Score ––", WatchViewState.from(null, now).scoreLabel)
        assertEquals("Daily Score ––", WatchViewState(PayloadStatus.WRONG_DAY).scoreLabel)
        assertEquals("Daily Score 0", WatchViewState(PayloadStatus.LIVE, score = 0).scoreLabel)
    }

    @Test
    fun `W5 unpaired face carries no captions`() {
        val heartRate = HeartRateState.from(72.0, permissionDenied = false)

        assertEquals(
            emptyList<WatchCaption>(),
            faceCaptions(WatchViewState.from(null, now), heartRate, noteQueued = false),
        )
    }

    @Test
    fun `W5 paired faces keep their data captions`() {
        val heartRate = HeartRateState.from(72.0, permissionDenied = false)

        // Live: no data caption.
        assertEquals(
            emptyList<WatchCaption>(),
            faceCaptions(WatchViewState.from(payload, now), heartRate, noteQueued = false),
        )
        // Stale today: the "As of" caption stays.
        val generatedAt = Instant.ofEpochMilli(payload.generatedAtMs)
        val stale = WatchViewState.from(
            payload,
            generatedAt.atZone(now.zone).plusHours(3).plusNanos(1_000_000),
        )
        assertEquals(
            listOf(WatchCaption.AS_OF),
            faceCaptions(stale, heartRate, noteQueued = false),
        )
        // Wrong day: the "Not synced today" caption stays.
        val yesterdayEvening = now.withHour(23).withMinute(30)
        val wrongDay = WatchViewState.from(
            payload.copy(generatedAtMs = yesterdayEvening.toInstant().toEpochMilli()),
            yesterdayEvening.plusHours(1),
        )
        assertEquals(
            listOf(WatchCaption.NOT_SYNCED_TODAY),
            faceCaptions(wrongDay, heartRate, noteQueued = false),
        )
    }

    @Test
    fun `W5 transient captions ride along in paired and unpaired states alike`() {
        val denied = HeartRateState.from(72.0, permissionDenied = true)
        val granted = HeartRateState.from(72.0, permissionDenied = false)
        val unpaired = WatchViewState.from(null, now)
        val live = WatchViewState.from(payload, now)

        assertEquals(
            listOf(WatchCaption.PERMISSION_DENIED),
            faceCaptions(unpaired, denied, noteQueued = false),
        )
        assertEquals(
            listOf(WatchCaption.PERMISSION_DENIED),
            faceCaptions(live, denied, noteQueued = false),
        )
        assertEquals(
            listOf(WatchCaption.NOTE_SAVED),
            faceCaptions(unpaired, granted, noteQueued = true),
        )
        assertEquals(
            listOf(WatchCaption.NOTE_SAVED),
            faceCaptions(live, granted, noteQueued = true),
        )
        // Display order: data caption, then permission, then note.
        assertEquals(
            listOf(WatchCaption.PERMISSION_DENIED, WatchCaption.NOTE_SAVED),
            faceCaptions(unpaired, denied, noteQueued = true),
        )
    }

    @Test
    fun `W4 gauge gradient runs deep at the right end through mid to light at the left end`() {
        val stops = GAUGE_GRADIENT_STOPS

        assertEquals(stops.sortedBy { it.first }, stops)
        assertEquals(GaugeGradientDeep, stops.first { it.first == 30f / 360f }.second)
        assertEquals(GaugeGradientMid, stops.first { it.first == 90f / 360f }.second)
        assertEquals(GaugeGradientLight, stops.first { it.first == 150f / 360f }.second)
    }
}
