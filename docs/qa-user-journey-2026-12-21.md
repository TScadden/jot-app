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
