package com.notel.notel

import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * PKG-4 (signed-in watch): pairing state machine, summary fetch with
 * the no-regression floor, 401 handling, server note drain, as-of
 * lines, and complication precedence. All logic under test is pure:
 * the API, token store, summary store, and clock are fakes.
 */
class WatchSignedInTest {
    @Before fun useUsLocale() {
        Locale.setDefault(Locale.US)
    }

    // ---------- fakes ----------

    private class MemoryTokenStore : WatchTokenStore {
        private var token: String? = null
        override fun read(): String? = token
        override fun write(token: String) { this.token = token }
        override fun clear() { token = null }
    }

    private class MemorySummaryStore : WatchSummaryStore {
        private var state = WatchSummaryState(null, 0L, lastFetchFailed = false, spikesRegression = false)
        override fun state(): WatchSummaryState = state
        override fun saveSuccess(summary: WatchSummary, fetchedAtMs: Long, regression: Boolean) {
            state = WatchSummaryState(summary, fetchedAtMs, lastFetchFailed = false, spikesRegression = regression)
        }
        override fun saveFailure() {
            state = state.copy(lastFetchFailed = true)
        }
    }

    private class FakeWatchApi : WatchServerApi {
        var startResult: ApiResult<PairingStart> = ApiResult.Failed
        var pollResults = ArrayDeque<ApiResult<PairingPoll>>()
        var summaryResult: ApiResult<WatchSummary> = ApiResult.Failed
        var notesResult: ApiResult<List<String>> = ApiResult.Failed
        val postedBatches = mutableListOf<List<WatchNote>>()
        var summaryCalls = 0

        override fun startPairing(deviceModel: String): ApiResult<PairingStart> = startResult
        override fun pollPairing(code: String, pollSecret: String): ApiResult<PairingPoll> =
            if (pollResults.isEmpty()) ApiResult.Ok(PairingPoll.Pending(0L)) else pollResults.removeFirst()
        override fun fetchSummary(token: String, date: LocalDate): ApiResult<WatchSummary> {
            summaryCalls++
            return summaryResult
        }
        override fun postNotes(token: String, notes: List<WatchNote>): ApiResult<List<String>> {
            postedBatches += notes
            return notesResult
        }
    }

    private class MemoryNoteStore : WatchNoteStore {
        private val notes = linkedMapOf<String, WatchNote>()
        override fun pending(): List<WatchNote> = notes.values.sortedBy { it.spokenAtMs }
        override fun save(note: WatchNote): Boolean { notes[note.id] = note; return true }
        override fun remove(id: String) { notes.remove(id) }
    }

    private val today: LocalDate = LocalDate.parse("2026-12-11")
    private val start = PairingStart(
        code = "CODE-abc", pollSecret = "SECRET-xyz",
        expiresAtMs = 1_000_000L + 600_000L, pollIntervalMs = 3_000L,
    )

    private fun summary(
        date: LocalDate = today,
        spikes: Int? = 7,
        scoreValue: Int? = 82,
        scoreState: String = "final",
        dayState: DayState = DayState.FINAL_DATA,
        serverAsOfMs: Long? = 1_700_000_000_000L,
    ) = WatchSummary(
        date = date, spikes = spikes, scoreValue = scoreValue, scoreState = scoreState,
        scoreMissing = emptyList(), scoreComputedAtMs = 1_699_000_000_000L,
        dayState = dayState, serverAsOfMs = serverAsOfMs, generatedAtMs = 1_700_000_100_000L,
    )

    // ---------- pairing ----------

    @Test fun `pairing start returns the code and the QR content carries it`() {
        val api = FakeWatchApi().apply { startResult = ApiResult.Ok(start) }
        val controller = PairingController(api, MemoryTokenStore()) { 1_000_000L }

        val begun = controller.beginPairing("Pixel Watch 2")

        assertEquals(
            PairingBeginResult.Started(start.code, start.expiresAtMs, start.pollIntervalMs),
            begun,
        )
        assertEquals(
            "https://api.jottracker.com/watch/approve?t=CODE-abc",
            pairingQrContent(start.code),
        )
        // The ruled expiry line renders the server lifetime: 10 minutes.
        assertEquals(10, pairingLifetimeMinutes(1_000_000L, start.expiresAtMs))
    }

    @Test fun `pairing start failure reports failed and no attempt is held`() {
        val api = FakeWatchApi().apply { startResult = ApiResult.Failed }
        val controller = PairingController(api, MemoryTokenStore()) { 1_000_000L }

        assertEquals(PairingBeginResult.Failed, controller.beginPairing("Pixel Watch 2"))
        assertEquals(PairingPollEvent.NotPairing, controller.poll())
    }

