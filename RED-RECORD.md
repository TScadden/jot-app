# RED-RECORD — Stage A3 (Dad Habit Reconciliation)

- Branch: `crew/dad-habit-reconcile`
- Base commits: `0eda5771` (`p1`–`p5`), `80daff4b` (`p6`–`p9`)
- Full run log: `C:\Users\tyson\agy-work\dad-habit-reconcile\red-run.log`
- Exit code: `1` (`00:04 +2 -16: Some tests failed.`)

## Zone Probe

```text
=== ZONE PROBE ===
Timestamp (ISO-8601): 2026-12-14T18:59:17-07:00
IANA TimeZone: America/Denver
Windows TimeZone Id: Mountain Standard Time
DisplayName: (UTC-07:00) Mountain Time (US & Canada)
StandardName: Mountain Standard Time
BaseUtcOffset: -07:00:00
CurrentOffset: -07:00
=== END ZONE PROBE ===
```

## Exact Command

- Working directory: `C:\Users\tyson\agy-work\dad-habit-reconcile\app\flutter`
- Environment:
  - `TEMP=C:\Users\tyson\agy-work\dad-habit-reconcile\tmp`
  - `TMP=C:\Users\tyson\agy-work\dad-habit-reconcile\tmp`
- Command:

```powershell
flutter test test\habit_reconciliation_p1_p5_test.dart test\habit_reconciliation_p6_p9_test.dart
```

## Tally

- Properties (`p1`–`p9`, 9 total): **8 failed as designed** (`p1`, `p2`, `p3`, `p4`, `p6`, `p7`, `p8`, `p9`), **1 passed** (`p5`), **0 compile errors**.
- Test cases (18 total): **16 failed as designed**, **2 passed** (`p5a`, `p5b`), **0 compile errors**.

## Observed Outcomes (p1–p9)

### p1 — failed as designed
- `p1a: logHabit 404 HABIT_NOT_FOUND re-fetches, maps to server id, and succeeds exactly once against the server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 211:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```
- `p1b: logHabit 404 HABIT_NOT_FOUND when habit is absent on server re-creates it and succeeds exactly once against the new server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 258:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```

### p2 — failed as designed
- `p2a: updateHabitTargetTime 404 HABIT_NOT_FOUND reconciles and retries once against the server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 308:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```
- `p2b: updateHabitColor 404 HABIT_NOT_FOUND reconciles and retries once against the server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 353:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```

### p3 — failed as designed
- `p3a: phantom genuinely absent after re-fetch and re-create fails -> returns false honestly, cache re-fetched, no retry loop` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 396:9`
  - Log excerpt:
    ```text
    Expected: <2>
      Actual: <1>
    404 HABIT_NOT_FOUND must invalidate and re-fetch once
    ```
- `p3b: retry itself receives 404 HABIT_NOT_FOUND -> stops after exactly one retry and returns false` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 438:9`
  - Log excerpt:
    ```text
    Expected: <2>
      Actual: <1>
    exactly one cache invalidation + re-fetch
    ```

### p4 — failed as designed
- `p4a: titled phantom in local list is re-created and id-swapped on refresh; title-less phantom is dropped` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 492:9`
  - Log excerpt:
    ```text
    Expected: an object with length of <1>
      Actual: []
       Which: has length of <0>
    only the titled phantom is re-created; title-less is dropped
    ```
- `p4b: titled phantom whose re-create POST fails is dropped from the actionable list (never offered with phantom id)` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 546:9`
  - Log excerpt:
    ```text
    Expected: an object with length of <1>
      Actual: []
       Which: has length of <0>
    reconciliation attempts to re-create the titled phantom once
    ```

### p5 — passed
- `p5a: normal toggle against a server-known id issues exactly one POST and no re-fetch storm` — **passed**
- `p5b: non-404 failure (500) on logHabit or PATCH triggers NO retry and NO re-fetch` — **passed**

### p6 — failed as designed
- `p6a: POST /api/habits 2xx whose row is absent from verification pull surfaces failure (returns null) and is never offered as toggleable` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 278:9`
  - Log excerpt:
    ```text
    Expected: a value greater than or equal to <1>
      Actual: <0>
       Which: is not a value greater than or equal to <1>
    createHabit must verify the created row via GET /api/habits
    ```
- `p6b: POST /api/habits 2xx whose verification pull carries only an unparseable/unusable row surfaces failure and never offers a phantom` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 311:9`
  - Log excerpt:
    ```text
    Expected: a value greater than or equal to <1>
      Actual: <0>
       Which: is not a value greater than or equal to <1>
    ```
