# Task 58: replay a saved Wrapped video when the server has none

**`flutter analyze` and `flutter test` were not run.** There is no Flutter SDK
on this lane's PATH. Hosted CI has to confirm the change before merge.

## Change

When `fetchAvailable()` returns null, `WrappedEntryScreen` now looks for a video
saved by the signed-in account and offers a "Watch video" button that plays the
local file. The lookup, owner gating and most tests are reused from attempt 1
(`orch/task-54`).

- **Owner:** the viewer saves under the payload's `userId`, not the email, so
  the screen tries the session's account ID first and its email second. With no
  session email it never consults the store. The lookup runs again on tap, so an
  account switch cannot play the earlier account's file.
- **Year:** the current and previous calendar years, all year round
  (`WrappedService.localReplayYears`). `candidateYears` drops the previous year
  after January, which would strand the video again.
- **Timed deck window:** this path makes no share, video or deck calls beyond
  the existing availability check. It writes no viewed stamp, gives no rewards
  and opens no deck. The reused player keeps its existing share button, which
  opens the system share sheet and calls no Tabs endpoint.

## The two tests that failed in CI

The likely cause, from reading the code (the log of run 52421515329 was not
accessible here): attempt 1 kept the spinner up until the lookup finished. In
those two tests the lookup reaches real plugins or file IO, which the widget-test
fake clock cannot advance, so the not-ready state never appeared.

The spinner now waits at most 300 ms (`savedVideoGrace`), then the not-ready
state shows. If the lookup answers later, the replay replaces it. This also
keeps a real device with stalled storage off an endless spinner. Neither
existing test was edited, and the readiness check still runs only on tap.

## Tests

`flutter/test/wrapped_local_replay_test.dart` covers required cases (a) to (d),
plus signed out, account switch before the tap, replay after January, a stalled
lookup, and leaving the screen during a stalled lookup.
