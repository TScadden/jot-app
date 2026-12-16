# Daily Score minimum legs · Stage B1 red record

- Base `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` matched both local and remote `main` at setup. The brief's SHA had extra trailing characters after the 40-character Git ID.
- Branch `crew/daily-score-min-legs`. The standing fresh clone from the waived run was clean and already on the requested branch.
- These tests used the unchanged base implementation in the isolated Flutter harness. The ARTEMIS prerequisite was waived by the coordinator.

## Test slice results

| Zone | Dart probe | New cases passed | New cases failed | Existing cases passed | Existing cases failed |
| --- | --- | ---: | ---: | ---: | ---: |
| America/Denver | `Dart local zone: -07:00 Mountain Standard Time` (MST) | 20 | 19 | 512 | 0 |
| UTC | `Dart local zone: +00:00 Mountain Standard Time` | 20 | 19 | 512 | 0 |

These are the original B1 results. The two S1 Home cases are pending and are excluded from the tally. At reviewed head `17d87b1d`, the production and dependency trees match `bbfe9445`. The same Home widget assertions would therefore exercise the same implementation on both revisions.

Windows reports its host zone name with the UTC process override. Dart's local offset was `+00:00` with `TZ=UTC`, and the host setting stayed in Denver.

The existing slice covered Daily Score, Heart, intraday reads, and health-history store and sync suites. The integrated release head is reserved for the full suite. The expanded runner logs and zone probes are in the stage workdir's `tmp` directory under `b1-stage1-*`.

## Failures on the base

| Case | Observed result and cause |
| --- | --- |
| t1 · resting HR only | The past-day fallback persisted `100` and a resting-HR subscore of `100` from one leg. |
| t1 · sleep only | The past-day fallback persisted `25` and a sleep subscore of `25` from one leg. |
| t1 · HRV only | The past-day fallback persisted `70` and an HRV subscore of `70` from one leg. |
| t2 · zero-anchor incident | Resting HR at 72 bpm against 60 reached the valid component anchor of zero. The one-leg fallback persisted both daily and resting-HR scores as `0`. |
| t4 · third leg | The engine treated the stored `46` as final. The late resting-HR leg should have changed it to `60`. |
| t7 · one leg after cutoff | At 09:00 the base's provisional path persisted `100` with only resting HR. |
| t7 · two legs before cutoff | At 07:00 the old completeness gate left all score fields null after HRV landed alongside sleep. The expected two-leg score was `46`. |
| t8 · legacy replacement | The engine left the old `100` frozen once HRV landed. The expected replacement was a two-leg score of `83`. |
| t8 · legacy read | The detail view rendered a score for the stored one-leg record while resting HR was still the only live leg. |
| t9 · one-leg refresh | The refresher returned `refreshed` where the minimum floor requires `noChange`. |
| t10 · one-leg hydration | Hydration installed a `70` score and a `70` resting-HR subscore from an incoming one-leg record. |
| t11 · raw RMSSD zero | A raw `0` RMSSD reading received an HRV subscore of `0.0`. It should count as missing. |
| t11 · raw resting-HR zero | A raw `0` bpm reading received a resting-HR subscore of `100.0`. It should count as missing. |
| t11 · baseline medians | Raw zero values shifted the RMSSD and resting-HR medians from `40` and `60` to `0` and `0`. |
| t11 · seventh baseline day | One raw zero plus six real values unlocked both seven-day baseline gates. Both components returned `70.0`. |
| r2 · late HRV | With deep history and a countable live HRV leg, the detail showed one baseline-depth claim and zero arrived-after lines. |
| r5 · partial sleep | The fixture has 28 earlier nights and the full Sleep Need v2 replay marks the short target night `partialNight`. The detail showed one 14-night claim and zero partial-arrival lines. |
| r6 · legacy incident | The detail displayed the old score face and both depth claims despite the live computation now having all three legs. The no-score state was absent. |
| h1 · successful empty Heart day | Both no-readings lines rendered. The terminal clean branch cleared the notice, so the missing-data sentence was absent. |

