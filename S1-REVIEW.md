SUPERVISOR PAUSE

# S1 Supervisor Review — Package C (Spikes stopped posting), B1 Fail-First Tests

- **Reviewed branch / head:** `crew/spikes-posting-fix` @ `ac2240bd80765d22eeac401c4aa27255f0a68db1`
- **Base:** `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` (`HEAD~1`)
- **Diff hygiene:** 1 commit touching only `RED-RECORD.md` (+30) and `flutter/test/spike_input_send_test.dart` (+209/-2). Zero production-code changes; all 17 pre-existing tests are untouched.
- **Reviewer lane:** Antigravity (paired supervisor; did not author or amend tests; no production edits, no merges, no sign).

## Blockers (must resolve before B2 proceeds)

1. **`t4` pins a stale `spikeCount` against a 2-spike fresh HR fixture (Check 2 & Check 4):**
   In `flutter/test/spike_input_send_test.dart:536-553`, the reopened process seeds `hc` with `[_s(0, 110), _s(20, 107)]` — two readings 20 minutes apart, which is **2 spikes** under `computeDailyHrSpikeSummary` (`flutter/lib/src/data/health_data.dart:367-370, 420`, 5-minute window; the same fixture `t2` uses for `spikeCount: 2` at `spike_input_send_test.dart:458-460`). `t4` then asserts `rows.single['spikeHighMs'] == [_at(0), _at(20)]` (line 551) alongside `rows.single['spikeCount'] == 1` (line 552, the stale count saved at `firstOpen`).
   - This contradicts Requirement B (*"re-posts carry the day's current computed values"*).
   - A B2 implementation that computes the current `spikeCount` (`2`) from the fresh clean HR read inside `sendTodaySpikeInput` so `spikeCount` and `spikeHighMs` agree by construction will **fail `t4`**, while only a B2 that ships a self-contradictory row (`spikeCount: 1` with 2-spike `spikeHighMs`) can pass `t4`.
   - **Required fix:** Update `t4` so the asserted `spikeCount` matches the fresh HR fixture's current computed count (`2` for `[_s(0, 110), _s(20, 107)]`), or if `t4` is meant to assert preservation of a 1-spike day, keep the reopen HR fixture at 1 spike (`[_s(0, 110)]`) and verify the 2-spike transition in a separate assertion/case.

2. **`t2` does not bind both `spikeCount` and `spikeHighMs` on the same later-tick row (Check 2):**
   In `flutter/test/spike_input_send_test.dart:467-470`, after the `skipCapture: true` tick with `[_s(0, 110), _s(20, 107)]`, `t2` checks `expect(todayRows, isNotEmpty)` and `expect(todayRows.map((row) => row['spikeCount']), contains(2))`, but never asserts that the row carrying `spikeCount: 2` also carries `spikeHighMs: [_at(0), _at(20)]` (Requirement A: *"every day-payload post for a day whose Health Connect data exists carries BOTH `spikeCount` and `spikeHighMs`"*). A B2 that posts a `spikeCount`-only row on the skipped-capture tick (or splits `spikeCount` and `spikeHighMs` across separate rows) would turn `t2` green without satisfying Requirement A + B together.
   - **Required fix:** Assert on the later tick's posted row for `_day` that it carries **both** `spikeCount == 2` and `spikeHighMs == [_at(0), _at(20)]`.

---

## Per-Check Findings

