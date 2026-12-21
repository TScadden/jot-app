# Tabs user-journey QA — 2026-12-21

Scope: real Flutter screen widgets, synthetic isolated test account and mocked transport, 360×780 dp phone. No production data or user account changed. Native-device verification is separate.

## First walkthrough (50833429818)

- Passed: create/discard/save/revisit a note; create/revisit a habit.
- Opened Habits, Water, Blood Pressure, Runs, Reminders, Lists, Notes, Project Focus, Body Info via actual Tools search and returned through system Back.
- Reproduced **Body Info 50px horizontal overflow** on small phone: visualizer option groups/legend need responsive wrapping.
- Reproduced **History card footer 61px and 20px overflow** with timestamp and sync status after offline Quick Log and dock navigation. Show both on narrow cards by wrapping.
- Reproduced **Notes incomplete response accepted as empty**: a 200 profile missing userLists still offered New note. It must not authorize a full-list overwrite.
- Code review also found the same absent-field ambiguity in Lists, Reminders and Project Focus. Lists fresh mutation used the forgiving decoder and lacked a session binding. The candidate makes these reads/writes honor a complete source, refuses an incomplete fresh blob, and retains previously confirmed fields in the same-owner display cache.

## Follow-up (pending)

Responsive wrapping, strict read/write guards, and owner-fenced Lists writes; regression asserts missing fields never become empty/writeable, failed note save retains draft, failed list write preserves existing notes, prior list data stays read-only through partial responses, and full navigation walks all standard tools. Do not claim green or native-device behavior until tests pass.

## Second walkthrough (50834934675)

8/9 scenarios passed, including the prior Notes, History, and Body Info regressions; the complete Tools navigation reached Key Metrics (12th of 15) and reproduced a new vertical overflow (4px) on two tiles with longer missing-data notes. Replaced fixed grid height with content-growing paired rows and flexible seven-day selector; added a compact 320dp/large-text test. The remaining Tools screens must still be exercised to finish the loop.

## Third walkthrough (50835911102)

All 15 actual standard tool routes opened and returned with no render overflows, and compact Key Metrics with 1.4× text passed. Nine of ten scenarios passed; the only failure was a pending 60-second timer from an unmocked notification plugin after the final route (no product assertion failed). The fixture now simulates the actual local notification channel, including the pending list, rather than leaving an unanswered platform call. The two archive-only regression fixture repairs are carried forward; test assertions are unchanged or stronger.
