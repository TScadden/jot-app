# ACCEPTANCE — Daily Score minimum-legs fix

Contract for the build. Evidence base: INVENTORY.md; behavior: SPEC.md.
All checks run at the package's merged head, in **America/Denver and
true UTC** (the standing two-zone rule).

## Checks

- **A1 — No 1-leg score exists anywhere.** For a day with exactly one
  leg present (each leg in turn): the engine persists nothing, a
  refresh persists nothing, hydration installs nothing, and no surface
  (Home face, day detail, history list, history chart) renders a
  number for the day. The day shows the waiting / no-score state.
- **A2 — A score can never be 0 from a single leg.** The Dec 13
  incident shape (RHR leg alone, its component at the 0 anchor) yields
  no score and no 0 anywhere — not persisted, not rendered, not synced.
- **A3 — 2 legs score.** A 2-leg day persists a score equal to the
  renormalized weighted mean of the two present legs (existing math),
  with the absent leg's component field null; the number renders on
  Home, detail, and history; the sync record carries the same null.
- **A4 — The third leg updates it.** When the missing leg's data lands,
  the next automatic engine run replaces the 2-leg score with the
  3-leg computation — exactly once, upward only. A later run that still
  finds 2 legs changes nothing (no 2 → 2 churn); a 3-leg score is
  never rewritten by any automatic path (write-once intact).
- **A5 — Today follows the same floor.** An incomplete today
  auto-scores at 2 legs via the post-capture run and auto-updates at
  3; at 1 leg today stays pending with the waiting indication. The old
  3-of-3 completeness gate and the 1-leg day-boundary fallback are
  both gone, replaced by the one floor.
- **A6 — Refresh honors the floor.** Refresh at ≥ 2 legs persists
  (including an on-demand 2 → 3 completion); refresh at 1 leg persists
  nothing and reports the no-change outcome.
- **A7 — Hydration honors the floor.** A 1-leg server record never
  installs as a score; 2-leg installs as incomplete (A4 applies);
  3-leg installs as final; the computedAt conflict rule is otherwise
  byte-for-byte the old behavior.
- **A8 — Legacy 1-leg rows are reclassified.** A row persisted at
  1 leg before this build renders as unscored on every surface, and
  the engine may persist a real (≥ 2-leg) score for that day when the
  legs exist. Its biometrics are untouched.
- **A9 — Reason lines tell the truth.** Per leg, on the detail screen:
  baseline-depth lines render **only** when the baseline is verifiably
  short (Cause C); when the leg's data arrived after the score was
  calculated, the arrived-after line renders and the baseline line is
  absent (Cause B); when today's data has not landed, the line says so
  (Causes A/D). The Dec 13 incident replay (deep history, sleep + HRV
  landing late) produces **no** baseline-depth line for either leg.
- **A10 — Copy matches the ruling.** The detail no-score copy for
  today and the history building-state explainer describe the 2-of-3
  rule (score at 2 legs, update at 3). All new/changed strings carry
  the Juno copy pass.
- **A11 — Heart notice parity.** An examined-empty Heart day carries
  "Some of this day's heart data is missing."; a partial day still
  carries it; a failed-read day keeps "Could not read heart rate
  data." and does not gain the partial message; a complete day with
  data carries no notice.
- **A12 — Zero is never a leg.** A stored 0 for any leg's value
  (0-minute sleep night; 0 HRV; 0 resting HR, in any row shape the
  store can hold) does not make the leg present and does not enter
  any baseline.
- **A13 — Nothing else moved.** Formula, weights, anchors, baselines,
  Sleep Need v2, and the sync record's shape are unchanged; algorithm
  version stays 3 unless Vera rules otherwise at sign. Existing
  Daily Score, refresh, background, circle/face, and Heart suites
  stay green (any string-change fallout updated in the same change,
  never by weakening an assertion's meaning).
- **A14 — Marker.** The shipped binary carries the package marker
  `daily_score_min_legs_v1` exactly once per ABI and zero times in
  the previous build (the standing marker gate).

## File map (expected; build verifies at activation)

- `flutter/lib/src/data/daily_score.dart` — leg-count concept
  (`legCount` / `hasMinimumComponents` alongside `hasAllComponents`),
  engine gates (floor, 2 → 3 upgrade, legacy-row guard), per-leg
  availability/reason facts for §4 of the SPEC.
- `flutter/lib/src/data/daily_score_refresh.dart` — refresh floor.
- `flutter/lib/src/data/daily_score_sync.dart` — hydration + upload
  floor.
- `flutter/lib/src/features/home/daily_score_screen.dart` — reason
  lines from the data layer's causes, no-score copy, legacy-row
  rendering, history states.
- `flutter/lib/src/features/heart/heart_screen.dart` — examined-empty
  notice parity (the :897 clear and the summary-only fall-through).
- `flutter/lib/src/features/home/home_screen.dart` — verify only;
  expected untouched (its pending derivation already treats an
  unscored today as waiting, at any leg count).
- Tests: new `flutter/test/daily_score_min_legs_test.dart` plus
  extensions to the existing score / refresh / background / face /
  Heart suites (see TEST-PLAN.md).

## Gates

- Fail-first tests land before the fix (TEST-PLAN.md).
- Juno copy pass on every new/changed string (meanings fixed in
  SPEC §4; strings are hers).
- **Sign: Tier R (health-data path) — Claude Vera, PARKED for the
  Dec 14, 2026, 11:00 PM Denver reset.** Brief: VERA-SIGN-BRIEF.md.
- Branch: `crew/daily-score-legs` from main. NOT in the 100272 batch.
  Build does not start until Rusty activates the package.
