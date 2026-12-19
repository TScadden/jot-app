# Battery fix3 B2 record

## Gate status

Both B2 findings are implemented. The Dec 15 coordinator ruling resolves the paired-partial capture gate with a base-drift correction in `g1-3`.

The branch was rebased onto `origin/main` at `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. Commit `e8e10766` records the rebase and original h1 pause. The Dec 15 ruling kept h1 intact and requires clear to finish while a dispatched write is held. The isolation file has Git blob ID `b980c4f9fc9c874b58e5759fcf5631ccd22909d2` at both the original B1 head and the B2 implementation head.

## Finding 1 · Owner isolation

Clear writes a fresh random owner epoch to a separate app-private file and removes the secure-storage battery blob. The epoch file is flushed and replaced by rename. The persist path can write only the battery blob. The separate epoch also fences a session warmed before a blob existed. An absent epoch still accepts a legacy untagged blob when its owner matches. A session that discovers a different epoch or owner discards its binding, so another capture with its old stamp stays revoked.

The foreground and WorkManager engines use the Flutter process-wide isolate name server to share the writer lock and the current in-memory fence. Clear has its own lock and rotates the in-memory fence before touching storage. Cached readers check that fence before serving summaries, starts, overrides, calibration, samples, and feature rows. Mutations recheck the stamp and durable epoch after the storage read. This lets clear finish during a held read or write. [Flutter engine isolate setup](https://github.com/flutter-team-archive/engine/blob/main/runtime/dart_isolate.cc)

For paragraph 3 of the ruling, a write that has already been dispatched may land bytes stamped with its old epoch. Cold warm compares the blob's epoch with the separate file before adopting it. Existing instances also lose their in-memory binding when the fence rotates. The late writer checks the epoch again and deletes its stale blob while holding the writer lock. Cold warm independently rejects and scrubs an epoch-mismatched blob under the same lock, so a scrub cannot erase a current writer's commit. The stale bytes cannot make a cleared summary readable during the cleanup window.

The writer lock spans the read, mutation, and write. Same-generation writers work against the previous committed state in sequence. The local queue keeps operations ordered within a store and starts fresh in the caller's zone after it drains.

## Finding 2 · Calibration races

Every mutation loads the current disk snapshot under the writer lock before applying the existing per-day rules. This lets the finalization guard see the first committed walk, sends a late HR delta through the retained sample union and normal accrual, and gives aggregate seeding the current live and finalized days. Finalization with retained live samples uses the current series for accrual while keeping the supplied morning inputs. An explicit complete HR series still replaces the retained series. Feature rebuilding uses the committed labels, and a repeated capture preserves the already finalized morning inputs.

| Test | Clause |
| --- | --- |
| h1 | Clear completes while the write is held. Cold warm cannot reload the late day, and the storage-key check sees no owner data. |
| h2 | Overlapping same-generation writers preserve D1 and D2. |
| h3 | The separate epoch revokes a session warmed with an absent blob. |
| h4 | Repeated captures with a rejected session cannot rebind the cleared owner. |
| h5 | The first finalization retains its morning start, hold, and B0. |
| h6 | Same-date sample deltas accrue together to 2 high minutes, 6 peak minutes, and 14 EU. |
| h7a | A real walk replaces an earlier aggregate and supplies the morning start. |
| h7b | Seeding after a walk preserves the walk. |
| h8 | Repeated capture preserves the walked summary and landed morning score. |

## Base-drift correction

Main commit `403afd8a`, shipped via the VC 100272 forward-merge, requires today-only score evaluation on partial captures. At or after the 08:00 cutoff, sufficient landed legs can produce a score before battery processing. The paired-partial `g1-3` fixture runs at 09:00 on Dec 15 with resting HR, sleep, and a partial HRV response. The `e8e10766` baseline with the pre-implementation battery store returned 0 PASS / 1 RED at the same daily-score assertion, which expected `null` and received `82`. Main's provisional-starvation suite passed 7/7 in the gate rerun that reproduced this mismatch. The coordinator ruled that shipped main behavior supersedes the old expectation. The [daily-score assertion](flutter/test/energy_battery_capture_test.dart#L386) now expects `82`. Once that assertion passed, the directly coupled battery-start assertion reported `100` against its old null expectation. It now expects the start of `100` produced from the landed score.

## Suite runs

Runs used Windows Mountain Standard Time with `TZ=America/Denver` and `TEMP` and `TMP` set to the clone's `tmp` directory.

| Source | Run | Result |
| --- | --- | --- |
| `7a4822d6` | Full isolation suite immediately after replay | 3 PASS / 6 RED, exit 1. h1, h2, h3, h5, h6, and h7a failed. |
| `d25b6c24` | Full isolation suite after preserving main's single post-capture sync | 3 PASS / 6 RED, exit 1. Same split. |
| `813356b2` | Full isolation suite after Finding 1 | 6 PASS / 3 RED, exit 1. h1–h4, h7b, and h8 passed. h5, h6, and h7a stayed RED. |
| Finding 2 working tree | Full isolation suite after Finding 2 | 9 PASS / 0 RED, exit 0. |
| `8f3bd9d7` | All six energy battery test files | 85 PASS / 1 RED, exit 1. Capture 4/5, engine 21/21, isolation 9/9, morning 14/14, store 23/23, widget 14/14. The paired-partial `g1-3` assertion is the sole failure. |
| `8f3bd9d7` | Flutter and Dart targeted analysis of `energy_battery_store.dart` | 2 info diagnostics on both runs. Flutter exited 1 and Dart exited 0. Corrected in `3ad14694`. |
| `e8e10766` | Targeted paired-partial `g1-3` baseline | 0 PASS / 1 RED, exit 1. Expected `null`, got `82` at the same assertion. |
| `3ad14694` | All six energy battery test files plus main's provisional-starvation suite | 92 PASS / 1 RED, exit 1. Battery split unchanged at 85 PASS / 1 RED. Main's provisional-starvation suite passed 7/7. |
| `3ad14694` | `flutter analyze --no-pub lib/src/data/energy_battery_store.dart` | No issues found, exit 0. |
| Daily-score correction only | `g1-3` spot run | 1 PASS / 1 RED, exit 1. The clean pass passed. The paired-partial score assertion passed and its battery-start assertion expected `null`, got `100`. |
| Final B2 correction | All six energy battery test files | 86 PASS / 0 RED, exit 0. Capture 5/5, engine 21/21, isolation 9/9, morning 14/14, store 23/23, widget 14/14. |
| Final B2 correction | Standalone pinned isolation suite | 9 PASS / 0 RED, exit 0. The test file matches the original B1 blob. |
| Final B2 correction | Main's `score_provisional_starved_test.dart` standalone | 7 PASS / 0 RED, exit 0. The suite matches the `403afd8a` blob. |
| Final B2 correction | `flutter analyze --no-pub lib/src/data/energy_battery_store.dart test/energy_battery_capture_test.dart` | No issues found, exit 0. |

## Coverage limits

The pinned tests use separate Dart store objects over one fake disk. Coverage still open includes separate Flutter engines, the real epoch file and secure-storage crash durability, a held disk read, a read in the interval between the late assignment and cleanup, and termination in that interval. The production locks are process-scoped. If a Flutter engine is abruptly destroyed while it holds a lock and the process survives, the name-server registration can persist until process restart. The separate epoch still fences cleared data in that case.
