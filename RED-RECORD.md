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
