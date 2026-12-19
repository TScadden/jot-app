# SPEC — Daily Score minimum-legs fix

Founder ruling (Tyson, Dec 13, 2026, binding): **"you can never get a 0.
If you only have 1/3 then you shouldn't get a score until you have 2/3.
Then it will update again when you have 3/3."**

Companion defects from the same incident: (1) the detail screen's reason
lines blamed history depth when the real cause was that today's data had
not landed yet; (2) a fully empty Heart day showed no missing-data
notice while a partial day showed the banner.

Evidence base: INVENTORY.md at jot-app origin/main `408f50ec`.
Formula, weights (40/35/25), anchors, and baselines (7-of-28) are
**unchanged**. This package changes when a score may exist, what an
incomplete score's lifecycle is, what the reason lines may claim, and
the Heart empty-day notice.

## 1. What "present" means (per leg)

A leg **counts** exactly when its component score in
`DailyScoreComputation` is non-null. Its current mechanics, which this
spec adopts as the definition:

- **Sleep leg present** ⟺ the row carries `sleepMinutes` for the night
  ending on the date AND that night evaluates under Sleep Need v2 with a
  displayable need (`needMinutes != null`; the personalised baseline
  itself requires ≥ 14 qualifying prior nights,
  `sleepNeedMinHistoryNights`). A 0-minute night is excluded from the
  v2 nights list (daily_score.dart:441) and can never make the leg
  present.
- **HRV leg present** ⟺ the row carries an HRV value in the day's
  effective series (RMSSD when present, else SDNN — never mixed) AND
  that series' baseline — the most recent 28 days with data strictly
  before the date — holds at least 7 days.
- **Resting-HR leg present** ⟺ the row carries `restingHrBpm` AND its
  baseline (same 7-of-28 rule) holds at least 7 days.
- **Zero rule (standing):** a biometric 0 is a failed read, never a
  value. No leg is present on a 0 value. (Sleep already cannot be; the
  build verifies HRV/RHR row shapes and pins the behavior in tests —
  see TEST-PLAN.)

**Leg count** of a day = the number of its non-null component scores,
in a live computation and in a persisted row alike (the persisted row's
`scoreSleep` / `scoreHrv` / `scoreRestingHr` nulls are the same fact —
`contributedComponentNames` already derives display from them).

## 2. The minimum-legs rule

1. **0 or 1 leg → there is no score.** No path persists one, no surface
   renders a number for the day. Surfaces show the waiting indication
   that already exists for an unscored day (Home "Waiting", the detail
   screen's no-score state, absence from the history list/chart).
2. **2 legs → a score exists.** It is computed from the two present legs
   with the existing renormalized weights, persisted with the missing
   leg's component field null, and displayed as a normal number on
   every surface (Home face, detail, history, and the sync record the
   watch pulls). No new label is required by the ruling; the detail
   screen's component rows already show which leg did not count.
3. **3 legs → the score updates.** A persisted 2-leg score is
   **incomplete**: an automatic run that finds the day's third leg
   present replaces it with the 3-leg computation. This is the only
   automatic rewrite the fix introduces; it fires at most once per day
   and only upward in leg count (2 → 3, never 2 → 2 or 3 → anything).
   A 3-leg score is final under write-once exactly as today.
4. The rule is a property of the score, enforced at every gate where a
   computation becomes or is treated as a score:
   - **Engine** (`DailyScoreEngine.computeMissingScores`): a day —
     today or past — is persisted only at ≥ 2 legs. This replaces the
     TODAY RULE's 3-of-3 completeness gate (today now auto-scores at 2
     legs and auto-updates at 3) and raises the DAY-BOUNDARY FALLBACK's
     floor from 1 leg to 2. The write-once skip treats a persisted
     2-leg row as replaceable-only-by-a-3-leg-computation, and a
     persisted 1-leg row (legacy, §3) as unscored.
   - **Refresh** (`DailyScoreRefresher`): keeps its exemption shape at
     the new floor — a refresh may persist at ≥ 2 legs, including
     completing a 2-leg day to 3 on demand. At 1 leg a refresh persists
     nothing and reports the no-change outcome; the day stays in the
     waiting state.
   - **Hydration** (`DailyScoreSync.hydrate`): a server record with
     1 leg never installs as a score; a 2-leg record installs as an
     incomplete score under the same 2 → 3 rule; a 3-leg record as
     final. The computedAt conflict rule is otherwise unchanged.
   - **Sync upload**: a 1-leg computation is never queued as a score
     record (it cannot exist as a persisted score after this fix; the
     guard is stated so the contract holds at the boundary too).
   - **Render**: every surface already keys off the persisted row; with
     the floor at persistence, a number on screen always has ≥ 2 legs
     behind it. Legacy rows are the one exception — §3.
5. `computeDailyScore` itself stays a pure function returning the
   computation whenever ≥ 1 leg counts: presence detection (Home's
   pending derivation, the detail screen's live recomputation, the
   reason-line logic in §4) depends on sub-score computations existing.
   The floor lives in the persistence/hydration contract and in a
   named leg-count concept the build adds alongside
   `hasAllComponents` (e.g. `legCount` / `hasMinimumComponents`) — one
   definition, used by every gate above.

