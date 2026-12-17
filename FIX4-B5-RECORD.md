# FIX4 B5 record: forward-merge and full verification (Phase 5)

Branch `crew/energy-battery-fix4`, started at `f27a470d` (verified). Flutter 3.47.7 / Dart 3.13.5.

## 1. Forward-merge
`origin/crew/integration-100274` (head `b36bd3c6`, merge-base `bbfe9445`) merged as `cf238710`. **No conflicts.** Git auto-merged
`health_history_sync.dart`, `daily_score_background.dart` and `home_screen.dart`; no hand resolution, nothing to record. Battery
suites after the merge are green (section 2), which shows the capture seam and the shipped min-legs score compose.

## 2. Battery suites per timezone configuration
Method, Mountain: system timezone (Mountain Standard Time, probe printed offset `-7:00:00`), plain `flutter test <file>`.
Method, UTC: `TZ=UTC flutter test <file>` from Git Bash; a probe test printed `timeZoneOffset = 0:00:00`, so the offset really was zero.
(A first attempt from PowerShell hung and was discarded; no result from it is claimed.)

| Suite | Mountain | UTC |
|---|---|---|
| energy_battery_revocation_test | 23/23 | 23/23 |
| energy_battery_capture_test | 5/5 | 5/5 |
| energy_battery_engine_test | 21/21 | 21/21 |
| energy_battery_isolation_test (baseline) | 9/9 | 9/9 |
| energy_battery_morning_test | 14/14 | 14/14 |
| energy_battery_store_test | 23/23 | 23/23 |
| energy_battery_widget_test | 14/14 | 14/14 |
| six pinned suites total | 86/86 | 86/86 |

## 3. Regression set
Disclosure: the "Dec 13 44-file set" list is not recorded in the repo or the packets I could reach, and the two named score-leg files
(`energy_battery_score_legs_test.dart`, `daily_score_engine_characterization_test.dart`) do not exist at any ref. I substituted a derived
set: every `*_test.dart` that references health_history_sync, account_actions, daily_score, score_morning, morning_score, spike, heart_
or energy_battery (excluding the battery files above): **131 files**, a superset of the score-legs coverage (includes
`daily_score_min_legs_test`, `daily_score_*`, `score_*`, `heart_*`, `*spike*`). Run once in Mountain on the merged head:
**+2004 passed, -24 failed.**

Failures were matched against the unmodified base head `b36bd3c6` (separate worktree, the 9 failing files rerun): **23 failures, same
test names**. Pre-existing on base (23, identical names): daily_score_paint_first (5), daily_score_zero_read_r1 (1), gem_pill_fit (2),
hc_background_sync (1), healthkit_sdnn_score_chunk7 (1), report_founder_fixtures (4), score_provisional_starved (6), tools_r48b (3).
The 24th, `resume_union_adoption_test` R8, timed out at 30 s inside the 22-minute full-set run; it passes 10/10 on three isolated reruns
on the merged head and on base. Load flake, not a regression. **Regressions caused by this branch: zero.**
Not run: the regression set in UTC (battery suites only, per the packet).

## 4. Mutation checks (revocation file, `energy_battery_store.dart` restored by `git checkout`, blob hash `5c8acdb7` before and after each)
- **M1 drop the session-fence carry** (`admitCapture` compares and warms against the current fence instead of the admission): 3 fail, all r1:
  r1c, r1d2, r1e. Killed.
- **M2 break lock recovery** (takeover never succeeds): 7 fail, all r2: r2a, r2a2, r2b, r2c, r2g, r2h, r2d-guard. Killed.
- **M3 swallow the epoch-publication failure** (catch returns the fence without writing the marker): 3 fail, all r3: r3a, r3b, r3c. Killed.

## 5. Analyze
`flutter analyze` on the 10 touched lib files and 7 battery test files: **No issues found.**

## 6. Marker
`energy_battery_v1` is defined at `flutter/lib/src/data/energy_battery_store.dart:72` (`BatteryDaySummary.currentVersion`) and consumed on
the live read path at `:124` (`BatteryDaySummary.fromJson` rejects any other version when stored blobs are decoded), with write-side
checks at `:900`, `:922`, `:974`. Nothing added.

## Fences
Finding 2 untouched; no Daily Score, Spikes or Heart edits; no database, server, permission or Shorebird change; no PR.
