# S2 Post-Build Supervisor Review — Package A (Dad's Habit Reconcile Fix)

- **Branch reviewed:** `crew/dad-habit-reconcile`
- **Implementation HEAD:** `1f23919e949f51cbcfcb49ddcca4182223957454` (matches `origin/crew/dad-habit-reconcile`)
- **B1 baseline HEAD:** `5ef452a94df5905ce79904a5cbf05b8852dd7830` (verified ancestor)
- **Disk free (C:):** ~5.36 GB (`5,751,816,192` bytes, >= 2 GB OK)
- **Delta commit:** `1f23919e` ("Reconcile habit IDs and check-ins against server pulls", 9 files: 4 prod, 5 test; +469 / -402)
- **Review branch:** `crew/dad-habit-s2-review`
- **VERDICT:** PASS

---

## Log

### Spot-Run 1: `p1: phantom-id toggle reconciliation` (`test/habit_reconciliation_p1_p5_test.dart`)
- **Command:** `flutter test --reporter expanded test/habit_reconciliation_p1_p5_test.dart --plain-name "p1: phantom-id toggle reconciliation"`
- **Outcome:** **PASS** (+2 / -0)
  - `p1a: logHabit 404 HABIT_NOT_FOUND re-fetches, maps to server id, and succeeds exactly once against the server id` — PASS
  - `p1b: logHabit 404 HABIT_NOT_FOUND when habit is absent on server re-creates it and succeeds exactly once against the new server id` — PASS

### Diff Review 1: `flutter/lib/src/data/today_summary.dart`
- **Scope:** In-seam. Switches `buildTodayPlan` habit completion authority from stale `"Completed habit: …"` sync entries (`habitCompletedFromEntries`) to `habit.logs.contains(todayStr)` from `GET /api/habits`, removes now-unused `habitCompletedFromEntries`/`_completionEntryPresent`, and forwards optional `onHabitNotFound` callback in `setHabitCompleted`. Matches diagnosis (`p7a`/`p9a`).

### Spot-Run 2: `p1 ` surface matrix (`test/habit_reconciliation_p1_p5_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart --plain-name "p1 "`
- **Outcome:** **PASS** (+4 / -0)
  - `p1 existing via Habits` — PASS
  - `p1 recreate via Habits` — PASS
  - `p1 existing via Daily Summary` — PASS
  - `p1 recreate via Daily Summary` — PASS

### Diff Review 2: `flutter/lib/src/features/home/today_summary_card.dart`
- **Scope:** In-seam. Surfaces `HabitStrings.toggleRefusedMessage` (live-region `Semantics`) when `setHabitCompleted` reports `onHabitNotFound` and restores the item; clears flag on sheet open and next tap.

### Diff Review 3: `flutter/lib/src/features/tools/habits_screen.dart`
- **Scope:** In-seam. Applies `_backend.lastKnownHabits()` in-place after `_toggleHabit` (no extra trailing `GET /api/habits`) and on `HABIT_NOT_FOUND` failures in `updateHabitTargetTime`/`updateHabitColor`, surfacing the Package B refused message.

### Spot-Run 3: `p6: create-verify-bind` (`test/habit_reconciliation_p6_p9_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p6_p9_test.dart --plain-name "p6"`
- **Outcome:** **PASS** (+8 / -0)
  - `p6a: POST /api/habits 2xx whose row is absent from verification pull surfaces failure (returns null) and is never offered as toggleable` — PASS
  - `p6b: POST /api/habits 2xx whose verification pull carries only an unparseable/unusable row surfaces failure and never offers a phantom` — PASS
  - `p6c minimal=false` — PASS
  - `p6c minimal=true` — PASS
  - `p6 unverified add minimal=false malformed=false` — PASS
  - `p6 unverified add minimal=false malformed=true` — PASS
  - `p6 unverified add minimal=true malformed=false` — PASS
  - `p6 unverified add minimal=true malformed=true` — PASS

### Diff Review 4: `flutter/lib/src/data/tabs_backend.dart`
- **Scope:** In-seam. Implements `_HabitSnapshot` (epoch + replacement map), `invalidateHabits()` epoch bump preserving prior snapshot for reconciliation, `_fetchHabitsUncached` empty-ID filter, `createHabit` POST + verification GET + `_verifiedHabit` binding, `_reconcileHabits` (match/recreate/drop phantoms), `_writeHabit` single-retry on `404 HABIT_NOT_FOUND` only (with session-token guard and in-place log snapshot update for `lastKnownHabits()`), and `deleteHabit` cache removal before invalidation.

### Diff Review 5: `flutter/test/daily_summary_race_test.dart`
- **Scope:** Mock-server update only (`RaceServer` now persists `habitLogs` on `POST /api/habits/log` and returns them on `GET /api/habits`). No assertions weakened.

### Diff Review 6: `flutter/test/habits_mosaic_test.dart`
- **Scope:** Mock-server update only (`MockClient` now answers verification `GET /api/habits` during `createHabit`). No assertions weakened.

### Diff Review 7: `flutter/test/habits_time_100137_test.dart`
- **Scope:** Mock-server update only (`MockClient` now answers verification `GET /api/habits` during `createHabit`). No assertions weakened.

