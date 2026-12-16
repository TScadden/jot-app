SUPERVISOR PAUSE

# S1 supervisor review — Daily Score minimum legs, B1 fail-first tests (Tier R)

- Reviewer: Claude review lane (S1 supervisor; not a sign).
- Reviewed head: `crew/daily-score-min-legs` @ `17d87b1d5c34719d2c7b995ee654a46de6be0482` (verified after a fresh clone). Base `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` = `origin/main` = merge-base.
- Diff: `RED-RECORD.md` plus five test files (one new, four extended). **No production code changed.** No test was edited or deleted. The only removed line is the `seriesStore:` argument in the shared `pumpHeart` helper (`intraday_chunked_read_test.dart`), which now passes stubbed IO.
- Spot-run: America/Denver (host zone, MST −07:00), Flutter 3.47.7 / Dart 3.13.5. Each file ran alone in the foreground with TEMP/TMP set to the scratch directory.

## Verdict summary

The 39 new cases are honest. All 19 RED cases fail on the base for exactly the reason and with exactly the values RED-RECORD states, and all 20 passing cases are real guards. No test pins a formula change. B2 is paused for two coverage gaps (check 2): the acceptance record is missing from the branch, and no test binds the ruling's "visible loading indication instead of silent dashes" clause.

## Required changes (quoted exactly)

1. "Commit SPEC.md, ACCEPTANCE.md (A1–A14, marker `daily_score_min_legs_v1`) and TEST-PLAN.md to `crew/daily-score-min-legs`, and add to RED-RECORD.md a table that maps each acceptance item A1–A14 to the test name(s) that exercise it."
2. "Add fail-first widget coverage for the ruling's loading indication: (a) Home, today, one leg only (resting HR), engine clock at or after 08:00 — the face shows `--` AND the pending line `Waiting on sleep and HRV` is visible (no score number, no provisional marker); (b) Home, today, two legs scored and the third leg not yet landed — a visible pending/updating indication accompanies the two-leg score. Each case must be RED on base bbfe9445 for the stated reason and recorded in RED-RECORD.md with updated tallies."

## Check 1 — every RED case fails for the stated reason

I read each assertion against the base code and then ran it. Observed values (Denver run):

| Case | Observed on base | Base cause (code) |
| --- | --- | --- |
| t1 resting HR only | `(100, null, null, 100)` | `computeDailyScore` returns non-null whenever `weightTotal > 0` (`daily_score.dart:588`), and the past-day path persists it (`:857-876`) |
| t1 sleep only | `(25, 25, null, null)` | same |
| t1 HRV only | `(70, null, 70, null)` | same |
| t2 zero anchor | `(0, null, null, 0)` | 72 vs 60 bpm reaches anchor 0. A one-leg fallback persists 0 |
| t4 third leg | `(46, 25, 70, null)`, expected `(60, 25, 70, 100)` | write-once skip for a non-provisional row (`:764-766`) |
| t7 one leg 09:00 | `(100, null, null, 100)` | the provisional carve-out at or after the cutoff (`:816-851`) |
| t7 two legs 07:00 | `(null×4)`, expected `(46, 25, 70, null)` | the completeness gate before the cutoff (`:830-833`) |
| t8 legacy replacement | `(100, null, null, 100)`, expected `(83, null, 70, 100)` | write-once skip (`:764-766`) |
| t8 legacy read (r70 file) | `No score stored for this day.` not found | the detail renders the stored one-leg score |
| t9 one-leg refresh | `refreshed`, expected `noChange` | the refresher replaces on any non-null computation (`daily_score_refresh.dart:222-257`) |
| t10 one-leg hydration | `(70, null, null, 70)` | `applyHydratedScores` has no leg-count floor |
| t11 raw RMSSD 0 | subscores `[null, 0.0, null]` | `row.hrvRmssdMs != null` admits 0 (`daily_score.dart:542-548`) |
| t11 raw RHR 0 | subscores `[null, null, 100.0]` | `row.restingHrBpm != null` admits 0 (`:564-571`) |
| t11 baseline medians | `(0.0, 0.0)`, expected `(40, 60)` | `_baselineValues` skips only null, never 0 (`:355-371`) |
| t11 seventh day | `(70.0, 70.0)`, expected `(null, null)` | a zero counts toward `baselineMinDays` (`:369`) |
| r2 late HRV | (arrived-after, depth) = `(0, 1)`, expected `(1, 0)` | the depth claim blames history while 28 HRV days exist |
| r5 partial sleep | (partial-arrival, 14-night) = `(0, 1)`, expected `(1, 0)` | same defect for sleep |
| r6 legacy incident | `(0, 1, 1, 1)`, expected `(1, 0, 0, 0)` | the legacy 0 face plus both depth claims still render |
| h1 empty Heart day | `Some of this day's heart data is missing.` not found | the terminal clean branch clears the notice |

