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
