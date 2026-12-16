# S2 Post-Build Supervisor Review — Package B (Advocate Documents Sign-Out Restore)

- **Branch reviewed:** `crew/advocate-docs-signout-restore`
- **Implementation HEAD:** `798c33d7364d0055bd6418c27af3e6fb7932b44e` (matches `origin/crew/advocate-docs-signout-restore`)
- **B1 baseline HEAD:** `0dd50d5c4af0cbea2d649687a1e9bc671bb42255` (verified ancestor; S1 review `CLEAR` at `2c253faa` on `crew/advocate-docs-s1-review`)
- **Main base HEAD:** `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` (verified ancestor)
- **Disk free (C:):** ~4.59 GB (`4,927,352,832` bytes, >= 4 GB OK)
- **Delta commit:** `798c33d7` ("Restore pending Advocate documents on sign-in via backfill (B2)", 3 files: 3 prod, 0 test; +125 / -76)
- **Review branch:** `crew/advocate-docs-s2-review`
- **VERDICT:** PASS

---

## Log

### Diff Review 1: `flutter/lib/main.dart` (+13 / -0)
- **Scope:** In-seam.
  - `_restoreSession` (L1227–L1228): adds `unawaited(KnowledgeExtractionStore.instance.clearIfOwnerMismatch(email))` alongside `HeartDataCache` and `HealthHistoryStore` owner claims. Delegates to `load(email)`, which synchronously drops a foreign mirror via `invalidateMirror()` before the disk read awaits.
  - `_resolveLoginRoute` (L1709–L1743): captures `knowledgeGeneration` before `fetchSyncPull()`, parses `KnowledgeDocumentMeta.listFromPull(body)`, and after verifying the widget is still mounted, stage is `_FlowStage.resolving`, a session token is present, and `knowledgeGeneration == knowledgeStore.generation`, kicks off `unawaited(KnowledgeDocumentService(backend: _tabsBackend, store: knowledgeStore).restorePending(email, documents))` — non-blocking and generation-fenced against mid-pull logout or account switch.
  - **Caller check:** Both callers of `_resolveLoginRoute(email)` (`_onLoginSuccess` L1676 and `_onVerificationSuccess` `_VerifyOrigin.login` L2308) pass through `_onLoginSuccess`, which already invoked `KnowledgeExtractionStore.instance.clearIfOwnerMismatch(email)` synchronously at L1597, so the store's owner and generation are already bound to `email` before `_resolveLoginRoute` captures `knowledgeGeneration`.

### Diff Review 2: `flutter/lib/src/data/knowledge_documents.dart` (+109 / -74)
- **Scope:** In-seam.
  - `KnowledgeExtractionStore`:
    - Exposes `generation`, `_session` (`(_owner, _generation)`), and `_isCurrent(session)` (`_loaded && _owner != null && _session == session`).
    - `invalidateMirror()` clears `_loading = null` in addition to bumping `_generation` and resetting mirror state. `debugSetStore()` and `clear()` both delegate to `invalidateMirror()`, guaranteeing `clear()` bumps `_generation` synchronously.
    - `load(email)` synchronously calls `invalidateMirror()` on owner switch (`_owner != owner && (_owner != null || _loading != null)`), deduplicates concurrent same-owner loads via `_loading`, awaits any in-flight `_diskMutation` before `_read(storageKey)`, checks `generationAtStart != _generation` before/after read and on catch, and gates `_loaded = true` on `generationAtStart == _generation` after foreign-owner disk wipe. No unguarded `await` exists between the post-read generation check and `_loaded = true` on either the normal or corrupt-blob paths.
    - `_mutateDisk` FIFO-serializes disk writes and deletes (`_persist`, `clear`, foreign-owner delete) so an in-flight `_write` can never overwrite a subsequent sign-out `_delete`, and a subsequent `_load` awaits `_diskMutation` before reading.
    - `clearIfOwnerMismatch(email)` delegates to `load(email)` when `_normEmail(email) != null`, ensuring synchronous foreign-mirror drop and shared disk check.
  - `KnowledgeDocumentService`:
    - `extractFromBytes` and `backfill` capture `session = store._session`, bail early if `!store._isCurrent(session)`, catch network throws, re-verify `store._isCurrent(session)` after every `await` (`fetchDocumentData`, `processDocument`), and support `keepPendingOnFailure` via `_extractionFailure` (leaving transient background failures `pending` with no `markFailed` write).
    - `restorePending(email, documents)` captures `(normEmail, store.generation)`, awaits `store.load(email)`, and for each `pending` doc calls `backfill(doc, keepPendingOnFailure: true)` while `store._isCurrent(session)` holds.
    - Cross-instance single-flight dedupe in `backfill`: keys `store._backfills` by `(session.$2, doc.id)` (`putIfAbsent` + `whenComplete` removal), so `main.dart` and `SettingsScreen` share one in-flight request per `(generation, docId)` without stale-generation collisions.

