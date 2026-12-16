# VERA-SIGN — Daily Score minimum legs (Tier R)

**Verdict: NO SIGN — 1 blocker (B1).** Head reviewed: `6bb51135`
(crew/daily-score-min-legs). Signer: Claude Vera. Hearing date: Dec 16, 2026.

## Head and ancestry (fresh clone)

Fresh blobless clone of origin: `origin/crew/daily-score-min-legs` =
`6bb51135391f3b80935036334343cc1ef8cf0edf`. Ancestry verified with
`merge-base --is-ancestor`: 9f8e7d28 → c1eb7074 → 9349876d → 5998908a →
main `bbfe9445` (7 commits above main). File scopes match the record:
9349876d = the 7 production files; c1eb7074 = 3 test files; 9f8e7d28 =
home_screen.dart (1 line) + refresh test; 6bb51135 = 4 strings in
daily_score_screen.dart.

## Runs (foreground, one file at a time)

| Run | Zone | Result |
|---|---|---|
| daily_score_min_legs_test.dart | America/Denver | 21/21 pass |
| daily_score_min_legs_test.dart + tz probe | UTC | 21/21 pass; probe offset = 0 min |
| daily_score_refresh_test.dart | America/Denver | 49/49 pass |
| daily_score_r70_test.dart (r6 incident replay) | America/Denver | 50/50 pass |
| flutter analyze, 7 touched production files | — | No issues found |

TZ probe: under `TZ=UTC` Dart reported offset 0; under
`TZ=America/Denver` −420. The TZ variable takes effect on this host.
The probe file was removed and is not committed.

## Blocker

**B1 — Legacy 1-leg rows still reach surfaces outside the Daily Score
screens.** SPEC §3 ("No surface renders their number"), ACCEPTANCE A2
("no 0 anywhere") and A8 ("renders as unscored on every surface"), and
invariant 1 all require legacy rows to read as unscored everywhere. The
build applies `hasMinimumScore` only in Home, the history list/chart, and
the day detail. These readers still take raw `dailyScore`:

- `flutter/lib/src/data/wear_companion_sync.dart:377`: the watch today
  payload. **Demonstrated:** a legacy row `{restingHrBpm: 72,
  dailyScore: 0, scoreRestingHr: 0}` with a valid pull stamp produces
  `payload.score == 0`. That is the Dec 13 incident on the watch face and
  complications. It is reachable on install day for a today row written
  at 1 leg by the old provisional path, until a second leg lands.
- `flutter/lib/src/features/settings/progress_reports_page.dart:682`: the
  clinician report score loader.
- `flutter/lib/src/data/progress_report.dart:1509`: the report
  collector's default score read.
- `flutter/lib/src/data/medication_timeline.dart:412`:
  `scoreMapFromHistoryRows`. **Demonstrated:** it maps the same legacy
  row to `0`.
- `flutter/lib/src/data/correlation_engine.dart:1531, 1532, 1646, 1720,
  1786`: insight outcome values.

Past-day legacy rows persist indefinitely when the second leg never
arrives. The report, timeline and insight exposure is therefore
permanent, not just a window on install day.

**Cure (narrow):** gate each read above on `row.hasMinimumScore`, or
reclassify once at the store read so callers cannot miss it. Add one
test pinning a legacy 1-leg row as null/absent in the watch payload and
in one report/timeline loader. No other change is required for sign.

Recommended in the same round (not blocking):
`daily_score_background.dart:756` `_scoredDates` uses raw
`dailyScore != null`. A legacy day that gains its real ≥2-leg score is
therefore never "newly scored", and no score-ready notification posts.
The same swap fixes it.

## Invariants

1. **No score < 2 legs produced or displayed: FAILS (B1).** Production
   paths hold. The engine skips persistence below the floor
   (`daily_score.dart:710`). `persistScore(allowScoreUpgrade)` re-checks
   against the current row (`health_history_store.dart:2763-2771`).
   Refresh returns noChange below the floor (`daily_score_refresh.dart:225`).
   Hydration filters < 2-leg records (`daily_score_sync.dart:873`). Upload
   guards (`daily_score_sync.dart:757`). Display of legacy rows fails
   outside the Daily Score screens, as B1 lists.
