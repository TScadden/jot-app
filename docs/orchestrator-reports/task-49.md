# Finding 12 — timer rebuilds and background jobs

The summary subtitle, full-screen detail and active migraine duration listen for elapsed ticks. Notification refresh still runs on schedule. Changes in posting status and attack state still reach controller listeners. The guided stopwatch updates its own text. Lean Test isolates the clock and live HR freshness from the rest of the screen while preserving capture rollover, early-end eligibility, phase transitions and expiry. The existing sample filter rejects nonpositive BPM.

## Periodic jobs

Intervals are requested WorkManager periods. No registrations or jobs changed.

| Interval | Job and source under flutter/ | Work and overlap |
| --- | --- | --- |
| 30 minutes | DailyScoreBackgroundScheduler in lib/src/data/daily_score_background.dart | Warms history, checks Health Connect access, captures when needed, scores past days and checks score notifications. Correlation refresh, appointment preparation and Wear push share this wake. A watch request can also trigger capture and scoring. The periodic runner checks recent capture completion under a claim to avoid repeating that capture. |
| 60 minutes | WeeklyReportBackgroundScheduler in lib/src/data/weekly_report_background.dart | Repeats account, history and Health Connect readiness checks also done by daily scoring. Checks the archive for a due week and coordinates report generation. The daily worker no longer runs this check. The separate budget lets generation finish even when daily capture takes 7–8 minutes. |
| 60 minutes | WatchSummaryWorker in android/wear/src/main/kotlin/com/notel/notel/WatchSummaryWorker.kt | With a token, fetches today's summary from the server and updates complications on success. The 30-minute phone push and the watch's 15-minute phone refresh request can already have delivered current data and updated complications. The hourly fetch can repeat that work, but has an independent server path. |

The overlap is partial. No entire job was identified as redundant. The phone handler for watch requests is one-off. The 30-minute app-open sync throttle is not a periodic wake.

## Verification

On local main at `2ea96d77`, `flutter analyze --no-pub` found no issues. The two Flutter test runs passed **332 distinct tests** across 17 files.

- Lean Test, migraine and Today Summary passed 257 tests.
- Daily Summary and Tools passed 75 more. This run also repeated all 20 Lean Test widget tests, for 95 passes.

The widget checks advance time and compare widget identity for the summary header, guided pain label and both Lean Test lists. The rest clock counts down and the standing clock counts up. The standing assertion runs inside the existing flow through completion.
