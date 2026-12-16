# S2 Post-Build Supervisor Review — Daily Score Minimum Legs (`score-legs`)

- **Package:** `score-legs` (Daily Score minimum-legs implementation, Tier R)
- **Review Branch:** `crew/daily-score-s2-review`
- **Implementation Head:** `c1eb70743404d4305aee2ed8d08ae258c07c0148` (`origin/crew/daily-score-min-legs`)
- **B1 Base Head:** `5998908a` (verified ancestor of `c1eb70743404d4305aee2ed8d08ae258c07c0148`)
- **S1 Delta Reference:** `477659d7175192dae67eeffca114ae77bee94d83` (`origin/crew/daily-score-min-legs-s1-delta-review`)
- **Implementation Commits Reviewed:** `5998908a..c1eb7074` (`9349876d` production, `c1eb7074` test re-pins)
- **Supervisor:** Antigravity (S2; not signer, not builder)
- **Verdict:** PAUSE

## Founder Ruling Checklist
- Never a 0 score
- No score at 1 of 3 legs (sleep, HRV, resting heart rate)
- A score at 2 of 3 legs
- Updates again at 3 of 3 legs
- A biometric 0 is a failed read, never a leg

## 1. S1 Delta & Diff Inspection (`5998908a..c1eb7074`)
- **S1 Delta (`477659d7:S1-DELTA-REVIEW.md`):** SUPERVISOR PASS on `5998908a`. Both S1 pause items satisfied (`SPEC.md`, `ACCEPTANCE.md` A1–A14 with marker `daily_score_min_legs_v1`, `TEST-PLAN.md`, and two fail-first `a7: Home` widget tests). B2 notes highlighted that Home's pending derivation must change alongside the engine and that `a7` (b) binds the pending indicator to visible text (`waiting|pending|updating|loading`) in the score column.
- **Commit separation (`5998908a..c1eb7074`):**
  - `9349876d` — 7 production files only (`daily_score.dart`, `daily_score_refresh.dart`, `daily_score_sync.dart`, `health_history_store.dart`, `heart_screen.dart`, `daily_score_screen.dart`, `home_screen.dart`).
  - `c1eb7074` — 3 test files only (`daily_score_background_test.dart`, `daily_score_r70_test.dart`, `daily_score_refresh_test.dart`).
- **Production diff summary (`9349876d`):**
  - `health_history_store.dart`: adds `dailyScoreMinimumLegs = 2`, `dailyScoreLegCount`, `DailyBiometrics.scoreLegCount`, `DailyBiometrics.hasMinimumScore`; removes `replaceProvisionalScore`; extends `persistScore` with `allowScoreUpgrade` enforcing `legs >= 2` and strict leg-count increase over existing valid scores (or replacing legacy `<2`-leg scores).
  - `daily_score.dart`: removes 08:00 provisional cutoff (`dailyScoreProvisionalCutoffHour`), treats biometric `0` as null via `_nonzero`, excludes zeros from `_baselineValues` and `_sleepNights`, adds `DailyScoreMissingReason` / `dailyScoreMissingReason`, updates `DailyScoreEngine.computeMissingScores` to enforce 2-leg floor and one-time 2→3 upgrade.
  - `daily_score_refresh.dart`: requires `computation.hasMinimumComponents` (returns `noChange` otherwise).
  - `daily_score_sync.dart`: guards `queueComputation` and hydration with 2-leg minimum.
  - `home_screen.dart`: derives `_todayScore` via `hasMinimumScore`, sets `_todayScoreProvisional` on 2-leg today, keeps `_todayScorePending` true while 2-leg today awaits the 3rd leg (rendering `Waiting on ...` alongside `Provisional`), and derives pending state when unscored with any counting leg or scored history.
  - `daily_score_screen.dart`: treats `<2`-leg legacy rows as unscored on read, renders `_missingReasons` per component, updates explanation copy to Juno's ruled sentence (`"A day's score can still change while its sleep, HRV, and resting heart rate are arriving. After that it stays put unless you refresh it."`).
  - `heart_screen.dart`: preserves `heartPartialMessage` when a successful read lands empty (`series.samples.isEmpty` / `_noReadingsDateStr == dateStr`).
