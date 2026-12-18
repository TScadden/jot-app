#!/usr/bin/env python3
"""Fail-closed baseline gate for the Tabs ship workflow's Test step.

Reads a `flutter test --machine` JSON stream and passes ONLY when
every failing test is one of the named pre-existing failures in
ALLOWED below. Any other failure — and any sign the stream cannot
be trusted (suite crash, missing done event, zero tests, duplicate
failing identities, unparsed post-stream lines, or an exit-code/
result mismatch) — fails the step closed.

Provenance: the original baseline-5 set was proven at base commit
ed77726d first-hand by Bram AND Vera (identical named failures,
independent trees). This gate's logic ran as a TEMP-only workflow
variant on the VC 100217 ship (run 46646278083) and the VC 100218 ship
(run 46726621734); both runs reported "BASELINE GATE PASS: 5
failure(s), all within the proven baseline-5". It was made permanent
by the build-baseline-gate package (Dec 2026) so future ships no
longer pay a TEMP variant + full CI re-run to get past the same five
failures.

Retired entries (the list is now empty):
- streak_render_test.dart 'capture Home + streak screens at
  1080x2400' -- baseline membership retired by Vera at the VC 100234
  ship; entry removed by the A2 test-health package (Dec 2026).
- The remaining four (gem_pill_fit_test.dart 'full Home band at
  360dp...' and the three heart_store_first_test.dart entries) --
  fixed by the A2 test-health package; entries removed by the
  Dec 6, 2026 combined batch under crew Vera's ruling (batch
  rulings, item 5) after the merged-head suite at 4034aa97 ran
  6,003 tests with zero failures under TZ=America/Denver. From
  that batch on, any failure in any shape fails the gate; no
  re-tolerizing without a fresh crew Vera ruling.

- Dec 17, 2026 (workflow-fixes package, Bug 6): the base moved
  under the gate. A full-suite machine run at base commit b36bd3c6
  (the PR #309 merge, the base PR #310 was checked against) ran
  6,881 tests with 32 failures: the 4 already listed below plus 28
  more named failures, every one of them failing AT the base
  itself, so none can be branch-caused for work based on it. The
  ship coordinator's CI-parity runs the same day independently
  found the suspect identities identical at b36bd3c6 and at the
  branch head (zero branch-caused failures), and PRs #309/#310
  merged under that parity standard while this gate read red.
  Failure shapes inspected first-hand: behavioral, timing, and
  fixture/date-sensitive assertions in the scoring, sync, and
  report subsystems — none was a stale expectation or dead
  fixture that a mechanical repair could honestly close, so no
  repairs ride along in this change. The 28 are added to ALLOWED
  below, each named, so the gate means "no NEW failures" again.
  Per the maintenance rules this list change is a Vera-reviewed
  change: this PR is staged for that ruling and must not merge
  without it. The list is expected to shrink from here — every
  entry names the test a future fix removes it by.

Maintenance rules for ALLOWED:
- The list is expected to SHRINK: when one of the five tests is fixed,
  remove its entry in the same PR that fixes it. The gate tolerates
  fewer failures than the list (including zero) — a fixed test never
  breaks the gate.
- Adding an entry is a Vera-reviewed change, never a ship-time edit:
  a new tolerated failure is a claim that a failure is pre-existing
  and environmental, and that claim needs first-hand proof at a base
  commit, like the original five.
- If a listed identity is not observed in a run at all (the test was
  renamed or deleted), the gate still passes but warns loudly — the
  list is stale and needs a reviewed cleanup.

Usage: baseline_gate.py [machine-output-path]
Env:   TEST_EXIT_CODE — the `flutter test` process exit code (required;
       missing or unexpected values fail closed).
Exit:  0 = gate pass, 1 = gate fail (closed).
"""

import json
import os
import sys

