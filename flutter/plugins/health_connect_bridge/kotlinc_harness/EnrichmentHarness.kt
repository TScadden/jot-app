// Workout sync ROUND 4 — kotlinc harness for the PURE native
// bucketer computeEnrichmentFromRecords (DIAGNOSIS-ROUND4 §F2
// acceptance). The function under test is extracted verbatim
// from HealthConnectBridgePlugin.kt by run_harness.sh (the
// BEGIN/END PURE ENRICHMENT block) and compiled with this file
// against the Kotlin stdlib only — no Android, no Health
// Connect types.
//
// Fixtures are built from founder-workouts-raw.json's 28 real
// sessions: real [startMs, endMs) windows; per session, two HR
// samples (at startMs and startMs + 60 s) whose mean is exactly
// the dump's hr_average_bpm and whose max is exactly its
// hr_max_bpm (samples are 2*avg-max and max); one total-calorie
// record spanning the window carrying the dump's
// energy_burned_kcal where present (absent on 5 sessions; a 6th
// carries 0.13 kcal, which rounds to 0 and must ship null under
// the zero rule). ALL sessions share ONE sample/record pool —
// the same shape the native read produces — and the bucketer
// must reproduce every session's published values from it.

import kotlin.math.roundToInt

data class SessionFixture(
    val startMs: Long,
    val endMs: Long,
    val hrAvg: Int,
    val hrMax: Int,
    val energyKcal: Double?
)

val fixtures = listOf(
    // Generated from founder-workouts-raw.json (28 real sessions):
    // (startMs, endMs, hrAvg, hrMax, energyKcal or null).
    SessionFixture(1790119667000L, 1790121729000L, 85, 119, null),
    SessionFixture(1790469537000L, 1790470722000L, 109, 152, null),
    SessionFixture(1790623591000L, 1790625374000L, 141, 183, null),
    SessionFixture(1790634712000L, 1790637143000L, 94, 116, null),
    SessionFixture(1790711377000L, 1790713120000L, 104, 132, 62.03768124999999),
    SessionFixture(1791837543000L, 1791838541000L, 118, 137, 33.72468194444445),
    SessionFixture(1791937895000L, 1791938410000L, 120, 144, 0.13251811046919912),
    SessionFixture(1792028895000L, 1792031216000L, 115, 161, 113.06267453156045),
    SessionFixture(1792031484000L, 1792033182000L, 144, 172, 78.17243513992287),
    SessionFixture(1792034144000L, 1792035052000L, 122, 144, 33.01713958333334),
    SessionFixture(1792683765000L, 1792684490000L, 159, 184, null),
    SessionFixture(1792723356000L, 1792726015000L, 96, 127, 79.95943472222223),
    SessionFixture(1793225280000L, 1793229512000L, 99, 135, 42.06437430600333),
    SessionFixture(1793668758000L, 1793669448000L, 103, 141, 13.288382638888889),
    SessionFixture(1793755146000L, 1793756656000L, 112, 171, 14.11617449842862),
    SessionFixture(1793758094000L, 1793759482000L, 102, 145, 3.4967506944444446),
    SessionFixture(1793838128000L, 1793840093000L, 117, 146, 18.599031249999996),
    SessionFixture(1793927606000L, 1793928728000L, 137, 199, 6.4581680555555545),
    SessionFixture(1794077662000L, 1794078665000L, 100, 124, 23.450895140555463),
    SessionFixture(1794079476000L, 1794080641000L, 99, 116, 41.97872176473697),
    SessionFixture(1794084313000L, 1794085388000L, 110, 125, 49.60299305663742),
    SessionFixture(1794088347000L, 1794091196000L, 92, 112, 40.20003541729399),
    SessionFixture(1794096748000L, 1794098918000L, 105, 139, 68.13891154480126),
    SessionFixture(1794160615000L, 1794161403000L, 112, 149, 10.168139583333334),
    SessionFixture(1794276447000L, 1794277510000L, 105, 137, 7.709459027777777),
    SessionFixture(1794441448000L, 1794444825000L, 121, 163, 8.928204166666665),
    SessionFixture(1795553884000L, 1795555628000L, 107, 126, 13.553463888888889),
    SessionFixture(1795749682000L, 1795751328000L, 104, 133, 5.575476388888888),
)

var checks = 0

fun expectEq(label: String, actual: Any?, expected: Any?) {
    checks++
    if (actual != expected) {
        throw AssertionError("$label: expected <$expected> but was <$actual>")
    }
}

