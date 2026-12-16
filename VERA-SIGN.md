# VERA SIGN — Package C (Spikes posting fix), Tier R

**Verdict: SIGN** for head `b8daa3084e34e9d945a0abc94cd8c3d737c551b0` on `crew/spikes-posting-fix`.

Signer: Claude Vera (Claude lane). The Claude lane did not build the production change and did not supervise. Its only earlier contact was the test-only amendment 2f174139, whose content the supervisor dictated. Hearing date: Dec 16, 2026. This is a re-hearing: the first one (package 20261216T112532Z) stopped with no verdict when disk ran low. C: had 9.1 GB free during this hearing.

## Head and ancestry (fresh clone)

A fresh clone of `TScadden/jot-app` was made at `C:\Users\tyson\claude-work\spikes-vera-sign\app`.

- `origin/crew/spikes-posting-fix` = `b8daa308` and `origin/main` = `bbfe9445` (ls-remote matches).
- Chain: `b8daa308` → `2f174139` (B1 amendment) → `ac2240bd` (B1 fail-first tests) → `bbfe9445` (main). Each commit has one parent. `bbfe9445` is an ancestor of the head.
- `2f174139..b8daa308` touches four production files (`daily_biometrics_sync.dart`, `health_history_sync.dart`, `heart_day_series_store.dart`, `spike_input.dart`). It changes one test assertion: t-light "fully landed" now expects `spikeCount: 1` next to `spikeHighMs`. That change is disclosed and correct, because the light send must now carry both fields.

## Test runs (`flutter/test/spike_input_send_test.dart`, one file at a time, in the foreground)

Ran from `flutter/` after `flutter pub get`. `TEMP` and `TMP` were set to `C:\Users\tyson\claude-work\spikes-vera-sign\tmp`.

| Zone | Probe | Result |
| --- | --- | --- |
| America/Denver (`TZ` unset) | `offset=-7:00 zone=Mountain Standard Time` | **21/21 passed**, exit 0. t1, t2, t3 and t4 are all green. |
| UTC (`TZ=UTC`) | A probe test inside the `flutter test` process: `offset=0:00:00 local=13:07:58 utc=13:07:58Z`. Its expectation `offset == 0` passed. | **21/21 passed**, exit 0 |

Note: with `TZ=UTC` on Windows, Dart still reports the zone *name* as "Mountain Standard Time". The offset, which is what the code uses, is 0, so the UTC run is real. The probe file was deleted afterwards, and the working tree was clean.

`flutter analyze` on the four production files and the test file: **No issues found.**

## The core invariant

The invariant: every day post carries `spikeCount` and `spikeHighMs` from the same read, and no day row from this client stores a NULL spike count again.

Every path that posts daily-biometrics rows was traced at the head:

1. **Recurring / full-series sync (`DailyBiometricsSync._run`)**, which the regression broke. Each chunk row goes to one of these branches:
   - **Ledger hit for this owner, with `highMs`.** The row carries `spikeHighMs` plus the ledger's `count`, and that count overrides the store's. Both come from the same clean capture read: `record(... extractSpikeHighMs(v), count: computeDailyHrSpikeSummary(v)?.spikeCount)` at `health_history_sync.dart:1939`. `computeDailyHrSpikeSummary` returns null only when no sample has bpm > 0, so a non-null `highMs` (which needs bpm ≥ 100) always comes with a non-null count. The pair cannot split. In repair mode the pair is sent only if the ledger count equals the stored count. Otherwise the stored snapshot goes out without timestamps, and the pair is still not split.
   - **Ledger hit with count 0 or null, or signed-out with a backend.** `row.toJson()` sends the store's count. `toJson` leaves the key out when the value is null (`health_history_store.dart:263`) and never sends `null`. These rows have no qualifying readings, so leaving out `spikeHighMs` is the designed absence.
   - **No ledger entry (fresh process or isolate: the t1 and t2 case).** `_rowWithSavedSpikes` reads the owner-stamped saved HR series (`HeartDaySeriesStore.readSavedDayForSync`, which checks the owner on the day file). It computes `spikeHighMs` and `spikeCount` from the same sample list. It uses only the complete series, or today's series cut off at `coveredThroughMs`. If no saved series exists, it falls back to `row.toJson()`. This is the path whose absence caused the regression: posts stopped carrying the current count after a fresh process. It is now closed.
2. **Light today-only send (`sendTodaySpikeInput` → `sendSpikeInputFor`).** `highMs`, `spikeCount` and `stamp` are now required. Both values come from the one clean `readHrDayChunked` outcome. The old send posted `{date, spikeHighMs}` only; that row could create or keep a server row with NULL `spike_count`. It now posts `{date, spikeCount, spikeHighMs}`. A day with no ≥ 100 readings sends nothing.
3. **Legacy `TabsBackend.postDailyBiometrics` (sends `toJson` rows only).** It has no callers in `lib/`. The test-only typed `poster` keeps the legacy shape and is not reachable in production (`_sendsInputs` is true whenever `_backend` is used).

Result: the client never sends `spikeCount: null`. It never sends `spikeHighMs` without a count from the same read. The recurring path no longer depends on the in-memory ledger of the instance doing the posting. **The regression is closed.**

## Scope

The diff stays inside the four files that make up the posting path. Other changes are owner-safety and ordering guards on that same path:
- `await store.warmFromDisk()` before the run.
- The `stampIsCurrent` check now also applies to non-repair runs.
- A second check of the owner gate and owner stamp right before each POST.
- The light send waits for an in-flight full-series POST (`_inFlight`).
- An owner-stamped read of the saved series.

None of these widens what is sent or to whom. Each one can only stop a send. The ledger kept its in-memory, unpersisted design. No server, schema or UI change.

## Non-blocking notes

- `_rowWithSavedSpikes` gets "today" from `DateTime.now()` instead of the sync's injected clock. In production that is the same local date. A test that pins a different "today" would not reach this branch. Not a blocker.
- A day with no qualifying readings, no ledger entry, no saved series, and a NULL store count still leaves the count key out. That is the designed no-data absence, not this regression.

**SIGN.** No blockers.
