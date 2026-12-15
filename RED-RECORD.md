# RED-RECORD — Stage A3 (Dad Habit Reconciliation)

- Branch: `crew/dad-habit-reconcile`
- Base commits: `0eda5771` (`p1`–`p5`), `80daff4b` (`p6`–`p9`)
- Full run log: `C:\Users\tyson\agy-work\dad-habit-reconcile\red-run.log`
- Exit code: `1` (`00:04 +2 -16: Some tests failed.`)

## Zone Probe

```text
=== ZONE PROBE ===
Timestamp (ISO-8601): 2026-12-14T18:59:17-07:00
IANA TimeZone: America/Denver
Windows TimeZone Id: Mountain Standard Time
DisplayName: (UTC-07:00) Mountain Time (US & Canada)
StandardName: Mountain Standard Time
BaseUtcOffset: -07:00:00
CurrentOffset: -07:00
=== END ZONE PROBE ===
```

## Exact Command

- Working directory: `C:\Users\tyson\agy-work\dad-habit-reconcile\app\flutter`
- Environment:
  - `TEMP=C:\Users\tyson\agy-work\dad-habit-reconcile\tmp`
  - `TMP=C:\Users\tyson\agy-work\dad-habit-reconcile\tmp`
- Command:

```powershell
flutter test test\habit_reconciliation_p1_p5_test.dart test\habit_reconciliation_p6_p9_test.dart
```

## Tally

- Properties (`p1`–`p9`, 9 total): **8 failed as designed** (`p1`, `p2`, `p3`, `p4`, `p6`, `p7`, `p8`, `p9`), **1 passed** (`p5`), **0 compile errors**.
- Test cases (18 total): **16 failed as designed**, **2 passed** (`p5a`, `p5b`), **0 compile errors**.

## Observed Outcomes (p1–p9)

### p1 — failed as designed
- `p1a: logHabit 404 HABIT_NOT_FOUND re-fetches, maps to server id, and succeeds exactly once against the server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 211:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```
- `p1b: logHabit 404 HABIT_NOT_FOUND when habit is absent on server re-creates it and succeeds exactly once against the new server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 258:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```

### p2 — failed as designed
- `p2a: updateHabitTargetTime 404 HABIT_NOT_FOUND reconciles and retries once against the server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 308:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```
- `p2b: updateHabitColor 404 HABIT_NOT_FOUND reconciles and retries once against the server id` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 353:9`
  - Log excerpt:
    ```text
    Expected: true
      Actual: <false>
    ```

### p3 — failed as designed
- `p3a: phantom genuinely absent after re-fetch and re-create fails -> returns false honestly, cache re-fetched, no retry loop` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 396:9`
  - Log excerpt:
    ```text
    Expected: <2>
      Actual: <1>
    404 HABIT_NOT_FOUND must invalidate and re-fetch once
    ```
- `p3b: retry itself receives 404 HABIT_NOT_FOUND -> stops after exactly one retry and returns false` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 438:9`
  - Log excerpt:
    ```text
    Expected: <2>
      Actual: <1>
    exactly one cache invalidation + re-fetch
    ```

### p4 — failed as designed
- `p4a: titled phantom in local list is re-created and id-swapped on refresh; title-less phantom is dropped` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 492:9`
  - Log excerpt:
    ```text
    Expected: an object with length of <1>
      Actual: []
       Which: has length of <0>
    only the titled phantom is re-created; title-less is dropped
    ```
- `p4b: titled phantom whose re-create POST fails is dropped from the actionable list (never offered with phantom id)` — **failed as designed**
  - Location: `test\habit_reconciliation_p1_p5_test.dart 546:9`
  - Log excerpt:
    ```text
    Expected: an object with length of <1>
      Actual: []
       Which: has length of <0>
    reconciliation attempts to re-create the titled phantom once
    ```

### p5 — passed
- `p5a: normal toggle against a server-known id issues exactly one POST and no re-fetch storm` — **passed**
- `p5b: non-404 failure (500) on logHabit or PATCH triggers NO retry and NO re-fetch` — **passed**

### p6 — failed as designed
- `p6a: POST /api/habits 2xx whose row is absent from verification pull surfaces failure (returns null) and is never offered as toggleable` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 278:9`
  - Log excerpt:
    ```text
    Expected: a value greater than or equal to <1>
      Actual: <0>
       Which: is not a value greater than or equal to <1>
    createHabit must verify the created row via GET /api/habits
    ```
- `p6b: POST /api/habits 2xx whose verification pull carries only an unparseable/unusable row surfaces failure and never offers a phantom` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 311:9`
  - Log excerpt:
    ```text
    Expected: a value greater than or equal to <1>
      Actual: <0>
       Which: is not a value greater than or equal to <1>
    ```
- `p6c: positive branch — POST /api/habits 2xx verified by pull binds to the server-returned id and the first toggle succeeds` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 342:9`
  - Log excerpt:
    ```text
    Expected: a value greater than or equal to <1>
      Actual: <0>
       Which: is not a value greater than or equal to <1>
    createHabit must verify by pull and bind to server id
    ```

### p7 — failed as designed
- `p7a: local/summary done state with NO server habit log for today reconciles away to not-done on pull` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 404:9`
  - Log excerpt:
    ```text
    Expected: <1>
      Actual: <0>
    stale local/entry done without a server habit log must reconcile away to not-done
    ```
- `p7b: undo (is_completed=false) against a server-known done habit issues exactly one log write and stays undone` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 469:9`
  - Log excerpt:
    ```text
    Expected: <1>
      Actual: <0>
    Daily Summary must also reflect the undone server log
    ```

### p8 — failed as designed
- `p8: delete then recreate a plain anytime habit under the same account verifies, binds to the new server id, and the toggle logs` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 519:9`
  - Log excerpt:
    ```text
    Expected: 'server-100'
      Actual: ''
       Which: is different. Both strings start the same, but the actual value is missing the following trailing characters: server-100 ...
    recreated habit must be verified by pull and bound to its new server id
    ```

### p9 — failed as designed
- `p9a: after pull, Daily Summary and Habits tab agree on habit ids and done states for today even when sync entries disagree` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 609:9`
  - Log excerpt:
    ```text
    Expected: ['server-2']
      Actual: ['server-1']
       Which: at location [0] is 'server-1' instead of 'server-2'
    Daily Summary and Habits tab must agree on which habits are open vs done for today
    ```
- `p9b: after a phantom-id reconcile cycle, Daily Summary and Habits tab carry identical server ids and identical done states` — **failed as designed**
  - Location: `test\habit_reconciliation_p6_p9_test.dart 658:9`
  - Log excerpt:
    ```text
    Expected: ['server-1', 'server-100']
      Actual: ['server-1']
       Which: at location [1] is ['server-1'] which shorter than expected
    ```