- **Flagged from re-pin diff (`c1eb7074`):** Two tests in `flutter/test/daily_score_refresh_test.dart` (`refresh during pending today...` and `no-change while away for a day that HAS a score...`) were renamed and had their assertions inverted rather than adding a leg to the fixture — detailed in Section 3.

## 2. Spot-Run Results (Local Zone: `America/Denver`)

### 2.1 `flutter/test/daily_score_min_legs_test.dart` (full)
- **Command:** `flutter test test/daily_score_min_legs_test.dart --reporter expanded` (`TZ=MST7MDT`)
- **Result:** **PASS** — `+21` / `0` failed (exit 0, 1m10s incl. `pub get`).
- Every case in `minimum legs` (`t1`–`t8`, 12 cases) and `zero biometrics` (`t11`, 9 cases) passed.

### 2.2 `flutter/test/daily_score_r70_test.dart` (4 re-pinned spot cases)
- **Command:** `flutter test test/daily_score_r70_test.dart --reporter expanded --name "a scored day never changes when earlier data drifts|history lists scored days incl\. a partial-component day|day detail shows inputs vs baselines \+ counted parts|score face appears in the corner band"` (`TZ=MST7MDT`)
- **Result:** **PASS** — `+4` / `0` failed (exit 0, 20s).
- Confirmed from diff `c1eb7074`: all four cases now exercise a 2-leg day (`hrvRmssdMs: 40` + `restingHrBpm: 54` vs `40`/`60` baselines -> `(35 × 70 + 25 × 100) / 60 = 83`), with history copy updated to Juno's ruled sentence.

### 2.3 `flutter/test/daily_score_background_test.dart` (full)
- **Command:** `flutter test test/daily_score_background_test.dart --reporter expanded` (`TZ=MST7MDT`)
- **Result:** **PASS** — `+30` / `0` failed (exit 0, 20s).
- All 30 cases green. Re-pinned fixtures gained `restingHrBpm: 60` alongside `sleepMinutes` (`420` -> `74`, `500` -> `88`).

### 2.4 `flutter/test/daily_score_refresh_test.dart` (full)
- **Command:** `flutter test test/daily_score_refresh_test.dart --reporter expanded` (`TZ=MST7MDT`)
- **Result:** **PASS** — `+48` / `0` failed (exit 0, 27s).
- All 48 cases pass at runtime, including `t9: refresh minimum legs` (3 cases). However, two re-pinned cases in this file exceed the allowed re-pin shape (see Section 3).

## 3. Re-Pin Diff Audit (`c1eb7074`)
Allowed re-pin shape: fixtures may gain a leg, expectations may be recomputed as renormalized means, and superseded copy pins may move to Juno's ruled sentence. Anything beyond that shape is a PAUSE item.

| File | Case / Hunk | Judgment | Notes |
| --- | --- | --- | --- |
| `daily_score_background_test.dart` | `channel unreachable` | OK | Gained `restingHrBpm: 60`; expectation pinned to `74`. |
| `daily_score_background_test.dart` | `shared throttle` | OK | Gained `restingHrBpm: 60`; expectation pinned to `88`. |
| `daily_score_background_test.dart` | `Juno C2: APP-OPEN capture` | OK | Gained `restingHrBpm: 60`; expectation pinned to `88`. |
| `daily_score_background_test.dart` | `seedPopulatedBlob` (`H1-04 (a)`, `(d2)`) | OK | Gained `restingHrBpm: 60`; expectations pinned to `74`. |
| `daily_score_r70_test.dart` | `a scored day never changes when earlier data drifts` | OK | Gained `hrvRmssdMs: 40`; expectations recomputed to `83` / drifted `58`. |
| `daily_score_r70_test.dart` | `history lists scored days incl. a partial-component day` | OK | `seededStore()` gained `hrvRmssdMs: 40`; `83`, 2-leg label, Juno ruled sentence. |
| `daily_score_r70_test.dart` | `day detail shows inputs vs baselines + counted parts` | OK | Uses 2-leg `seededStore()`; `83`, HRV line, `Not counted` ×1, `Higher by 13`. |
| `daily_score_r70_test.dart` | `score face appears in the corner band` | OK | Gained `hrvRmssdMs: 40`; expectations recomputed `100` → `83`. |
| `daily_score_refresh_test.dart` | `MF-1: scored day detail footer` | OK | Moved to Juno's ruled sentence. |
| `daily_score_refresh_test.dart` | `widgets: history + Home` ("How this score works") | OK | Moved to Juno's ruled sentence. |
| `daily_score_refresh_test.dart` | `day-boundary fallback: yesterday incomplete` | OK | Yesterday gained `restingHrBpm: 60`; expectation recomputed to `88`, `scoreRestingHr: 70`. |
| `daily_score_refresh_test.dart` | `snapshot-first triggers: history screen` | OK | Gained `restingHrBpm` baseline + target so 7th HRV baseline day forms leg 2; recomputed to `83`. |
| `daily_score_refresh_test.dart` | `refresh during pending today...` (`L1241-1284`) | **PAUSE** | Renamed and inverted from testing refresh-scoring-today-from-snapshot to asserting a sleep-only day stays unscored (duplicates `t9` and exceeds re-pin shape). |
| `daily_score_refresh_test.dart` | `no-change while away for a day that HAS a score (Juno ruling)` (`L1715-1747`) | **PAUSE** | Renamed and inverted to assert the unscored notice (`findsOneWidget`) instead of giving `persistScore('2026-10-16', dailyScore: 42)` two counted legs; silently drops coverage of Juno's "no deferred notice when a day HAS a score" ruling. |

