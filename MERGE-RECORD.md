# VC 100272 forward-merge record

Release 100273 base repair for Packages A, B, and C.

| Ref | SHA |
| --- | --- |
| `origin/main` at branch creation | `522ab132008fa66bacdb7487b88b91547fb05763` |
| `origin/crew/batch-100272-integration` ship head | `aa9df55c1ad0e538b6d347f76bf698e7a153975e` |
| Merge base | `408f50ec9ea636b83fe8672d2b03688eab65db29` |
| Two-parent merge commit and test head | `f73ef36ace8e7da432885d82dc6c72937f824acb` |

The merge on `crew/forward-merge-100272` completed with zero conflicts. Its first parent is the recorded `origin/main` and its second parent is the VC 100272 ship head.

The observations below describe the original merge at the recorded test head. Fix round 1 documents the subsequent restorations.

- Every tracked path outside `.github/workflows/` has the same Git content as the ship head.
- `.github/workflows/` and `.github/scripts/baseline_gate.py` match `origin/main`. Only `flutter-pr-check.yml`, `ios-build.yml`, and `play-internal-release.yml` differ from the ship tree.
- Both parents use `1.0.0+1` in `flutter/pubspec.yaml`. The merge retains the ship head's manifest and lockfile, including the additive local `wear_bridge` dependency. Main has no manifest or lockfile edits after the merge base. The shipped Wear `versionCode` is `1100272`. The phone build receives VC `100272` through the production build input.
- The ship tree already removes the GitHub issue templates, Dependabot configuration, and pull request template. The lineage merge carries those removals.

## Local evidence

Initial C: free space was 7,185,711,104 bytes. Flutter 3.47.7 and Dart 3.13.5 ran from `flutter/` with `TEMP` and `TMP` set to `C:\Users\tyson\codex-work\forward-merge-100272\tmp` and `TZ` unset. The Dart probe reported Windows `Mountain Standard Time`, December UTC−07:00 (MST), and July UTC−06:00 (MDT), consistent with America/Denver.

`flutter pub get --enforce-lockfile` succeeded with the committed lockfile.

`flutter analyze --no-pub` exited 0 with `No issues found!`.

`flutter test --no-pub --machine --concurrency=3` exited 0 for the 38 paths below. The machine report counted **601 passed, 0 failed, 0 skipped, and 0 suite-load errors**.

| Slice | Files | Passed | Failed | Skipped |
| --- | ---: | ---: | ---: | ---: |
| watch_refresh | 1 | 40 | 0 | 0 |
| spike_input_send | 1 | 17 | 0 | 0 |
| spike_input_corpus | 1 | 21 | 0 | 0 |
| Daily biometrics sync (`hr_spike_summary`) | 1 | 23 | 0 | 0 |
| daily_score_sync | 1 | 51 | 0 | 0 |
| wear_companion_sync | 1 | 25 | 0 | 0 |
| Habits | 7 | 107 | 0 | 0 |
| today_summary | 3 | 91 | 0 | 0 |
| Knowledge documents | 4 | 31 | 0 | 0 |
| Settings | 20 | 215 | 0 | 0 |

The DailyBiometricsSync slice ran inside `hr_spike_summary_test.dart`. All four cases in its named group passed. The knowledge documents and settings slices share `settings_docfix_knowledge_test.dart` and `settings_r65_knowledge_test.dart`. The unique run total counts each file once. The habits slice uses the existing suites at the ship head. Package A reconciliation tests are on their own branch.

All test paths below are relative to `flutter/test/`.

