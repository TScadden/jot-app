CLEAR

# S1 Supervisor Review — Advocate Documents Sign-Out Restore (Tier R)

- **Reviewed branch / head**: `origin/crew/advocate-docs-signout-restore` at `0dd50d5c4af0cbea2d649687a1e9bc671bb42255`
- **Clone root**: `C:\Users\tyson\agy-work\advocate-docs-s1\app`
- **Old base SHA**: `522ab132008fa66bacdb7487b88b91547fb05763`
- **New base (`origin/main` / merge-base) SHA**: `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` (`Merge pull request #306 from TScadden/crew/forward-merge-100272`)
- **Ground truth note**: `INVENTORY.md` and `BUILD-BRIEF.md` are absent from the clone root (`C:\Users\tyson\agy-work\advocate-docs-s1\app`). This review was conducted against `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\test\advocate_documents_signout_test.dart`, `C:\Users\tyson\agy-work\advocate-docs-s1\app\RED-RECORD.md`, and the production sources listed below.
- **Disk check**: C: free space verified at 9.67 GB (> 4 GB gate).

---

## 1. Spec Binding & Production Seam Audit

All seven tests (`a1`–`a7`) in `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\test\advocate_documents_signout_test.dart` map cleanly to the four parts of the brief and exercise production seams directly (`AppFlow` in `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\main.dart`, `KnowledgeExtractionStore` / `KnowledgeDocumentService` in `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\data\knowledge_documents.dart`, `AccountActions.logout` in `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\features\settings\account_actions.dart`, and `SettingsScreen` in `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\features\settings\settings_screen.dart`) with no test-only shadow implementations.

