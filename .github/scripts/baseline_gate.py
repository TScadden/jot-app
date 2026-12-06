#!/usr/bin/env python3
"""Fail-closed baseline gate for the Tabs ship workflow's Test step.

Reads a `flutter test --machine` JSON stream and passes ONLY when every
failing test is one of the five named pre-existing environment failures
(the "baseline-5"). Any other failure — and any sign the stream cannot
be trusted (suite crash, missing done event, zero tests, duplicate
failing identities, unparsed post-stream lines, or an exit-code/result
mismatch) — fails the step closed.

Provenance: the baseline-5 set was proven at base commit ed77726d
first-hand by Bram AND Vera (identical named failures, independent
trees) and reproduces identically at every merged head since. This
gate's logic ran as a TEMP-only workflow variant on the VC 100217 ship
(run 46646278083) and the VC 100218 ship (run 46726621734); both runs
reported "BASELINE GATE PASS: 5 failure(s), all within the proven
baseline-5". It was made permanent by the build-baseline-gate package
(Dec 2026) so future ships no longer pay a TEMP variant + full CI
re-run to get past the same five failures.

Retired entries: streak_render_test.dart 'capture Home + streak
screens at 1080x2400' -- baseline membership retired by Vera at the
VC 100234 ship; entry removed by the A2 test-health package (Dec 2026).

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
    ('gem_pill_fit_test.dart', 'full Home band at 360dp: 10000 gems / 132 streak render at intrinsic width; neighbors unmoved; counter clearance positive'),
    ('heart_store_first_test.dart', 'Heart store-first render 3. date switch during a pending load loads the picked date with its own data'),
    ('heart_store_first_test.dart', "Vera conditions discharge (PR #171) Condition 2 (reverse). overlapping loads over the REAL service: the first date succeeds, the second times out — the timeout is the second date's own"),
    ('heart_store_first_test.dart', 'Vera conditions discharge (PR #171) Condition 2. overlapping loads over the REAL service (mock channel): the first date times out, the second succeeds — each load keeps its OWN outcome'),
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
            print("::error::UNEXPECTED FAILURE (not in baseline-5): %s: %s" % ident)
        fail("%d unexpected failure(s) beyond the proven baseline-5" % len(unexpected))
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
    print("BASELINE GATE PASS: %d failure(s), all within the proven baseline-5:" % len(failed))
    for ident in sorted(set(failed)):
        print("  tolerated: %s: %s" % ident)


if __name__ == "__main__":
    main()