ALLOWED = {
    # VC 100260 ship (Dec 10, 2026): four SleepScreen / sleep-debt
    # failures proven pre-existing at batch base e11d2718 first-hand
    # by the CI triage (independent tree) AND lane Vera's baseline
    # ruling (VERA-BASELINE.md in the sync-speed audit records; she
    # re-ran both files at the base and at ship head 1785179a and
    # observed exactly these four, identically). TEMP CI run
    # 48565580790 on the ship head: 6,433 tests, these four the ONLY
    # failures. Environmental widget-test class in files the sync
    # batch does not own. Remove each entry in the same change that
    # fixes its test.
    ('tools_r48b_test.dart', 'SleepScreen (round 48) compare days: picker → comparison card with difference'),
    ('tools_r48b_test.dart', 'SleepScreen (round 48) tapping a recent night selects it (Daily label + Today)'),
    ('tools_r48b_test.dart', 'SleepScreen (round 48) wedged stages channel no longer hangs the load'),
    ('tools_r48fix_b_test.dart', 'sleepDebtMinsOrNull (Vera F4) pre-history night shows Deficit: --, never -0m'),
    # VC 100274 base inventory (Dec 17, 2026, Bug 6): the 28 named
    # failures proven at base b36bd3c6 by the full-suite run in the
    # provenance note above. Staged for a Vera/founder ruling.
    ('celebration_delay_grants_test.dart', 'celebration delay — both network gates closed (Home level) celebration presents WITH projected gem lines while the push AND grant gates stay closed; the claim then lands exactly once per key when the gates open'),
    ('celebration_delay_repro_test.dart', 'celebration delay — Today Summary toggle path completing the last habit IN the Today Summary sheet fires the evaluation from the toggle itself and presents the celebration while the streak push is still gated'),
    ('combine_100109_integration_test.dart', "1. F2 reads item 4's real target store stored targets drive the engine's hit/missed split"),
    ('combine_100109_integration_test.dart', '3. F5 passthrough battery + S9 record spans S9 spans ride the numbers-state records only'),
    ('daily_score_paint_first_test.dart', 'history: paint-first a background chain failure keeps the painted stored days up'),
    ('daily_score_paint_first_test.dart', 'history: paint-first order pin: a past day computeMissingScores would score does NOT appear before the snapshot completes and DOES after'),
    ('daily_score_paint_first_test.dart', 'history: paint-first paints stored scored days while the snapshot is still pending; pre-paint body is a loading indicator, not a blank'),
    ('daily_score_paint_first_test.dart', 'history: paint-first repaints when the snapshot lands: a day the capture brings in is scored by the real chain and appears without reopening'),
    ('daily_score_paint_first_test.dart', 'home: paint-first stored today score shows in the circle while the snapshot is stalled; after it completes an updated score replaces it'),
    ('daily_score_zero_read_r1_test.dart', 'R1 E2E: 0 HRV sample through store + engine baseline: 0 HRV days neither dilute the median nor consume window slots — 7 real days behind them still form the baseline'),
    ('gem_pill_fit_test.dart', 'full Home band at 360dp: 10000 gems / 132 streak render at intrinsic width; neighbors unmoved; counter clearance positive'),
    ('gem_pill_fit_test.dart', 'full Home band at 360dp: 415 gems / 32 streak render at intrinsic width; neighbors at their fixed rects'),
    ('hc_background_sync_test.dart', 'capture progress Home repaints from the store while the spike walk is pending'),
    ('healthkit_sdnn_score_chunk7_test.dart', 'engine persistence + labels an unscored SDNN-only day (SDNN data present, RMSSD absent, SDNN baseline < 7) renders the detail row name HRV (SDNN)'),
    ('report_founder_fixtures_test.dart', 'founder 30-day slice — the 24-of-30 score truth standard + clinician agree on 24 of 30'),
    ('report_founder_fixtures_test.dart', 'full founder shape — standard surface (180 days) every section carries its verified founder count'),
    ('report_founder_fixtures_test.dart', 'full founder shape — standard surface (180 days) health summary frames every total by its true coverage'),
    ('report_founder_fixtures_test.dart', 'full founder shape — standard surface (180 days) no "Available (0 records)" anywhere; payload is founder-scale'),
    ('score_provisional_starved_test.dart', '(a) the cutoff is 08:00 local 07:59 — incomplete today stays scoreless'),
    ('score_provisional_starved_test.dart', '(a) the cutoff is 08:00 local 08:00 — incomplete today scores provisionally'),
    ('score_provisional_starved_test.dart', '(b/c) partial captures and the cutoff partial capture at 07:30 creates nothing'),
    ('score_provisional_starved_test.dart', "(b/c) partial captures and the cutoff partial capture at 08:30 creates today's provisional from sleep + resting HR (HRV absent)"),
    ('score_provisional_starved_test.dart', '(d/e) the rescore half, on partial captures a changed component updates the provisional on a partial capture; the flag stays'),
    ('score_provisional_starved_test.dart', '(d/e) the rescore half, on partial captures late HRV landing finalizes the provisional on a partial capture'),
    ('skip_resettlement_test.dart', 'an UNATTESTED plan defers without burning the one shot: marker untouched, and a later attested run heals'),
    ('skip_resettlement_test.dart', 'idempotent: a second run changes nothing'),
    ('skip_resettlement_test.dart', "the founder's Nov 25 heals: counted + summary-completed, streak +1 exactly, freeze lists untouched, gem hook fired once, NO celebration emitted"),
    ('tools_r48d_test.dart', 'r48d habits UI post-create refresh failure: error shown, list PRESERVED (not blanked)'),
}