- `p6c: positive branch — POST /api/habits 2xx verified by pull binds to the server-returned id and the first toggle succeeds` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 342:9`
  - Log excerpt:
    ```text
    Expected: a value greater than or equal to <1>
      Actual: <0>
       Which: is not a value greater than or equal to <1>
    createHabit must verify by pull and bind to server id
    ```

### p7 — failed as designed
- `p7a: local/summary done state with NO server habit log for today reconciles away to not-done on pull` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 404:9`
  - Log excerpt:
    ```text
    Expected: <1>
      Actual: <0>
    stale local/entry done without a server habit log must reconcile away to not-done
    ```
- `p7b: undo (is_completed=false) against a server-known done habit issues exactly one log write and stays undone` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 469:9`
  - Log excerpt:
    ```text
    Expected: <1>
      Actual: <0>
    Daily Summary must also reflect the undone server log
    ```

### p8 — failed as designed
- `p8: delete then recreate a plain anytime habit under the same account verifies, binds to the new server id, and the toggle logs` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 519:9`
  - Log excerpt:
    ```text
    Expected: 'server-100'
      Actual: ''
       Which: is different. Both strings start the same, but the actual value is missing the following trailing characters: server-100 ...
    recreated habit must be verified by pull and bound to its new server id
    ```

### p9 — failed as designed
- `p9a: after pull, Daily Summary and Habits tab agree on habit ids and done states for today even when sync entries disagree` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 609:9`
  - Log excerpt:
    ```text
    Expected: ['server-2']
      Actual: ['server-1']
       Which: at location [0] is 'server-1' instead of 'server-2'
    Daily Summary and Habits tab must agree on which habits are open vs done for today
    ```
- `p9b: after a phantom-id reconcile cycle, Daily Summary and Habits tab carry identical server ids and identical done states` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 658:9`
  - Log excerpt:
    ```text
    Expected: ['server-1', 'server-100']
      Actual: ['server-1']
       Which: at location [1] is ['server-1'] which shorter than expected
    ```

## Rebase + RED re-run on post-merge main

- New `origin/main` SHA is `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`.
- All three commits rebased cleanly. The rebased tests-only HEAD before this update was `d62a1046d97a97ed5855ae4aca0cb6bac20586ad`. Both test files match their pre-rebase versions.
- The zone probe recorded `America/Denver` at `UTC-07:00` on `2026-12-15 04:59:23 -07:00` (Windows zone `Mountain Standard Time`).
- Working directory was `C:\Users\tyson\agy-work\dad-habit-reconcile\app\flutter`. Both `TEMP` and `TMP` were set to `C:\Users\tyson\agy-work\dad-habit-reconcile\tmp`.
- Full output is in `C:\Users\tyson\agy-work\dad-habit-reconcile\red-run-2.log`.

```cmd
C:\Windows\System32\cmd.exe /d /c "C:\Users\tyson\flutter\bin\flutter.bat test C:\Users\tyson\agy-work\dad-habit-reconcile\app\flutter\test\habit_reconciliation_p1_p5_test.dart C:\Users\tyson\agy-work\dad-habit-reconcile\app\flutter\test\habit_reconciliation_p6_p9_test.dart >> C:\Users\tyson\agy-work\dad-habit-reconcile\red-run-2.log 2>&1"
```

Flutter exited with code `1`. Line 249 reads `00:00 +2 -16: Some tests failed.` All 16 failure blocks match the first run, including their assertion locations. The two passes are the p5 guard cases, established by the aggregate count and the identities of all 16 failures.

| Property | First run | Post-merge run | Evidence in `red-run-2.log` |
| --- | --- | --- | --- |
| p1 | RED | RED (2 failed) | Lines 98 and 117. Both expected `true` and received `<false>`. |
| p2 | RED | RED (2 failed) | Lines 126 and 146. Both expected `true` and received `<false>`. |
| p3 | RED | RED (2 failed) | Lines 155 and 175. Both expected `<2>` and received `<1>`. |
| p4 | RED | RED (2 failed) | Lines 195 and 217. Both expected length `<1>` and received `[]`. |
| p5 | GREEN | GREEN (2 passed) | The pass counter reaches `+2` on line 239. Line 249 confirms two passes and the 16 failures identified for the other properties. |
| p6 | RED | RED (3 failed) | Lines 87, 107, and 135. All expected at least `<1>` and received `<0>`. |
| p7 | RED | RED (2 failed) | Lines 164 and 184. Both expected `<1>` and received `<0>`. |
| p8 | RED | RED (1 failed) | Line 206. Expected `'server-100'` and received `''`. |
| p9 | RED | RED (2 failed) | Line 228 expected `['server-2']` and received `['server-1']`. Line 240 expected `['server-1', 'server-100']` and received `['server-1']`. |