## 3. Legacy 1-leg rows

Days already persisted at 1 leg on devices (the incident shape) are
**reclassified as unscored**, without recomputing or deleting their
underlying biometrics:

- No surface renders their number (Home, detail, history, chart).
- The engine treats the day as unscored: when a run finds ≥ 2 legs it
  persists the real score; the 2 → 3 rule then applies as normal.
- The detail screen for such a day shows the no-score state with its
  per-leg reason lines (§4) — the honest lines are computable from the
  row + live computation exactly as for any unscored day.
- This bends the literal write-once guard (engine skips any day with
  `dailyScore != null`): the guard's protected set becomes "days with a
  score at ≥ 2 legs." Named here as a deliberate, bounded exception —
  Vera's brief flags it as a decision to confirm.

## 4. Reason lines that name the true cause

The detail screen's per-leg line is decided in the **data layer** (the
widget renders strings) from facts the screen already loads: the
persisted row, the live recomputation, and each leg's baseline day
count. Per leg, exactly one cause holds:

- **Cause A — no value stored.** The leg's raw value is absent from the
  row. The existing lines stay (they are true): "No sleep stored for
  this night." / "No HRV reading stored for this day." / "No resting
  heart rate stored for this day." For **today**, this cause IS
  "today's data has not arrived yet," and the line's meaning must say
  the data has not landed rather than implying the day is empty by
  nature — Juno rules the final strings; the meaning is fixed here.
- **Cause B — data arrived after the score.** A score exists for the
  day, the leg did not count in it, but the **live computation counts
  the leg now**. The line must say the data arrived after this score
  was calculated (and, for the third leg of a 2-leg day, that the score
  updates when it completes — automatically on a later capture, or now
  via refresh). The baseline-depth lines are **forbidden** for this
  cause: the baseline was never the problem.
- **Cause C — baseline genuinely short.** No score counts the leg in
  either the persisted row or the live computation, the value is
  present, and the baseline is verifiably short (HRV/RHR baseline day
  count < 7; sleep-need history < 14 nights). Only here may the
  existing lines render: "Not counted: the baseline needs 7 earlier
  days." / "Not counted: the target estimate needs 14 earlier nights."
- **Cause D — value present, not yet countable, baseline not short.**
  The sleep shape: a session has landed but the night cannot yet
  evaluate (partial or still-open session). The line must say the
  day's data has not fully arrived — never the baseline line. (For
  HRV/RHR this combination cannot arise by construction — value +
  ≥ 7 baseline days always counts — so no HRV/RHR string is needed;
  if the state is ever reached, the not-arrived meaning is the
  fallback, never the baseline claim.)

Net rule, stated once for the build and for Vera: **a baseline-depth
line may render only when the baseline is verifiably short; whenever
the cause is that today's (or the day's) data has not landed, the line
says the data has not arrived.**

Copy whose meaning the ruling changes, also in scope (Juno rules final
strings at build): the detail no-score copy for today (currently
"once sleep, HRV, and resting heart rate are **all** available" →
2-of-3 scores, updating at 3-of-3) and the history building-state
explainer (currently keyed to "one part of the score").

## 5. Heart empty-day notice parity

When a Heart day resolves to the **examined-empty (no-readings) state**
— a completed read that returned zero samples, including the
summary-only fall-through that lands on the same mark — the screen
carries the missing-data notice (`heartPartialMessage`, "Some of this
day's heart data is missing.") in the same `_error` slot a partial day
uses. The two ruled no-readings lines in the spikes card are unchanged;
the notice is additive at screen level.

Out of this change's scope: the loading state, the failed-read state
("Could not read heart rate data."), and the permission/grant states —
each keeps its own existing line. The parity rule is about terminal
day classifications only: **partial and empty both carry the notice;
neither resolves with the notice cleared.**

## 6. Immutability check (standing lessons rule)

Past days' heart and score data are final once complete. This package
recomputes nothing historical: 3-leg scores stay write-once; the sole
automatic rewrite is the founder-directed completeness upgrade of a
2-leg score (§2.3), bounded to once per day and upward only; legacy
1-leg rows are reclassified at read, not rewritten in place (§3).
Today's data is mutable until it lands — which is precisely the state
the waiting indication and Cause B/D lines exist to describe honestly.

## 7. Out of scope

- Formula, weights, anchors, baselines, Sleep Need v2 — untouched.
- Algorithm version: stays 3 (component math unchanged; the floor is a
  scoring-eligibility rule). Flagged for Vera: if she rules eligibility
  is part of the sync contract's formula identity, the bump is her
  call at sign.
- Watch app code (not in this repo) and server schema (the sync record
  already carries per-leg fields) — untouched.
- Energy Battery — consumes the persisted score as specced there; its
  "real score exists" test is this package's ≥ 2-leg persisted score.