def main():
    machine_path = sys.argv[1] if len(sys.argv) > 1 else "test-machine.json"
    suites = {}
    tests = {}
    failed = []
    total_done = 0
    skipped = 0
    unparsed = []
    preamble = []
    stream_started = False
    done_event = None
    with open(machine_path, encoding="utf-8") as fh:
        for raw_line in fh:
            line = raw_line.strip()
            if not line:
                continue
            try:
                parsed = json.loads(line)
            except Exception:
                # flutter prints pub-get chatter to stdout BEFORE the JSON
                # stream begins; only pre-stream lines may be non-JSON.
                if stream_started:
                    unparsed.append(line[:200])
                else:
                    preamble.append(line[:200])
                continue
            stream_started = True
            # The machine stream can batch several events into one JSON
            # array line; normalize every line to a list of event objects.
            if isinstance(parsed, list):
                events = parsed
            elif isinstance(parsed, dict):
                events = [parsed]
            else:
                unparsed.append(line[:200])
                continue
            for ev in events:
                if not isinstance(ev, dict):
                    unparsed.append(repr(ev)[:200])
                    continue
                etype = ev.get("type")
                if etype == "suite":
                    suites[ev["suite"]["id"]] = os.path.basename(ev["suite"]["path"])
                elif etype == "testStart":
                    test = ev["test"]
                    tests[test["id"]] = (suites.get(test.get("suiteID"), "?"), test.get("name", ""))
                elif etype == "testDone":
                    total_done += 1
                    if ev.get("skipped"):
                        skipped += 1
                    elif ev.get("result") in ("failure", "error"):
                        failed.append(tests.get(ev["testID"], ("?", "?")))
                elif etype == "done":
                    done_event = ev

    def fail(msg):
        print("::error::BASELINE GATE FAIL: " + msg)
        sys.exit(1)

    exit_code = os.environ.get("TEST_EXIT_CODE", "")
    print("flutter test exit code: %s" % exit_code)
    print("tests completed: %d (skipped %d), failed: %d" % (total_done, skipped, len(failed)))
    print("pre-stream non-JSON lines (pub preamble): %d" % len(preamble))
    for ident in failed:
        print("FAILED: %s: %s" % ident)
    if unparsed:
        fail("machine output contained %d unparsed line(s); refusing to guess: %r" % (len(unparsed), unparsed[:3]))
    if done_event is None:
        fail("suite never emitted a done event (crash or abort) - failing closed")
    if total_done == 0:
        fail("zero tests completed - failing closed")
    if len(failed) != len(set(failed)):
        fail("duplicate failing identities (%d failures, %d distinct) - count mismatch, failing closed" % (len(failed), len(set(failed))))
    unexpected = sorted(set(failed) - ALLOWED)
    if unexpected:
        for ident in unexpected:
            print("::error::UNEXPECTED FAILURE (not in the proven baseline list): %s: %s" % ident)
        fail("%d unexpected failure(s) beyond the proven baseline list" % len(unexpected))
    if exit_code == "0":
        if failed:
            fail("flutter exited 0 but %d failure(s) were recorded - count mismatch" % len(failed))
        if done_event.get("success") is not True:
            fail("flutter exited 0 but the done event does not report success")
    elif exit_code == "1":
        if not failed:
            fail("flutter exited 1 but no failing test was identified - a failure is hidden, failing closed")
        if done_event.get("success") is not False:
            fail("flutter exited 1 but the done event does not report failure - inconsistent result")
    else:
        fail("flutter test exited with unexpected code %r (crash or tooling error) - failing closed" % exit_code)
    # Tolerated failures are reported LOUDLY, never silently swallowed:
    # each one becomes a workflow warning annotation, and any baseline
    # entry not observed in this run at all is flagged as a stale list.
    for ident in sorted(set(failed)):
        print("::warning::BASELINE-TOLERATED FAILURE: %s: %s" % ident)
    observed = set(tests.values())
    for ident in sorted(ALLOWED - observed):
        print("::warning::BASELINE ENTRY NOT OBSERVED in this run (test renamed or removed?): %s: %s" % ident)
    print("BASELINE GATE PASS: %d failure(s), all within the proven baseline list:" % len(failed))
    for ident in sorted(set(failed)):
        print("  tolerated: %s: %s" % ident)


if __name__ == "__main__":
    main()
