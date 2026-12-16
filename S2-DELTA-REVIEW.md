# Tier R S2 Delta Re-Review — Daily Score Minimum-Legs (`score-legs`)

- **Review Branch:** `crew/daily-score-s2-delta-review`
- **Target Branch / Head:** `origin/crew/daily-score-min-legs` @ `6bb51135391f3b80935036334343cc1ef8cf0edf`
- **Base (prior S2 review target):** `c1eb7074` (S2 fix commit `9f8e7d28` + Juno copy commit `6bb51135`)
- **Prior S2 Review:** `crew/daily-score-s2-review` @ `a4dc0146` (`S2-REVIEW.md`)
- **Reviewer Role:** Supervisor (Tier R S2 Delta Re-Review; Claude Vera signs; no production or test code modified)
- **Local Zone:** America/Denver
- **Verdict:** _PENDING_

---

## 1. Setup & Ancestor Verification

- C: free space: `9.24 GB` (>= 4 GB required)
- `origin/crew/daily-score-min-legs` head verified: `6bb51135391f3b80935036334343cc1ef8cf0edf`
- `c1eb7074` ancestor check: `True`
- `9f8e7d28` ancestor check: `True`

---

## 2. Delta Commits & Scope Guard

_PENDING_

---

## 3. Verification of the 3 S2 PAUSE Items

### Item 1: `home_screen.dart:552` needless `!` (`row!.scoreSleep`) & `flutter analyze`
_PENDING_

### Item 2: Refresh test (old L1715-1747) — Juno's original 2-leg case restored; legacy zero-leg as separate test
_PENDING_

### Item 3: Refresh test (old L1241-1284) — Snapshot case re-shaped (forced capture `restingHrBpm: 60`, 2 legs = 74, later automatic run stays 74)
_PENDING_

---

## 4. Juno Copy Verification

- STRING-A (`Your score appears once at least two of sleep, HRV, and resting heart rate count.`): _PENDING_
- STRING-B (`Today's score has not been calculated yet.`): _PENDING_
- STRING-C (`This reading arrived after this score was calculated. The score will update to include it.`): _PENDING_
- STRING-D (`This reading has not fully arrived.`): _PENDING_
- Test pins match: _PENDING_

---

## 5. Verification Runs (America/Denver, at `6bb51135391f3b80935036334343cc1ef8cf0edf`)

### `flutter analyze` on touched production files
_PENDING_

### `flutter test test/daily_score_refresh_test.dart`
_PENDING_

---

## 6. Final Verdict

_PENDING_