    @Test fun `poll pending keeps waiting then approval stores the token once`() {
        val api = FakeWatchApi().apply {
            startResult = ApiResult.Ok(start)
            pollResults.addAll(
                listOf(
                    ApiResult.Ok(PairingPoll.Pending(start.expiresAtMs)),
                    ApiResult.Ok(PairingPoll.Approved("tabs_watch_TOKEN")),
                ),
            )
        }
        val tokens = MemoryTokenStore()
        val controller = PairingController(api, tokens) { 1_100_000L }
        controller.beginPairing("Pixel Watch 2")

        assertEquals(PairingPollEvent.Pending, controller.poll())
        assertNull(tokens.read())
        assertFalse(controller.isSignedIn())

        assertEquals(PairingPollEvent.Approved, controller.poll())
        assertEquals("tabs_watch_TOKEN", tokens.read())
        assertTrue(controller.isSignedIn())
        // The code is dead after delivery: no attempt remains to poll.
        assertEquals(PairingPollEvent.NotPairing, controller.poll())
    }

    @Test fun `poll denied ends the attempt with no token`() {
        val api = FakeWatchApi().apply {
            startResult = ApiResult.Ok(start)
            pollResults.add(ApiResult.Ok(PairingPoll.Denied))
        }
        val tokens = MemoryTokenStore()
        val controller = PairingController(api, tokens) { 1_100_000L }
        controller.beginPairing("Pixel Watch 2")

        assertEquals(PairingPollEvent.Denied, controller.poll())
        assertNull(tokens.read())
        assertEquals(PairingPollEvent.NotPairing, controller.poll())
    }

    @Test fun `local expiry ends the attempt and a fresh code can be issued`() {
        var nowMs = 1_100_000L
        val api = FakeWatchApi().apply { startResult = ApiResult.Ok(start) }
        val controller = PairingController(api, MemoryTokenStore()) { nowMs }
        controller.beginPairing("Pixel Watch 2")

        nowMs = start.expiresAtMs + 1L
        assertEquals(PairingPollEvent.Expired, controller.poll())
        assertEquals(PairingPollEvent.NotPairing, controller.poll())

        // Re-issue: a new begin starts a new attempt.
        assertTrue(controller.beginPairing("Pixel Watch 2") is PairingBeginResult.Started)
    }

    @Test fun `server expired ends the attempt`() {
        val api = FakeWatchApi().apply {
            startResult = ApiResult.Ok(start)
            pollResults.add(ApiResult.Ok(PairingPoll.Expired))
        }
        val controller = PairingController(api, MemoryTokenStore()) { 1_100_000L }
        controller.beginPairing("Pixel Watch 2")

        assertEquals(PairingPollEvent.Expired, controller.poll())
        assertEquals(PairingPollEvent.NotPairing, controller.poll())
    }

    @Test fun `poll transport failure keeps the attempt alive`() {
        val api = FakeWatchApi().apply {
            startResult = ApiResult.Ok(start)
            pollResults.addAll(
                listOf(
                    ApiResult.Failed,
                    ApiResult.Ok(PairingPoll.Approved("tabs_watch_TOKEN")),
                ),
            )
        }
        val tokens = MemoryTokenStore()
        val controller = PairingController(api, tokens) { 1_100_000L }
        controller.beginPairing("Pixel Watch 2")

        assertEquals(PairingPollEvent.Failed, controller.poll())
        assertEquals(PairingPollEvent.Approved, controller.poll())
        assertEquals("tabs_watch_TOKEN", tokens.read())
    }

    @Test fun `token invalid drops the token back to signed out`() {
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val controller = PairingController(FakeWatchApi(), tokens) { 0L }

        assertTrue(controller.isSignedIn())
        controller.onTokenInvalid()
        assertFalse(controller.isSignedIn())
        assertNull(tokens.read())
    }

    // ---------- summary fetch ----------

    @Test fun `fetch success persists the summary`() {
        val api = FakeWatchApi().apply { summaryResult = ApiResult.Ok(summary()) }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val store = MemorySummaryStore()
        val fetcher = WatchSummaryFetcher(api, tokens, store) { 5_000L }

        assertEquals(FetchOutcome.SUCCESS, fetcher.refresh(today))
        assertEquals(summary(), store.state().summary)
        assertEquals(5_000L, store.state().fetchedAtMs)
        assertFalse(store.state().lastFetchFailed)
        assertFalse(store.state().spikesRegression)
    }

