# Task 79: heart ingestion and time-aware totals (fifth attempt)

**Status: not verified. Nothing here has been compiled, analyzed or tested.** Under the execution evidence rule this report does not pass.

## Command output

Run from `flutter/`:

```
$ flutter analyze --no-pub
This command requires approval

$ flutter test test/heart_aggregate_test.dart
This command requires approval
```

This lane cannot grant approval. The worktree also has no `flutter/.dart_tool`, so `flutter pub get` has not been run in it.

To verify, run from `flutter/`:

```
flutter pub get
flutter analyze
flutter test test/heart_aggregate_test.dart test/wear_push_spikes_hotfix_test.dart test/heart_today_salvage_test.dart
flutter test
```

## What was not available

- **The four review notes were not read.** Access to the task-76 worktree was refused, and this branch has no copy. The work follows the task text only.
- The #76 cold-start test is **my reconstruction** from its name.
- This branch had none of attempt 4's gate or aggregate, so both were written again from scratch.

## The fix

`flutter/lib/src/data/heart_aggregate.dart` (new): `HeartAggregate` carries `coveredThroughMs`, the totals and an as-of time. It never reads the saved `complete` flag.

- Today is partial when `now - coveredThroughMs > 30 min`.
- A past day is partial when coverage stops before the end of that day.
- Today with no coverage evidence is partial. A past day with no saved series keeps its history row.

**Why 30 minutes:** it is the background capture period, and it spans the 15 to 25 minutes a watch is routinely late reaching Health Connect.

**Ingestion (cause inferred from the code, not confirmed on a device):**

1. The capture walk re-read today from midnight on each pass, so a slow day could spend its budget on early hours. It now resumes from the saved series.
2. A clean but empty read could move the watermark past data the watch had not synced yet. Both the walk and the Heart screen now resume from the last sample when it trails the watermark by more than 30 minutes.

## Consumers

| Consumer | Behavior when partial |
| --- | --- |
| Heart screen | Spikes card adds "Partial: data through <time>". The counts stay visible. |
| Wear push | `spikes` is null. The history-row count is used only when a current series backs it. |
| Daily biometrics sync | Heart total keys are omitted from the upload. |
| Capture's early publish of a partial today read | Not queued for upload and not sent to the watch. |
| Progress/weekly report (phone) | The day's spike count is left out. |
| Daily Score inputs | No change: `daily_score.dart` reads no heart totals. |
| Battery accrual | A past day finalized with partial coverage cannot calibrate. |

Only the wear push and Heart screen hold the aggregate object. Sync, report and battery call `heartTotalsWithheld`, which builds it and returns the verdict.

## Tests

- `flutter/test/heart_aggregate_test.dart` (new): the #76 incident, cold start, slack boundary, past days, missing evidence and the resume point.
- `flutter/test/wear_push_spikes_hotfix_test.dart`: C1 and C3 expected an uncovered history count to reach the watch. They now expect it to be withheld.
- There is no end-to-end test of the capture resume, sync omission, report omission or battery finalize. "All prior scenarios" from earlier attempts could not be read.

## Existing tests that may now fail

These are predictions from reading the code:

- Sync and watch tests that upload or push today's spike count with no saved series or recorded read: `watch_sync_post_test.dart`, `watch_refresh_test.dart`, `spike_input_send_test.dart`, `wear_companion_sync_test.dart`.
- Report tests that expect today's spikes.
- Heart screen or walk tests that expect a delta from the watermark when the last sample is more than 30 minutes older.

## Limits

- **Not gated:** the Home spike ring, Home Weekly Snapshot, Key Metrics and pattern surfaces can still show a partial count.
- Omitting a key from an upload does not clear a partial count the server already has.
- If the watch already received a count today and coverage then goes stale, the existing no-regression rule skips the whole push, including the score.
- Late data that fills a hole *before* the last sample is picked up only when the day is re-read in full.
- Energy Battery zones at 0 has no separate fix. It depends on the ingestion change, and today's freshness gate is unchanged.
- Calorie read timeouts are unchanged.
