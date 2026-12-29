# Task 71 — Make entire Home Today Summary card tappable to open Daily Summary

## Root cause

In `flutter/lib/src/features/home/today_summary_card.dart`, the card's `InkWell` only wrapped the header `Row` (`Today Summary` + subtitle) inside the `Padding(16)` `Column`. The scored Morning Score / Average row (`checkInScoredLine`), the progress bar (`_progressBar`), the outer 16dp card padding, and the lower body of a `minHeight`-stretched card (`ConstrainedBox(minHeight: 142)` on Home) all sat outside the `InkWell` and were dead tap targets. In addition, the card had no local `Material(type: MaterialType.transparency)` inside its glass `Container`, so ink splashes painted behind the opaque card decoration.

## Changes

- `flutter/lib/src/features/home/today_summary_card.dart`
  - Wrapped the card's inner `Stack` (`fit: StackFit.passthrough`) in `Material(type: MaterialType.transparency)` inside the card `Container`.
  - Moved the `InkWell` (`key: ValueKey('todaySummaryCardTapTarget')`, `borderRadius: BorderRadius.circular(18)`, `onTap: () => unawaited(_openSheet())`) so it wraps the entire padded card body (`Padding(16)` + header + subtitle + optional `checkInScoredLine` + `_progressBar`, stretched to the card's full inner size including `minHeight`).
  - Kept `NotelGlass.rimPainter(18)` inside `IgnorePointer` and kept `headerTrailing` (`Home`'s Daily Score corner ring `home_daily_score_corner`) as a `Positioned` sibling painted and hit-tested above the full-card `InkWell`, so existing inner controls retain their own tap behavior without opening Daily Summary.
  - Preserved `_openSheet()` as the single Daily Summary destination (the same route used by `openSheet()` / `DailySummaryOpenSignal`).
- `flutter/test/daily_summary_full_screen_test.dart`
  - Added widget tests verifying that tapping the exact middle of the card body (`cardRect.center`, confirmed outside the inner corner control) opens the Daily Summary page (`Today's Plan`, `2 things left`, `Meds 1/1`, `Habits 1/3`), that tapping `'2 items remaining'`, `'Morning Score: 3 · Average'`, the progress bar, and the lower body of a `minHeight: 142` card also open Daily Summary, and that the inner corner control still handles its own tap without opening Daily Summary.
- `flutter/test/home_redesign_test.dart`
  - Added a Home-level widget test mounting `HomeScreen` that taps the middle of `TodaySummaryCard` (verified outside `home_daily_score_corner`) and confirms Daily Summary opens, returns via Back, and confirms tapping `home_daily_score_corner` still opens `DailyScoreScreen`.
- `flutter/test/flare_day_logging_test.dart`
  - Updated the two round-5 scored-face-line tests to reflect that tapping the scored line on the card face now opens Daily Summary via the enclosing card while still never reopening the check-in amend sheet, writing nothing, and keeping `button: isNot(true)` on the line's own semantics node.

## Execution evidence

### `flutter analyze --no-pub` (run from `flutter/`)

```text
$ flutter analyze --no-pub
Analyzing flutter...                                            
No issues found! (ran in 23.1s)
```

### Focused test command: `flutter test --no-pub -r expanded test/daily_summary_full_screen_test.dart`

```text
00:00 +0: loading /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/daily_summary_full_screen_test.dart
00:00 +0: Anytime today renders first, above Overdue (Tyson, Dec 19)
00:00 +1: grouping helpers habits group by their target time; past ones are overdue
00:00 +2: grouping helpers meds group by slot; a Daily dose is overdue after 6 PM
00:00 +3: grouping helpers next up is the soonest timed item that is not overdue
00:00 +4: grouping helpers labels
00:00 +5: TodayPlanData carries resolved items through JSON (cache path)
00:00 +6: tapping the card opens a full-screen page: header counts, grouped rows, done strip, Back returns
00:01 +7: tapping the middle of the card body (not an inner control) opens Daily Summary while keeping the corner control working
00:02 +8: tapping the lower body of a minHeight-stretched card opens Daily Summary
00:02 +9: a check-off moves the item into the done count at once
00:03 +10: capture light and dark frames (only with an out dir)
00:03 +11: All tests passed!
```

### Combined modified-suite run: `flutter test --no-pub -r expanded test/daily_summary_full_screen_test.dart test/home_redesign_test.dart test/flare_day_logging_test.dart`

```text
00:00 +0: loading /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/daily_summary_full_screen_test.dart
...
00:03 +11: loading /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/home_redesign_test.dart
...
00:34 +17: /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/home_redesign_test.dart: summary card header trailing (seventh ruling) the trailing widget (weather on Home) takes its OWN tap and does NOT open the summary sheet
00:34 +18: /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/home_redesign_test.dart: summary card header trailing (seventh ruling) Home screen: tapping the middle of TodaySummaryCard opens Daily Summary while the Daily Score ring corner still opens DailyScoreScreen
...
00:55 +59: /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/flare_day_logging_test.dart: Home flow (merged) round 5: tapping the scored face line does not reopen the amend sheet and writes nothing
...
01:04 +70: /home/orchestrator/orchestrator/worktrees/task-71/flutter/test/flare_day_logging_test.dart: Home flow (merged) F4 (round 5 form): a severity-less flare record (chips hold only the Flare Day tag) on a ranking-4 day renders the plain summary, and the scored line is inert — no invented severity is ever written for this shape
...
01:06 +77: All tests passed!
```

### Additional regression suites run (all passed)

- `flutter test test/daily_summary_full_screen_test.dart test/flare_day_logging_test.dart test/home_redesign_test.dart test/today_summary_r35_test.dart test/daily_score_r70_test.dart test/score_morning_fix_test.dart` — `01:34 +237: All tests passed!`
- `flutter test test/daily_summary_notification_tap_test.dart test/home_first_paint_test.dart test/today_plan_instant_tap_test.dart test/today_summary_sheet_reload_test.dart test/daily_summary_race_test.dart test/weekly_snapshot_test.dart test/offline_first_paint_regression_test.dart test/meds_drawer_test.dart test/celebration_present_repro_test.dart` — `01:24 +59: All tests passed!`
