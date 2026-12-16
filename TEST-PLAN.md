# Daily Score minimum legs test plan

## Scope

Exercise the score engine, legacy reads, refresh, hydration, Daily Score detail and Home, and the Heart day screen. Use the established Flutter unit and widget harnesses with seeded health history and in-memory storage. Keep the scoring formula, component fixtures, and production code out of the B1 amendment.

| Test file | B1 coverage |
| --- | --- |
| `flutter/test/daily_score_min_legs_test.dart` | Past-day and today score floor, renormalization, one-time third-leg upgrade, write-once guards, legacy replacement, and zero handling. |
| `flutter/test/daily_score_refresh_test.dart` | Explicit refresh at one, two, and three legs. |
| `flutter/test/daily_score_sync_test.dart` | Reject one-leg hydration, accept two-leg hydration, and retain a final three-leg result against a stale refresh. |
| `flutter/test/daily_score_r70_test.dart` | Legacy detail reads, baseline depth and arrival copy, and two-leg detail. |
| `flutter/test/intraday_chunked_read_test.dart` | Empty, partial, failed, and complete Heart day reads. |
| Home widget coverage required by S1 | One leg with waiting copy at or after 08:00, and a scored two-leg day with a visible pending indication. |

## Home regression cases

1. Seed enough baseline history and only a countable resting HR reading for today. Run the engine at a deterministic local 09:00 and pump Home through its score load. Scope assertions to the Daily Score face and its status line. Require `--` and `Waiting on sleep and HRV` together, with neither a numeric Daily Score nor `Provisional`.
2. Seed countable sleep and HRV for today and leave resting HR absent. After the engine persists the two-leg score, pump Home through the same load and require both the numeric score and a visible pending or updating indication for the outstanding leg.

## Run and record

- Run Flutter tests from `flutter/`, one test file per foreground invocation. Use the test-group filter when a file contains cases outside the slice.
- Run the new cases in `America/Denver` against base `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a` and the amendment head. Verify the Dart process's local offset. Spot-check the new cases once in UTC.
- Record exact assertion failures, counts, and observed UI states in `RED-RECORD.md`. A compilation, fixture, or setup failure does not establish a RED case. Green verification requires an implementation that satisfies the two UI assertions.
