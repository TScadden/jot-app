# FIX4 B1 record: fail-first revocation tests (base 79b6bb96)

Branch `crew/energy-battery-fix4` cut from `crew/energy-battery-fix3` @ `79b6bb96542408b047015ed943a58385d1ca1df9` (verified).
Test-only commit: new file `flutter/test/energy_battery_revocation_test.dart`. No production edits; no existing test touched
(`energy_battery_isolation_test.dart` byte-untouched).
Flutter 3.47.7 / Dart 3.13.5, Windows Mountain time. Run: `flutter test test/energy_battery_revocation_test.dart --no-pub`.

## Tally at base 79b6bb96
New file: **17 cases, 14 RED, 3 guards GREEN.**
Pinned six battery files (capture, engine, isolation, morning, store, widget): **86/86 pass** (isolation 9/9 inside).

## Vera change -> case -> base failure (quoted)
| Change | Case | Base failure |
|---|---|---|
| 1 | r1a warm queued behind writer lock, clear, then warm runs | `Expected: false  Actual: <true>` (bg.isLoaded: stale warm bound the owner to the new epoch) |
| 1 | r1b warm held on a read across clear | `(anchor:false, loaded:false)` expected, actual `loaded: true` (retry rebound after the fence changed) |
| 1 | r1c production capture seam after clear | expected `(hasD1:false, hasAnchor:false, hasOwnerData:false)`, actual `hasD1: true, hasOwnerData: true` |
| 1 | r1d stale warm after new owner wrote | `Expected: true  Actual: <false>` (new owner's d2 wiped by the stale warm's owner-mismatch `_clearDisk`) |
| 1 | r1e interrupted warm + capture seam | same shape as r1c: `hasD1: true, hasOwnerData: true` |
| 2 | r2a orphaned writer lock, cold warm | `cold warm did not complete in 0:00:05` |
| 2 | r2a2 orphaned writer lock, mutation | stall (`mutation did not complete`) |
| 2 | r2b orphaned clear lock, clear | `clear did not complete in 0:00:05` |
| 2 | r2c orphaned clear lock, warm | `cold warm did not complete in 0:00:05` (warm samples the clear lock) |
| 3 | r3a cached + cold readers after failed epoch publish | cached rejects (fence) but cold: `coldAnchor: true, coldD1: true` |
| 3 | r3b failure after bounded wait expired | `(anchor:true, d1:true)` readable |
| 3 | r3c authorized session recovers | recovered session sees cleared data: `(anchor:true, d1:true)`; the recovery write assertions are behind it |
| 4 | r4a clear completes while native queue is held | `Expected: true  Actual: <false>` (clear future blocked behind the held write) |
| 4 | r4b clear completes, stale bytes unreadable while held | `completed: false` |

Guards (green at base, must stay green): `r1c-guard` (capture admitted AFTER the clear binds and writes), `r2d-guard`
(live writer holder still excludes; second warm waits then completes), `r2e-guard` (clear completes independently of a held writer).
r5: the nine pinned isolation properties + Finding 2 calibration cases (h5-h8) are in the untouched isolation file: 9/9 green.

## Seams and why they are honest
- **Storage fake `_Disk`**: injected through `debugSetStore`. It routes the epoch through `write(_epochKey)`, so
  *epoch publication failure* is injected as a throwing/held `write` of key `energy_battery_store_v1_epoch`
  (`epochWriteError`, `holdEpochWrite`). That is the `_writeEpoch` call at store line 369. A dispatched pre-clear write is a held
  battery-key `write` (the same gate the pinned isolation suite uses).
- **Native queue (r4)**: `nativeQueue = true` serializes every battery-key read/write/delete on one FIFO chain, as the pinned
  Android plugin posts every call for an engine onto one worker. Epoch calls bypass it (production epoch is a separate flushed file).