| Test | Brief Part | Lines in `advocate_documents_signout_test.dart` | Production Seams & Findings |
| --- | --- | --- | --- |
| `a1` | (1) Background sign-in restore via hydration funnel, non-blocking | L211–L240 (with `_Harness.signIn` L163–L185) | Mounts `AppFlow`, signs in via `LoginScreen` UI (`_onLoginSuccess` -> `_resolveLoginRoute` -> `MainShell`), verifies `SettingsScreen` is never mounted, and asserts both documents (`a-first`, `a-second`) and owner stamp `_a` land in `KnowledgeExtractionStore.instance` and persisted disk blob. |
| `a2` | (1) + (2) Cross-account isolation probe | L242–L293 | **Isolation probe verdict: PASS.** Seeds account A in `KnowledgeExtractionStore.instance` + disk, invokes production `AccountActions(backend: app.backend, sessionStore: app.session).logout()` (`account_actions.dart` L384–L468 -> `_clearDefaultCaches` L304–L305) + `shell.onLogout!()` (`main.dart` L915), asserts A is wiped from memory and disk, clears mock request logs, then signs in as B via UI. Asserts A's text is absent from memory and disk, B's owner/text/blob are populated, and only B's bytes + extraction endpoints were called. Catches both logout-wipe failure and cross-account leak on B sign-in. |
| `a3` | (2a) `clear()` generation bump + (2b) `backfill`/`extractFromBytes` owner+generation fence | L295–L379 | **Isolation probe verdict: PASS.** Exercises three distinct race windows on production `KnowledgeExtractionStore` and `KnowledgeDocumentService`: (i) `bytes` phase holds `GET /api/sync/documents/a-private`, calls `session.clear()` + `testStore.clear()`, switches to owner `_b`, releases bytes — catches missing fence across `fetchDocumentData` (`knowledge_documents.dart` L824); (ii) `extraction` phase holds `POST /api/ai/process-document`, calls `session.clear()` + `testStore.clear()`, reloads **same owner `_a`** in a new session, releases extraction — catches an owner-only check that omits the generation fence across `processDocument` (`knowledge_documents.dart` L790); (iii) `held load` phase holds `store.load(_a)` after snapshot capture (`_Disk.read` L45–L51), calls `store.clear()`, releases the read — directly catches `clear()` (`knowledge_documents.dart` L483–L492) not bumping `_generation` against `load()`'s generation check (`knowledge_documents.dart` L244, L280). |
| `a4` | (2c) `_restoreSession` `clearIfOwnerMismatch` with synchronous in-memory drop | L381–L417 | **Isolation probe verdict: PASS.** Seeds singleton `KnowledgeExtractionStore.instance` + disk with account A, holds disk read (`disk.holdRead`), mounts `AppFlow` with restored session B (`_restoreSession`, `main.dart` L1098). Checks `store.textFor(id)` **while the disk read is still held** (`mirrorWhileReadHeld == null`), then releases the read and asserts `ownerCheckReadDisk == true`, `mirrorAfterRead == null`, and `diskAfterRead == null`. Simultaneously catches: (i) missing `KnowledgeExtractionStore.instance.clearIfOwnerMismatch(email)` in `_restoreSession` (`main.dart` L1191–L1226), (ii) non-synchronous in-memory drop before `await _read(storageKey)` (`knowledge_documents.dart` L498–L514), and (iii) failure to wipe A's persisted blob on disk. |
| `a5` | (1) Non-blocking login + (3) Single-flight dedupe with Settings backfill | L419–L475 | Holds `GET /api/sync/documents/shared-doc`, verifies `app.signIn` still reaches `MainShell` (non-blocking proof), verifies `bytesBeforeSettings == [(_a, id)]`, then pushes real `SettingsScreen(openAiKnowledge: true, knowledgeStore: store, backend: app.backend)` (which constructs its own `KnowledgeDocumentService` at `settings_screen.dart` L562 and calls `_backfillKnowledgeDocs` at L781/L4322). Asserts `bytesWhileHeld`, `totalBytes`, and `totalExtractions` all stay at 1 (`[(_a, id)]`). Properly forces cross-instance single-flight dedupe across `main.dart` and `SettingsScreen`. |
| `a6` | (4) Transient background failure stays `pending` and retries on next sign-in | L477–L520 | Injects HTTP 503 on first bytes fetch (`failFirstBytes`), verifies sign-in consumes the 503 with zero extractions, leaves `store.stateFor(id) == KnowledgeExtractionState.pending` and `failedOnDisk == false` (catching background misuse of `markFailed` at `knowledge_documents.dart` L826), then remounts with cleared fake session and intact disk blob to prove a second sign-in retries and succeeds. |
| `a7` | (4) Ready documents never re-derived | L522–L542 | Pre-seeds a locally edited ready doc via `saveEditedText`, invalidates the in-memory mirror (`invalidateMirror`) so readiness must come from disk, signs in as `_a`, and asserts zero bytes/extraction calls, byte-identical disk blob, `KnowledgeExtractionState.ready`, and preserved edited text. |

---

## 2. Base-Delta Check (`522ab132` -> `bbfe9445`)

- **Old base**: `522ab132008fa66bacdb7487b88b91547fb05763`
- **New base (`origin/main`)**: `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`

### Target file verification
1. `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\data\knowledge_documents.dart`: **re-verified byte-identical** (Git blob `15792c9b878e6375a7e28822e16a85c3a14b492d` on both `522ab132` and `bbfe9445`; empty diff).
2. `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\features\settings\account_actions.dart`: **re-verified byte-identical** (Git blob `30cbad3aee5588b0e5bb3dd88cdb4a20b141fc30` on both `522ab132` and `bbfe9445`; empty diff).
3. `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\main.dart`: **changed by 54 insertions / 54 deletions** across 6 hunks:
   - `@@ -655,12 +655,14 @@`: `AppFlow` doc comment restored to 3900ms splash timeline.
   - `@@ -739,23 +741,19 @@`: `_AppFlowState` removes adaptive splash timer fields (`_splashMinimum`, `_splashCap`, `_splashMinimumElapsed`, `_restoreResolved`, `_landingFrameRendered`, `_splashExiting`, `_splashMinimumTimer`, `_splashCapTimer`) and restores `static const _splashDismissMs = 3900`.
   - `@@ -1892,10 +1890,30 @@`: `_triggerAppOpenCapture()` adds `WearCompanionSync.instance.pushToday()` on capture settle and `HealthHistorySync.instance.sendTodaySpikeInput(after: capture)`.
   - `@@ -2442,14 +2460,11 @@`: `initState()` reverts `unawaited(_restoreSession().whenComplete(...))` to `unawaited(_restoreSession())`.
   - `@@ -2483,38 +2498,33 @@`: `initState()` replaces `_splashMinimumTimer`/`_splashCapTimer`/`_dismissSplashIfReady`/`_dismissSplash` with `Future.delayed(const Duration(milliseconds: _splashDismissMs), ...)`.
   - `@@ -2979,27 +2989,16 @@` and `@@ -3072,11 +3071,12 @@`: `dispose()` removes splash timer cancels; `build()` removes `_restoreResolved` post-frame callback; reduced-motion comment updated.
