# Task 69 — account switching in Tabs

The worktree already contained a version of the task 68 implementation. I added a check against stale plain-storage parking, compared the original bytes before unfenced swaps and stamps, and verified fenced restores by reading them back. Health history and capture receipts, home, heart, quick logs, migraine attacks and runs keep the last active blob available for immediate reads. Switching parks the old bytes under a hashed owner key and verifies them before replacing the shared slot. Logout still clears the departing account.

## Regression coverage

The five numbered groups in `flutter/test/account_switch_retention_test.dart` cover the following cases.

1. Warm as A, bind B, persist. The bind drops A’s in-memory state immediately. The next save first claims B’s slot. B has zero A rows and the parked bytes match A’s original blob.
2. A refused fenced stamp, throwing plain write or silent plain write failure leaves the claim unsettled. Both paths check the stored result.
3. A commit after the empty replacement survives conditional cleanup. Backends with fenced writes alone keep the empty record.
4. Parking captures the destination fence before validating the active fence. The tests race both the park and the replacement and check recoverability.
5. Separate release and _emptyFor tests inject commits after reading and after parking. Release leaves the winning record active and does not retry deletion against a new session. Unreadable state cannot authorize a delete.

Encrypted storage checks the fence under the file lock. Plain storage has no native compare-and-delete. Its exact-value check and deletion share a per-key queue with active writes in the writer isolate. This assumes plain storage writers use that queue. An independent writer bypassing it during the underlying delete would require a conditional operation in the storage backend.

## Local execution

I ran these commands sequentially from `flutter/` with `$HOME/flutter-sdk/bin` on PATH. The transcript shows analyzer output and the final count line from each test run, omitting per-test progress.

```text
$ flutter analyze --no-pub
Analyzing flutter...
No issues found! (ran in 22.7s)
$ flutter test --no-pub -r expanded -j 1 test/account_switch_retention_test.dart test/history_owner_atomic_r2_test.dart test/home_data_cache_c02b_foreign_test.dart test/encrypted_file_cache_v4_test.dart
00:13 +87: All tests passed!
$ flutter test --no-pub -r expanded -j 1 test/health_history_r70_test.dart test/r19c_instant_render_test.dart test/session_fence_test.dart test/advocate_documents_signout_test.dart test/bandit_tap_replay_test.dart test/heart_instant_load_screen_test.dart test/wear_companion_sync_test.dart
01:06 +94: All tests passed!
$ flutter test --no-pub -r expanded -j 1 test/history_owner_atomic_test.dart test/owner_warm_gate_test.dart test/logout_bounded_sync_test.dart test/register_owner_claims_test.dart
00:37 +18: All tests passed!
```

All 199 tests passed with zero failures. The seven files with earlier CI failures accounted for 94 passes. Hosted full-suite CI and review remain pending. Merge requires green CI and consistent passing result_summary and review_notes.