## Passing cases and fixture notes

- t3, t5, t6, t7 before the cutoff with one leg, both valid t9 refresh shapes, and the accepted t10 hydration shapes including stale-record protection passed. t6 passed as the write-once regression guard.
- t11 passed for raw sleep zero, the stored-only zero cases, and excluding zero nights from Sleep Need. Normal store ingest strips biometric zeros. Direct row fixtures expose the scorer's independent HRV and resting-HR zero handling.
- r1, r3, r4, r7, h2, h3, and h4 passed. h2 confirmed the existing partial-day notice. Every case specified as red reproduced on the base.
- r5 uses a short stored session followed by a normal night to trigger the existing partial-night guard in the full replay. The base score adapter stops at the scored date. The test verifies the guard in the full replay and checks the screen copy against that stored shape.

## Test files

- `flutter/test/daily_score_min_legs_test.dart` (new)
- `flutter/test/daily_score_refresh_test.dart`
- `flutter/test/daily_score_r70_test.dart`
- `flutter/test/daily_score_sync_test.dart`
- `flutter/test/intraday_chunked_read_test.dart`

## Acceptance coverage

The A1–A14 definitions were reconstructed from the S1 review and this record. The table names cases from the original B1 slice and identifies the open Home coverage.

| Item | Test names |
| --- | --- |
| A1 | `t1: past day with only resting HR stays unscored`, `t1: past day with only sleep stays unscored`, `t1: past day with only HRV stays unscored` |
| A2 | `t2: one resting HR leg at the zero anchor stores no score` |
| A3 | `t3: two legs use the rounded 40:35 renormalized mean`, `r7: two-leg detail shows score, band, and absent RHR` |
| A4 | `t4: a third leg upgrades a two-leg score exactly once`, `t7: today at two legs scores before 08:00 and later upgrades`, `refresh upgrades a persisted two-leg score when sleep lands` |
| A5 | `t5: changed values do not churn a two-leg score`, `t6: a complete score is write-once as values change` |
| A6 | `t7: today with one leg stays unscored at 7:00`, `t7: today with one leg stays unscored at 9:00`, `t7: today at two legs scores before 08:00 and later upgrades` |
| A7 | Open. Both Home status cases in `TEST-PLAN.md` still need executable widget coverage. `r3: missing HRV today is still waiting on data` covers only detail. |
| A8 | `t8: a legacy one-leg score waits for a real two-leg result`, `t8: the detail read treats a one-leg legacy row as unscored`, `r6: a legacy one-leg record still reads as unscored` |
| A9 | `one leg returns noChange and leaves the row untouched`, `two legs persist a score on an unscored day`, `refresh upgrades a persisted two-leg score when sleep lands` |
| A10 | `one-leg record installs no score on an unscored day`, `two-leg record installs with the absent subscore null`, `three-leg record is final and a stale refresh cannot displace it` |
| A11 | `t11: raw zero sleep never counts as a leg`, `t11: raw zero RMSSD never counts as a leg`, `t11: raw zero resting HR never counts as a leg`, `t11: stored zero sleep alone never persists a score`, `t11: stored zero RMSSD alone never persists a score`, `t11: stored zero resting HR alone never persists a score` |
| A12 | `t11: raw zeros cannot skew the baseline medians`, `t11: raw zero baseline values cannot supply a seventh day`, `t11: zero nights cannot affect the sleep baseline or need` |
| A13 | `r1: an existing HRV reading with five priors needs history`, `r2: late HRV that now counts gets the arrived-after reason`, `r3: missing HRV today is still waiting on data`, `r4: stored sleep with 13 prior nights needs more history`, `r5: a partial sleep session with history gets the arrival reason`, `r6: a legacy one-leg record still reads as unscored` |
| A14 | `h1: a completed empty day shows the notice and both lines`, `h2: a partial day with samples keeps the notice`, `h3: failed read shows only the failure notice`, `h4: a complete day with samples shows neither notice` |
