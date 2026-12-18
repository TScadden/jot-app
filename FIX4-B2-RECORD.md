# FIX4 B2 record: implementation (Phase 2) and config shape (Phase 4)

Branch `crew/energy-battery-fix4`, from B1 head `e8333fcc` (verified before starting). Flutter 3.47.7 / Dart 3.13.5.

## Vera change -> what changed
1. **Capture admission fence.** `EnergyBatteryStore.sessionFence` (a `BatterySessionFence` wrapping the process-wide memory-fence port) is sampled
   as the first statement of `_captureFromHealthConnect`, before any await, and passed to `_updateBatteryForDay`,
   `_backfillBatteryFromHistory` and `_finalizePendingBatteryDays`. Each calls `admitCapture(owner:, admission:)`, which returns null when
   the admission is no longer current, warms with the admission, rechecks the loaded fence, and only then returns the stamp. `warmFromDisk`
   samples the fence at call time; `_warm` aborts (never retries into a new epoch) when the fence differs under the clear lock or after
   its reads. The owner-mismatch branch uses a guarded revoke, so a stale warm cannot wipe a new owner. A new binding needs current authority.
2. **Lock recovery.** `_withLock` (writer and clear locks): the ticket port answers pings; after 250 ms of contention the waiter probes the
   holder; two consecutive unanswered probes trigger an atomic takeover (`<name>_takeover` guard). Live holders keep excluding; clear does not
   take the writer lock.
3. **Fail closed on epoch publication failure.** If `_writeEpoch` throws, clear writes a secure-storage revocation marker naming the
   unpublished epoch (counts as closed only while it matches the disk epoch), dispatches the blob delete, and still rethrows if no channel
   could record it. Cached and cold readers reject cleared data. `_recoverRevocation` (under the clear lock) lets an authorized session
   publish a fresh epoch and delete the marker.
4. **Clear independent of the native queue.** The blob delete is dispatched right after durable revocation and awaited only for a 100 ms
   grace; clear completes after the durable epoch/marker, while stale bytes stay unreadable (stale-byte rejection and serialized scrub kept).
   `account_actions.dart`: comment only; the `_bounded` swallow stays.

## Phase 4 config
`flutter/lib/src/data/energy_battery_config.dart`: `EnergyBatteryConfig` (const, `defaults` = shipped values): zone rates 0/0.25/1/2,
rest +10, high min(100, base+30), peak min(120, high+20), B0 clamp 15..120 (founder hard clamps), morning tiers 45/60/75/90/100, score
minimums 80/65/50/35, calibration 7 valid days in 28, 14-day normalization, 480-min valid day, 5-min segment cap, refine 0.05/week, EU
weights 2.0/0.5. `energy_battery.dart` and `energy_battery_features.dart` read it; `energy_battery.dart` re-exports it. No server endpoint.
Note: pinned test t16 greps the literal `const int CALIBRATION_VALID_DAYS = 7;` in `energy_battery.dart`, so that one literal stays there
and matches `defaultCalibrationValidDays` (7).

## Engine-proof disclosures (carry-forward from B1)
- flutter_test cannot create a second Flutter engine, and a spawned Dart isolate calling `IsolateNameServer` hung the process in B1's probe.
  Strongest equivalents used: (a) orphaned names via a closed local port (r2a-r2c); (b) a REAL separate Dart isolate holds a real,
  probe-answering port registered in the name server (r2g writer lock, r2h clear lock): exclusion asserted for 1.8 s, the isolate is killed,
  takeover asserted. Revocation cases (r1/r3/r4) use same-process store instances sharing a fake disk and the real process-wide name server.
- Residual risks: if both the epoch file and secure storage fail, revocation is not durable (fence rotates, delete dispatched, error
  rethrown); a crash between fence rotation and publication is the accepted power-loss note; the marker write goes through the native
  queue; a live holder with an event loop blocked beyond about 1 s could be taken over wrongly.

## Tallies (identical before and after Phase 4)
- Revocation file: **23/23** (the 21 B1 cases all green plus new r2g, r2h). All four guards green.
- Six pinned suites (capture, engine, isolation, morning, store, widget): **86/86** before Phase 4 and **86/86** after. Isolation 9/9 inside.
- `flutter analyze`: no issues on energy_battery.dart, energy_battery_config.dart, energy_battery_features.dart, energy_battery_store.dart,
  health_history_sync.dart, account_actions.dart, energy_battery_revocation_test.dart.
- Not done by design: Phase 5, PR, DB, server, permissions, Shorebird.