### Diff Review 3: `flutter/lib/src/features/settings/settings_screen.dart` (+3 / -2)
- **Scope:** In-seam.
  - `_backfillKnowledgeDocs` (L4322–L4346): captures `generation = _kStore.generation` before the loop, guards `markFailed(doc.id)` in `catch` with `if (_kStore.generation == generation)`, and exits the loop early if `!mounted || _kStore.generation != generation`.

### Branch & Test Integrity Check
- `git diff --stat 0dd50d5c..798c33d7` touches **only** the 3 production files above (`+125 / -76`).
- B1 test file `flutter/test/advocate_documents_signout_test.dart` and `RED-RECORD.md` are **unmodified** in the B2 delta.

### Spot-Run 1: `a1` standalone (`test/advocate_documents_signout_test.dart`)
- **Timezone:** America/Denver (`Mountain Standard Time`, `TZ` unset)
- **Command:** `flutter test --no-pub --reporter expanded test/advocate_documents_signout_test.dart --plain-name "a1 sign-in restores both documents without opening Settings"`
- **Outcome:** **PASS** (`00:07 +1: All tests passed!`)

### Spot-Run 2: Full Package B probe suite `a1`–`a7` (`test/advocate_documents_signout_test.dart`) — includes Primary Targets `a3` (isolation interleave) and `a5` (request counts)
- **Timezone:** America/Denver (`Mountain Standard Time`, `TZ` unset)
- **Command:** `flutter test --no-pub --reporter expanded test/advocate_documents_signout_test.dart`
- **Outcome:** **PASS** (`00:30 +7: All tests passed!`)
  - `a1 sign-in restores both documents without opening Settings` — **PASS**
  - `a2 logout removes A and B restores only B documents` — **PASS**
  - `a3 clear fences backfill and a previously started load` (**Primary S2 Target — isolation interleave**) — **PASS** (all 3 interleave phases — `bytes` with owner switch A->B, `extraction` with same-owner new session A->A, `held load` racing `clear()` — left `(memory: null, disk: null, reload: null)`)
  - `a4 session restore drops a foreign mirror before disk returns` — **PASS**
  - `a5 Settings joins the in-flight sign-in restore for the same id` (**Primary S2 Target — request counts**) — **PASS** (`beforeSettings == whileHeld == totalBytes == totalExtractions == [(_a, shared-doc)]` across separate `main.dart` and `SettingsScreen` `KnowledgeDocumentService` instances)
  - `a6 background failure stays pending and next sign-in retries` — **PASS**
  - `a7 sign-in leaves a ready document alone` — **PASS**

### Spot-Run 3: Adjacent regression — `test/docfix_knowledge_service_test.dart`
- **Command:** `flutter test --no-pub --reporter expanded test/docfix_knowledge_service_test.dart`
- **Outcome:** **PASS** (`00:00 +8: All tests passed!`)

### Spot-Run 4: Adjacent regression — `test/knowledge_extraction_store_load_failure_test.dart`
- **Command:** `flutter test --no-pub --reporter expanded test/knowledge_extraction_store_load_failure_test.dart`
- **Outcome:** **PASS** (`00:00 +3: All tests passed!`)

### Spot-Run 5: Adjacent regression — `test/settings_docfix_knowledge_test.dart`
- **Command:** `flutter test --no-pub --reporter expanded test/settings_docfix_knowledge_test.dart`
- **Outcome:** **PASS** (`00:02 +3: All tests passed!`)

### Spot-Run 6: Adjacent regression — `test/settings_r65_knowledge_test.dart`
- **Command:** `flutter test --no-pub --reporter expanded test/settings_r65_knowledge_test.dart`
- **Outcome:** **PASS** (`00:03 +17: All tests passed!`)

---

## Verdict Rationale

**VERDICT: PASS**

- **Probe coverage:** All seven Package B probes (`a1`–`a7`) in `test/advocate_documents_signout_test.dart` — including both primary S2 targets (`a3` isolation interleave across bytes/extraction/held-load windows and `a5` cross-instance single-flight request counts) — ran independently and passed (`7 / 7` passed, `0` failed).
- **Adjacent regression coverage:** All four adjacent `KnowledgeExtractionStore` / `KnowledgeDocumentService` / `SettingsScreen` knowledge suites passed (`31 / 31` passed, `0` failed; `38 / 38` total across the slice and adjacent suites).
- **Diff scope & integrity:** All 3 production files in commit `798c33d7364d0055bd6418c27af3e6fb7932b44e` (`main.dart`, `knowledge_documents.dart`, `settings_screen.dart`) are strictly in-seam for Package B. Neither `advocate_documents_signout_test.dart` nor `RED-RECORD.md` was modified, and no B1 assertions were weakened.
- **Pilot discipline:** No production code or tests edited; no merges, PRs, or database touches; no sign performed.
- **Ready for Tier R sign-off** (Claude Vera).