    @Test fun `fetch while signed out never calls the server`() {
        val api = FakeWatchApi().apply { summaryResult = ApiResult.Ok(summary()) }
        val fetcher = WatchSummaryFetcher(api, MemoryTokenStore(), MemorySummaryStore()) { 0L }

        assertEquals(FetchOutcome.SIGNED_OUT, fetcher.refresh(today))
        assertEquals(0, api.summaryCalls)
    }

    @Test fun `fetch 401 drops the token and reports token invalid`() {
        val api = FakeWatchApi().apply { summaryResult = ApiResult.TokenInvalid }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val fetcher = WatchSummaryFetcher(api, tokens, MemorySummaryStore()) { 0L }

        assertEquals(FetchOutcome.TOKEN_INVALID, fetcher.refresh(today))
        assertNull(tokens.read())
    }

    @Test fun `fetch failure keeps the persisted summary and marks the failure`() {
        val api = FakeWatchApi().apply { summaryResult = ApiResult.Ok(summary()) }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val store = MemorySummaryStore()
        val fetcher = WatchSummaryFetcher(api, tokens, store) { 5_000L }
        assertEquals(FetchOutcome.SUCCESS, fetcher.refresh(today))

        api.summaryResult = ApiResult.Failed
        assertEquals(FetchOutcome.FAILED, fetcher.refresh(today))
        assertEquals(summary(), store.state().summary)
        assertTrue(store.state().lastFetchFailed)
    }

    @Test fun `no regression floor keeps a persisted spike count against a null fetch`() {
        val store = MemorySummaryStore()
        store.saveSuccess(summary(spikes = 7), fetchedAtMs = 1_000L, regression = false)
        val api = FakeWatchApi().apply { summaryResult = ApiResult.Ok(summary(spikes = null)) }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val fetcher = WatchSummaryFetcher(api, tokens, store) { 2_000L }

        assertEquals(FetchOutcome.SUCCESS, fetcher.refresh(today))
        assertEquals(7, store.state().summary?.spikes)
        assertTrue(store.state().spikesRegression)
    }

    @Test fun `no regression floor does not carry a count across dates`() {
        val store = MemorySummaryStore()
        store.saveSuccess(summary(date = today.minusDays(1), spikes = 9), fetchedAtMs = 1_000L, regression = false)
        val api = FakeWatchApi().apply { summaryResult = ApiResult.Ok(summary(spikes = null)) }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val fetcher = WatchSummaryFetcher(api, tokens, store) { 2_000L }

        assertEquals(FetchOutcome.SUCCESS, fetcher.refresh(today))
        assertNull(store.state().summary?.spikes)
        assertFalse(store.state().spikesRegression)
    }

    @Test fun `merge alone honors the floor`() {
        val persisted = summary(spikes = 4)
        val incoming = summary(spikes = null)

        val merged = SummaryMerge.merge(persisted, incoming)
        assertEquals(4, merged.summary.spikes)
        assertTrue(merged.regression)
        // A real incoming count replaces, no regression.
        val replaced = SummaryMerge.merge(persisted, summary(spikes = 5))
        assertEquals(5, replaced.summary.spikes)
        assertFalse(replaced.regression)
        // Nothing persisted: incoming stands as-is.
        val fresh = SummaryMerge.merge(null, incoming)
        assertNull(fresh.summary.spikes)
        assertFalse(fresh.regression)
    }

    // ---------- face state from a server summary ----------

    private val denver: ZoneId = ZoneId.of("America/Denver")
    // 2026-12-11 09:41 in Denver.
    private val asOfMs = ZonedDateTime.of(2026, 12, 11, 9, 41, 0, 0, denver).toInstant().toEpochMilli()
    private val nowDenver: ZonedDateTime = ZonedDateTime.of(2026, 12, 11, 12, 0, 0, 0, denver)

    @Test fun `summary final renders its score and spikes`() {
        val state = WatchViewState.fromSummary(summary(serverAsOfMs = asOfMs), nowDenver, lastFetchFailed = false)

        assertEquals("82", state.scoreText)
        assertEquals("7", state.spikesText)
        assertEquals("Data as of 9:41 AM", state.asOfLine)
        assertNull(state.refreshFailedLine)
        assertEquals(ScoreArcMode.SWEEP, state.scoreArcMode)
    }

    @Test fun `yesterday summary is not shown as todays data`() {
        val state = WatchViewState.fromSummary(summary(serverAsOfMs = asOfMs),
            nowDenver.plusDays(1), lastFetchFailed = false)
        assertEquals(PayloadStatus.WRONG_DAY, state.status)
        assertEquals(EMPTY_METRIC, state.scoreText)
        assertEquals(EMPTY_METRIC, state.spikesText)
        assertEquals(listOf(WatchCaption.NOT_SYNCED_TODAY),
            faceCaptions(state, HeartRateState.from(null, false), 0, true))
    }

