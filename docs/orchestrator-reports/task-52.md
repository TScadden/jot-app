# Task 52: account switching wipes local health history

## Status

- The code change and tests are written. **Nothing has been compiled, analyzed or run.**
  `flutter analyze` and `flutter test` were refused in this session ("This command requires
  approval"), so there are no pass counts. Both must run before merge.
- Requirement 3 is **only partly met**. Four stores are fixed. Others with the same wipe are
  listed below, not converted. `RunStore` matters most.
- Logging out still deletes the account's local history. That is existing policy, and I left it.
  See "Logout" below.

Run first:

```
cd flutter
flutter analyze
flutter test test/account_switch_retention_test.dart
flutter test
```

## What changed

Each account's data now has its own key: `<old key>_owner_<sha256 of the email>`. On an account
change the store drops its memory and loads the new account's data. It no longer deletes the
previous account's.

| Store | File |
|---|---|
| Health history, and its capture receipt | `flutter/lib/src/data/health_history_store.dart` |
| Home cache | `flutter/lib/src/data/home_data_cache.dart` |
| Heart cache | `flutter/lib/src/data/heart_data_cache.dart` |
| Quick Log cache | `flutter/lib/src/data/quick_log_cache.dart` |
| Shared key handling and migration | `flutter/lib/src/data/owner_scoped_storage.dart` (new) |

`migration_bundle.dart` reads and writes history at the account's key. The bundle file format is
unchanged. Sync, server contracts and collected data are unchanged.

A small `<old key>_active_owner` record holds the last active account's email, in the same
encrypted storage. Background runs that cannot read the session use it to find the right data.

## Migration of existing data

| Data under the old shared key | Result |
|---|---|
| Names its owner | Moves to that owner, even if another account signs in first |
| Names no owner, account known | Adopted by that account |
| Names no owner, no account known | Left byte-for-byte as it is until an account is known |
| Move cannot be written | Original kept, data still shown, retried on the next load |
| Read fails | Treated as unknown, not empty; nothing is written |

The first row differs from the literal request ("adopted by the currently signed-in owner").
Giving A's named data to B would break the isolation requirement.

Data this build saves while no account is known is marked and never adopted, because it could be
a departed account's late write.

## Logout

Explicit logout (`account_actions.dart:189,190,207,258`) and session expiry (`main.dart:1509,1510,1523,1572`)
call `clear()`. That still deletes the departing account's data, and now only that account's.

So this fix covers a switch **without** a logout, which is what the baseline probe did. A user who
logs out of A, uses B and returns to A will still find A's local history gone. The code comments
state this as a privacy rule ("must leave none of it on device"), so changing it needs a product decision.

The other side of the fix: after a switch without a logout, A's encrypted data stays on the device
until A signs in there and logs out.

## Same wipe, not converted

These also delete one shared key on an owner mismatch.

| Store | Evidence | Why it was left |
|---|---|---|
| `RunStore` | `run_store.dart:490-499`, `:533`, `clear()` | Account deletion erases the shared key only (`eraseDeletedAccount`, `:560`) |
| `WorkoutSyncStore` | `workout_sync_store.dart:640-653`, `:766` | Same deletion path (`:783`) |
| `WaterStore` | `water_store.dart:228-237`, `:318` | Holds unsent sync state; the mismatch wipe is its only erase |
| `HcCoverageStore` | `hc_coverage_store.dart:227-236`, `:377` | Read marks only; losing them causes a re-read, not data loss |

`RunStore` is the serious one: `main.dart:1691-1693` calls it local-only, so a switch loses the runs
for good. Moving it to per-account keys without also reworking account deletion could leave a
deleted account's GPS routes on the device. I did not want to make that change without being able to
run its tests. It should be the next task.

These have the same kind of wipe and are also unchanged:

- `TodaySummaryCache` (`today_summary.dart:1082`)
- `TodayPlanStore` (`today_plan_store.dart:274`)
- `CoachMemoryStore` (`coach_memory_store.dart:607`)
- `MigraineAttackStore` (`migraine_attack_store.dart:622`)
- `KnowledgeExtractionStore` (`knowledge_documents.dart:502`, through `load`)
- `OnboardingStore` (`onboarding_store.dart:400`)
- Food history (`food_screen.dart:597`)
- Tips cache (`tips_tricks_screen.dart:134`)
- Deleted-counter ids in `SettingsStore` (`settings_store.dart:706`)

I did not check which of these can be restored from the server.

## Related but different, not changed

| Store | Evidence | Difference |
|---|---|---|
| `LabsOfflineCache` | `labs_offline_cache.dart` `_readEntries`; `patterns_cache_session.dart:203,294` | No mismatch wipe of its own. Entries are tied to one login session and erased when it ends |
| `PatternSurfaceStore`, `CorrelationInsightStore` | `patterns_cache_session.dart:203,215-216,290-292` | Have a mismatch wipe, but are also erased by the same session teardown |
| `EnergyBatteryStore` | `energy_battery_store.dart:672-682` | The delete is part of a revocation protocol with epochs |
| `HeartDaySeriesStore`, `HeartDayDetailStore` | `heart_day_series_store.dart:489`, `heart_day_detail_store.dart:625` | One file per day plus an index, not one shared value |
| `StreakStore`, `GemService`, `BadgeService`, `CosmeticsService` | `streak_store.dart:166`, `gem_service.dart:503`, `badge_store.dart:397`, `cosmetics_service.dart:403` | Claim-based reward state; gems and badges also hold pending grants |
| `OfflineSyncSnapshot`, `HabitLogOutbox`, `SummaryCompletionJournal` | `offline_sync.dart:202-203` | Sync state |
| `LogEntryOutbox`, `OnboardingSyncOutbox`, `MedicationChangeEventOutbox`, `DailyScoreSync`, `LeanTestSessionStore` | `main.dart:1681,1708,1715,1733,1756` | Unsent work dropped on purpose for another account; changing it changes sync |
| `WeeklySnapshotCache`, `DailyScoreRefreshOwner` | `weekly_snapshot_cache.dart:134`, `daily_score_refresh_owner.dart:368` | Memory only |

## Tests

New: `flutter/test/account_switch_retention_test.dart`

- **A → B → A:** 30 and 1,095 rows, compared row by row, in one session and across restarts. One
  case uses the real encrypted file cache. B sees zero dates.
- **Migration:** every row of the migration table above, plus unowned data from this build.
- **Isolation:** while B is active, A's key is never read and its bytes never change. A background
  load with no known account does not fall back to A. B signing out deletes only B's data.
- **Home, Heart and Quick Log:** A → B → A, and migration of a named shared value.

Existing test files were updated to the new keys. Where one asserted that the previous account's
data was deleted, it now asserts the data is kept. Three `reads == 1` checks in
`history_owner_atomic_r2_test.dart` were removed because a load now reads several keys; two of
them became checks that A's data is still on disk.
