# Juno copy and privacy pass: release 100273

Date: Dec 16, 2026. Reviewer: Juno (Claude copy lane). This covers copy and privacy only. I did not edit production code, merge anything, or sign.

I read the code. I did not run any test suites, build the app, or look at it on a device. Every check below was done by reading source at the refs listed.

## Refs reviewed

| Package | Repo | Ref reviewed | Note |
| --- | --- | --- | --- |
| Runs Auto v1 | jot-app | `crew/runs-auto-health-connect` @ `ddf558b2` | The branch has moved past `d8be4af4`, which is in its history. |
| Daily Score minimum legs | jot-app | `crew/daily-score-min-legs` @ `17d87b1d` | The branch head is now `5998908a`, two commits later. Those commits only add tests and docs. |
| Dad's habit fix | jot-app | `crew/dad-habit-reconcile` @ `1f23919e` | |
| Advocate documents restore | jot-app | `crew/advocate-docs-signout-restore` @ `798c33d7` | |
| Spikes posting fix | jot-app | `crew/spikes-posting-fix` @ `2f174139` | |
| Shop | jot-app | `crew/shop-cosmetics-fix` @ `4a67065b` | Sign package `20261215T224830Z` is not on this PC. I used the branch named in Vera's Shop sign `20261215T211334Z`, whose head is `4a67065b`. |
| Wrapped labs (c) | jot-server | `crew/wrapped-server-followup` @ `45203488` | |
| Diagnostics server | jot-server | `main` @ `f5f233a` (PR #143) | |
| Diagnostics client copy | jot-app | build brief section 5, plus `crew/support-reporter` @ `ab9f568f` and `crew/support-reporter-p3b` @ `b35321d2` | |

## Per-package items

### Runs Auto v1: PASS

- **PASS:** Source chips `Health Connect` and `File import` (`flutter/lib/src/data/runs_list_merge.dart:9`, `:13`).
- **PASS:** Empty state when auto import is possible (`flutter/lib/src/features/tools/runs_tool_screen.dart:56-57`): `No runs yet. Upload a GPX or TCX file to see a run here. Runs and walks from Health Connect appear here on their own.` The code comment says this copy is "PROPOSED" and waiting on a Juno ruling. **Ruling: approved as written.** The comment can be updated whenever someone next edits that file.
- **PASS:** Empty state without auto import (`:51-52`) is unchanged.
- **PASS:** Auto row line `{date} · {duration} · avg HR {n}` (`runs_tool_screen.dart:470-474`) matches how file rows are written.
- **PASS:** Detail screen labels `Run details`, `Duration`, `Avg HR`, `Max HR`, `Calories`, `Total {n} kcal (incl. rest)` (`flutter/lib/src/features/tools/run_auto_detail_screen.dart:21-38`).
- **PASS:** Import notices. The Health Connect sync adds no new notice, snackbar or dialog (`workout_sync.dart` only records summaries). The file-import dialogs are unchanged.
- **PASS, privacy:** The Health Connect session title (free text from the source app) is shown only on the detail screen and stored only on the device in secure storage. It does not reach any share, report or release-note surface.
- Advisory (not a FAIL): a walk opens a screen titled `Run details`. You could make that title neutral (`Details`) in a later pass.

### Daily Score minimum legs: FAIL

- **FAIL, copy not implemented at the reviewed ref:** `17d87b1d` changes only `RED-RECORD.md` and five test files. The current head `5998908a` also changes no code under `flutter/lib`. The loading indicator and the reason-line copy this pass is meant to check do not exist in production code yet. They only appear as expectations inside tests:
  - `The score for today is waiting on sleep and HRV.` (`flutter/test/daily_score_min_legs_test.dart`)
  - `Waiting on sleep and HRV` / `Provisional` (Home pending states, added in `5998908a`)
  - partial-arrival and "arrived after" reason lines (checked only with `textContaining`)

  The wording pinned by the tests is fine. It is plain, does not blame the user's history, and the tests check that a one-leg or zero-anchor day never shows a score of `0`. But I cannot pass copy that does not ship. Send this package back to Juno once the implementation lands.
- **FAIL, existing copy now contradicts the package's own behavior:** The package makes a stored score change when a late leg arrives (tests t4 and t8). Two lines on `main` tell the user the opposite, and they need to change together with the implementation:
  - `flutter/lib/src/features/home/daily_score_screen.dart:420`: `A day is scored once and does not change on its own. You can refresh a day from its detail screen.`
  - `flutter/lib/src/features/home/daily_score_screen.dart:1323-1325`: `This score uses the data stored for this day and your baseline from earlier days. It does not change on its own. It changes only when you refresh it.`

  Suggested replacement for both: `A day's score can still change while its sleep, HRV, and resting heart rate are arriving. After that it stays put unless you refresh it.`
- **PASS:** The existing reason lines `Not counted: the baseline needs 7 earlier days.` (`daily_score_screen.dart:1493`, `:1508`) and `Not counted: the target estimate needs 14 earlier nights.` (`:1442`) describe what the baseline needs, without blaming the user.

### Dad's habit fix: PASS

- **PASS:** `Could not update that habit. Our server did not accept the change.` (`HabitStrings.toggleRefusedMessage`, `flutter/lib/src/features/tools/habit_strings.dart`, ruled Dec 11). It is now also shown when the server no longer has that habit, on check-in from Today (`flutter/lib/src/features/home/today_summary_card.dart:707-714`, as a live region) and on time or color saves (`flutter/lib/src/features/tools/habits_screen.dart:613-617`, `:661-664`). The wording fits all three paths and does not blame the user.
- **PASS:** `Could not save that time. Check your connection and try again.` and `Could not save that color. Check your connection and try again.` are unchanged. They now only show for connection failures, which matches what they say.
- **PASS:** No habit-creation copy changed. The new `StateError('Habit session changed')` messages are internal and never shown to the user.
- **PASS, privacy:** The mirrored History entry is still `Completed habit: {title}`. It sits in the user's own log and is not a new share surface.

### Advocate documents restore: PASS

- **PASS:** No user-facing strings were added or changed (`flutter/lib/main.dart`, `knowledge_documents.dart`, `settings_screen.dart:4320-4343`). The restore runs quietly in the background, with no prompt. Account handling is code only (clearing data when the account owner changes, plus generation guards), with no new wording.

### Spikes posting fix: PASS

- **PASS, explicit:** This package carries **no user-facing copy changes**. At `2f174139` the branch changes only `RED-RECORD.md` and `flutter/test/spike_input_send_test.dart`. It also has no production fix yet (it is fail-first tests only). That is outside the copy lane, but it matters for the release notes below.

### Shop: PASS

- **PASS:** `4a67065b` changes no balance or purchase wording. The only string changes are internal storage keys (`cosmetics-hydration-v2-account-id-blob`, `ownerAccountId`) in `flutter/lib/src/data/cosmetics_service.dart`.
- Note for release notes: the developer gem tools (`Grant 1,000 gems (dev)`, `chest_sim.dart`) are dev-only. Per the founder rule, they must not appear in release notes.

### Wrapped labs (c): PASS

- **PASS:** The labs share rows are counts only (`src/services/wrappedCopy.js:836`): `Lab reports logged`, plus `Results logged` / `Panels logged` when above zero. There are no marker names, values, flagged counts, clinician names or calendar year.
- **PASS:** The calendar-year row (`Your Tabs year`) is **gone from the labs copy path**. Commit `4520348` removed it from `labsCard` and from the caller (`src/services/wrapped.js:1148`).
- **PASS:** The labs share body is counts plus a fixed sentence: `{n} results across {m} panels, all filed in one place instead of buried in three different portals. Every draw is a receipt your care team can actually read.` The hero label is `lab report(s) logged this year`, which names no year.
- Advisory, existing before this train (not a FAIL for 100273): a separate card, the share rows of `minedCard` (ER visits, infusions and similar), still has `{ label: 'Your Tabs year', value: String(year) }` at `src/services/wrappedCopy.js:702`. It is also on `main` (`:558`) and dates from `5b8c616`. The concern Codex Vera raised for labs applies here too. I recommend removing it in a follow-up.

### Diagnostics reporter: FAIL

- **PASS, server:** The `POST /v1/reports` schema (`src/diag/schema.js`) is a strict zod object. Every text field is either an enum or a tight regex (versions, OS version, device model, ISO time, UUIDs, ref). There is no free-text field, no health value, no habit or medication name, and no token. Server responses are machine codes only (`src/diag/app.js:62-93`). The 30-day purge (`src/diag/cli.js:33`, `deploy/tabs-diag-purge.*`) matches the privacy copy's "after 30 days".
- **PASS:** Client copy items 1-5 match the brief byte for byte on both client branches. Items 1-5 are `Send report`; `That didn't save, so we undid it.`; the sheet title, body and buttons; both toasts; and the Settings row, subtitle, footnote, toggle and toggle subtitle. Each one says technical details only and never health information or typed text.
- **PASS:** Sending is user-tapped by default. Auto-send defaults to off (`support_reporter.dart:253` on `crew/support-reporter`, `:121` on `-p3b`). The `Send report` action is hidden only when auto-send is on.
- **FAIL, the privacy body leaves out a field the report carries:** the server requires `install_id` (a stable per-install UUID, `src/diag/schema.js:71`) in every report. The privacy body presents itself as the full list of contents and does not mention it.
  - String (`crew/support-reporter` `flutter/lib/src/features/support_report/report_toasts.dart:46`; `-p3b` `:29`; build brief section 5 item 6): `A report contains technical details only: the app and phone versions, your phone model, what failed and when, the error the app received, whether you were online, and the names of the last few screens and actions you used.`
  - Fix: insert `a random ID for this install of the app (not tied to your account), ` before `and the names of the last few screens`. The `copy_byte_exact` test needs the same change.
  - Also fold in (minor): the report carries your UTC offset (`utc_offset_min`). `what failed and when` covers it if you read "when" as local time. If you want it explicit, write `what failed and when (with your time zone)`.

## Release notes draft (Play "What's new", 100273)

Written to the founder rule: no dev features, dev buttons or test tools; plain spoken language; no health values, habit or medication names, or free text. **Lines marked [if shipped] apply only if that package's implementation is on the release head.** At the refs I reviewed, Daily Score minimum legs and Spikes have no production code yet.

> Runs and walks you track in Health Connect now show up in Runs on their own, alongside the files you upload. Tap one to see its time, heart rate, and calories.
>
> Checking off a habit now stays in step with your other devices, and if a change can't be saved you'll see why instead of the habit quietly flipping back.
>
> If you sign out and back in, your Advocate documents come back on their own.
>
> Items you own in the Shop stay with your account after you sign in again.
>
> Your Health Wrapped can now include your lab work, and sharing that card only shows how many reports and results you logged.
>
> If something goes wrong, you can send us a support report with one tap. It holds technical details only, never your health information or anything you typed, and automatic sending stays off unless you turn it on.
>
> [if shipped] Your Daily Score now waits until it has enough of your sleep and heart data, rather than showing a number built on one reading.
>
> [if shipped] Fixed an issue where heart-rate spikes weren't always saved.

## Summary of FAIL items

1. Daily Score: the loading and reason-line copy is not in production code at `17d87b1d` (or at `5998908a`), so it cannot be reviewed.
2. Daily Score: `flutter/lib/src/features/home/daily_score_screen.dart:420`, `A day is scored once and does not change on its own.`, contradicts the late-leg rescoring.
3. Daily Score: `flutter/lib/src/features/home/daily_score_screen.dart:1323-1325`, `It does not change on its own. It changes only when you refresh it.`, has the same contradiction.
4. Diagnostics: the privacy body (`report_toasts.dart:46` / `:29`, brief section 5 item 6) does not mention the `install_id` every report carries.

JUNO FAIL