    @Test fun `summary provisional today renders its score`() {
        // PKG-1 mapping: a proven today score carries dayState finalData
        // with score.state provisional; the face shows it (PLAN SS4).
        val provisional = summary(scoreState = "provisional", serverAsOfMs = asOfMs)
        val state = WatchViewState.fromSummary(provisional, nowDenver, lastFetchFailed = false)

        assertEquals("82", state.scoreText)
    }

    @Test fun `summary pending hides the score but keeps spikes`() {
        val pending = summary(
            scoreValue = null, scoreState = "pending",
            dayState = DayState.PENDING, serverAsOfMs = asOfMs,
        )
        val state = WatchViewState.fromSummary(pending, nowDenver, lastFetchFailed = false)

        assertEquals("––", state.scoreText)
        assertEquals("7", state.spikesText)
        assertEquals(ScoreArcMode.FAINT_TRACK, state.scoreArcMode)
    }

    @Test fun `summary finalNoData is settled empty`() {
        val empty = summary(
            spikes = 0, scoreValue = null, scoreState = "pending",
            dayState = DayState.FINAL_NO_DATA, serverAsOfMs = asOfMs,
        )
        val state = WatchViewState.fromSummary(empty, nowDenver, lastFetchFailed = false)

        assertEquals("––", state.scoreText)
        assertTrue(state.isSettledEmpty)
        assertEquals(ScoreArcMode.SETTLED_TRACK, state.scoreArcMode)
    }

    @Test fun `failed refresh swaps the as of line for the ruled failure line`() {
        val state = WatchViewState.fromSummary(summary(serverAsOfMs = asOfMs), nowDenver, lastFetchFailed = true)

        assertEquals("Could not refresh. Data as of 9:41 AM.", state.refreshFailedLine)
        assertEquals("82", state.scoreText)
        // The refresh-failed caption replaces the plain as-of caption.
        val captions = faceCaptions(state, HeartRateState.from(72.0, false), noteCount = 0, signedIn = true)
        assertEquals(listOf(WatchCaption.REFRESH_FAILED), captions)
    }

    @Test fun `as of line names the date when the stamp is another day`() {
        val yesterdayMs = ZonedDateTime.of(2026, 12, 10, 21, 41, 0, 0, denver).toInstant().toEpochMilli()

        assertEquals("Data as of Dec 10, 2026 at 9:41 PM", asOfLine(yesterdayMs, denver, today))
        assertEquals("Data as of 9:41 AM", asOfLine(asOfMs, denver, today))
        assertNull(asOfLine(null, denver, today))
    }

    @Test fun `load failed surface only when signed in with no summary after a failure`() {
        assertTrue(shouldShowLoadFailed(signedIn = true, summary = null, lastFetchFailed = true))
        assertFalse(shouldShowLoadFailed(signedIn = true, summary = summary(), lastFetchFailed = true))
        assertFalse(shouldShowLoadFailed(signedIn = true, summary = null, lastFetchFailed = false))
        assertFalse(shouldShowLoadFailed(signedIn = false, summary = null, lastFetchFailed = true))
    }

    // ---------- captions: queued notes ----------

    @Test fun `queued notes line is singular plural or absent`() {
        assertNull(queuedNotesLine(0))
        assertEquals("1 note waiting to send", queuedNotesLine(1))
        assertEquals("3 notes waiting to send", queuedNotesLine(3))
    }

    @Test fun `signed in face shows the queued count and never the phone connects caption`() {
        val state = WatchViewState.fromSummary(summary(serverAsOfMs = asOfMs), nowDenver, lastFetchFailed = false)
        val heartRate = HeartRateState.from(72.0, false)

        assertEquals(
            listOf(WatchCaption.SERVER_AS_OF, WatchCaption.NOTE_QUEUED_COUNT),
            faceCaptions(state, heartRate, noteCount = 2, signedIn = true),
        )
        assertEquals(
            listOf(WatchCaption.SERVER_AS_OF),
            faceCaptions(state, heartRate, noteCount = 0, signedIn = true),
        )
    }