Both runs finished with eight RED properties and one GREEN guard. Zero properties flipped.


## B1 amendment after S1 review, December 15, 2026

Read the full review at `0af90658a19b1bede97dfca272b316e59dd7176e`. Test commit
`afc0be10061da5e5b8b5d5fd58f231e67a44fd4e` is based on `5768c4ea` with unchanged production code.
The coordinator waived ARTEMIS for this isolated Flutter widget run.
The mounted tab has no pull gesture, so the tests save Anytime via the keyed
schedule control and require a new habits GET from the screen's refresh.
They read each card's ID and pill together. Bounded frame pumps follow
the Package B harness because checked cards keep animating.

Denver probe with TZ unset returned `2026-12-15T06:21:53.8317545-07:00`,
Windows `Mountain Standard Time` (America/Denver, MST). TEMP and TMP used
the existing sibling `tmp` directory. From `app/flutter` the final run was

```powershell
flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart test/habit_reconciliation_p6_p9_test.dart
```

Exit 1, `00:09 +11 -28: Some tests failed.` All 39 cases ran.
Local log at `C:\Users\tyson\agy-work\dad-habit-reconcile\amend-final.log`.
Before refers to the reviewed 2-pass, 16-failure run. Counts below are cases.

| Property | Before | After | Why |
| --- | --- | --- | --- |
| p1 | RED 2 | RED 6 | Existing replacement and recreate both fail. Habits shows refusal, Summary setHabitCompleted and direct log return false instead of recovering and logging once. |
| p2 | RED 2 | RED 2 | Both time and color PATCH still return false on the stale ID. |
| p3 | RED 2 | RED 6 | Only the seed GET and stale log occur on each surface. No recovery GET, failed recreate in p3a or replacement retry in p3b. p3a requires exactly one create and one total log. Habits already rolls back and shows “Could not update that habit. Our server did not accept the change.” Summary returns false. |
| p4 | RED 2 | RED 2 | Zero recreate POSTs instead of one for both successful and refused recreation fixtures. |
| p5 | GREEN 2 | GREEN 9 | Normal toggle logs once. Other-code 404 and 500 cause no retry or refetch through either surface, direct log or either PATCH. Package B refusal copy passes on both Habits failures. |
| p6 | RED 3 | RED 8 | Direct creates skip verification GET, including well-formed success. For either POST body the sheet closes without inline failure on absent and malformed pulls. The empty-ID row is actionable in the malformed case. |
| p7 | RED 2 | RED 1, GREEN 1 | The checked card already clears when the log disappears. Summary still omits known with a stale entry. Real undo passes because the shipped mirror deletes that entry, unlike the old direct-write fixture. One false log sticks through refresh. |
| p8 | RED 1 | RED 1, GREEN 1 | The clean pull already works through the screen refresh. With an empty-ID duplicate ahead of server-100 on the first post-create pull, both cards appear. Tapping the first displayed title sends the empty ID and zero logs land. The clean control verifies one accepted new-ID write and completion after refresh in the same session. |
| p9 | RED 2 | RED 2 | Summary renders water instead of walk despite the opposite card pills. After drift the tab contains only checked water, missing recreated server-100. Tests compare planned count and exact open IDs, then remove Water's log to expose its otherwise omitted ID. |

The RED cases stop at their first failing assertions. Later success checks in
those cases remain expectations for B2, including the second p9 pull.


---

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


---

# Spikes posting B1 RED record

The tests ran against `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`, the fetched `main` head. Production sources matched that commit. The Flutter harness used synthetic Health Connect samples, in-memory storage, and a row poster that captured the outgoing daily biometrics payloads.

## Denver run

`TZ` was unset. `TEMP` and `TMP` were set to `C:\Users\tyson\codex-work\spikes-posting\tmp` for the Dart probe and Flutter commands. Windows reported `Mountain Standard Time`. The Dart probe checked the local offset and rendered the Windows zone name as `MST`.

