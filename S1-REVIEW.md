SUPERVISOR PASS

# S1 Supervisor Review — Energy Battery Fix Round 3 (B1 Fail-First Tests)

- **Reviewer lane:** Antigravity (paired supervisor; independent of builder Dex/Codex; not a sign lane)
- **Reviewed branch / head:** `crew/energy-battery-fix3` @ `47198c575963d6ba17695ec0a92327614a8d1f89`
- **Base head:** `2cfd3699a4bb8bb5988c95c6454f40cbd6092289`
- **Verdict:** **SUPERVISOR PASS** (B2 implementation may proceed)

---

## Scope & Diff Integrity

- Verified `git rev-parse HEAD` equals `47198c575963d6ba17695ec0a92327614a8d1f89`.
- Verified `git log 2cfd3699a4bb8bb5988c95c6454f40cbd6092289..HEAD` has exactly 2 commits:
  - `52fe019406c155c163cb17b439adba44e756d7fc` — `Battery fix3 B1a: fail-first owner-isolation tests (RED)`
  - `47198c575963d6ba17695ec0a92327614a8d1f89` — `Battery fix3 B1b: fail-first calibration race tests (RED)`
- Verified `git diff --stat 2cfd3699a4bb8bb5988c95c6454f40cbd6092289..HEAD` touches only:
  - `FIX3-RED-RECORD.md` (+44)
  - `flutter/test/energy_battery_isolation_test.dart` (+456)
- **Production-code changes:** None (0 files).

---

## Supervisor Spot-Run

Executed on Windows (`TEMP`/`TMP` set to `C:\Users\tyson\agy-work\battery-fix3-s1\tmp`) from `flutter/`:

```powershell
flutter test test/energy_battery_isolation_test.dart
```

- **Exit code:** `1`
- **Tallies:** **9 total — 6 RED (failed), 3 PASS (passed)** (`+3 -6`)
  - **RED (6):** `h1`, `h2`, `h3`, `h5`, `h6`, `h7a`
  - **PASS (3):** `h4`, `h7b`, `h8`

---

## Check 1 — Each RED Test Fails for the Stated Reason

All 6 RED tests fail for the exact root causes in `flutter/lib/src/data/energy_battery_store.dart` at base `2cfd3699a4bb8bb5988c95c6454f40cbd6092289`:

| Test | Test Location | Observed Spot-Run Failure | Base Store Code Cause |
| --- | --- | --- | --- |
| `h1` clear during in-flight persist cannot resurrect | `flutter/test/energy_battery_isolation_test.dart:147-174` | Expected `(hasOwnerData: false, hasSummary: false)`, got `(hasOwnerData: true, hasSummary: true)` | `_persist` (`energy_battery_store.dart:552-607`) checks `_accepts(stamp)` before `_write` (`:587`), so once `bg` enters `_write` and `fg.clear()` deletes `storageKey` (`:300-304`), releasing `bg`'s write restores owner A's full blob to disk. |
| `h2` same-generation writes lose nothing | `flutter/test/energy_battery_isolation_test.dart:176-208` | Expected `(hasD1: true, hasD2: true)`, got `(hasD1: false, hasD2: true)` | Both `first` and `second` read gen 1 in `_persist` (`:559-585`). `first` writes gen 2 (`_d1`) while `second` is blocked at `_write` (`:587`); releasing `second` overwrites `storageKey` with its stale gen-2 blob (`_d2` only), losing `_d1`. Note: `Future<void>(gate.release)` (`:191`) ensures serialization-based B2 fixes will not deadlock. |
| `h3` empty-key-warmed writer cannot create after clear | `flutter/test/energy_battery_isolation_test.dart:210-227` | Expected `(hasOwnerData: false, hasSummary: false)`, got `(hasOwnerData: true, hasSummary: true)` | Both instances warm with `storageKey` absent (`_loadedPersistedGeneration == 0`, `:245, :306-328`). `fg.clear()` leaves the key absent with no tombstone. `bg._persist` sees `raw == null` and `_loadedPersistedGeneration == 0` (`:563-568`), treating it as a first write (`nextGeneration = 1`). |
| `h5` first finalization wins across instances | `flutter/test/energy_battery_isolation_test.dart:298-339` | Expected `(b0: 50.0, hold: overnightHr, start: 75)`, got `(b0: 60.0, hold: none, start: 90)` | In `_mergeFromDisk` (`energy_battery_store.dart:458-464`), when both `diskDay` and `localDay` are non-aggregate closed days, `localDay.computedAtMs > diskDay.computedAtMs` (`:458`) sets `useLocal = true`, letting the second finalization overwrite the first. |
| `h6` same-date late samples from two instances both survive | `flutter/test/energy_battery_isolation_test.dart:341-370` | Expected `(high: 2.0, peak: 6.0, spent: 14.0)`, got `(high: 0.0, peak: 2.0, spent: 4.0)` | `_mergeFromDisk` (`energy_battery_store.dart:458-469`) selects either `_samples[date]` or `disk.samples[date]` wholesale based on `useLocal` rather than unioning and re-accruing both sample lists. Verified EU math against `energy_battery.dart:147-154`: 11:00 (92 bpm, 1 min High = 1 EU) + 11:01 (94 bpm, 1 min High = 1 EU) + 11:10 (112 bpm, capped 5 min Peak = 10 EU) + 11:11 (114 bpm, 1 min Peak = 2 EU) = `high: 2.0, peak: 6.0, spent: 14.0`. |
| `h7a` seed-then-walk serves the walked summary | `flutter/test/energy_battery_isolation_test.dart:372-392` | Expected `(aggregate: false, morningStart: 75, spent: 2.0, start: 75)`, got `(aggregate: true, morningStart: null, spent: 20.0, start: null)` | During `walker`'s `_capture`, `_mergeFromDisk` (`energy_battery_store.dart:447, :476-477`) places disk's aggregate-derived `_d1` into `closedDates` and drops `walker._live[_d1]` via `liveDates..removeAll(closedDates)`. `walker.peekDay(_d1)` then returns the aggregate, and `finalizeDay` (`:720-721`) no-ops on `summary.aggregateDerived`. |