4. Adjacent sign-out loading screen & backend check:
   - `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\features\settings\settings_screen.dart` (`@@ -8353,128 +8252,113 @@`) and new `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\features\settings\sign_out_loading_screen.dart`: `_showLogoutDialog()` now pushes `SignOutLoadingRoute` in `_runSignOut()`, executing the same `_flushPendingContextEdit()` -> `await _actions.logout()` -> `widget.onLogout?.call()` sequence.
   - `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\lib\src\data\tabs_backend.dart`: none of the base-delta hunks touch `fetchSyncPull`, `fetchDocumentData`, `processDocument`, `syncDocumentsDetailed`, or `logoutAccount`.

### Base-Delta Ruling
**NO IMPACT (CLEAR).** None of the `522ab132` -> `bbfe9445` changes alter what `a1`–`a7` must cover, change any test's meaning (`_Harness.mount` pumps 3900ms + 550ms, matching both splash implementations), or move/invalidate any B2 anchor (`_restoreSession` at `main.dart:1098` / owner-claim block `L1191–L1226`, `_onLoginSuccess` at `main.dart:1493` / `L1594–L1595`, `_resolveLoginRoute` at `main.dart:1689` / `L1709–L1793`, `KnowledgeExtractionStore` / `KnowledgeDocumentService` in `knowledge_documents.dart`, and `AccountActions._clearDefaultCaches` in `account_actions.dart`).

---

## 3. Fail-First Honesty & Branch Hygiene

- **Branch diff vs `origin/main` (`bbfe9445`)**: `git diff --stat origin/main..HEAD` shows **only 2 files**:
  - `C:\Users\tyson\agy-work\advocate-docs-s1\app\RED-RECORD.md` (+47)
  - `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter\test\advocate_documents_signout_test.dart` (+543)
  - **Zero `lib/` changes.**
- **No test edits between RED runs**: `git show --stat 0f4409cb` added `RED-RECORD.md` + `flutter/test/advocate_documents_signout_test.dart`; `git show --stat 0dd50d5c` modified **only** `RED-RECORD.md` (+25).
- **RED run consistency**: `RED-RECORD.md` records identical `a1`–`a6` RED + `a7` GREEN outcomes on both `522ab132` and `bbfe9445`.
- **Independent supervisor verification**: Re-ran `flutter test --no-pub --reporter expanded test/advocate_documents_signout_test.dart` from `C:\Users\tyson\agy-work\advocate-docs-s1\app\flutter` with `TEMP` and `TMP` set to `C:\Users\tyson\agy-work\advocate-docs-s1\tmp`. Result: exit code 1, `00:30 +1 -6: Some tests failed.` (`a1`–`a6` RED, `a7` GREEN), matching `RED-RECORD.md`.

---

## 4. Pilot Discipline

- Scope held strictly to the Advocate documents sign-out restore slice; no full-suite claims made.
- ARTEMIS / device verification waived per coordinator ruling; mock harness governs.
- No tests edited, no production code implemented, no merge or sign performed.
