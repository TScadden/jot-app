package com.notel.notel

import java.time.LocalDate
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * PKG-4: WatchSummary parsing against the exact JSON shapes PKG-1's
 * server returns (fixtures copied from HANDOFF-PKG-1.md, Dec 11, 2026).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class WatchSummaryParseTest {

    @Test fun `final fixture parses whole`() {
        val parsed = WatchSummary.parse(
            JSONObject(
                """{
                  "date": "2026-12-10",
                  "spikes": 4,
                  "score": { "value": 82, "state": "final", "missing": [], "computedAtMs": 1796997300000 },
                  "dayState": "finalData",
                  "serverAsOfMs": 1796997600000,
                  "generatedAtMs": 1797017400000
                }""",
            ),
        )

        assertEquals(LocalDate.parse("2026-12-10"), parsed?.date)
        assertEquals(4, parsed?.spikes)
        assertEquals(82, parsed?.scoreValue)
        assertEquals("final", parsed?.scoreState)
        assertEquals(emptyList<String>(), parsed?.scoreMissing)
        assertEquals(1796997300000L, parsed?.scoreComputedAtMs)
        assertEquals(DayState.FINAL_DATA, parsed?.dayState)
        assertEquals(1796997600000L, parsed?.serverAsOfMs)
        assertEquals(1797017400000L, parsed?.generatedAtMs)
    }

    @Test fun `provisional fixture keeps its state and finalData day state`() {
        val parsed = WatchSummary.parse(
            JSONObject(
                """{
                  "date": "2026-12-11",
                  "spikes": 2,
                  "score": { "value": 77, "state": "provisional", "missing": [], "computedAtMs": 1797015300000 },
                  "dayState": "finalData",
                  "serverAsOfMs": 1797015600000,
                  "generatedAtMs": 1797017400000
                }""",
            ),
        )

        assertEquals(77, parsed?.scoreValue)
        assertEquals("provisional", parsed?.scoreState)
        assertEquals(DayState.FINAL_DATA, parsed?.dayState)
    }

    @Test fun `pending fixture carries nulls and the missing leg`() {
        val parsed = WatchSummary.parse(
            JSONObject(
                """{
                  "date": "2026-12-09",
                  "spikes": 1,
                  "score": { "value": null, "state": "pending", "missing": ["hrv"], "computedAtMs": null },
                  "dayState": "pending",
                  "serverAsOfMs": 1796914800000,
                  "generatedAtMs": 1797017400000
                }""",
            ),
        )

        assertEquals(1, parsed?.spikes)
        assertNull(parsed?.scoreValue)
        assertEquals("pending", parsed?.scoreState)
        assertEquals(listOf("hrv"), parsed?.scoreMissing)
        assertNull(parsed?.scoreComputedAtMs)
        assertEquals(DayState.PENDING, parsed?.dayState)
    }

    @Test fun `nothing synced parses with null spikes and null as of`() {
        val parsed = WatchSummary.parse(
            JSONObject(
                """{
                  "date": "2026-12-11",
                  "spikes": null,
                  "score": { "value": null, "state": "pending", "missing": ["sleep", "hrv", "restingHr"], "computedAtMs": null },
                  "dayState": "pending",
                  "serverAsOfMs": null,
                  "generatedAtMs": 1797017400000
                }""",
            ),
        )

        assertNull(parsed?.spikes)
        assertNull(parsed?.serverAsOfMs)
        assertEquals(listOf("sleep", "hrv", "restingHr"), parsed?.scoreMissing)
    }

    @Test fun `malformed payloads do not parse`() {
        assertNull(WatchSummary.parse(JSONObject("""{ "spikes": 3 }""")))
        assertNull(WatchSummary.parse(JSONObject("""{ "date": "not-a-date", "dayState": "pending", "generatedAtMs": 1 }""")))
        assertNull(WatchSummary.parse(JSONObject("""{ "date": "2026-12-11", "dayState": "bogus", "generatedAtMs": 1 }""")))
    }

    @Test fun `summary round trips through its stored JSON`() {
        val original = WatchSummary.parse(
            JSONObject(
                """{
                  "date": "2026-12-10",
                  "spikes": 4,
                  "score": { "value": 82, "state": "final", "missing": [], "computedAtMs": 1796997300000 },
                  "dayState": "finalData",
                  "serverAsOfMs": 1796997600000,
                  "generatedAtMs": 1797017400000
                }""",
            ),
        )!!

        assertEquals(original, WatchSummary.parse(original.toJson()))
    }
}