## 4. `flutter analyze` on Touched Production Files
- **Command:** `flutter analyze lib/src/data/daily_score.dart lib/src/data/daily_score_refresh.dart lib/src/data/daily_score_sync.dart lib/src/data/health_history_store.dart lib/src/features/heart/heart_screen.dart lib/src/features/home/daily_score_screen.dart lib/src/features/home/home_screen.dart`
- **Result:** **FAIL** — exit code `1`, `1 issue found` (69.8s):
  - `warning - The '!' will have no effect because the receiver can't be null. Try removing the '!' operator - lib\src\features\home\home_screen.dart:552:22 - unnecessary_non_null_assertion`
  - Introduced in `9349876d` (`if (row!.scoreSleep == null)` where `row` is already promoted on line 549).

## 5. Verdict & Required Changes

**VERDICT: PAUSE**

All runtime spot-runs pass (`daily_score_min_legs_test.dart`: +21, `daily_score_r70_test.dart` 4 re-pins: +4, `daily_score_background_test.dart`: +30, `daily_score_refresh_test.dart`: +48), and the production implementation enforces the founder's Dec 13, 2026 ruling across engine, store, refresh, sync, Home, Daily Score detail, and Heart. However, three exact items require fixes before S2 can pass:

1. **Fix `flutter analyze` warning in `flutter/lib/src/features/home/home_screen.dart:552`:**
   - Change `if (row!.scoreSleep == null)` to `if (row.scoreSleep == null)` so `flutter analyze` on the 7 touched production files exits 0 with 0 issues.
2. **Restore Juno's ruling test in `flutter/test/daily_score_refresh_test.dart:1715-1747`:**
   - Restore the test name `'no-change while away for a day that HAS a score: no deferred notice at all (Juno ruling)'`.
   - Keep the fixture representing a day that *has* a valid score by passing two counted leg subscores to `bare.persistScore('2026-10-16', dailyScore: 42, scoreHrv: 42, scoreRestingHr: 42)` (or any two valid legs), and restore the assertions that the standing score renders and `find.textContaining('Still no score')` finds nothing. (If legacy-zero-leg no-change coverage is wanted, add it as a separate test case rather than inverting Juno's test.)
3. **Keep `refresh during pending today` within the re-pin shape in `flutter/test/daily_score_refresh_test.dart:1241-1284`:**
   - Do not invert and rename `'refresh during pending today scores immediately from the snapshot data, complete or not'` into a 1-leg refusal test (1-leg refresh refusal is already covered by `t9`).
   - Instead, have the forced capture land a second leg (e.g., `restingHrBpm: 60` on `todayStr`) so the refresh scores today immediately at 2 legs (renormalized mean `74` for `sleepMinutes: 420` + `restingHrBpm: 60`, `scoreHrv` null, `Not counted` ×1), and assert that a subsequent automatic run with drifted sleep at the same leg count leaves `dailyScore` at `74`.
