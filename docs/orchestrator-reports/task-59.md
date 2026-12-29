# Task 59: account switching keeps each account's local data

## Status

- Code and tests are written. **Nothing here has been compiled, analyzed or run.** This lane
  refused `flutter analyze` and `flutter test` ("This command requires approval"). The 12 tests
  that failed in attempt 1 were checked by reading only, and not all of them in full.
- Run before merge, from `flutter/`: `flutter analyze`,
  `flutter test test/account_switch_retention_test.dart`, then `flutter test`.
- **Logout and session expiry still delete the departing account's local data.** See below.
- Requirement 3 is met for the stores in the first table. Others are listed with the reason
  they were left.

## Design

The old shared key stays as the **active slot**: it holds the last active account's data. Every
other account's data is parked, byte for byte, under `<key>_owner_<sha256 of the email>`
(`lib/src/data/owner_slot.dart`).

- **Instant load:** a warm with no known account reads the same key as before, so it paints.
- **Account change:** memory is dropped at once. The old blob is parked and read back, and only
  then is the slot replaced with the new account's own data.
- **Parking fails:** the slot is left alone, saves are held back, and the change is retried.

| Store | Data with no recorded owner |
|---|---|
| `HealthHistoryStore` and its capture receipt | Adopted by the first known account |
| `HomeDataCache`, `HeartDataCache`, `QuickLogCache` | Adopted by the first known account |
| `RunStore` (no server copy) | Discarded, as before |
| `MigraineAttackStore` (no server copy) | Discarded, as before (an existing test requires it) |

Deleting an account also erases runs parked for it.

## Migration

| Data under the old shared key | Result |
|---|---|
| Names no owner, account known | Adopted, and the owner is recorded on disk |
| Names no owner, no account known | Painted, left adoptable, adopted once an account is known |
| Names its owner | Goes to that owner, even if another account signs in first |

The last row differs from the literal request ("adopted by the currently signed-in owner").
Giving A's named data to B would break isolation.

Data this build saves with no account known is marked `unverifiedOwner` and never adopted. It
could be a departed account's late write, and `health_history_r70_test` requires it to be dropped.

## Decision needed: logout

`clear()` runs on logout (`account_actions.dart`, `_clearDefaultCaches`) and on session expiry
(`main.dart`, `_onSessionExpired`). Code comments state this as a privacy rule ("must leave none
of it on device"), so I left it. It now deletes only the departing account's data.

So this fixes a switch **without** a logout. Someone who logs out of A, uses B and returns to A
still finds A's health history gone. Runs are not cleared at logout, so they now survive.

## Audit: not changed

| Store | Difference |
|---|---|
| `WaterStore` | Its blob includes unsent sync state. Account deletion does not erase it, so parking would leave a deleted account's data behind. **Its entries are local-only and a switch still loses them; this should be the next task.** |
| `WorkoutSyncStore`, `HcCoverageStore` | Control what sync creates or re-reads |
| `LogEntryOutbox`, `OnboardingSyncOutbox`, `MedicationChangeEventOutbox`, `DailyScoreSync`, `LeanTestSessionStore`, `OfflineSyncSnapshot` | Unsent work or sync state |
| `CoachMemoryStore` | Same wipe, but with its own epoch and mirror rules, and the migration import writes its key directly. Facts are lost on a switch |
| `KnowledgeExtractionStore` | Same wipe, but a different owner field and a shared load path. Local text edits are lost on a switch |
| `TodayPlanStore`, `TodaySummaryCache` | Same wipe, but the data is only valid for one day |
| Food history, Tips, `OnboardingStore`, `SettingsStore` identity | Owner kept in a separate key, over one or more value keys |
| `HeartDaySeriesStore`, `HeartDayDetailStore` | One file per day plus an index |
| `LabsOfflineCache` | No mismatch wipe; entries are tied to one login session |
| `PatternSurfaceStore`, `CorrelationInsightStore` | Same wipe, but also erased by the session teardown |
| `EnergyBatteryStore` | The delete is part of a revocation protocol |
| `StreakStore`, `GemService`, `BadgeService`, `CosmeticsService` | Claim-based reward state |
| `WeeklySnapshotCache`, `DailyScoreRefreshOwner` | Memory only |

## Tests

`test/account_switch_retention_test.dart` covers:

- A → B → A with 30 and 1,095 rows, compared row by row, in one session and across restarts,
  plus a 30-row run through the encrypted file cache.
- Each migration row above, storage failures, and isolation while B is active.
- The same switch for Home, Heart, Quick Log, Runs and Migraine.

Two existing tests changed:

- `history_owner_atomic_r2_test`: its fake now counts only reads of the history key, because an
  account change also reads the parked keys. The `reads == 1` checks are unchanged.
- `home_data_cache_c02b_foreign_test`: its fake counts only writes to the active key, and it now
  also checks that A's data is kept.

No sync, server or data-collection code changed. Handling of biometric zeros is unchanged.