### Diff Review 8: `flutter/test/today_summary_r35_test.dart`
- **Scope:** Spec-supersession update + mock-server fidelity. Updates old R41 assertions (which required `"Completed habit: …"` sync entries to override `habit.logs`) to match Package A's server-logs authority (`p7a`/`p9a`), and updates `matrixServer` to persist `habitLogs`. Zero B1 assertions weakened.

### Diff Review 9: `flutter/test/tools_r47_test.dart`
- **Scope:** Spec-supersession update + mock-server fidelity. Adds verification `GET /api/habits` response to `createHabit` mock, and flips the old R47 placeholder test (`createHabit: a 2xx without a habit object is still success`) to assert `null` per Package A `p6` create-verify-bind. Zero B1 assertions weakened.
- **Note:** Neither B1 test file (`habit_reconciliation_p1_p5_test.dart`, `habit_reconciliation_p6_p9_test.dart`) was modified in the B2 delta.

### Spot-Run 4: `p2` PATCH reconciliation (`test/habit_reconciliation_p1_p5_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart --plain-name "p2"`
- **Outcome:** **PASS** (+2 / -0)
  - `p2a: updateHabitTargetTime 404 HABIT_NOT_FOUND reconciles and retries once against the server id` — PASS
  - `p2b: updateHabitColor 404 HABIT_NOT_FOUND reconciles and retries once against the server id` — PASS

### Spot-Run 5: `p3` refusal & 1-retry cap (`test/habit_reconciliation_p1_p5_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart --plain-name "p3"`
- **Outcome:** **PASS** (+6 / -0)
  - `p3a create refused via Habits` — PASS
  - `p3b retry refused via Habits` — PASS
  - `p3a create refused via Daily Summary` — PASS
  - `p3b retry refused via Daily Summary` — PASS
  - `p3a: phantom genuinely absent after re-fetch and re-create fails -> returns false honestly, cache re-fetched, no retry loop` — PASS
  - `p3b: retry itself receives 404 HABIT_NOT_FOUND -> stops after exactly one retry and returns false` — PASS


### Spot-Run 6: `p4` reconcile-before-toggle (`test/habit_reconciliation_p1_p5_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart --plain-name "p4"`
- **Outcome:** **PASS** (+2 / -0)
  - `p4a: titled phantom in local list is re-created and id-swapped on refresh; title-less phantom is dropped` — PASS
  - `p4b: titled phantom whose re-create POST fails is dropped from the actionable list (never offered with phantom id)` — PASS


### Spot-Run 7: `p5` no-recovery guards (`test/habit_reconciliation_p1_p5_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart --plain-name "p5"`
- **Outcome:** **PASS** (+9 / -0)
  - `p5 normal via Habits` — PASS
  - `p5 other 404 via Habits` — PASS
  - `p5 500 via Habits` — PASS
  - `p5 normal via Daily Summary` — PASS
  - `p5 other 404 via Daily Summary` — PASS
  - `p5 500 via Daily Summary` — PASS
  - `p5a: normal toggle against a server-known id issues exactly one POST and no re-fetch storm` — PASS
  - `p5b: unrelated failure (500) on logHabit or PATCH triggers NO retry and NO re-fetch` — PASS
  - `p5b: unrelated failure (404) on logHabit or PATCH triggers NO retry and NO re-fetch` — PASS


### Spot-Run 8: `p7` Daily Summary refresh / undo authority (`test/habit_reconciliation_p6_p9_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p6_p9_test.dart --plain-name "p7"`
- **Outcome:** **PASS** (+2 / -0)
  - `p7a stale mirror after checked card refresh` — PASS
  - `p7b real undo survives refresh` — PASS


### Spot-Run 9: `p8` delete-then-recreate Anytime (`test/habit_reconciliation_p6_p9_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p6_p9_test.dart --plain-name "p8"`
- **Outcome:** **PASS** (+2 / -0)
  - `p8 delete, recreate Anytime and tap first displayed card shadow=false` — PASS
  - `p8 delete, recreate Anytime and tap first displayed card shadow=true` — PASS

### Spot-Run 10: `p9` inverted completion entries & phantom reconcile (`test/habit_reconciliation_p6_p9_test.dart`)
- **Command:** `flutter test --no-pub --reporter expanded test/habit_reconciliation_p6_p9_test.dart --plain-name "p9"`
- **Outcome:** **PASS** (+2 / -0)
  - `p9a inverted completion entries` — PASS
  - `p9b recreate and drop phantoms` — PASS

---

## Verdict Rationale

**VERDICT: PASS**

- **Probe coverage:** All nine probe groups (`p1`–`p9`) across `test/habit_reconciliation_p1_p5_test.dart` and `test/habit_reconciliation_p6_p9_test.dart` ran independently and passed (`39 / 39` passed, `0` failed).
- **Diff scope & integrity:** All 4 production files and 5 updated test files in commit `1f23919e949f51cbcfcb49ddcca4182223957454` are strictly in-seam for Package A. Neither B1 probe test file was modified, and no B1 assertions were weakened.
- **Ready for Tier R sign-off** (Claude Vera).