---

## Check 2 — The Three Unexpected Passes Are Genuine & Binding

Each of the 3 passing tests asserts real required behavior and would fail if its underlying guard or priority rule were removed or inverted:

1. **`h4` (`rejected-session capture cannot rebind the old owner`, `energy_battery_isolation_test.dart:229-249`) — BINDING:**
   - `bg` warms on an existing blob (`_loadedPersistedGeneration == 1`). After `fg.clear()`, the first `_capture(bg, _d1)` hits `raw == null && _loadedPersistedGeneration > 0` in `_persist` (`energy_battery_store.dart:564-567`), which calls `_reset(null)` (clearing `_ownerEmail` and `_loaded`). The second `_capture(bg, _d2)` passes `stamp = bg.ownerStamp` (`email: null`) and is rejected by `_accepts(stamp)` (`:256-257, :674`).
   - **Failure sensitivity:** If `_persist` returned without calling `_reset(null)` (or cleared `_loadedPersistedGeneration` while preserving `_ownerEmail`), the second capture would persist `_d2` and fail `h4`.

2. **`h7b` (`walk-then-seed preserves the walked summary`, `energy_battery_isolation_test.dart:394-412`) — BINDING:**
   - `seeder` writes an aggregate with a **strictly later** `computedAtMs` (`_time(_d1, 2)` vs walker's `_time(_d1, 1)`). In `_mergeFromDisk` (`energy_battery_store.dart:456-457`), `diskDay.aggregateDerived != localDay.aggregateDerived` sets `useLocal = !localDay.aggregateDerived` (`false`), preserving the walked summary.
   - **Failure sensitivity:** Removing or inverting the `aggregateDerived` priority branch at `:456-457` causes fallthrough to `localDay.computedAtMs > diskDay.computedAtMs` (`:458`), letting the aggregate overwrite the walk and failing `h7b`.

3. **`h8` (`repeated capture preserves landed morning inputs`, `energy_battery_isolation_test.dart:414-454`) — BINDING:**
   - Runs `[walkAndFinalize, recordMorningScore]` from `first` and then from a stale `second` warmed at gen 1, asserting all 8 fields (`aggregate: false, start: 75, hold: overnightHr, spent: 2.0, morningStart: 75, morningHold: overnightHr, score: 49, legs: 3`).
   - **Failure sensitivity:** Any non-idempotent behavior on repeat capture — double-accruing EU (`spent != 2.0`), demoting `_days[_d1]` back to live (`readSummary == null`, `morningStart == null`), clobbering morning inputs, or dropping `_anchor`'s `nextDayScoreValue`/`nextDayLegsPresent` — fails `h8`.

---

## Check 3 — No Test Tuned to Pass

- Every test in `flutter/test/energy_battery_isolation_test.dart` asserts the required post-fix contract without weakened matchers or workarounds.
- `hasOwnerData` (`:57-76`) appropriately permits a tombstone containing `ownerEmail` and generation metadata while forbidding `calibration` or non-empty `days`/`live`/`samples`/`features`/`startOverrides`, keeping the owner-isolation tests faithful to the requirement without coupling to one tombstone encoding.

---

## Check 4 — Coverage Completeness

Every clause of Codex Vera's two NO SIGN findings maps to at least one binding test:

| Finding & Required Clause | Binding Test(s) | Status on Base |
| --- | --- | --- |
| **1. Owner isolation:** no in-flight persist resurrects cleared owner data | `h1` | RED |
| **1. Owner isolation:** no stale-writer persist resurrects cleared owner data | `h3`, `h4` | `h3` RED, `h4` PASS |
| **1. Owner isolation:** overlapping same-generation writes lose nothing | `h2` | RED |
| **2. Calibration races:** first finalization wins | `h5` | RED |
| **2. Calibration races:** sample sets from two instances union | `h6` | RED |
| **2. Calibration races:** real walk beats seeded aggregate (seed-then-walk) | `h7a` | RED |
| **2. Calibration races:** real walk beats seeded aggregate (walk-then-seed) | `h7b` | PASS |
| **2. Calibration races:** repeat capture is idempotent | `h8` | PASS |

No unmapped clauses found.

---

## Check 5 — Record Accuracy (`FIX3-RED-RECORD.md`)

- **Heads:** B1a tested head `2cfd3699a4bb8bb5988c95c6454f40cbd6092289` (`:3`) and B1b tested head `52fe019406c155c163cb17b439adba44e756d7fc` (`:22`) match the exact parent commits of `52fe0194` and `47198c57`.
- **Run command:** `flutter test test/energy_battery_isolation_test.dart` from `app/flutter` (`:5-9, :24-28`) matches the repo layout and reproduces identically.
- **Tallies & observations:** B1a (`3 failed, 1 passed`, exit code 1) and B1b (`6 failed, 3 passed`, exit code 1) match our spot-run (`+3 -6`, exit code 1) and every per-test failure/pass detail matches observed values and `energy_battery_store.dart` behavior.