```text
TZ=<unset> offset=-07:00 zone=MST nativeName=Mountain Standard Time local=2026-12-15 12:00:00.000
```

Run from `flutter/` after resolving dependencies.

```powershell
flutter test --no-pub --reporter expanded --plain-name 'Spikes posting regression' test/spike_input_send_test.dart
```

**RED** with 1 passed, 3 failed, and exit code `1`.

| Case | Result | Observed at the post seam |
| --- | --- | --- |
| t1 Fields | RED | A fresh poster sent the saved `spikeCount` of `2`. It omitted `spikeHighMs` even though the saved HR series contained three qualifying readings. |
| t2 Cadence | RED | The first tick sent `spikeCount` of `1`. The later periodic path skipped a fresh capture and sent a row for the same day. That row omitted the updated `spikeCount` of `2`. |
| t3 Absence | PASS | The below-threshold HR day omitted `spikeHighMs`. The no-HC day produced neither spike field. |
| t4 Light send | RED | The new app-open instances reloaded the same saved history. The light send read today and posted its updated `spikeHighMs`. Its row omitted the saved `spikeCount` of `1`. |

The whole `spike_input_send_test.dart` file also ran in Denver, with 18 passed and the same 3 failures.

t1 demonstrates the dependence on the posting instance's pending ledger. t2 uses the periodic capture-and-send entry point with `skipCapture: true`. t4 exercises AppFlow's capture-then-light-send sequence with fresh harness instances. Both later triggers run on base and can send input-only rows while the current count remains local. The fixtures use clean heart-rate reads, so production read classification remains open.

## Amendment: supervisor PAUSE response

This amendment answers the S1 supervisor PAUSE on `crew/spikes-s1-review` @ `853786a02f9228bb3d3daef8a7490af79120cc89`. It changes tests only; production sources still match `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. It builds on B1 head `ac2240bd80765d22eeac401c4aa27255f0a68db1`.

### Changes

- **t2 Cadence (Fix 2):** The old check, `contains(2)` over the later tick's `spikeCount` values, is gone. Now one later-tick row for `_day` must carry both `spikeCount == 2` and `spikeHighMs == [_at(0), _at(20)]`, checked with `contains(allOf(containsPair(...), containsPair(...)))`. A B2 that split the two fields across separate rows would now fail.
- **t4 Light send (Fix 1, option A):** The test now expects `spikeCount` of `2` instead of the stale `1`. The reopen fixture stays at `[_s(0, 110), _s(20, 107)]`. This is the first option the supervisor offered: t4 asserts the fresh read's current count. **Why:** Requirement B says re-posts carry the day's current computed values. With this option a correct B2 makes `spikeCount` and `spikeHighMs` agree by construction, and the test stays one case. t4 was never meant to check that a 1-spike day is preserved, so the second option (a 1-spike fixture plus a separate case) would add a case with no requirement behind it.

### Post-amendment Denver run

Fresh clone in `C:\Users\tyson\claude-work\spikes-b1-amend\app`, with `TEMP` and `TMP` set to `C:\Users\tyson\claude-work\spikes-b1-amend\tmp`. `TZ` was unset and Windows reported `Mountain Standard Time`. Both commands ran from `flutter/` after `flutter pub get`.

- Regression group (`--plain-name 'Spikes posting regression'`): **1 passed, 3 failed**, exit code `1`.
- Whole file (`test/spike_input_send_test.dart`): **18 passed, 3 failed**, exit code `1`. These are the same tallies as before the amendment.

| Case | Result | Failure at the post seam |
| --- | --- | --- |
| t1 Fields | RED (unchanged) | L426: `Expected: [1797231660000, 1797231720000, 1797232800000]`, `Actual: <null>`. `spikeHighMs` is omitted. |
| t2 Cadence | RED | L470: `Actual: [{'date': '2026-11-20', 'spikeHighMs': [1795190400000, 1795191600000]}]`. The later-tick row carries the updated `spikeHighMs` but omits `spikeCount`, which is the original production defect. |
| t3 Absence | PASS (unchanged) | Spike fields are absent where they should be. |
| t4 Light send | RED | L563: `Expected: <2>`, `Actual: <null>`. The light-send row omits `spikeCount`, which is the original production defect. Its `spikeHighMs` assertion on the line before passes. |

Both amended cases still fail because a production row leaves out a field. Neither fails because of an artifact in the assertions themselves.
