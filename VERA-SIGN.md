# VERA-SIGN — Package A, Dad's habit reconcile fix (Tier R)

**VERDICT: SIGN** — head `1f23919e949f51cbcfcb49ddcca4182223957454` on `crew/dad-habit-reconcile`.

There are no blockers. The four advisories (A1–A4) below do not block this sign.

- Signer: Claude Vera (Tier R). I did not build or supervise this package. I changed no code.
- Date: 2026-12-16, America/Denver.
- Disk: C: had 4.9 GB free at the start and 4.4 GB after the runs. Both are above the 4 GB stop line.
- Toolchain: Flutter 3.47.7. Windows zone `Mountain Standard Time`.

## 1. Head and ancestry (fresh clone)

I cloned `https://github.com/TScadden/jot-app.git` fresh into `C:\Users\tyson\vera-fresh\jot` and checked out the head.

- `HEAD` = `origin/crew/dad-habit-reconcile` = `1f23919e949f51cbcfcb49ddcca4182223957454`.
- The base `5ef452a94df5905ce79904a5cbf05b8852dd7830` is an ancestor of the head. The delta is exactly one commit (`rev-list --count 5ef452a9..HEAD` = 1).
- `origin/main` = `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. It is an ancestor of both the base and the head. `merge-base(5ef452a9, main)` = `bbfe9445`.
- **Wording correction (not a blocker):** the brief says the base is a "verified ancestor of main bbfe9445 lineage". The direction is the other way round: main `bbfe9445` is an ancestor of the base. The base is **not** an ancestor of main, because the package is not merged yet. Main has not moved since then, so the branch is current with main and needs no forward merge.
- The B1 files `habit_reconciliation_p1_p5_test.dart` and `habit_reconciliation_p6_p9_test.dart` are unchanged between `5ef452a9` and `HEAD` (`git diff --quiet`).

## 2. B2 diff read

The diff covers 9 files: 4 production and 5 test, +469 / −402. I read all of it.

- `tabs_backend.dart`: all three writes go through `_writeHabit`: `logHabit`/`logHabitDetailed`, the time PATCH and the color PATCH. The first send applies any known replacement ID. Recovery runs only on `404` with body `code == HABIT_NOT_FOUND`. Recovery pulls the list once, resolves the replacement and retries **once**, pinned to the same session token. A token change throws `StateError` inside `send()`. That throw is caught by `_sendAuthedDetailed`'s `try/catch` (null response) and is not a crash. Any other status (500, an unrelated 404, 400) returns at once, with no GET and no retry. On an accepted log, the cached snapshot is patched so the Habits tab can render it without another GET.
- `createHabit`: it returns only a server row that it has verified. The row must carry the POST's ID, or, if no ID came back, be a single new title/time/color match that was not in the earlier snapshot. A 2xx response with no verifiable row now returns null. The earlier "placeholder on 2xx" hardening is reversed, and `tools_r47_test` was updated to match. The verify pull means a landed POST is still found, so this change does not invite a duplicate retry.
- `fetchHabitsOrNull`: a pull that has a previous snapshot reconciles it. A missing ID binds to a single unclaimed exact match. If there is no single match, the habit is re-created once (POST, then a verify pull) under the same token. If that POST fails, nothing is retried. Title-less phantoms are dropped. Concurrent pulls wait on `_habitsReconciling`, so two pulls cannot re-create the same habit twice. The epoch gating is kept.
- `today_summary.dart` / `today_summary_card.dart` / `habits_screen.dart`: habit completion in the Daily Summary now comes from `habit.logs` (server). The History "Completed habit:" entry is still written and deleted as a mirror. The refusal copy appears on `HABIT_NOT_FOUND`. The Habits tab applies `lastKnownHabits()` after a write instead of issuing another GET.
- **Ownership and the Tabs database:** no server code, ownership check or auth path changed. Every request still carries the session bearer token, and recovery cannot switch accounts mid-flight. The client does not touch the Tabs database.
- All changes are inside the seam the B1 probes define. I found nothing outside it.

## 3. Runs (fresh clone, foreground, one file at a time)

| Run | Zone | Command (from `flutter/`) | Result |
| --- | --- | --- | --- |
| p1–p5 file (p1 matrix, p1a/b, p2, p3, p4, p5 guards) | America/Denver (probe `-7:00`, Jul `-6:00`) | `flutter test --no-pub --reporter expanded test/habit_reconciliation_p1_p5_test.dart` | exit 0, **+25 −0** |
| p6–p9 file (p6 create-verify-bind 8, p7, p8, p9) | America/Denver | `flutter test --no-pub --reporter expanded test/habit_reconciliation_p6_p9_test.dart` | exit 0, **+14 −0** |
| p1 group | UTC (`TZ=UTC0`, probe `offset=0:00`) | `TZ=UTC0 flutter test --no-pub --reporter expanded --name "p1" test/habit_reconciliation_p1_p5_test.dart` | exit 0, **+6 −0** |
| Existing suites changed by B2 | America/Denver | `daily_summary_race`, `habits_mosaic`, `habits_time_100137`, `today_summary_r35`, `tools_r47` | all exit 0: +5, +19, +30, +80, +46 |

In total, all **39 of 39** B1 cases pass in Denver.

**The p5 no-recovery guards were confirmed by running them**: p5a (a normal toggle sends exactly one POST and causes no re-fetch storm) passed, and so did p5b for 500 and for an unrelated 404 on both the log and the PATCH paths (no retry, no re-fetch). The six surface cases also passed: p5 normal, 500 and other-404, each via Habits and via Daily Summary.

**UTC probe caveat (A3):** on Windows, Dart's `TZ=UTC0` gives a December offset of `0:00`, which makes the run valid for December dates. However, the CRT still reports zone name `Mountain Standard Time` and a July offset of `+1:00`. The run also happened at 07:41Z, when the UTC date and the Denver date were both Dec 16, so it did not cross a day boundary between the two zones.

## 4. Ruling on the record

- B1 (fail-first, 39 cases at `5ef452a9`): accepted. The files are unchanged in the delta, and they now pass.
- B2 (`1f23919e`): every behavior claimed in the record is backed by a passing case. That covers the bind-to-server-ID retry on log and both PATCHes, no retry after a failed re-creation, the two-attempt stop, the single write with zero recovery GETs for normal writes, 500s and unrelated 404s, and exactly one check-in write for undo and for delete-then-recreate.
- S2 PASS (`crew/dad-habit-s2-review` @ `91633f2c`, `S2-REVIEW.md`): its head and base match what I verified. My independent runs agree with all of its spot-run groups.

## 5. Advisories (not blockers)

- **A1 — re-creation also resurrects habits deleted elsewhere.** B1 p4a requires a titled habit that is missing on the server to be re-created on reconcile. As a result, a habit deleted on another client (web, native or a second device) while this app process holds a snapshot will be re-created on the phone's next pull. Deletes made on the phone itself are safe, because `deleteHabit` prunes the snapshot. The snapshot lives only in memory, so the exposure ends when the app restarts. This is the spec working as written, and B1 and S1 approved those semantics. Product should confirm it before a multi-client release.
- **A2 — the brief's ancestry wording is reversed** (see §1). The facts are fine.
- **A3 — the UTC run has limits** (see §3).
- **A4 — the Daily Summary habit-completion rule changed.** The Round 41 rule "delete the History entry to restore the habit" no longer applies to habits, because server logs now decide completion (p7a/p9a). Medications still follow the History-entry rule. Release notes should say so.

The verdict stands: **SIGN** `1f23919e949f51cbcfcb49ddcca4182223957454`.