| Test file | Passed | Failed | Skipped |
| --- | ---: | ---: | ---: |
| `connect_ai_premium_gate_settings_test.dart` | 1 | 0 | 0 |
| `daily_score_settings_bg_test.dart` | 3 | 0 | 0 |
| `daily_score_sync_test.dart` | 51 | 0 | 0 |
| `docfix_knowledge_service_test.dart` | 8 | 0 | 0 |
| `habit_daily_legacy_failfirst_test.dart` | 2 | 0 | 0 |
| `habit_daily_reminder_projection_test.dart` | 17 | 0 | 0 |
| `habit_toggle_error_copy_test.dart` | 13 | 0 | 0 |
| `habits_cache_epoch_test.dart` | 3 | 0 | 0 |
| `habits_mosaic_screen_test.dart` | 23 | 0 | 0 |
| `habits_mosaic_test.dart` | 19 | 0 | 0 |
| `habits_time_100137_test.dart` | 30 | 0 | 0 |
| `hr_spike_summary_test.dart` | 23 | 0 | 0 |
| `knowledge_extraction_store_load_failure_test.dart` | 3 | 0 | 0 |
| `lab_settingsgear_test.dart` | 5 | 0 | 0 |
| `settings_apple_test.dart` | 7 | 0 | 0 |
| `settings_customize_groups_test.dart` | 6 | 0 | 0 |
| `settings_docfix_knowledge_test.dart` | 3 | 0 | 0 |
| `settings_opening_sound_test.dart` | 6 | 0 | 0 |
| `settings_r29_test.dart` | 42 | 0 | 0 |
| `settings_r30_editors_test.dart` | 9 | 0 | 0 |
| `settings_r30_google_test.dart` | 8 | 0 | 0 |
| `settings_r30_navlabels_test.dart` | 6 | 0 | 0 |
| `settings_r30_notifications_test.dart` | 13 | 0 | 0 |
| `settings_r37_counters_test.dart` | 18 | 0 | 0 |
| `settings_r51_connstate_test.dart` | 14 | 0 | 0 |
| `settings_r64_advocate_collapse_test.dart` | 6 | 0 | 0 |
| `settings_r65_knowledge_test.dart` | 17 | 0 | 0 |
| `settings_system_back_test.dart` | 9 | 0 | 0 |
| `settings_w3_context_hint_test.dart` | 19 | 0 | 0 |
| `shared_entry_settings_test.dart` | 1 | 0 | 0 |
| `spike_input_corpus_test.dart` | 21 | 0 | 0 |
| `spike_input_send_test.dart` | 17 | 0 | 0 |
| `sync_settings_post_grant_test.dart` | 22 | 0 | 0 |
| `today_summary_c07_med_outbox_test.dart` | 8 | 0 | 0 |
| `today_summary_r35_test.dart` | 80 | 0 | 0 |
| `today_summary_sheet_reload_test.dart` | 3 | 0 | 0 |
| `watch_refresh_test.dart` | 40 | 0 | 0 |
| `wear_companion_sync_test.dart` | 25 | 0 | 0 |

GitHub's Flutter PR check and the separately scheduled Vera sign are the merge gates.

## Fix round 1 (post NO SIGN)

The ship branch's revert `1faec168` (`revert: undo the wholesale main merge 51ea0dec`) rode the three-way merge. It removed five GitHub configuration files from main and backed out main's legacy Android sync fix across four files. The original record disclosed the GitHub removals and omitted the Android regression. This round restores all nine paths from main at `522ab132008fa66bacdb7487b88b91547fb05763`.

GitHub configuration and templates (5)

- `.github/ISSUE_TEMPLATE/bug_report.yml`
- `.github/ISSUE_TEMPLATE/config.yml`
- `.github/ISSUE_TEMPLATE/feature_request.yml`
- `.github/dependabot.yml`
- `.github/pull_request_template.md`

Legacy Android app (4)

- `app/src/main/java/com/notel/notel/data/preferences/NotelPreferences.kt`
- `app/src/main/java/com/notel/notel/data/repository/ReminderRepository.kt`
- `app/src/main/java/com/notel/notel/data/repository/UserListRepository.kt`
- `app/src/main/java/com/notel/notel/data/sync/SyncManager.kt`

The four Kotlin files preserve main's merge-on-pull sync fix from `a67fd53b`, including deletion tombstones, the profile-push retry flag, and `SyncManager` merge logic.

### Verification

The `.github/` and `app/` diff against main was empty.

```text
$ git diff --exit-code 522ab132 -- .github/ app/
[no output, exit 0]
```

The name-status diff against the VC 100272 ship head contained exactly 13 paths.

```text
$ git diff --name-status aa9df55c
A	.github/ISSUE_TEMPLATE/bug_report.yml
A	.github/ISSUE_TEMPLATE/config.yml
A	.github/ISSUE_TEMPLATE/feature_request.yml
A	.github/dependabot.yml
A	.github/pull_request_template.md
A	.github/workflows/flutter-pr-check.yml
M	.github/workflows/ios-build.yml
M	.github/workflows/play-internal-release.yml
A	MERGE-RECORD.md
M	app/src/main/java/com/notel/notel/data/preferences/NotelPreferences.kt
M	app/src/main/java/com/notel/notel/data/repository/ReminderRepository.kt
M	app/src/main/java/com/notel/notel/data/repository/UserListRepository.kt
M	app/src/main/java/com/notel/notel/data/sync/SyncManager.kt
```

`git diff --quiet aa9df55c -- flutter/` exited 0. The entire `flutter/` tree, including the shipped `WearBridge.kt` relocation, matches the ship head. The original Flutter slice tallies of 601 passed, 0 failed, 0 skipped, and 0 suite-load errors still apply. The Flutter suites were not rerun for this restoration.

The legacy compile check was not run in this round because Gradle's disk usage triggered the previous BLOCKED-DISK stop. This change touches no Flutter source, and the entire `flutter/` tree matches the ship head. The PR's own checks cover the branch.