fun main() {
    // ── The founder's 28 sessions from ONE shared pool ──────────
    val hrPool = mutableListOf<HrSamplePoint>()
    val totalPool = mutableListOf<CalorieRecordSpan>()
    for (f in fixtures) {
        hrPool.add(HrSamplePoint(f.startMs, 2 * f.hrAvg - f.hrMax))
        hrPool.add(HrSamplePoint(f.startMs + 60_000L, f.hrMax))
        if (f.energyKcal != null) {
            totalPool.add(CalorieRecordSpan(f.startMs, f.endMs, f.energyKcal))
        }
    }
    hrPool.sortBy { it.timeMs }
    for ((i, f) in fixtures.withIndex()) {
        val r = computeEnrichmentFromRecords(
            f.startMs, f.endMs, hrPool, totalPool, emptyList()
        )
        expectEq("session $i hrAvg", r.hrAvg, f.hrAvg)
        expectEq("session $i hrMax", r.hrMax, f.hrMax)
        // kcal: the dump's double rounded once; a figure that
        // rounds to 0 (the 0.13-kcal session) is missing data.
        val expectedKcal = f.energyKcal
            ?.roundToInt()
            ?.takeIf { it > 0 }
        expectEq("session $i kcalTotal", r.kcalTotal, expectedKcal)
        expectEq("session $i kcalActive", r.kcalActive, null)
    }
    println("founder fixtures: 28 sessions reproduced from one shared pool")

    // ── Edge: sample exactly at endMs excluded, at startMs in ──
    run {
        val r = computeEnrichmentFromRecords(
            1000L, 2000L,
            listOf(HrSamplePoint(1000L, 100), HrSamplePoint(2000L, 200)),
            emptyList(), emptyList()
        )
        expectEq("edge boundary hrAvg", r.hrAvg, 100)
        expectEq("edge boundary hrMax", r.hrMax, 100)
    }

    // ── Edge: calorie record straddling the boundary counts
    //    once, in full ──
    run {
        val r = computeEnrichmentFromRecords(
            1000L, 2000L, emptyList(),
            listOf(CalorieRecordSpan(1500L, 2500L, 50.0)),
            emptyList()
        )
        expectEq("edge straddle kcalTotal", r.kcalTotal, 50)
        // A record entirely outside the window contributes 0.
        val r2 = computeEnrichmentFromRecords(
            1000L, 2000L, emptyList(),
            listOf(CalorieRecordSpan(2000L, 3000L, 50.0)),
            emptyList()
        )
        expectEq("edge outside kcalTotal", r2.kcalTotal, null)
    }

    // ── Edge: two disjoint sessions bucketed from one pool ─────
    run {
        val pool = listOf(
            HrSamplePoint(1000L, 90),
            HrSamplePoint(2000L, 110),
            HrSamplePoint(21000L, 130)
        )
        val a = computeEnrichmentFromRecords(
            0L, 10000L, pool, emptyList(), emptyList()
        )
        expectEq("edge disjoint A hrAvg", a.hrAvg, 100)
        expectEq("edge disjoint A hrMax", a.hrMax, 110)
        val b = computeEnrichmentFromRecords(
            20000L, 30000L, pool, emptyList(), emptyList()
        )
        expectEq("edge disjoint B hrAvg", b.hrAvg, 130)
        expectEq("edge disjoint B hrMax", b.hrMax, 130)
    }

    // ── Edge: empty window → all nulls, never 0 ────────────────
    run {
        val r = computeEnrichmentFromRecords(
            5000L, 6000L, emptyList(), emptyList(), emptyList()
        )
        expectEq(
            "edge empty result", r,
            EnrichmentResult(null, null, null, null)
        )
    }

    // ── Edge: HR but no calorie records → HR only ──────────────
    run {
        val r = computeEnrichmentFromRecords(
            0L, 10000L,
            listOf(HrSamplePoint(100L, 100), HrSamplePoint(200L, 120)),
            emptyList(), emptyList()
        )
        expectEq("edge hr-only hrAvg", r.hrAvg, 110)
        expectEq("edge hr-only hrMax", r.hrMax, 120)
        expectEq("edge hr-only kcalTotal", r.kcalTotal, null)
        expectEq("edge hr-only kcalActive", r.kcalActive, null)
    }

    // ── Edge: active calories bucket independently of total ────
    run {
        val r = computeEnrichmentFromRecords(
            0L, 10000L, emptyList(),
            listOf(CalorieRecordSpan(0L, 10000L, 90.0)),
            listOf(CalorieRecordSpan(0L, 10000L, 62.0))
        )
        expectEq("edge active kcalActive", r.kcalActive, 62)
        expectEq("edge active kcalTotal", r.kcalTotal, 90)
    }

    println("HARNESS PASS: $checks checks (28 founder sessions + edge cases)")
}
