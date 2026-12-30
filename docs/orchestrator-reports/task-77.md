# Task 77: last Daily Summary task to streak screen (attempt 3)

## Status: BLOCKED. Stopped under the toolchain rule.

This lane could not run `flutter analyze` or `flutter test`. No app code was changed, the stall was not reproduced, and there are no before or after measurements. This report is the only file added.

## Toolchain

**Toolchain path used: none.** `which flutter dart` printed nothing and exited 1, so neither is on `PATH`. I could not look for an SDK elsewhere: searching outside the worktree is blocked.

Commands and their output, from the worktree root (`/home/orchestrator/orchestrator/worktrees/task-77`):

```text
$ which flutter dart
Exit code 1

$ flutter --version
This command requires approval

$ flutter analyze --no-pub
This command requires approval

$ flutter test --no-pub test/offline_streak_test.dart
This command requires approval
```

The last two were refused before running, so their working directory made no difference. A real run needs to be from `flutter/`.

## Needed before another attempt

1. A Flutter SDK installed for the worker lane, with its path on `PATH` or given in the task.
2. Permission for the lane to run `flutter pub get`, `flutter analyze` and `flutter test`.
3. Permission for `gh pr view`, or the review notes pasted into the task.

Attempts 1 and 2 report the same refusal of Flutter commands. Sending the task again without items 1 and 2 will end the same way.

## What was read

- Read: the reports on `orch/task-72` and `orch/task-75`, and the file lists of both commits.
- Not read: the code diffs, and the review notes for PR #467, PR #470 and baseline PR #452. `gh pr view` was refused.

## Notes for the next attempt

These come from the earlier reports and `git log`. I have not checked them against the code.

- `orch/task-75` branches from the same base as `orch/task-72` (`b87efd649`) and does not include it. Attempt 2 changed only `offline_sync.dart` and added one test, so it lacks attempt 1's changes to lock scope and completion ordering.
- Attempt 2's report says that saving still compares the whole history in memory, that `StreakStore` still encodes its whole record on completion, and that `pushStreakRecord` sends that whole record to the server. It says scoping this needs a server protocol change. The requirement of no whole-history serialization on the completion path has to cover it.
- Attempt 2's report also says each earlier habit's History mirror and reminder projection are still awaited. These are network calls.
- Attempt 1's report puts the offline snapshot (`offline_sync_snapshot_v1`) at 147,941 bytes in the 3-year baseline, and says it, not `health_history_store_v1`, is the store written on this path. The task quotes 601,318 bytes for the 3-year store. Check which store that figure measures before using it as the "before" number.
