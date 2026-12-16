# VERA-SIGN — Package B, Tier R: Clinical Advocate documents survive sign-out

**VERDICT: SIGN** — `798c33d7364d0055bd6418c27af3e6fb7932b44e` on `crew/advocate-docs-signout-restore`. No blockers.

Signer: Vera (Tier R). I didn't build or supervise this code, and I changed no code.

## Head and ancestry (fresh clone, 2026-12-16)
- `origin/crew/advocate-docs-signout-restore` = `798c33d7364d0055bd6418c27af3e6fb7932b44e` ✔
- `0dd50d5c` (B1 head) is an ancestor of `798c33d7` ✔; `bbfe9445` (main) is an ancestor of `0dd50d5c` ✔; `origin/main` is an ancestor of the head ✔
- `bbfe9445..798c33d7` = 3 commits: `0f4409cb` (B1 tests), `0dd50d5c` (RED record), `798c33d7` (B2)
- The B2 delta `0dd50d5c..798c33d7` touches only `main.dart`, `knowledge_documents.dart`, and `settings_screen.dart` (+125/−76). `flutter/test` is unchanged in the delta ✔
- Review records found where cited: S1 `crew/advocate-docs-s1-review` @ `2c253faa` (CLEAR), S2 `crew/advocate-docs-s2-review` @ `410ff97d` (PASS) ✔

## My read of the B2 diff
- **Logout** (`clear()`): bumps the generation synchronously through `invalidateMirror()`. The disk delete goes through `_mutateDisk`, so it runs after any write that is already in progress and a later write cannot undo it. Any load that started before the logout sees the new generation and leaves both the mirror and the disk alone.
- **`load()`**: when the account changes, it drops the foreign mirror synchronously before any await. Concurrent loads for the same account share one future. The read waits for any pending disk change first.
- **`clearIfOwnerMismatch`** now just calls `load()`. That covers all three call sites (session restore L1228, login L1597, verification L2209), which gives the eager drop that a4 needs.
- **Backfill/extract**: each is fenced to the current account and generation before and after every network await. A stale session returns `pending` and writes nothing. That is the a3 property, and generation is part of the key, so a new sign-in to the same account is fenced too.
- **Sign-in restore** (`_resolveLoginRoute`): runs only after the existing "this login is still live" checks (still mounted, still resolving, token present), plus an unchanged-generation check, and doesn't block routing. The login path loads the store for this email before the generation is captured (L1597).
- **Single-flight**: duplicate requests are merged by (generation, docId) in a map on the shared store, so the sign-in service and the Settings service send one request between them (a5).
- **Settings**: the loop stops when the generation changes, and `markFailed` is skipped if the generation changed.

## Runs (fresh clone at `798c33d7`, foreground, one file per invocation)
| Case | TZ | Result |
|---|---|---|
| a2 logout removes A, B restores only B | America/Denver | PASS |
| a3 clear fences backfill and a previously started load | America/Denver | PASS |
| a4 session restore drops a foreign mirror before disk returns | America/Denver | PASS |
| a5 Settings joins the in-flight sign-in restore | America/Denver | PASS |
| a3 (rerun) | UTC | PASS |
| full file a1–a7 | America/Denver | 7/7 PASS |
| adjacent: docfix_knowledge_service (8), knowledge_extraction_store_load_failure (3), settings_docfix_knowledge (3), settings_r64_advocate_collapse (6), settings_r65_knowledge (17) | America/Denver | all PASS |

Timezone probe (Dart VM, same machine): `TZ=America/Denver` gives offset −7:00 and `TZ=UTC` gives offset 0:00. On Windows the zone *name* always shows the host's "Mountain Standard Time", but the offset changes, so the TZ override took effect. The probe ran in a separate `dart run` right before the UTC test run, not inside the test process.

I confirmed the cross-account cases a2, a3, and a4 by running them.

## Observations (not blockers)
1. **Degraded storage path.** `extractFromBytes`/`backfill` now return `pending` without calling the server if the store isn't loaded and owned. That happens when the secure-storage read failed or the email couldn't be read. A Settings upload or retry in that state ends `pending` with no error shown. Before B2, the extracted text was kept in memory only and never saved, so nothing that was persisted is lost, and the document gets backfilled on the next successful load or sign-in. A follow-up could show an error message for this case.
2. **Merged requests mix failure handling.** If Settings (`keepPendingOnFailure: false`) joins a sign-in restore that's already running (`true`), a failure leaves the document `pending` instead of `failed`, and the reverse is also true. Either way the document is retried or can be retried. Nothing leaks across accounts.
3. **Skipped restore.** If the generation changes during the sign-in pull (for example a migration import calls `invalidateMirror`), that sign-in skips the restore. This is the safe direction, and the next Settings open or sign-in backfills.

## Ruling on the record
The B1 RED split (a1–a6 fail before the fix, a7 guard passes), the S1 CLEAR (including the rebase ruling), and the S2 PASS all match what I see at this head. My own runs reproduce S2's results for every case I spot-ran, and the cross-account isolation holds by run.