### Check 1 — Each RED test fails for the stated reason at the post seam (PASS)
Verified by code inspection at base `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` and independent spot-run:
- **`t1 fields`** (`spike_input_send_test.dart:379-428`): **RED** at line 426 (`Expected: [1797231660000, 1797231720000, 1797232800000], Actual: <null>`). `DailyBiometricsSync._run` (`daily_biometrics_sync.dart:243-257`) calls `_pendingInputsFor(chunk)` (`daily_biometrics_sync.dart:133-140`), which reads only the in-memory `SpikeInputLedger` (`spike_input.dart:71-85`) and never derives `spikeHighMs` from saved `HeartDaySeriesStore` day files. `spikeCount: 2` passes (line 425); `spikeHighMs` is omitted.
- **`t2 cadence`** (`spike_input_send_test.dart:430-471`): **RED** at line 469 (`Expected: contains <2>, Actual: [null]`). On `skipCapture: true`, `DailyScoreBackgroundRunner.captureAndSendSpikeInput` (`daily_score_background.dart:740-750`) skips `captureInBackgroundWithPost()` and runs `sendTodaySpikeInput(after: Future.value(false))` (`health_history_sync.dart:805-836`), which calls `DailyBiometricsSync.sendSpikeInputFor` (`daily_biometrics_sync.dart:214-226`). Line 220 posts `[DailyBiometrics(date: date)]` — `{date, spikeHighMs}` only, omitting `spikeCount`.
- **`t3 absence`** (`spike_input_send_test.dart:473-498`): **PASS** on base. `extractSpikeHighMs` (`spike_input.dart:35-43`) returns `null` for the below-threshold day (`72`, `99`) and the no-data day (`2026-11-19`); `dailyBiometricsPayloadRow` (`spike_input.dart:49-56`) omits `spikeHighMs`; `computeDailyHrSpikeSummary` (`health_data.dart:413-417`) returns `null` for empty samples so neither `spikeCount` nor `spikeHighMs` is fabricated for `noDataDay`.
- **`t4 light send`** (`spike_input_send_test.dart:500-554`): **RED** at line 552 (`Expected: <1>, Actual: <null>`). Mirrors `main.dart:1893-1914` (`_triggerAppOpenCapture`: `captureOnAppOpen()` + `sendTodaySpikeInput(after: capture)`). Ten minutes after `firstOpen`, `captureOnAppOpen()` returns `false` under `appOpenMinInterval` (30 min, `health_history_sync.dart:179, 188-196, 1025-1031`), and `sendTodaySpikeInput` posts via `sendSpikeInputFor` (`daily_biometrics_sync.dart:220`), which includes `spikeHighMs` but omits `spikeCount`.

### Check 2 — Requirement B (Cadence) binding & gap ruling (PAUSE — see Blockers 1 & 2)
- **Why `t2` / `t4` already fire a post on base:** On base, `sendTodaySpikeInput` fires a single-day `{date, spikeHighMs}` post whenever `hrDayReadClean` passes and at least one `>=100` bpm reading exists. Consequently, neither `t2` nor `t4` fails on base for *zero* later posts — both already produce a non-empty `rows` list on base and fail only because `spikeCount` is absent from the light-send row.
- **Does the suite still fail if NO later post fires at all?** Yes for clean `>=100` bpm days: `t2` asserts `expect(todayRows, isNotEmpty)` (line 468) and `t4` asserts `expect(await lightSend, isTrue)` + `rows.single[...]` (lines 548-552), so a B2 regression that stops later posts altogether would fail both `t2` and `t4`.
- **Precise gaps identified:**
  1. **Blocking (`t4` stale-count bug):** As detailed in Blocker 1, `t4` line 552 asserts stale `spikeCount: 1` for a 2-spike fresh HR series `[_s(0, 110), _s(20, 107)]`, directly contradicting Requirement B's *"re-posts carry the day's current computed values"*.
  2. **Blocking (`t2` missing `spikeHighMs` co-presence assertion):** As detailed in Blocker 2, `t2` lines 467-470 do not assert `spikeHighMs` on the later-tick row carrying `spikeCount: 2`.
  3. **Non-blocking observation (cadence paths not exercised on base):** Neither `t2` nor `t4` exercises `DailyScoreBackgroundRunner.runPeriodic()` end-to-end (`daily_score_background.dart:767-938`) or a second non-skipped capture tick past `appOpenMinInterval` (`+31 min` / `skipCapture: false`); on base those full-capture paths already call `syncAfterCapture()` (`health_history_sync.dart:2294`), so they would not fail on base under clean fixtures, though once `t1` is fixed they inherit `HeartDaySeriesStore`-backed `spikeHighMs` automatically. Note also that on a skipped-capture tick for a day with clean HR but *no* `>=100` bpm readings (`spikeCount: 0`), `sendTodaySpikeInput` returns `false` and does not post; full-series captures remain the path that posts `spikeCount: 0` days.