Every row matches RED-RECORD's "Failures on the base" table, including every number.

## Check 2 — ACCEPTANCE A1–A14 coverage — **FAIL**

- SPEC.md, ACCEPTANCE.md and TEST-PLAN.md are **not on the branch** at 17d87b1d. `git ls-files` finds none of them, and `git grep daily_score_min_legs_v1` returns nothing. They also exist on no remote branch, and I found no local package folder holding them. The A1–A14 mapping therefore cannot be audited. → Required change 1.
- Against the ruling text itself, the tests cover: one-leg no score (t1, t2, t7, t8, t9, t10); two-leg score (t3, t7, t9, t10, r7); the 3-of-3 upgrade (t4, t7, t9); a biometric 0 is never a leg (t11 ×3, t2); a 0 never enters a baseline (t11 medians, seventh day, sleep need); the reason-line corrections (r1–r7); and the Heart empty-day notice (h1–h4).
- **Unbound: "with a visible loading indication instead of silent dashes."** No new test asserts any loading or pending indication. The base Home face renders `'--'` for a null score (`daily_score_circle.dart:94`), and `homeWaitingOnLine` (`daily_score_vocabulary.dart:142`) exists, but no new case pins it for the states the ruling creates. Today at one leg after 08:00 used to show a provisional score and will now have none. The two-leg → three-leg updating window is also unpinned. r3 covers only the detail screen's existing copy, and only at one leg. → Required change 2.

## Check 3 — the 20 passing cases are genuine guards — PASS

- t3: the stored score must equal the rounded 40:35 renormalized mean of the live subscores. It fails if two-leg scoring stops persisting or changes.
- t5 and t6: no churn on a scored day. A rewrite would change the blob, which both tests compare.
- t7 one leg at 07:00, and the first step of the t7 two-leg test: the unscored state holds. It fails if a one-leg score appears.
- t9 two legs → `refreshed (62, null, 35, 100)`, and t9 upgrade on sleep: it fails if the minimum floor over-blocks the refresh.
- t10 two-leg install, and t10 three-leg final with a stale refresh rejected: it fails if hydration over-blocks or the conflict rule regresses.
- t11 raw sleep 0, plus stored zeros ×3 (the store's ingest sanitization) and zero nights in Sleep Need: each would fail if zeros started counting.
- r1 and r4: depth reasons still show when depth is truly short, which guards against over-correcting. r3 shows the waiting copy, r7 the two-leg band and the absent resting HR.
- h2, h3, h4: the partial, failed and complete notice states.
- The `pumpHeart` helper change does not weaken existing cases. The full `intraday_chunked_read_test.dart` ran 13 passed / 1 failed, and the only failure is h1.
- Nit (non-blocking): r3 uses `DateTime.now()` for "today", so it can flake on a run that crosses local midnight.

## Check 4 — no formula, weight, anchor, baseline or version pins — PASS

No test references `dailyScoreAlgorithmVersion`. t3 restates the existing 40/35 weights (`daily_score.dart:167-169`), and t2 asserts the existing anchor `scoreRestingHrComponent(72, 60) == 0`. The literal tuples in t4, t6, t7, t9 and r7 (46/60/62/83) are the base formula's own outputs: the passing first steps of t4 and t6 produce them on the unchanged engine. These pin the unchanged formula and do not change it.

## Check 5 — RED-RECORD matches the branch — PASS (with limits)

- Base SHA, branch name, test-file list and the 20 / 19 new-case tally all match: 39 new cases = 21 + 3 + 3 + 8 + 4, and my run splits them 9/12, 2/1, 2/1, 4/4, 3/1.
- All 19 named failures and all named passes match my run.
- Not verified by me: the UTC run, the 512-case existing slice, and the `b1-stage1-*` logs, which are not on this machine. The brief asks for one zone only.

## Check 6 — spot-run (Denver, one file at a time, foreground)

| File (group filter) | Passed | Failed |
| --- | ---: | ---: |
| `daily_score_min_legs_test.dart` (whole file) | 9 | 12 |
| `daily_score_refresh_test.dart` (`t9: refresh minimum legs`) | 2 | 1 |
| `daily_score_sync_test.dart` (`t10: hydration minimum legs`) | 2 | 1 |
| `daily_score_r70_test.dart` (`widgets: minimum-legs reasons`) | 4 | 4 |
| `intraday_chunked_read_test.dart` (`Heart missing-data parity`) | 3 | 1 |
| **Total** | **20** | **19** |

This confirms the recorded 20 passed / 19 failed split.
