# Task 66: account switching keeps each account's local history

## Status

- **Not compiled, analyzed or run.** This lane refused `flutter analyze`, `flutter test`, `dart`
  and `gh`. Everything below was checked by reading only, and of the 12 binding tests only
  the `health_history_r70`, `session_fence` S1 and `heart_instant_load_screen` B/C1 code was read.
- Before merge, from `flutter/`: `flutter analyze`,
  `flutter test test/account_switch_retention_test.dart`, then full hosted CI, which covers the
  12 binding tests.
- PR #456's review could not be opened, so the invariants were taken from the task text.

## Base

Task #59's code and tests (commit `687de90bf`, directly on this branch's base), unchanged except
as listed here. Its own report is at `687de90bf:docs/orchestrator-reports/task-59.md` and covers
the design, the migration rules and the stores left out.

## The three invariants

All tests are in `test/account_switch_retention_test.dart`, in groups named `invariant 1` to
`invariant 3`.

| Invariant | Fix |
|---|---|
| 1. `HealthHistoryStore.bindToAccount` never relabels rows | Binding a different account empties memory at once and marks the slot as still to be claimed. The next read or save parks the old account's blob first. If parking fails, nothing is saved |
| 2. A failed `_stamp` write is unsettled | The unfenced path no longer swallows errors, and it reads the value back, because `EncryptedFileCache.write` fails silently. The fenced path already returned null and now has a test |
| 3. `_replace` never destroys a commit that lands mid-replace | New `EncryptedFileCache.deleteFenced` checks the fence under the same lock as the delete. If refused, the claim reads what landed and returns or parks it |

Rows that name **no** account are still kept on the first bind. `health_history_r70_test`
requires this.

## Related losses also fixed

- Signing out right after a bind would have deleted the previous account's only copy.
- A save by the previous account still in progress during a switch was refused. It now lands
  under that account before its blob is parked.
- Bringing back a parked blob deleted the parked key unconditionally, so it could remove a newer
  copy parked by another engine. That delete is now conditional too.

## Unchanged

- The warm path with no account known, which the 12 binding tests rely on.
- Logout and session expiry still delete the departing account's history.

## Left open

`bindToAccount` in `HomeDataCache`, `HeartDataCache` and `QuickLogCache` (and
`QuickLogCache.applyLoad`) still relabels without dropping memory, as it did before this work.
The login paths call `clearIfOwnerMismatch`, which does not have this problem. The task limits
invariant 1 to `HealthHistoryStore`.
