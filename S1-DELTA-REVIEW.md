SUPERVISOR PASS

# S1 delta re-review — Daily Score minimum legs, B1 amendment (Tier R)

- Reviewer: Claude review lane (S1 supervisor that issued the PAUSE at `59bd320f`; not a sign, not the builder). No code changed.
- Reviewed head: `crew/daily-score-min-legs` @ `5998908a06f2f9110795230ab81defcc68e04c8a` (= `origin/crew/daily-score-min-legs` after fetch). Delta over the paused head `17d87b1d`: `9a805b26` (docs) and `5998908a` (new cases).
- Base `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. `git diff bbfe9445 5998908a -- flutter/lib` is empty: still no production code on the branch.
- Scope: only whether the two required changes are satisfied.
- Environment: Flutter 3.47.7 / Dart 3.13.5. One file per foreground run, TEMP/TMP set to scratch. The Dart local offset was probed at `-7:00` under `TZ=MST7MDT` and `0:00` under `TZ=UTC`.

## Required change 1 — acceptance record on the branch — SATISFIED

- `SPEC.md`, `ACCEPTANCE.md` and `TEST-PLAN.md` are committed at `9a805b26`. `ACCEPTANCE.md` carries marker `daily_score_min_legs_v1` and items A1–A14.
- `RED-RECORD.md` has an "Acceptance coverage" table that maps each of A1–A14 to named tests. I checked every name in it against the five test files. All 41 resolve. Eleven are built by interpolation (the `t1`, `t7` and `t11` loops), and I confirmed those names from an expanded-reporter run.
- Substance vs my pause terms: nothing is missing. Each ruling clause I listed in S1 check 2 has an item, and the item maps to the tests I credited there:
  - one-leg no score: A1, A2, A6, A8, A9, A10
  - two-leg score: A3
  - the 3-of-3 upgrade: A4
  - write-once: A5
  - a zero is never a leg: A11
  - a zero never enters a baseline: A12
  - reason lines: A13
  - Heart notice: A14
  - the loading indication, which was unbound in S1: A7.
  
  Spot checks of wording against the tests: A2 says "no score metadata", and t2 asserts `scoreMetaFor(_target)` is null. A6 says "two legs can score before 08:00 and upgrade later", which matches the t7 two-leg test. I found nothing wrong.
- Caveat (non-blocking, stated as the brief asks): `ACCEPTANCE.md` says outright that it was reconstructed from my S1 review and the RED record, because the coordinator package was unavailable. I never had the original A1–A14 text either (S1 check 2). So I can confirm only that the reconstruction is consistent with the ruling clauses quoted in S1 and with the tests. I cannot confirm that it is word-for-word the coordinator's checklist. When the package folder is reachable, the coordinator should diff it against the original. Any divergence is a docs fix and does not reopen B1.

## Required change 2 — fail-first Home loading indication — SATISFIED

Two cases were added to `group('widgets: Home header')` in `flutter/test/daily_score_r70_test.dart`:

- **(a)** `a7: Home with only resting HR at 09:00 shows dashes and waits`
  - Setup: 28 full prior days plus resting HR only for today. The engine runs with `now` at today 09:00 through the gated today path (`completeOnlyDate: today`), then Home is pumped.
  - Assertion: on the hit-testable face and score column, `(face text, 'Waiting on sleep and HRV' count, 'Provisional' count) == ('--', 1, 0)`.
  - This is exactly term (a): the dashes and the waiting line together, no number, no provisional marker.
- **(b)** `a7: Home shows a pending indication alongside a two-leg score`
  - Setup: sleep and HRV today, no resting HR. The two-leg score of 46 is persisted through the ungated engine path, then Home is pumped.
  - Assertion: `(face text, count of visible waiting|pending|updating|loading text in the score column) == ('46', 1)`.
  - This is term (b): a visible indication together with the two-leg score.

Both REDs are for the stated reason, not for setup:

- On base, (a) gets `(100, 0, 1)`. That is the provisional carve-out persisting 100 from one leg (S1 check 1, t7 row). Home then paints the number plus `Provisional`, and the pending line is suppressed because `_todayScorePending` requires a null score (`home_screen.dart:557-559`, `:4467-4485`).
- On base, (b) gets `(46, 0)`. The stored score clears `pending`, so nothing under the face says the resting HR leg is still due.
- Both failures are assertion mismatches on rendered state. Neither is a compile, fixture or setup failure.

B2 heads-up (not a defect): (a) cannot be turned green by the engine change alone. Once one-leg `computeDailyScore` returns null, Home's `pending` derivation (`home_screen.dart:557-559`) also evaluates false on this fixture, because no row is scored. So Home's pending logic must change too, which is the point of the binding.

The `showHome` helper extraction moves the existing `score face appears in the corner band…` test body without changing it. That test passes on head (+1 in the group run). The unmodified original passes on base.

## Spot-runs (all foreground, one file per invocation)

| Rev | Zone | File / filter | Result | Signatures |
| --- | --- | --- | --- | --- |
| head `5998908a` | Denver | r70 `widgets: Home header` | +1 −2 | (a) `(100, 0, 1)` vs `(--, 1, 0)`; (b) `(46, 0)` vs `(46, 1)`; corner-band passes |
| head `5998908a` | UTC | r70 `a7: Home` | +0 −2 | same two pairs |
| base `bbfe9445` + head's r70 test file | Denver | r70 `a7: Home` | +0 −2 | same two pairs |
| base `bbfe9445` (unmodified) | Denver | r70 `corner band` | +1 | — |
| head | Denver | `daily_score_min_legs_test.dart` (whole file) | +9 −12 | matches record |
| head | Denver | refresh `t9: refresh minimum legs` | +2 −1 | matches record |
| head | Denver | intraday `Heart missing-data parity` | +3 −1 | matches record |
| head | Denver | min-legs `t4: a third leg` | −1 | `(46, 25, 70, null)` vs `(60, 25, 70, 100)`, as in S1 |

Every count and signature matches `RED-RECORD.md`: 9/12 for minimum legs, 2/1 for refresh, 3/1 for Heart, and both a7 pairs on base and head. The base run was an in-place detached checkout of `bbfe9445` with only `flutter/test/daily_score_r70_test.dart` overlaid from head, then restored. The tree was clean before and after.

Not re-run by me: the full 41-case slice in UTC (only the two new cases ran in UTC), sync `t10`, and the 512-case existing slice. I also did not inspect the stage workdir logs under `tmp/b1-amendment-5a6de4a4/`, which are not on this machine. The recorded 20 / 21 tally is arithmetically consistent: 41 = 21 + 3 + 3 + 10 + 4, split 9/12, 2/1, 2/1, 4/6, 3/1.

## Non-blocking notes for B2

1. (b) binds the indication to visible **text** matching `waiting|pending|updating|loading`, exactly once in the score column. A spinner-only or icon-only indicator would not satisfy it. That is acceptable as a binding of "visible pending/updating indication", but B2 should know it before choosing a design. A line such as `Waiting on resting HR` (from the existing `homeWaitingOnLine`) satisfies it.
2. Both new cases take "today" from `DateTime.now()`, so a run that crosses local midnight can flake. This is the same nit as r3 in S1.
3. (b) seeds through the ungated engine rather than the 08:00-gated today path. That is fine, because Home reads the store and t7 covers the gated engine path.

## Verdict

**SUPERVISOR PASS.** Both required changes from the S1 PAUSE are satisfied at `5998908a`. B2 may proceed.
