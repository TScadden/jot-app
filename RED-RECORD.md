# B1 fail-first record

- Base and fetched `origin/main` were both `522ab132008fa66bacdb7487b88b91547fb05763`.
- The run used the unchanged Flutter application and dependency files with the new tests, in-memory secure storage, and mock HTTP responses.
- Windows used the `Mountain Standard Time` zone. The Dart probe reported `TZ=[unset]` and `December local offset=-07:00 Mountain Standard Time` (Denver, MST).
- In `flutter/`, with `TEMP` and `TMP` set to `C:\Users\tyson\codex-work\advocate-docs-signout\tmp`, ran `flutter test --no-pub --reporter expanded test/advocate_documents_signout_test.dart` using Flutter 3.47.7 and Dart 3.13.5.

The runner exited 1 with **6 expected failures and 1 pass**.

| Case | Base result | Observed behavior |
| --- | --- | --- |
| a1 | RED | A reached Home with two documents in the pull. Both texts and the owner-stamped blob were absent. Settings was never mounted. |
| a2 | RED | Logout removed A's text from memory and disk. B reached Home but made zero document bytes or extraction requests. B's text and blob were absent. |
| a3 | RED | Releasing A's held bytes response after B loaded wrote A's text into B's memory and blob. Releasing A's held extraction response after a new A session also repopulated memory and disk. Fresh loads recovered both writes. Separately, a disk read that had captured A's blob before `clear()` repopulated memory after deletion. Disk and the next fresh load were empty in that read-only interleave. |
| a4 | RED | B's restored session reached Home without checking the extraction blob's owner. A's text remained in memory and on disk. |
| a5 | RED | Mock counts for the same ID were 0 bytes fetches before Settings, 1 while the response was held with Settings open, and 1 bytes fetch plus 1 extraction in total. Settings started that sole request. The failing assertion requires a request already in flight before Settings opens and checks that the totals stay at 1 and 1. |
| a6 | RED | Sign-in attempted zero bytes fetches, so the injected HTTP 503 was never consumed. The document stayed pending by default. The second sign-in also made no request and produced no text. |
| a7 | PASS | With a ready document in the persisted blob and a cold mirror, sign-in made zero bytes fetches and zero extraction calls. The blob stayed byte-identical and its cached text loaded as ready. |

In a6, the test triggers the second login by remounting the app with a cleared fake session and the same extraction storage. That preserves any failed marker for the retry check.

Edits made with `saveEditedText` are local-only. Sign-out clears them, and the planned restore derives fresh text from server-held document bytes.

## Rebase + RED re-run on post-merge main

- Fetched `origin/main` at `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. `git rebase origin/main` replayed the B1 tests-and-record commit cleanly as `0f4409cb5cbb47832aa9e7f03a579076d36e0582`. The tests are byte-identical to B1.
- Compared old main `522ab132008fa66bacdb7487b88b91547fb05763` to the new main with `git diff --stat` and Git blob IDs. `flutter/lib/src/data/knowledge_documents.dart` is byte-identical (`15792c9b878e6375a7e28822e16a85c3a14b492d`) and `flutter/lib/src/features/settings/account_actions.dart` is byte-identical (`30cbad3aee5588b0e5bb3dd88cdb4a20b141fc30`). The combined diff stat for those two files is empty (0 files changed). `flutter/lib/main.dart` changed by 54 insertions and 54 deletions.
- The initial Windows zone probe, with `TZ` unset, printed `LOCAL_TIME=2026-12-15T04:18:57-07:00` and `ZONE_ID=Mountain Standard Time`. The Dart probe independently printed `TZ=[unset]` and `December local offset=-07:00 Mountain Standard Time` (Denver, MST).
- In `flutter/`, with `TZ` unset and both `TEMP` and `TMP` set to `C:\Users\tyson\codex-work\advocate-docs-signout\tmp`, ran `flutter pub get --offline --enforce-lockfile` to refresh the package configuration for the new main's lockfile. The test run used Flutter 3.47.7, Dart 3.13.5, and the repository's mock harness.

The first invocation produced no runner output. The completed run used direct log capture with this command from PowerShell in `flutter/`.

```powershell
& cmd.exe /d /c 'flutter test --no-pub --reporter expanded test/advocate_documents_signout_test.dart > C:\Users\tyson\codex-work\advocate-docs-signout\tmp\advocate-br-red.log 2>&1'
```

The runner exited 1 and reported `00:39 +1 -6: Some tests failed.` All seven outcomes matched B1.

| Case | B1 | Rerun | Runner evidence and observed behavior |
| --- | --- | --- | --- |
| a1 | RED | RED | `00:12 +0 -1: a1 sign-in restores both documents without opening Settings [E]`. The owner, both texts, and persisted texts were null after sign-in. |
| a2 | RED | RED | `00:18 +0 -2: a2 logout removes A and B restores only B documents [E]`. A cleared on logout. After B signed in, the owner, B's text, and persisted texts were null, and both request lists were empty. |
| a3 | RED | RED | `00:18 +0 -3: a3 clear fences backfill and a previously started load [E]`. Late bytes for A wrote into B's blob, and late extraction wrote into the new A session's blob. Both repopulated memory and survived reload. A held disk read repopulated memory after clear while disk and the next reload stayed empty. |
| a4 | RED | RED | `00:22 +0 -4: a4 session restore drops a foreign mirror before disk returns [E]`. `ownerCheckReadDisk` was false. A's text remained in the mirror and A's blob remained on disk after B's session restore. |
| a5 | RED | RED | `00:28 +0 -5: a5 Settings joins the in-flight sign-in restore for the same id [E]`. `beforeSettings` was empty. Settings initiated the sole bytes fetch, and the final totals were one bytes fetch and one extraction. |
| a6 | RED | RED | `00:35 +0 -6: a6 background failure stays pending and next sign-in retries [E]`. Both sign-ins made zero bytes or extraction requests. The injected 503 was unconsumed, state stayed pending, and final text was null. |
| a7 | GREEN | GREEN | `00:35 +0 -6: a7 sign-in leaves a ready document alone` was followed by the summary `00:39 +1 -6: Some tests failed.` The guard's assertions passed for zero requests, a byte-identical blob, and ready cached text. |
