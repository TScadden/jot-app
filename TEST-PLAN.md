# TEST-PLAN — Daily Score minimum-legs fix (fail-first)

Every test below is written against the CURRENT code first and must
fail for the stated reason before the fix lands (the fail-first
record goes in the package STAGE-LOG at build). Full set runs in
**America/Denver and true UTC**.

## Engine / persistence (new: `flutter/test/daily_score_min_legs_test.dart`)

- **t1 — 1-leg day, engine.** Store history with deep baselines; the
  target day carries only resting HR. Engine run ⇒ row keeps
  `dailyScore == null`, all component fields null. (Fails today: the
  day-boundary fallback persists the RHR-only score.) Repeat with
  sleep-only and HRV-only days.
- **t2 — Incident replay.** The target day carries only resting HR at
  the 0 anchor (≥ +20% over baseline). Engine run ⇒ no score, and no
  0 persisted anywhere. (Fails today: persists exactly 0.)
- **t3 — 2-leg day scores.** Sleep + HRV present, RHR absent ⇒
  persisted score equals the renormalized mean (40·sleep + 35·hrv)/75
  rounded; `scoreRestingHr` null; `scoreSleep`/`scoreHrv` non-null.
- **t4 — 2 → 3 upgrade.** Persist a 2-leg day via the engine; add the
  third leg's data to the row; run the engine again ⇒ the row now
  holds the 3-leg computation and components. Run a third time ⇒
  byte-identical row (no further rewrite).
- **t5 — No 2 → 2 churn.** Persist a 2-leg day; change one present
  leg's value; run the engine ⇒ row unchanged (the 2-leg score is
  not recomputed until the third leg arrives).
- **t6 — 3-leg write-once.** Persist a 3-leg day; change values; run
  the engine ⇒ row unchanged. (Pins existing behavior; must pass
  before and after.)
- **t7 — Today at the floor.** With `completeOnlyDate` = the target
  day: at 1 leg ⇒ nothing persisted; at 2 legs ⇒ persisted; the
  day's later completion to 3 legs via a normal (non-gated) run ⇒
  upgraded per t4. (The 2-leg half fails today: the completeness
  gate blocks anything under 3.)
- **t8 — Legacy 1-leg row.** Seed a row with a persisted 1-leg score
  (the incident shape). Engine run with the day still at 1 leg ⇒ the
  day is treated as unscored (no new persist, and read-side leg count
  reports it unscored); add a second leg's data; run ⇒ the real
  2-leg score persists over it.
- **t9 — Refresh floor** (extends `daily_score_refresh_test.dart`).
  Refresh a 1-leg day ⇒ outcome noChange, row untouched. Refresh a
  2-leg day ⇒ refreshed, 2-leg score persisted. Refresh a persisted
  2-leg day whose third leg has landed ⇒ refreshed to the 3-leg
  computation.
- **t10 — Hydration floor.** A 1-leg server record for an unscored
  day ⇒ after `hydrate()`, the row holds no score. A 2-leg record ⇒
  score installed with the third component null. A 3-leg record ⇒
  final. A stale (older computedAt) record never displaces a newer
  local score (existing conflict behavior, pinned).
- **t11 — Zero rule.** Rows carrying a 0 value for a leg
  (`sleepMinutes` 0; `hrvRmssdMs` 0; `restingHrBpm` 0, each with an
  otherwise-valid baseline) ⇒ that leg does not count; a day whose
  only "value" is a 0 has leg count 0 and gets no score; 0 values
  inside baseline windows do not enter the baseline median.

## Reason lines (widget tests, `daily_score_screen.dart` suites)

- **r1 — Cause C (HRV).** Persisted score without HRV; the day's HRV
  value present; live baseline has 5 days ⇒ "Not counted: the
  baseline needs 7 earlier days." renders.
- **r2 — Cause B (HRV).** Persisted 2-leg score (sleep + RHR); the
  day's HRV value present and the live computation counts it (deep
  baseline) ⇒ the arrived-after line renders and "baseline needs 7
  earlier days" appears **nowhere** on the screen. (Fails today: the
  baseline line renders.)
- **r3 — Cause A (today).** Today, no HRV value in the row, no score
  ⇒ the no-score state renders with the not-arrived meaning; no
  number.
- **r4 — Cause C (sleep).** Sleep minutes stored; sleep-need history
  under 14 nights ⇒ "Not counted: the target estimate needs 14
  earlier nights." renders.
- **r5 — Cause D (sleep).** Sleep minutes stored; ≥ 14 nights of
  history; the night cannot evaluate (partial session shape) ⇒ the
  not-fully-arrived line renders and "14 earlier nights" appears
  nowhere. (Fails today.)
- **r6 — Incident replay (screen).** Deep history everywhere; the day
  persisted at 1 leg under the old rules (legacy seed); sleep + HRV
  values now in the row ⇒ the detail shows the no-score state (A8),
  and neither leg's line blames baseline depth.
- **r7 — 2-leg detail.** A 2-leg scored day whose third leg has NOT
  landed: the number and band render; the missing leg shows its
  Cause A/C line truthfully; no arrived-after line.

## Heart parity (widget tests, `heart_screen.dart` suites)

- **h1 — Empty day carries the notice.** A completed read returning
  zero samples ⇒ "Some of this day's heart data is missing." is on
  screen, alongside the two no-readings lines. (Fails today: the
  :897 clear removes it.)
- **h2 — Partial day keeps the notice.** A partial read ⇒ the same
  message renders. (Pins existing behavior.)
- **h3 — Failed read keeps its own line.** A hard-failed read ⇒
  "Could not read heart rate data." renders and the partial message
  does not.
- **h4 — Complete day, no notice.** A complete read with samples ⇒
  neither message renders.

## Mutation checks (the fix must be load-bearing)

- Reverting the engine floor to ≥ 1 leg must fail t1, t2, t8.
- Making the automatic upgrade fire on any recomputation (not only
  2 → 3) must fail t5.
- Keying the HRV reason line off the persisted row alone (the old
  rule) must fail r2.
- Restoring the Heart :897 `_error = null` clear for the empty
  terminal state must fail h1.

## Regression set

Existing suites stay green in both zones: `daily_score_r70_test`,
`daily_score_refresh_test`, `daily_score_background_test`,
`daily_score_circle_r72_test`, `daily_score_face_r71_test`, the
Heart screen suites, and the store/sync suites. String changes from
the Juno pass update their pinned expectations in the same change.
