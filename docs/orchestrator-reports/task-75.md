# Task 75: last Daily Summary task to streak screen (attempt 2)

## Status: NOT VERIFIED. This fails the execution evidence rule.

No Flutter command ran. Each of these was refused by the session's permission mode:

```text
$ flutter --version
This command requires approval
$ cd .../worktrees/task-75/flutter && flutter analyze
This Bash command contains multiple operations. The following part requires approval: flutter analyze
$ flutter analyze --no-pub lib/src/data/offline_sync.dart
This Bash command contains multiple operations. The following part requires approval: flutter analyze --no-pub lib/src/data/offline_sync.dart
$ flutter test test/summary_completion_write_scope_test.dart
This Bash command contains multiple operations. The following part requires approval: flutter test test/summary_completion_write_scope_test.dart
```

So there is no analyze output, no test output, no reproduction of the stall and **no before/after measurement**. The code has not been compiled. Another attempt will hit the same wall until the worker lane is allowed to run `flutter analyze` and `flutter test`.

To verify, from `flutter/`:

```sh
flutter analyze --no-pub
flutter test --no-pub -r expanded \
  test/summary_completion_write_scope_test.dart test/offline_store_hydration_test.dart \
  test/offline_streak_test.dart test/offline_profile_ack_test.dart \
  test/offline_first_paint_regression_test.dart test/weekly_snapshot_cache_wipe_test.dart \
  test/weekly_snapshot_reopen_performance_test.dart test/celebration_delay_repro_test.dart
```

The first test prints the old blob size and encode time next to the new write count, size and time. It writes to an in-memory map, so it does not time device secure storage.

The PR #467 review notes and checks were not read (`gh` needs approval). I read the `orch/task-72` diff and its report.

## Change

All in `flutter/lib/src/data/offline_sync.dart`. `OfflineSyncSnapshot` was one blob holding every log entry and every habit check-in day, re-encoded on each check-in, pull and habits fetch. It is now:

- a small manifest at `offline_sync_snapshot_v1`
- entries by month
- habit check-in days by year
- one key per profile field, plus the roster, categories, notes, blood pressure and calories

A save serializes only the segments that differ from what was last written. Comparing them still walks the history in memory, without encoding it. Nothing is deferred to after the celebration, and there is no sync timeout.

New tests are in `flutter/test/summary_completion_write_scope_test.dart`.

## Where the requirement is not fully met

- **Streak record:** `StreakStore` still encodes the whole record on completion, including every counted day, and `pushStreakRecord` sends that whole blob to the server. Scoping it needs a server protocol change.
- **First save:** a fresh install or login writes every segment once. An upgraded account splits its old blob once, when it is loaded. That is normally app start, but a completion right then would overlap it.
- **Other stores:** I did not trace `HealthHistoryStore` or Energy Battery saves myself. Attempt 1's report found no await of them on this path. The 601,318 and 6,008,404 byte fixtures were not used.
- **Other waits:** the card still waits for each earlier habit's History mirror and reminder projection, which are network calls. If the stall persists after this change, look there.

## Risks

- A save interrupted partway can leave the offline display copy with a mix of old and new months until the next pull. A moved entry could show twice.
- Startup now reads several dozen secure storage keys for a 3-year account instead of one. Time this on a device.
- After a rollback to the old app version, the offline copy reads as empty until the next pull.
