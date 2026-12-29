# Task 68: account switching keeps each account's local history

## Status: code written, required local checks NOT run

**`flutter analyze` and the focused tests were never run, so this delivery does not meet the task's
execution requirement.** By the task's own rule that is an automatic fail until someone runs them.

What was tried, from the worktree root, and the full output each time:

| Command | Output |
|---|---|
| `flutter --version` | `This command requires approval` |
| `flutter analyze` | `This command requires approval` |
| `flutter test test/owner_warm_gate_test.dart` | `This command requires approval` |
| `flutter analyze lib/src/data/owner_slot.dart test/account_switch_retention_test.dart` | `This command requires approval` |
| `which flutter` | exit code 1, so `flutter` is not on this lane's `PATH` either |

Task #66 reported the same refusal. Filing the task again will not help until the lane allows
`flutter` and has it on its `PATH`.

Everything below was checked by reading only. The code has not been compiled.

To run, from `flutter/`:

    flutter analyze
    flutter test test/account_switch_retention_test.dart
    flutter test test/encrypted_file_cache_v3_test.dart test/encrypted_file_cache_v4_test.dart
    flutter test test/history_owner_atomic_test.dart test/history_owner_atomic_r2_test.dart
    flutter test test/home_data_cache_c02b_foreign_test.dart
    flutter test test/health_history_r70_test.dart test/session_fence_test.dart
    flutter test test/advocate_documents_signout_test.dart test/heart_instant_load_screen_test.dart
    flutter test test/wear_companion_sync_test.dart

`bandit_tap_replay` and the r19c account-binding tests are also in the binding list. Full hosted CI
must be green before merge.

## Base

The code and tests of task #66 (commit `87cf455ed`, whose parent is this branch's base), plus the
changes below. The reviews of PRs #456 and #459 could not be opened (`gh` was refused), so the
invariants come from the task text.

## The five invariants

Tests are in `test/account_switch_retention_test.dart`, in groups named `invariant 1` to
`invariant 5`.

| Invariant | Where | Origin |
|---|---|---|
| 1. `bindToAccount` never relabels rows | `HealthHistoryStore.bindToAccount` | task #66, unchanged |
| 2. A failed stamp is unsettled | `OwnerSlot._stamp` | task #66, unchanged |
| 3. A commit landing mid-replace survives | `OwnerSlot._replace`, `EncryptedFileCache.deleteFenced` | task #66, unchanged |
| 4. A stale claimant never overwrites a newer parked history | `OwnerSlot._park` | new |
| 5. Sign-out never destroys a concurrent commit | `OwnerSlot.release`, `_emptyFor` | new |

### Invariant 4

`_park` now works in this order:

1. Read the parked record's fence.
2. Check that the active slot still carries the fence the caller read.
3. Write the parked key, conditional on the fence from step 1.

Checking the slot alone would leave a gap between the check and the write. A newer copy parked
before step 1 must have moved the slot, so step 2 sees it. One parked after step 1 makes step 3
refuse. In both cases the claim reads the slot again, up to three attempts, and then reports
unsettled.

### Invariant 5

- After parking a foreign blob, `release` deletes the slot only if it still carries the fence that
  was read. If that is refused, it reads again: another account's commit is parked, and the
  departing account's own commit is deleted.
- On storage with a conditional delete, which includes the production encrypted cache, this check
  now runs on every sign-out of a known account. Before, a caller that believed it owned the slot
  deleted it without looking. The cost is one extra read of the slot.
- Fenced storage without a conditional delete, as some existing tests set up, gets a conditional
  empty write. The stores' post-delete fence refresh now accepts that empty record as deleted.

## Limits

- **Stores without fences.** Quick Log, Runs and Migraine use plain secure storage, which has no
  conditional operations. There, `release` compares the value again just before deleting, which
  narrows the gap but cannot close it. `claim` does not re-check.
- **Sign-out with an unreadable slot** still deletes it, so the departing account's data is not left
  behind.
- **`bindToAccount` in the Home, Heart and Quick Log caches** still relabels without dropping
  memory, as before this work. The task limits invariant 1 to `HealthHistoryStore`.

## Unchanged

- Reads made before any account is known, which the 12 binding tests rely on.
- Logout and session expiry still delete the departing account's history.
