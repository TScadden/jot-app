# Task 72: last Daily Summary task to streak screen

## Status: NOT VERIFIED

**No Flutter command ran. This does not meet the execution evidence rule.** In this session `which flutter dart` found nothing (exit code 1), and `flutter --version` and `flutter analyze --no-pub` were both refused with:

```text
This command requires approval
```

So the code has not been compiled, analyzed or tested, and the stall has not been reproduced by execution. The cause below comes from reading the code. The claims that the new tests fail on the old code are also reasoned, not observed.

Run this from `flutter/` before merging:

```sh
flutter pub get --offline
flutter analyze --no-pub
flutter test --no-pub -r expanded \
  test/summary_completion_stall_test.dart test/celebration_delay_repro_test.dart \
  test/celebration_delay_grants_test.dart test/celebration_present_repro_test.dart \
  test/daily_summary_race_test.dart test/today_summary_r35_test.dart \
  test/today_summary_sheet_reload_test.dart test/today_plan_instant_tap_test.dart \
  test/dad_field_reports_test.dart test/habit_daily_reminder_projection_test.dart \
  test/summary_completeness_test.dart test/midnight_grace_test.dart \
  test/midnight_grace_c2_guard_test.dart test/streak_p0_acceptance_test.dart \
  test/streak_store_test.dart test/offline_streak_test.dart \
  test/offline_store_hydration_test.dart test/feeling_checkin_r21_test.dart
```

To confirm the tests catch the bug, run the first two files with the `flutter/lib` changes reverted.

## The path

1. A habit tap enters the card's `_actionChain`, then `setHabitCompleted` sends `POST /api/habits/log`. A medication tap goes to `stageMedicationTap`, which takes the session lock and writes the outbox.
2. `onPlanActionLanded` queues a Home completion evaluation. It tries local evidence first, then falls back to a full sync pull.
3. `SummaryCompletionWatcher` reads its marker, writes the completion journal, records the streak and writes the marker.
4. `_presentCompletion` projects gem lines (at most 300 ms), holds the celebration, and the root presenter pushes the streak screen. The streak push and gem claims run behind it.

## What it waited for

| Wait | Where | Grows with |
|---|---|---|
| Each earlier habit's History mirror (full pull and POST), reminder projection (up to 10 s) and any reload already running | card `_actionChain` | tasks tapped × history |
| An earlier task's or a resume's network evaluation, including a full pull | Home `_completionEvalChain` | history |
| The session lock, held while the entire offline snapshot was encoded and written | `_saveOfflineSnapshot`, `_saveHabitDisplaySnapshot` | history |
| Encoding the entire offline snapshot on the main isolate, just before the trigger | `applyConfirmedHabitLog` | history |
| A full pull before staging, when the check-in is the last task | `_commitRanking` | history |

The third and fourth rows are the whole-history persist. The store is `offline_sync_snapshot_v1` (147,941 bytes in the 3-year baseline), not `health_history_store_v1`.

**Differences from the evidence pack.** I found no await of `HealthHistoryStore._persistSnapshot`, `persistScore`, `DailyBiometricsSync.syncAfterCapture` or an Energy Battery save on this path. They could still compete for CPU, which I did not measure. The PR #462 settle-wait and reload code is not in this branch, so I could not assess it. I left those stores alone.

## The fix

- **Card:** the next habit write starts when the previous check-in lands. History writes and reminder projections stay in order.
- **Home:** a landed task is evaluated from local evidence immediately, even while a network evaluation is running. The watcher rechecks just before firing, so only one evaluation can fire.
- **Session lock:** only the owner-checked memory update happens under the lock. The snapshot write follows after release.
- **Check-in roster:** the update is memory only before the trigger. The snapshot is written after the History mirror.
- **Durability:** the celebration now requires a confirmed journal write (at most 21 days of completions) or, failing that, a confirmed streak record write. Previously both could fail and it still celebrated. If both fail, nothing is shown and the next trigger retries.
- **Check-in as last task:** the pull that checks for duplicates is limited to 2 seconds once today's entries are known.

## Tests added

`test/summary_completion_stall_test.dart` uses the baseline's 1,095-day log and note input:

- no whole-history write before the completion trigger, and the snapshot is saved afterwards
- the session lock is free while a snapshot write is stalled
- overlapping evaluations fire once
- a 3-year streak celebrates on a journal write under 1 KB
- nothing is celebrated until a write succeeds, then the retry works

`test/celebration_delay_repro_test.dart` gains a Home test. It has 1,095 days of logs and health history, two habits, and every pull stalled after the first tap. The streak screen must appear with the streak record on disk and no history or snapshot write. Its health rows leave out the baseline's spike events.

The 2-second check-in limit has no new test.

## Risks to review

- **Duplicate check-in:** if the pull takes over 2 seconds and another device already checked in today, a second check-in can be saved. A failed pull already behaves this way.
- **Offline display copy:** if the app dies before the History mirror finishes, an offline restart can show that habit as open until the next pull. The server check-in and the journaled completion are unaffected.
- **Remaining network wait:** the last habit still waits for its own `POST /api/habits/log`, because a refused habit must not celebrate.
- **Not changed:** creating or deleting a habit still writes the snapshot under the session lock (`_changeSavedHabitRoster`).
