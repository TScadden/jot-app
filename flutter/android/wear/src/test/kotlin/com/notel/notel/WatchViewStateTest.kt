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
        // Schema v2 is accepted from the v2 package on; unknown versions are not.
        assertNull(TodayPayload.parse(required + ("v" to 3)))
    }

    // ---- Schema v2: dayState (founder data rule, Dec 9, 2026) ----
    // pending = inputs still arriving / not yet pulled (WAITING);
    // finalData = pull complete, score stands; finalNoData = pull
    // complete, day genuinely empty (SETTLED empty, never waiting).

    private fun v2Fields(
        dayState: String?,
        score: Int? = 86,
        spikes: Int? = 3,
        date: String = "2026-12-07",
        generatedAtMs: Long = payload.generatedAtMs,
    ): Map<String, Any?> = buildMap {
        put("v", 2)
        put("date", date)
        put("generatedAtMs", generatedAtMs)
        if (score != null) put("score", score)
        if (spikes != null) put("spikes", spikes)
        if (dayState != null) put("dayState", dayState)
    }

    @Test
    fun `V2 finalData carries the day state and shows the score`() {
        val parsed = TodayPayload.parse(v2Fields("finalData"))

        assertNotNull(parsed)
        assertEquals(DayState.FINAL_DATA, parsed?.dayState)
        val state = WatchViewState.from(parsed, now)
        assertEquals(PayloadStatus.LIVE, state.status)
        assertEquals(DayState.FINAL_DATA, state.dayState)
        assertEquals("86", state.scoreText)
        assertEquals("3", state.spikesText)
        assertFalse(state.isSettledEmpty)
        assertEquals(ScoreArcMode.SWEEP, state.scoreArcMode)
    }

    @Test
    fun `V2 pending hides even a carried score and keeps the waiting treatment`() {
        // The founder rule is no score before the pull: a pending payload
        // must render waiting even if a score value rides along.
        val parsed = TodayPayload.parse(v2Fields("pending"))

        assertEquals(DayState.PENDING, parsed?.dayState)
        val state = WatchViewState.from(parsed, now)
        assertEquals("––", state.scoreText)
        assertNull(state.score)
        // Spikes are the phone's count and still render as sent.
        assertEquals("3", state.spikesText)
        assertFalse(state.isSettledEmpty)
        assertEquals(ScoreArcMode.FAINT_TRACK, state.scoreArcMode)
        assertNull(ringSweepDegrees(state.score))
    }

    @Test
    fun `V2 finalNoData is settled empty and never presents a number`() {
        val parsed = TodayPayload.parse(v2Fields("finalNoData", score = null, spikes = 0))

        assertEquals(DayState.FINAL_NO_DATA, parsed?.dayState)
        val state = WatchViewState.from(parsed, now)
        assertEquals("––", state.scoreText)
        assertTrue(state.isSettledEmpty)
        assertEquals(ScoreArcMode.SETTLED_TRACK, state.scoreArcMode)
        assertNull(ringSweepDegrees(state.score))
    }

    @Test
    fun `V2 finalNoData suppresses a stray carried score`() {
        val parsed = TodayPayload.parse(v2Fields("finalNoData", score = 86))

        val state = WatchViewState.from(parsed, now)
        assertEquals("––", state.scoreText)
        assertNull(state.score)
        assertTrue(state.isSettledEmpty)
    }

    @Test
    fun `V2 settled empty is visually distinct from pending while both show the placeholder`() {
        val pending = WatchViewState.from(TodayPayload.parse(v2Fields("pending", score = null)), now)
        val settled = WatchViewState.from(
            TodayPayload.parse(v2Fields("finalNoData", score = null)), now,
        )

        assertEquals("––", pending.scoreText)
        assertEquals("––", settled.scoreText)
        assertFalse(pending.isSettledEmpty)
        assertTrue(settled.isSettledEmpty)
        assertEquals(ScoreArcMode.FAINT_TRACK, pending.scoreArcMode)
        assertEquals(ScoreArcMode.SETTLED_TRACK, settled.scoreArcMode)
    }

    @Test
    fun `V1 fallback maps score presence to finalData and absence to pending`() {
        val withScore = TodayPayload.parse(
            mapOf(
                "v" to 1, "date" to "2026-12-07",
                "generatedAtMs" to payload.generatedAtMs, "score" to 86, "spikes" to 3,
            ),
        )
        val withoutScore = TodayPayload.parse(
            mapOf("v" to 1, "date" to "2026-12-07", "generatedAtMs" to payload.generatedAtMs),
        )

        assertEquals(DayState.FINAL_DATA, withScore?.dayState)
        assertEquals("86", WatchViewState.from(withScore, now).scoreText)
        assertEquals(DayState.PENDING, withoutScore?.dayState)
        assertEquals("––", WatchViewState.from(withoutScore, now).scoreText)
        assertFalse(WatchViewState.from(withoutScore, now).isSettledEmpty)
    }

    @Test
    fun `V2 missing or unknown dayState falls back by score presence`() {
        val missingWithScore = TodayPayload.parse(v2Fields(null))
        val missingNoScore = TodayPayload.parse(v2Fields(null, score = null))
        val unknownWithScore = TodayPayload.parse(v2Fields("bogus"))
        val unknownNoScore = TodayPayload.parse(v2Fields("bogus", score = null))

        assertEquals(DayState.FINAL_DATA, missingWithScore?.dayState)
        assertEquals(DayState.PENDING, missingNoScore?.dayState)
        assertEquals(DayState.FINAL_DATA, unknownWithScore?.dayState)
        assertEquals(DayState.PENDING, unknownNoScore?.dayState)
    }

    @Test
    fun `V2 wrong day blanks score and spikes for every day state`() {
        for (dayState in listOf("pending", "finalData", "finalNoData")) {
            val parsed = TodayPayload.parse(v2Fields(dayState, date = "2026-12-06"))
            val state = WatchViewState.from(parsed, now)

            assertEquals(dayState, PayloadStatus.WRONG_DAY, state.status)
            assertEquals(dayState, "––", state.scoreText)
            assertEquals(dayState, "––", state.spikesText)
            assertFalse(dayState, state.isSettledEmpty)
            assertEquals(dayState, ScoreArcMode.FAINT_TRACK, state.scoreArcMode)
        }
    }

    @Test
    fun `V2 stale finalData keeps the score and stale finalNoData stays settled`() {
        val staleAt = now.minusHours(4).toInstant().toEpochMilli()

        val dataState = WatchViewState.from(
            TodayPayload.parse(v2Fields("finalData", generatedAtMs = staleAt)), now,
        )
        assertEquals(PayloadStatus.STALE_TODAY, dataState.status)
        assertEquals("86", dataState.scoreText)
        assertFalse(dataState.isSettledEmpty)

        val emptyState = WatchViewState.from(
            TodayPayload.parse(v2Fields("finalNoData", score = null, generatedAtMs = staleAt)), now,
        )
        assertEquals(PayloadStatus.STALE_TODAY, emptyState.status)
        assertEquals("––", emptyState.scoreText)
        assertTrue(emptyState.isSettledEmpty)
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

    @Test
    fun `W6 granted permission goes live`() {
        assertEquals(
            HeartRatePermissionAction.LIVE,
            heartRatePermissionAction(granted = true, requestedBefore = true, shouldShowRationale = false),
        )
    }

    @Test
    fun `W6 never requested prompts with the system dialog`() {
        assertEquals(
            HeartRatePermissionAction.REQUEST_PROMPT,
            heartRatePermissionAction(granted = false, requestedBefore = false, shouldShowRationale = false),
        )
    }

    @Test
    fun `W6 requested before with rationale prompts again`() {
        assertEquals(
            HeartRatePermissionAction.REQUEST_PROMPT,
            heartRatePermissionAction(granted = false, requestedBefore = true, shouldShowRationale = true),
        )
    }

    @Test
    fun `W6 requested before without rationale shows the settings caption`() {
        assertEquals(
            HeartRatePermissionAction.SHOW_SETTINGS_CAPTION,
            heartRatePermissionAction(granted = false, requestedBefore = true, shouldShowRationale = false),
        )
    }

    @Test
    fun `W9 no request in flight never expires`() {
        assertFalse(
            permissionRequestExpired(
                inFlight = false, launchedAtMs = 1_000L,
                nowMs = 1_000L + PERMISSION_REQUEST_TIMEOUT_MS + 1L,
            ),
        )
    }

    @Test
    fun `W9 request inside the timeout has not expired`() {
        assertFalse(
            permissionRequestExpired(
                inFlight = true, launchedAtMs = 1_000L,
                nowMs = 1_000L + PERMISSION_REQUEST_TIMEOUT_MS - 1L,
            ),
        )
    }

    @Test
    fun `W9 request at the timeout has expired`() {
        assertTrue(
            permissionRequestExpired(
                inFlight = true, launchedAtMs = 1_000L,
                nowMs = 1_000L + PERMISSION_REQUEST_TIMEOUT_MS,
            ),
        )
    }

    @Test
    fun `W9 request past the timeout has expired`() {
        assertTrue(
            permissionRequestExpired(
                inFlight = true, launchedAtMs = 1_000L,
                nowMs = 1_000L + PERMISSION_REQUEST_TIMEOUT_MS + 60_000L,
            ),
        )
    }

    @Test
    fun `W10 granted goes live whatever the history`() {
        assertEquals(
            HeartRatePermissionAction.LIVE,
            heartRateResumeAction(granted = true, requestedBefore = false, shouldShowRationale = false),
        )
        assertEquals(
            HeartRatePermissionAction.LIVE,
            heartRateResumeAction(granted = true, requestedBefore = true, shouldShowRationale = false),
        )
    }

    @Test
    fun `W10 never requested prompts`() {
        assertEquals(
            HeartRatePermissionAction.REQUEST_PROMPT,
            heartRateResumeAction(granted = false, requestedBefore = false, shouldShowRationale = false),
        )
    }

    @Test
    fun `W10 requested with rationale prompts`() {
        assertEquals(
            HeartRatePermissionAction.REQUEST_PROMPT,
            heartRateResumeAction(granted = false, requestedBefore = true, shouldShowRationale = true),
        )
    }

    @Test
    fun `W10 requested without rationale still prompts at resume`() {
        // That state is produced both by a terminal denial and by a dismissal or silent
        // resolution with no user decision, and the two cannot be told apart from inside
        // the app (API 34 measurement: lifecycle and result timing overlap). The prompt
        // is re-offered; the caption is a per-open outcome, never a suppression.
        assertEquals(
            HeartRatePermissionAction.REQUEST_PROMPT,
            heartRateResumeAction(granted = false, requestedBefore = true, shouldShowRationale = false),
        )
    }

    @Test
    fun `W10 unrequested with rationale prompts`() {
        assertEquals(
            HeartRatePermissionAction.REQUEST_PROMPT,
            heartRateResumeAction(granted = false, requestedBefore = false, shouldShowRationale = true),
        )
    }

    @Test
    fun `W11 no launches are settled`() {
        assertTrue(permissionRequestsSettled(launches = 0, results = 0))
    }

    @Test
    fun `W11 an outstanding launch is not settled`() {
        assertFalse(permissionRequestsSettled(launches = 1, results = 0))
        assertFalse(permissionRequestsSettled(launches = 2, results = 1))
    }

    @Test
    fun `W11 balanced or over-delivered books are settled`() {
        assertTrue(permissionRequestsSettled(launches = 1, results = 1))
        assertTrue(permissionRequestsSettled(launches = 2, results = 2))
        assertTrue(permissionRequestsSettled(launches = 1, results = 2))
    }

    @Test
    fun `W12 a balancing delivery settles immediately`() {
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = true, launches = 1, results = 1, resultPending = true,
                deliveredAtMs = 0L, launchedAtMs = 500L, attemptStoppedAtMs = 0L,
            ),
        )
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = true, launches = 2, results = 2, resultPending = true,
                deliveredAtMs = 0L, launchedAtMs = 500L, attemptStoppedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `W12 a delivery against a newer outstanding attempt defers`() {
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = true, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 0L, launchedAtMs = 500L, attemptStoppedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `W12 a pending result settles at resume whatever the deficit`() {
        // An outcome delivered after the current attempt stopped retires the deficit.
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 2_000L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 3, results = 1, resultPending = true,
                deliveredAtMs = 2_000L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
    }

    @Test
    fun `W12 nothing pending never settles`() {
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 1, results = 0, resultPending = false,
                deliveredAtMs = 2_000L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = true, launches = 1, results = 1, resultPending = false,
                deliveredAtMs = 2_000L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
    }

    @Test
    fun `W13 a result delivered before the attempt stopped is not attributable`() {
        // Sequence B: the predecessor's late result lands during the transition to
        // the current dialog, before this activity stops for it. It must not settle
        // the current attempt at resume.
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 900L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
    }

    @Test
    fun `W13 a result delivered after the attempt stopped is attributable`() {
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 1_500L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
    }

    @Test
    fun `W13 a result delivered at the stop is attributable`() {
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 1_000L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
    }

    @Test
    fun `W13 a missing delivery stamp never attributes`() {
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 0L, launchedAtMs = 500L, attemptStoppedAtMs = 1_000L,
            ),
        )
    }

    @Test
    fun `W14 a no-dialog terminal result settles at resume`() {
        // The OS answers a terminal (USER_FIXED) request without a dialog, so the
        // activity never stops for the attempt: the genuine result arrives after
        // the launch with the stop watermark still zero.
        assertTrue(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 2_000L, launchedAtMs = 1_500L, attemptStoppedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `W14 a result delivered before the current launch never settles`() {
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 1_200L, launchedAtMs = 1_500L, attemptStoppedAtMs = 0L,
            ),
        )
    }

    @Test
    fun `W14 a pre-stop delivery stays rejected after the current launch`() {
        assertFalse(
            permissionResultSettles(
                triggerIsDelivery = false, launches = 2, results = 1, resultPending = true,
                deliveredAtMs = 1_800L, launchedAtMs = 1_500L, attemptStoppedAtMs = 2_000L,
            ),
        )
    }

    @Test
    fun `W7 API 30 selects body sensors`() {
        assertEquals("android.permission.BODY_SENSORS", heartRatePermissionForSdk(30))
    }

    @Test
    fun `W7 API 34 selects body sensors`() {
        assertEquals("android.permission.BODY_SENSORS", heartRatePermissionForSdk(34))
    }

    @Test
    fun `W7 API 35 selects body sensors`() {
        assertEquals("android.permission.BODY_SENSORS", heartRatePermissionForSdk(35))
    }

    @Test
    fun `W7 API 36 selects read heart rate`() {
        assertEquals("android.permission.health.READ_HEART_RATE", heartRatePermissionForSdk(36))
    }

    @Test
    fun `W7 API 37 selects read heart rate`() {
        assertEquals("android.permission.health.READ_HEART_RATE", heartRatePermissionForSdk(37))
    }

    @Test
    fun `W7 requested flag is tracked per permission`() {
        // The shipped build wrote the legacy flag while (silently) requesting BODY_SENSORS on
        // API 36 watches where that dialog can never grant heart rate. That attempt must not
        // count as having requested READ_HEART_RATE, or the fixed build would open on the
        // Settings caption and never present the new permission's dialog.
        assertEquals(
            "requested_body_sensors",
            heartRateRequestedKey("android.permission.BODY_SENSORS"),
        )
        assertEquals(
            "requested_read_heart_rate",
            heartRateRequestedKey("android.permission.health.READ_HEART_RATE"),
        )
    }
}