### Check 3 — Suspect S3 (`hrDayReadClean` gate) ruling (B2 MAY PROCEED WITHOUT AN S3 CASE)
- **Ruling:** B2 can proceed **without** adding an S3 regression test, and **must not weaken `hrDayReadClean`**.
- **Basis:**
  1. Production logs on Dec 14 showed rows demonstrably posting in two first-run bursts, proving clean day reads landed on the production day rather than `hrDayReadClean` universally blocking reads.
  2. `hrDayReadClean` (`health_history_sync.dart:247-248, 828, 1882`) enforces the anti-understatement doctrine (DESIGN §8) and is explicitly pinned by 4 pre-existing tests in `flutter/test/spike_input_send_test.dart`: line 218 (`an unclean (window-missing) capture day records nothing`), line 295 (`partial today read → nothing sent`), line 307 (`a missing window → nothing sent`), and line 317 (`a failed read → nothing sent`).
  3. With `t1` fixed, any full capture (`syncAfterCapture()`) still posts saved clean days from `HeartDaySeriesStore` + `HealthHistoryStore` even if a later read of today is partial. If post-fix production logs still show chronic `hrDayReadClean` rejections on today's reads, that should be tracked as a separate Health Connect read-reliability / window-budget issue rather than relaxing the post-seam clean gate.

### Check 4 — No test tuning / guard integrity (FAIL on `t4` L552; PASS on `t3` and pre-existing tests)
- All 17 pre-existing tests in `flutter/test/spike_input_send_test.dart` (lines 64-371) are unchanged and pass on base, including the owner-conflict gate (lines 331-337).
- `t3 absence` (lines 473-498) passes on base by design and directly asserts absence of `spikeHighMs` on the below-threshold day and absence of both `spikeCount` and `spikeHighMs` on `noDataDay`; it would fail immediately if absence semantics regressed.
- **`t4` line 552** is mis-specified (asserts stale `spikeCount: 1` for a 2-spike fresh HR fixture — see Blocker 1).
- *Minor hygiene note (non-blocking):* `t1` (`spike_input_send_test.dart:391-398`) mutates the singleton `HeartDaySeriesStore.instance.debugSetIO(...)` without resetting it in `addTearDown`; fine today since no other test in this file uses `HeartDaySeriesStore`, but worth restoring or injecting a test instance if B2 adds more tests.

### Check 5 — Record accuracy (`RED-RECORD.md`) (PASS)
- **Base SHA:** `RED-RECORD.md:3` records `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` — matches `git rev-parse HEAD~1`.
- **Head SHA:** `ac2240bd80765d22eeac401c4aa27255f0a68db1` — matches brief.
- **Zone probe:** `RED-RECORD.md:10` records `TZ=<unset> offset=-07:00 zone=MST nativeName=Mountain Standard Time local=2026-12-15 12:00:00.000`. Our independent Dart probe on Windows with `TZ` unset returned:
  ```text
  TZ=<unset> offset=-07:00 zone=Mountain Standard Time local=2026-12-15 12:00:00.000
  ```
- **Spot-run tallies** (fresh clone in `C:\Users\tyson\agy-work\spikes-s1\app`, `TEMP`/`TMP` = `C:\Users\tyson\agy-work\spikes-s1\tmp`, `TZ` unset):
  - Regression group (`flutter test --no-pub --reporter expanded --plain-name "Spikes posting regression" test/spike_input_send_test.dart`): **1 passed, 3 failed, exit code 1** (`t1` RED at L426, `t2` RED at L469, `t3` PASS, `t4` RED at L552) — exact match with `RED-RECORD.md:19-26`.
  - Whole file (`flutter test --no-pub --reporter compact test/spike_input_send_test.dart`): **18 passed, 3 failed, exit code 1** (same 3 failures) — exact match with `RED-RECORD.md:28`.
