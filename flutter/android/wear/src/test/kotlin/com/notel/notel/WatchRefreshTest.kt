package com.notel.notel

import java.time.LocalDate
import java.time.ZoneId
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Watch-initiated refresh ("the watch asks the phone", DESIGN.md §2,
 * Dec 11, 2026): the ask payload the watch sends on
 * /tabs/refresh-today, the ack it parses from /tabs/refresh-ack, and
 * the ack receipt's summary refresh. Fail-first: written and run RED
 * before the implementation existed. The WatchSummaryParseTest
 * harness (Robolectric for org.json) with WatchSignedInTest-style
 * memory fakes.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WatchRefreshTest {

    private val today: LocalDate = LocalDate.parse("2026-12-11")

    // ---------- fakes ----------

    private class MemoryTokenStore(private var token: String? = "token") : WatchTokenStore {
        override fun read(): String? = token
        override fun write(token: String) { this.token = token }
        override fun clear() { token = null }
    }

    private class MemorySummaryStore(initial: WatchSummaryState) : WatchSummaryStore {
        var state = initial
        override fun state(): WatchSummaryState = state
        override fun saveSuccess(summary: WatchSummary, fetchedAtMs: Long, regression: Boolean) {
            state = WatchSummaryState(summary, fetchedAtMs, lastFetchFailed = false, spikesRegression = regression)
        }
        override fun saveFailure() { state = state.copy(lastFetchFailed = true) }
    }

    private class FakeWatchApi(var summaryResult: ApiResult<WatchSummary>) : WatchServerApi {
        var summaryCalls = 0
        override fun startPairing(deviceModel: String): ApiResult<PairingStart> = ApiResult.Failed
        override fun pollPairing(code: String, pollSecret: String): ApiResult<PairingPoll> = ApiResult.Failed
        override fun fetchSummary(token: String, date: LocalDate): ApiResult<WatchSummary> {
            summaryCalls++
            return summaryResult
        }
        override fun postNotes(token: String, notes: List<WatchNote>): ApiResult<List<String>> = ApiResult.Failed
    }

    private fun summary(spikes: Int?, asOf: Long) = WatchSummary(
        date = today, spikes = spikes, scoreValue = 80, scoreState = "provisional",
        scoreMissing = emptyList(), scoreComputedAtMs = asOf - 60_000L,
        dayState = DayState.FINAL_DATA, serverAsOfMs = asOf, generatedAtMs = asOf,
    )

    private val held = summary(spikes = 33, asOf = 1_797_000_000_000L)
    private val fresh = summary(spikes = 40, asOf = 1_797_003_000_000L)

    private fun ack(
        v: Any? = 1,
        date: Any? = "2026-12-11",
        ranCapture: Any? = true,
        payloadStampMs: Any? = 1_797_003_100_000L,
    ): String = JSONObject().apply {
        if (v != null) put("v", v)
        if (date != null) put("date", date)
        if (ranCapture != null) put("ranCapture", ranCapture)
        put("payloadStampMs", payloadStampMs ?: JSONObject.NULL)
    }.toString()

    private class Rig(held: WatchSummary, fresh: WatchSummary, today: LocalDate) {
        val api = FakeWatchApi(ApiResult.Ok(fresh))
        val store = MemorySummaryStore(WatchSummaryState(held, 1_000L, lastFetchFailed = false, spikesRegression = false))
        val fetcher = WatchSummaryFetcher(api, MemoryTokenStore(), store) { 2_000L }
        val handler = WatchRefreshAckHandler(refresh = { date -> fetcher.refresh(date) }, today = { today })
    }

    /** The face's server-derived render inputs (as-of line,
     *  complication text) — what "face state" means for the summary. */
    private fun faceLines(state: WatchSummaryState): List<String?> = listOf(
        asOfLine(state.summary?.serverAsOfMs, ZoneId.of("America/Denver"), today),
        refreshFailedLine(state.summary?.serverAsOfMs, ZoneId.of("America/Denver")),
        complicationServerScoreText(state.summary, today),
        state.summary?.spikes?.toString(),
    )

    // ---------- ask payload ----------

    @Test fun `ask payload is v1 with today's date and the request stamp`() {
        val json = JSONObject(WatchRefreshAsk.payload(today, 1_797_000_123_000L))
        assertEquals(1, json.getInt("v"))
        assertEquals("2026-12-11", json.getString("date"))
        assertEquals(1_797_000_123_000L, json.getLong("requestedAtMs"))
        assertEquals(3, json.length())
    }

    // ---------- ack parse ----------

    @Test fun `valid ack parses`() {
        val parsed = WatchRefreshAck.parse(ack(), today)
        assertNotNull(parsed)
        assertEquals(today, parsed?.date)
        assertEquals(true, parsed?.ranCapture)
        assertEquals(1_797_003_100_000L, parsed?.payloadStampMs)
    }

    @Test fun `valid answer-only ack with no payload stamp parses`() {
        val parsed = WatchRefreshAck.parse(ack(ranCapture = false, payloadStampMs = null), today)
        assertEquals(false, parsed?.ranCapture)
        assertNull(parsed?.payloadStampMs)
    }

    @Test fun `stale-date ack is rejected`() {
        assertNull(WatchRefreshAck.parse(ack(date = "2026-12-10"), today))
    }

    @Test fun `malformed acks are rejected`() {
        assertNull(WatchRefreshAck.parse("not json", today))
        assertNull(WatchRefreshAck.parse("", today))
        assertNull(WatchRefreshAck.parse("[]", today))
        assertNull(WatchRefreshAck.parse(ack(v = 2), today))
        assertNull(WatchRefreshAck.parse(ack(v = null), today))
        assertNull(WatchRefreshAck.parse(ack(date = "Dec 11"), today))
        assertNull(WatchRefreshAck.parse(ack(date = null), today))
        assertNull(WatchRefreshAck.parse(ack(ranCapture = "yes"), today))
        assertNull(WatchRefreshAck.parse(ack(ranCapture = null), today))
        assertNull(WatchRefreshAck.parse(ack(payloadStampMs = "soon"), today))
    }

    // ---------- ack receipt ----------

    @Test fun `ack receipt triggers a summary refresh for today`() {
        val rig = Rig(held, fresh, today)
        val outcome = rig.handler.onAck(ack())
        assertEquals(FetchOutcome.SUCCESS, outcome)
        assertEquals(1, rig.api.summaryCalls)
        assertEquals(40, rig.store.state.summary?.spikes)
        assertEquals(fresh.serverAsOfMs, rig.store.state.summary?.serverAsOfMs)
    }

    @Test fun `no ack leaves the summary store and face state byte-identical`() {
        val rig = Rig(held, fresh, today)
        val before = rig.store.state
        val beforeJson = before.summary?.toJson()?.toString()
        val beforeFace = faceLines(before)

        // No ack at all: nothing runs. Then the rejected shapes.
        for (raw in listOf(ack(date = "2026-12-10"), "garbage", ack(v = 7))) {
            assertNull(rig.handler.onAck(raw))
        }

        assertEquals(0, rig.api.summaryCalls)
        assertEquals(before, rig.store.state)
        assertEquals(beforeJson, rig.store.state.summary?.toJson()?.toString())
        assertEquals(beforeFace, faceLines(rig.store.state))
        assertFalse(rig.store.state.lastFetchFailed)
    }

    @Test fun `ack receipt under a failing server keeps the held summary (fetcher semantics)`() {
        val rig = Rig(held, fresh, today)
        rig.api.summaryResult = ApiResult.Failed
        assertEquals(FetchOutcome.FAILED, rig.handler.onAck(ack()))
        assertEquals(held, rig.store.state.summary)
        assertTrue(rig.store.state.lastFetchFailed)
    }

    // ---------- ask cadence ----------

    @Test fun `ask cadence is ten minutes in-app and fifteen periodic`() {
        assertEquals(10L * 60_000L, WatchRefreshDelivery.IN_APP_ASK_INTERVAL_MS)
        assertEquals(15L, WatchRefreshDelivery.PERIODIC_ASK_MINUTES)
    }
}
