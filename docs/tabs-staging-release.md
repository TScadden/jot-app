# Tabs Staging (separate Android app, internal-only)

## Why separate

Tabs Staging (`com.notel.notel.staging`, red launcher) is a **different
Android application** from Tabs (`com.notel.notel`, purple launcher) and
Tabs Lab (`com.notel.notel.playground.flutter`). It is installed alongside
them. Android's per-package storage and permissions create the migration
boundary: no production auth tokens, local database, secure cache, offline
outbox, or pre-existing grants are accessed. Do not uninstall or clear either
existing app. No migration/export/import of production records. Use a
separate staging login/password and synthetic data only.

The existing prod and Lab builds retain their existing identity/route.
The staging app has a different Play listing; it is **not** an update on
the original Tabs internal track. No version-code ordering between apps is
needed. Do not promote a staging artifact to Closed Alpha or production.

## Preconditions (not completed by this PR)

- Verify a dedicated staging AWS HTTPS origin using a full approved DNS
  hostname and valid TLS. Tyson explicitly wants no Tailscale requirement.
  Do not invent or create DNS, expose a server, or use production fallback.
  The actual hostname/access architecture is not verified. Before enabling,
  confirm restricted tester authentication, HTTPS and correct server/DB
  environment independently of prod without real records. The phone must
  reach the exact approved HTTPS endpoint without a VPN.
- Separate staging account, with non-production credentials and synthetic
  fixture data. No real Google/Health Connect/calendar/wearable account.
- Server response URLs (including capability downloads, reset emails)
  must use the staging origin; never direct a staging session to prod.
  The client fences authenticated HTTP to its exact origin and disables
  redirects. Server configuration and live physical behavior must be
  verified separately. Registration may need the existing staging-only
  email/App Check policy; provision a synthetic account before testing.
- Separate Play app/listing for `com.notel.notel.staging`, Internal Testing
  only (founder), separate upload signing certificate. No listing, permissions,
  DNS, credential, key or release operation is made by this draft.
- Create/protect the GitHub Actions environment `tabs-staging` with the
  owner-approved exact `TABS_STAGING_APPROVED_HOST` and
  `TABS_STAGING_API_URL` secrets (canonical `https://<host>`), independent
  staging-only upload key/password as
  `TABS_STAGING_UPLOAD_KEYSTORE_BASE64` /
  `TABS_STAGING_UPLOAD_KEYSTORE_PASSWORD`, alias `tabs-staging-upload`,
  and `TABS_STAGING_UPLOAD_CERT_SHA256` variable. Do not reuse prod key.
  Workflow never prints secrets or uploads to Play.

## Build gates

`TabsEnvironment` accepts only the approved full dedicated non-production HTTPS host and exact
origin; no custom port/path/userinfo/query, no redirects, no fallback. Both
auth and authenticated API share this configuration. Staging startup validates
native package before reading session/cache or touching network. The Gradle
flavor guard rejects stage values on prod/Lab and absent/invalid values on
staging. A staging bundle additionally requires separate staging signing;
unsigned/test APKs use the existing test key only for disposable local/CI
verification.

The stage manifest removes all Health Connect and calendar permissions, wearable
listener services and Firebase auto-initialization. Native bridge package
guards also deny health/calendar/wear calls from every Flutter engine (synthetic
file export stays allowed). The staging app does not bind Google accounts,
enable production telemetry/diagnostics/FCM, or register background health
scoring. Live external provider integrations, real health data, real Wear
and payments are not staging test surfaces unless independently designed and
authorized with separate test infrastructure.

## Release policy (founder Jan 1, 2027)

1. Test staging and deliver **Tabs Staging Internal Testing** only.
2. Closed Alpha tester release and production server deployment require
   Tyson's explicit **push to testers** authorization. Never default to prod.
3. Production Play track remains separate and requires its own approval.
4. Use `Tabs Staging signed archive (no publish)` only when protected
   staging environment and separate listing are verified. It builds exactly
   the requested main ref and archives only the separate staging AAB.
   Any later authorized upload must target package `com.notel.notel.staging`
   and **internal** track and verify package, signature, artifact and track.
   The legacy native production-package Internal upload action is removed;
   its workflow is archive-only. The old historical version-specific branch
   workflows are archival and must never be re-run or used for new releases.
5. The current Flutter production workflow defaults to archive-only.
   Only an explicit `publish_closed_alpha=true` plus the existing armed
   variable enables Closed Alpha (hardcoded `alpha`), never Internal or
   public Production. Shorebird remote release is gated by the same explicit
   approval. The already-uploaded Play rollout workflow and helper also
   require explicit Closed Alpha authorization and reject Internal,
   arbitrary tracks, and non-production-package targets before credentials.
   A tester release to the original Tabs application is a different,
   explicitly approved production-flavor artifact/server operation.
6. Do not remove the founder from the original purple app's Internal track
   until the new red app's Internal link is available and the founder can
   still install/update the purple app on Closed Alpha. The apps then live
   side-by-side everywhere, with separate accounts. Red never falls back
   to purple or switches host based on location.

## Required verification before upload

- Focused route/identity tests, full Flutter suite, Lab production-compatible
  build, synthetic staging APK compile with no real networking, merged
  manifest permissions and red logo identity proof. Disposable synthetic
  build fixtures are not a live URL and must never be uploaded.
- Actual dedicated HTTPS endpoint reachability on approved tester device; known
  staging DB and matching API revision; login with synthetic-only account;
  no prod auth/session/cache transfer; real Health Connect/Wear/calendar
  denied and no FCM token registration.
- Confirm staged AAB exact SHA, package, staging key, Internal-only release
  configuration, explicit authorized upload. No production deploy or Alpha
  upload through this workflow.