- **Orphaned locks (r2)**: the name is registered to a port whose receiver was closed and never unregistered. This is the state
  the name server holds after an engine is destroyed without running the holder's `finally`.
  **Not a separate Flutter engine**: flutter_test cannot create one, and a spawned Dart isolate calling `IsolateNameServer`
  hung the test process in this environment (probed, then removed). This is the strongest host-side equivalent. B2 must record it.
- **r1d new-owner write**: the new owner's persisted state is seeded as the blob a persisting session writes (`_blob`),
  after clear published the new epoch, because a real new-owner write cannot interleave while the stale warm holds the writer lock.
- **Capture seam mirror `_productionCaptureSeam`**: line for line `health_history_sync.dart` 2401-2404 (also 2517-2523, 2646-2652):
  warm if `!isLoaded || ownerEmail != owner`, take `ownerStamp`, require `stamp.email == owner`, then the first battery write.

## Missing production seam B2 must add (named, not dropped)
**Capture admission fence.** Today `warmFromDisk(currentEmail:)` samples the session only when it runs, so a worker that was
admitted before a clear is indistinguishable from a legitimate fresh login (the `r1c-guard` shape). The capture must take the
process-wide memory fence at admission (before its awaits) and carry it through `warmFromDisk` and into every battery mutation, so
revoked work aborts and only a capture admitted under current authority can bind. In the tests `_productionCaptureSeam(...,
admission:)` already receives the fence (`_sessionFenceNow()`); it is unused at base. B2 wires it through this one helper
(or an equivalent store API, e.g. a public fence getter) and the r1c/r1e cases then pin it. r1a, r1b and r1d need no new API
(warm must sample the fence at call time, the queued/held warm must abort).
Required cross-cutting B2 fact for r3: revocation must still be durable when `_writeEpoch` throws (r3b/r3c).

## Addendum 2026-12-17: Codex HOLD corrections (test-only)
Codex returned B1 (CHECKPOINT-B1-codex.txt) for three coverage gaps. Only `flutter/test/energy_battery_revocation_test.dart`
changed (plus a `_Disk.epochWrites` counter); no production edits. Existing cases are retained unchanged.

Method: the same test file was copied into a scratch worktree at `79b6bb96` (fix3 base) and run there, then removed.
Production code at the branch head is identical to the base (the B1 commit added only tests and this record).

| Correction | New case | Base result and reason |
|---|---|---|
| 1 r1d stale arrival | `r1d2` (r1d retained): old-owner capture admitted (warmed, fence held), clear, new owner genuinely persists d2 via a real store, then the old capture resumes through `_productionCaptureSeam(admission:)`; asserts d2 and the epoch survive and d1 is absent | RED. New owner wiped (`newOwnerDay: false`) and epoch rotated: the stale warm hits the owner-mismatch branch and calls `_clearDisk()` |
| 2 r2 live clear lock | `r2f-guard`: real clear held at epoch publication, second clear on another store must not enter publication (`epochWrites` stays 1, not complete in 400 ms) until release, then both complete (`epochWrites` 2) | GREEN at base by design: it guards against B2 stealing live clear locks, so it cannot be red against a correct lock. Stays green after B2 |
| 3 r4 publication ordering | `r4c`: native queue + held battery write; asserts clear success observed with the durable epoch already changed and the write still unreleased. `r4d`: epoch publication held independently; clear must not report success while held, and after releasing only the epoch it must complete with the battery write still held | Both RED. `completed: false` (r4c) and `completedAfterEpoch: false` with `epochChanged: true` (r4d): epoch is durable but clear blocks behind the held native write. The no-premature-success half of r4d passes at base and is pinned for B2 |

Tallies (revocation file): at base 79b6bb96 and at branch head: 4 passed, 17 failed (14 original reds + r1d2, r4c, r4d).
Guards green: r1c-guard, r2d-guard, r2e-guard, r2f-guard. Isolation file: 9/9. `flutter analyze` on the test file: no issues.