    @Test fun `signed out face keeps the shipped note caption`() {
        val state = WatchViewState.from(null, nowDenver)
        val heartRate = HeartRateState.from(72.0, false)

        assertEquals(
            listOf(WatchCaption.NOTE_SAVED),
            faceCaptions(state, heartRate, noteCount = 1, signedIn = false),
        )
        // The shipped three-argument form is unchanged.
        assertEquals(
            listOf(WatchCaption.NOTE_SAVED),
            faceCaptions(state, heartRate, noteQueued = true),
        )
    }

    // ---------- server note drain ----------

    @Test fun `server drain posts in order and removes only confirmed ids`() {
        val store = MemoryNoteStore()
        store.save(WatchNote("n1", "First", 100L))
        store.save(WatchNote("n2", "Second", 200L))
        val api = FakeWatchApi().apply { notesResult = ApiResult.Ok(listOf("n1")) }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val poster = ServerNotePoster(api, tokens)

        assertEquals(NotePostOutcome.POSTED, poster.postAll(store))
        assertEquals(listOf("n2"), store.pending().map { it.id })
        // The batch carried both notes in queue order with their ids.
        assertEquals(listOf("n1", "n2"), api.postedBatches.single().map { it.id })
    }

    @Test fun `server drain retry reuses the same note ids`() {
        val store = MemoryNoteStore()
        store.save(WatchNote("n1", "First", 100L))
        val api = FakeWatchApi().apply { notesResult = ApiResult.Failed }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val poster = ServerNotePoster(api, tokens)

        assertEquals(NotePostOutcome.FAILED, poster.postAll(store))
        assertEquals(listOf("n1"), store.pending().map { it.id })

        api.notesResult = ApiResult.Ok(listOf("n1"))
        assertEquals(NotePostOutcome.POSTED, poster.postAll(store))
        assertTrue(store.pending().isEmpty())
        // Both attempts carried the identical id: the server dedupes on it.
        assertEquals(listOf("n1"), api.postedBatches[0].map { it.id })
        assertEquals(listOf("n1"), api.postedBatches[1].map { it.id })
    }

    @Test fun `server drain 401 drops the token and keeps the queue`() {
        val store = MemoryNoteStore()
        store.save(WatchNote("n1", "First", 100L))
        val api = FakeWatchApi().apply { notesResult = ApiResult.TokenInvalid }
        val tokens = MemoryTokenStore().apply { write("tabs_watch_TOKEN") }
        val poster = ServerNotePoster(api, tokens)

        assertEquals(NotePostOutcome.TOKEN_INVALID, poster.postAll(store))
        assertNull(tokens.read())
        assertEquals(listOf("n1"), store.pending().map { it.id })
    }

    @Test fun `server drain signed out and empty queue are no-ops`() {
        val store = MemoryNoteStore()
        val api = FakeWatchApi()
        val poster = ServerNotePoster(api, MemoryTokenStore())

        assertEquals(NotePostOutcome.NOTHING_PENDING, poster.postAll(store))
        store.save(WatchNote("n1", "First", 100L))
        assertEquals(NotePostOutcome.SIGNED_OUT, poster.postAll(store))
        assertTrue(api.postedBatches.isEmpty())
    }

    // ---------- complication precedence ----------

    @Test fun `complication signed in reads the server summary states`() {
        assertEquals("82", complicationServerScoreText(summary(), today))
        assertEquals("82", complicationServerScoreText(summary(scoreState = "provisional"), today))
        assertEquals(
            "––",
            complicationServerScoreText(summary(scoreValue = null, scoreState = "pending", dayState = DayState.PENDING), today),
        )
        assertEquals(
            "––",
            complicationServerScoreText(summary(scoreValue = null, scoreState = "pending", dayState = DayState.FINAL_NO_DATA), today),
        )
        assertEquals("––", complicationServerScoreText(null, today))
    }

    @Test fun `complication signed in never presents another day's score as today's`() {
        assertEquals(
            "––",
            complicationServerScoreText(summary(date = today.minusDays(1)), today),
        )
    }

    @Test fun `complication precedence picks the source by sign in state`() {
        val payload = TodayPayload(
            date = today, generatedAtMs = 1_700_000_000_000L,
            score = 55, spikes = 1, scoreComputedAtMs = null,
        )
        // Signed in: the server summary wins even over a fresher payload.
        assertEquals(
            "82",
            complicationTextPrecedence(signedIn = true, summary = summary(), payload = payload, today = today),
        )
        // Signed out: the shipped DataItem mapping, summary ignored.
        assertEquals(
            "55",
            complicationTextPrecedence(signedIn = false, summary = summary(), payload = payload, today = today),
        )
        assertEquals(
            "––",
            complicationTextPrecedence(signedIn = false, summary = null, payload = null, today = today),
        )
    }
}
