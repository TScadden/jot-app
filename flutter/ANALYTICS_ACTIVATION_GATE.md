# Usage analytics activation-readiness (release hold)

## Current state

**Sending is disabled.** `Analytics.activationReviewed = false` is a
source-level hold. No key or dart-define can bypass it; staging has a separate
environment prohibition. The optional Settings → Privacy switch simply records
an explicit local choice. Existing default-ON preference values are ignored.
Declining does not change any feature. Because this is a signed-in Settings
choice, first-login, account-creation and onboarding events before that choice
are intentionally absent; never reconstruct them retroactively. Consent v1 is bound to the current local
auth generation (a local counter, never sent); a new sign-in/teardown does not
inherit the prior session's grant. Logout closes the wrapper gate synchronously
and clears pending events; the durable generation is checked before dispatch.

The authorized founder dashboard is private and its 15 event definitions do not
authorize activation. Label observations as **opted-in installations**, not
people, patients, customer counts, or total time. Distinct identifiers can be
rotated at logout; they do not represent individual users. No foreground duration is collected (app kill or a missing leave has no
inferred event). Use existing Play reporting for available time-spent summary;
do not infer missing intervals or enrich with health, record counts, chat text,
account IDs, profiles or exact durations.

The old SDK setup-on-decline flaw is removed. No provider SDK runtime
setup/capture/identify/reset remains in app code; only a sanitized injected sink
for offline tests and a pure config/scrubber for the native probe remain. PostHog Flutter 5.58.4's Dart
`beforeSend` operates before the native bridge; it cannot prove the native
envelope is clean. Android manifest auto-init is disabled in the product.
Native SDK queues, auto-added metadata, configuration endpoints, network
source IP and provider ingestion settings are separate review gates—not
solved by checking Flutter's config map or `$geoip_disable` alone.

## Synthetic native-envelope probe (no real provider)

`tool/analytics_native_canary.dart` is a debug Android-only **synthetic**
fixture, not an app entrypoint or deployable product. The CI probe creates a
throwaway minimal Android Flutter app with the exact pinned PostHog dependency
and copies the production config/scrubber. It sets a fixed fake project token
and loopback HTTP origin via adb reverse. No real Tabs account, auth credential,
network destination, health records or personal data may be used. The local
receiver (`tool/analytics_native_canary_receiver.py`) prints field names,
route counts and boolean checks only; even random IDs/headers/values are omitted.
It inspects the actual native HTTP body and records any unexpected fields,
requests, forbidden synthetic markers, pre-consent/post-revoke transmissions,
or unexpected events. A successful *probe* is not an activation pass: any
listed blocker keeps the release hold closed.

Run in a disposable Android emulator; never on a customer's phone. The
temporary fixture's debug manifest may allow loopback cleartext traffic.
Never relax the product manifest or use a real project token/host here.
The receiver must obtain the three explicit synthetic events and the final
fixture marker; missing events are an incomplete probe, not a clean result.
An offline queue scenario additionally queues a synthetic event just before
revocation; its presence in the received body is a blocker. Test a process
restart and same/different account change after revocation on the eventual
transport, with no customer data, before activation.

## Required separate approval and evidence before sending any real data

1. Review the actual Android native envelope and transport. No device model,
   device ID, native session ID, raw OS build, location, real IP, push token,
   console/network log, person-property or other unintended field may reach
   storage. Every event must match the exact taxonomy in ANALYTICS_EVENTS.md.
   If the SDK re-enriches past the Dart scrub or retains a native offline
   queue after revocation, do not use it for customer telemetry. Select a
   constrained first-party relay/explicit envelope transport with a verified
   small schema; never forward incoming source IP, headers or cookies to
   PostHog. A direct client connection reveals source IP at transport level
   even if `$geoip_disable` prevents geo enrichment. No claim of anonymous
   network transport is justified until the relay and provider retention
   behavior are verified. Retain no IP in analytics data or logs.
2. With the owner's separate approval, use a synthetic **Lab-only** fixture
   and an isolated provider project, not red Staging, the private founder
   dashboard project, or production. Supply the project ingestion token only to the separately reviewed relay via
   protected server/build-time configuration; no provider key belongs in the client. Never commit a token; never put provider
   personal/admin keys in an app. Canonical US origin is
   `https://us.i.posthog.com`; arbitrary hosts, userinfo, ports and paths fail
   closed. Tokens are not proof of consent. Exercise explicit opt-in,
   decline/no initialization, opt-out while queue is pending, device offline
   and restart, authentication transition, and all disabled capture classes.
   Inspect provider event records and network requests end to end. Verify no
   person profiles, identification, geo enrichment, session replay, feature
   flags, surveys, exception, network or log collection and no push IDs.
   No real customer events or deployment until this evidence is complete.
3. Update and review privacy policy and Play Data Safety disclosures to match
   the actual final transport, processing, data categories, retention/deletion,
   access, opt-in and revocation. If the consent text/data scope changes, bump
   the consent version; prior grants do not migrate. Do not claim anonymous
   individual people: the dashboard reports only opted-in installation
   observations and unlinkable sessions after identifier rotation.
4. Sign off the relay/SDK evidence and explicitly authorize a separate code
   patch changing the hard activation latch, build configuration and approved
   destination. Default OFF, customer production and red Staging remain OFF
   until their own approval. A flag, dashboard setup, token, or toggle alone
   is not authorization. Verify release artifact and monitoring; roll back by
   restoring the hard latch if any unlisted property/route appears.

The eventual relay may require a random analytics-only installation pseudonym,
never account/email/auth/ad/device-derived. Rotate it on opt-out/logout and
disclose that already-ingested events may remain according to the retention
policy. No pseudonym is generated or sent by this readiness patch.

No credential, provider request, server, terms, Data Safety, CI secret,
Play track or actual telemetry configuration changes belong to this readiness
patch.
