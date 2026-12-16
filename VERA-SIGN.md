# VERA — Tier R RE-SIGN: Shop cosmetics owner isolation

**Verdict: SIGN** on `e86948849eebab0054627484021de50e6b3ad588` (branch `crew/shop-cosmetics-fix`).

Signer: Claude Vera, the issuing lane. My hearing on `4a67065b` returned NO SIGN (P1-A, P2, residual P3). This is the first and only sign hearing on the fixed version. I did not build or supervise it, and I changed no code.

## Head and ancestry (fresh clone, 2026-12-16)

- `git clone --branch crew/shop-cosmetics-fix`: HEAD = `e86948849eebab0054627484021de50e6b3ad588`.
- HEAD^ = `2bd7b7c6640389509e9ad0b350ea0e7de66cdced` (tests). HEAD^^ = `4a67065b683f876d9112fa5438137048059e48f8` (the NO SIGN head). `rev-list --count 4a67065b..HEAD` = 2.
- Tests commit touches only `flutter/test/cosmetics_owner_isolation_test.dart` (+184). Fix commit touches only `flutter/lib/main.dart` (+19/−5) and `flutter/lib/src/data/cosmetics_service.dart` (+61/−51). No test edits in the fix.

## Fail-first direction (run, not only ancestry)

Ran the new file on `2bd7b7c6` (tests on the unfixed code), America/Denver: **0 passed / 4 failed**, matching the builder's account:
- P1-A in-process: got `[bandit_rose, acct-a]`, expected `[bandit_original, acct-b]`.
- P1-A signed-out cold start: got `[bandit_rose, bandit_rose, acct-a]`.
- P2: A's blob seeded and kept on disk.
- P3: got `[acct-b, account-a@example.test]`, expected `[acct-b, null]`.

## Runs on the reviewed head

| Zone | Probe (`DateTime.now().timeZoneOffset`) | Run | Result |
|---|---|---|---|
| America/Denver (system zone, `TZ=America/Denver`) | −07:00 (Jul 1 → −06:00, DST correct) | `flutter test test/cosmetics_owner_isolation_test.dart`, one file, foreground | **4/4 pass** |
| UTC (`TZ=UTC0`) | +00:00 today | `--plain-name "P1-A in-process switch"` | **1/1 pass** |

- `flutter analyze` on the three changed files: no issues.
- Probe note: on Windows the CRT `TZ` override still applies DST rules (Jul 1 read +01:00 under `TZ=UTC0` and `TZ=UTC`). Today's date (Dec 16) is +00:00, so the UTC run is a real +00:00 run. The probe test was temporary and never committed.

## Diff read: rulings

**P1-A: CLOSED.**
- All three claim sites (bootstrap restore around main.dart:1213, `_onLoginSuccess` around :1539, `_onRegisterSuccess` around :2151) now read the stored account ID and pass it to `clearIfOwnerMismatch`.
- In-process A → logout → B: `_claimOwner(emailB, idB)` sees owner ID `acct-a` ≠ claimed `acct-b`. That synchronously resets state to defaults, sets `_loaded=false`, deletes the blob, and restamps to B before any await.
- Signed-out cold start: `hydrateFromDisk()` has no claim. The ID-bound blob makes the reader return null, so `ensureDiskLoaded` returns *without* setting `_diskLoaded` and without seeding. B's later claim re-enters the load, compares `acct-a` with `acct-b`, and drops the blob. `_persist` can't write before the load completes (`if (!_diskLoaded) return`), so B's look can't be written under `acct-a`.
- An email-only claim for a different email clears the previously claimed ID (`_claimOwner`, first branch), so A's ID can't be reused for B.

**P2: CLOSED.** With a null reader and an email-only claim whose email differs from the blob's email, `_ownerMismatch` falls through to the email comparison, which is true. The blob is deleted, nothing is seeded, and a profile refresh is queued. If the emails can't establish a mismatch (claim missing, blob email missing, or equal), the ID-bound blob stays on disk, unseeded and unwritable, until an ID claim arrives. That fails safe.

**P3: CLOSED.** For an ID-only claim with a new ID, `_claimOwner` nulls `_claimedOwner` and then, on mismatch, copies both claimed stamps into the owner stamps. The wipe is synchronous (the test checks this before awaiting) and the next write carries `[acct-b, null]`.

**Invariant: HOLDS.** "A genuinely different-account blob is always dropped and never seeded." Whenever the difference is provable (both IDs known and different, or both emails known and different when an ID is missing), every path drops the blob and none seeds it. Each check runs against the current claim *after* every await, and late reader results are discarded if the claim changed mid-flight (`if (_claimedOwner == claimEmail)`, `??=`).

## Non-blocking advisories

1. **Login/register now drop out after the ID read if the stage moved.** `_onLoginSuccess` / `_onRegisterSuccess` are `async void` with `if (!mounted || _stage != _FlowStage.login) return;` after `_readUserIdOrNull()`. The callbacks only exist inside the login stage, so this needs the stage to change during a single secure-storage read, e.g. a Back tap right as login succeeds. In that case every store clear and the routing for that login are skipped. The session is already stored, so the next cold start restores through the bootstrap claim, which is covered. Worth a follow-up test, not a blocker.
2. **Blobs with no provable owner stay claimable (by design, carried from 97a8b6ac).** An unbound legacy blob (no stamps) seeds and is restamped to whoever claims it. A legacy email-only blob plus an ID-only claim (bootstrap with a null email read and a known ID) is ID-stamped without a mismatch. Neither case is a *provably* different account. `_persist` never writes an ownerless blob, so the first case only applies to pre-v1 data.
3. **The fix fails safe on the owner's own data.** A same-account email change with a null ID reader wipes the account's own cached look and refetches it. It is a cache, so this is acceptable.
4. **Not verified on a device** (same as the builder). The sign-in regressions drive production `AppFlow` in the Flutter host harness with fake session storage and network. I did not re-run the 92-case slice. My mandate was the four regressions.

## Signed

SIGN — Claude Vera, Tier R, 2026-12-16, on `e86948849eebab0054627484021de50e6b3ad588`.
