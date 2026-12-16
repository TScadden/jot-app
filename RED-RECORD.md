# Spikes posting B1 RED record

The tests ran against `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`, the fetched `main` head. Production sources matched that commit. The Flutter harness used synthetic Health Connect samples, in-memory storage, and a row poster that captured the outgoing daily biometrics payloads.

## Denver run

`TZ` was unset. `TEMP` and `TMP` were set to `C:\Users\tyson\codex-work\spikes-posting\tmp` for the Dart probe and Flutter commands. Windows reported `Mountain Standard Time`. The Dart probe checked the local offset and rendered the Windows zone name as `MST`.

```text
TZ=<unset> offset=-07:00 zone=MST nativeName=Mountain Standard Time local=2026-12-15 12:00:00.000
```

Run from `flutter/` after resolving dependencies.

```powershell
flutter test --no-pub --reporter expanded --plain-name 'Spikes posting regression' test/spike_input_send_test.dart
```

**RED** with 1 passed, 3 failed, and exit code `1`.

| Case | Result | Observed at the post seam |
| --- | --- | --- |
| t1 Fields | RED | A fresh poster sent the saved `spikeCount` of `2`. It omitted `spikeHighMs` even though the saved HR series contained three qualifying readings. |
| t2 Cadence | RED | The first tick sent `spikeCount` of `1`. The later periodic path skipped a fresh capture and sent a row for the same day. That row omitted the updated `spikeCount` of `2`. |
| t3 Absence | PASS | The below-threshold HR day omitted `spikeHighMs`. The no-HC day produced neither spike field. |
| t4 Light send | RED | The new app-open instances reloaded the same saved history. The light send read today and posted its updated `spikeHighMs`. Its row omitted the saved `spikeCount` of `1`. |

The whole `spike_input_send_test.dart` file also ran in Denver, with 18 passed and the same 3 failures.

t1 demonstrates the dependence on the posting instance's pending ledger. t2 uses the periodic capture-and-send entry point with `skipCapture: true`. t4 exercises AppFlow's capture-then-light-send sequence with fresh harness instances. Both later triggers run on base and can send input-only rows while the current count remains local. The fixtures use clean heart-rate reads, so production read classification remains open.

## Amendment: supervisor PAUSE response

This amendment answers the S1 supervisor PAUSE on `crew/spikes-s1-review` @ `853786a02f9228bb3d3daef8a7490af79120cc89`. It changes tests only; production sources still match `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. It builds on B1 head `ac2240bd80765d22eeac401c4aa27255f0a68db1`.

### Changes

- **t2 Cadence (Fix 2):** The old check, `contains(2)` over the later tick's `spikeCount` values, is gone. Now one later-tick row for `_day` must carry both `spikeCount == 2` and `spikeHighMs == [_at(0), _at(20)]`, checked with `contains(allOf(containsPair(...), containsPair(...)))`. A B2 that split the two fields across separate rows would now fail.
- **t4 Light send (Fix 1, option A):** The test now expects `spikeCount` of `2` instead of the stale `1`. The reopen fixture stays at `[_s(0, 110), _s(20, 107)]`. This is the first option the supervisor offered: t4 asserts the fresh read's current count. **Why:** Requirement B says re-posts carry the day's current computed values. With this option a correct B2 makes `spikeCount` and `spikeHighMs` agree by construction, and the test stays one case. t4 was never meant to check that a 1-spike day is preserved, so the second option (a 1-spike fixture plus a separate case) would add a case with no requirement behind it.

### Post-amendment Denver run

Fresh clone in `C:\Users\tyson\claude-work\spikes-b1-amend\app`, with `TEMP` and `TMP` set to `C:\Users\tyson\claude-work\spikes-b1-amend\tmp`. `TZ` was unset and Windows reported `Mountain Standard Time`. Both commands ran from `flutter/` after `flutter pub get`.

- Regression group (`--plain-name 'Spikes posting regression'`): **1 passed, 3 failed**, exit code `1`.
- Whole file (`test/spike_input_send_test.dart`): **18 passed, 3 failed**, exit code `1`. These are the same tallies as before the amendment.

| Case | Result | Failure at the post seam |
| --- | --- | --- |
| t1 Fields | RED (unchanged) | L426: `Expected: [1797231660000, 1797231720000, 1797232800000]`, `Actual: <null>`. `spikeHighMs` is omitted. |
| t2 Cadence | RED | L470: `Actual: [{'date': '2026-11-20', 'spikeHighMs': [1795190400000, 1795191600000]}]`. The later-tick row carries the updated `spikeHighMs` but omits `spikeCount`, which is the original production defect. |
| t3 Absence | PASS (unchanged) | Spike fields are absent where they should be. |
| t4 Light send | RED | L563: `Expected: <2>`, `Actual: <null>`. The light-send row omits `spikeCount`, which is the original production defect. Its `spikeHighMs` assertion on the line before passes. |

Both amended cases still fail because a production row leaves out a field. Neither fails because of an artifact in the assertions themselves.