2. **Stored 0 never a leg, never in a baseline: HOLDS.** `_nonzero` gates
   HRV/RHR legs, `_sleepNights` excludes ≤ 0 nights, and `_baselineValues`
   skips 0. t11 (9 cases) is green in both zones.
3. **2→3 exactly once, upward only; 3-leg write-once: HOLDS.** Two
   guards enforce it. The engine skips 3-leg rows and skips a 2-leg row
   unless the computation has all three. The store refuses
   `legs <= existing.scoreLegCount` on a ≥ 2-leg row. Both run on the
   current row. t4/t6 are green.
4. **Baseline-depth line only when verifiably short: HOLDS.**
   `dailyScoreMissingReason` returns `shortHistory` only after the
   reading is present, no saved/live score counts it, and the same
   series/zero-filtered baseline the scorer uses is below the minimum.
   The sleep check falls to `incomplete` (Cause D) whenever its history
   count is not short. That errs toward "not arrived", never toward a
   false depth claim. The incident replay (t2 + r6) is green end to end:
   no score, no stored 0, no depth lines.
5. **Marker: HOLDS.** `daily_score_min_legs_v1` appears exactly once in
   app sources (`daily_score.dart:753`). The per-ABI binary count is the
   release gate's job (A14) and was not re-checked here.

## Disclosures

1. **Docs gap: ACCEPTED.** The payload originals (SPEC 198 / ACCEPTANCE
   101 / TEST-PLAN 115 lines) are the ruling record, and this hearing
   used them. The branch's condensed copies are an index only. The
   originals should be committed to the branch in the cure round so the
   record travels with the code.
2. **Server insert-only: NOT A BLOCKER.** The ruling is satisfied by the
   local behavior. The watch builds its payload from the phone's local
   store (`buildWearTodayPayload`), not from the server, so the 3/3
   update reaches both screens the founder looks at. The server
   answers an `auto` overwrite as ignored, and the flush treats the
   response as success, so the queue does not wedge. The residue is a
   2-leg row on the server for other devices or a reinstall. Hydration
   installs it as incomplete, and the local engine completes it when the
   biometrics exist locally. Follow-up for the server lane: accept an
   `auto` record that strictly raises the leg count.
3. **STRING-B placement: CORRECT.** `daily_score_screen.dart:1116` shows
   only for today with no score and `missingScoreComponents` empty, i.e.
   all three legs count but no score is persisted yet.
   "Today's score has not been calculated yet." is literally true there.
   The replaced fallback ("waiting for health data") was false in that
   state.
4. **D1–D6:**
   - **D1 (legacy 1-leg rows unscored at read/render): CONFIRMED as policy.**
     The implementation is incomplete; see B1.
   - **D2 (single automatic 2→3 upgrade, upward, at most once):
     CONFIRMED.** It is double-guarded as described in invariant 3.
   - **D3 (algorithm version stays 3): CONFIRMED.** The component math is
     unchanged. Eligibility is not part of the formula identity, and the
     record's per-leg nulls already make leg count derivable from any
     record.
   - **D4 (refresh floor ≥ 2): CONFIRMED.**
   - **D5 (reason causes decided in the data layer): CONFIRMED.**
     `dailyScoreMissingReason` decides; the widget maps to strings.
   - **D6 (Heart empty-day notice parity scope): CONFIRMED.** The three
     `_error` sites now carry `heartPartialMessage` on examined-empty.
     The failed-read path is untouched. I did not re-run the Heart suite
     in this hearing; S1/S2 evidence stands for it.

## Not checked in this hearing

- background, face and Heart suites (not in the brief's run list)
- the per-ABI binary marker count
- whether a local legacy 1-leg row blocks a server 2-leg `auto` record
  at hydration. That is edge-only: the local engine supplies the real
  score when legs exist.

## To reach SIGN

Cure B1 with tests. A delta hearing then needs only the B1 diff, the new
tests, and the two Denver files plus one UTC run.
