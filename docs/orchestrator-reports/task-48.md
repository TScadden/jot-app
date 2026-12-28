# Task 48: coverage correctness gate (PR #447 finding 8, P0)

## Verification status: NOT RUN

`flutter analyze` and `flutter test` both needed an approval this lane did not
have. There are **no pass/fail counts**. The code and the new tests have only
been checked by reading them. No PR was opened (the lane was told not to
commit), and PR #447 itself could not be read (`gh` also needed approval), so
the work follows the task text.

Run before merging, from `flutter/`:

    flutter analyze
    flutter test test/hc_coverage_gate_test.dart test/hc_coverage_test.dart
    flutter test

## Change

- `flutter/lib/src/data/health_history_sync.dart`: a day answered only with
  zero or invalid values is no longer marked covered (resting HR, sleep, HRV
  RMSSD and SDNN, calories including the chunked salvage, and the spike walk).
  Pass diagnostics count such a due day as failed, not read.
- `flutter/lib/src/data/hc_coverage.dart`: doc comment only.
- `flutter/test/hc_coverage_gate_test.dart`: 5 new tests (zero-only, valid,
  explicit empty, out-of-range HRV, later successful read).

Read windows, batching and overlap code are unchanged.

## Judgement calls to confirm

1. **Explicit empty** means a clean response (no error or partial code) that
   does not mention the date at all, or a clean day read with no samples. There
   is no per-date "no data" flag in the bridge. If absence should not count,
   this needs a bridge change.
2. **In range** means above zero, plus HRV at most 500 ms (the server's limit,
   cited in `tabs_backend.dart`). I found no other upper bounds. The gate does
   not change which values are stored.

## Consequences and limits

- Days that always answer 0 stay due on every pass. This includes iOS calorie
  days with no data (the bridge sends 0). The existing widening rule can then
  make a leg read up to 30 extra days per pass, and zero-only spike days older
  than 31 days keep the spike backfill from completing.
- iOS HealthKit reports a denied read as an empty success, so absent dates
  there are still marked covered.
- Marks already stamped on zero-only evidence are not cleared.
- The heart day-series cache still stores a zero-only past day as complete.
  Coverage retries the day regardless, but I did not check what the Heart
  screen shows in the meantime.
- Workout coverage is unchanged.
