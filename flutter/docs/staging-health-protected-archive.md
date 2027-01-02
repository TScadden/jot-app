# Protected red Health Connect Steps archive (source-only)
 
This is a separate red package AAB archive, not a release. The ordinary
`.github/workflows/tabs-staging-archive.yml` stays unchanged and still
rejects every health permission. The new
`tabs-staging-health-archive.yml` is manually dispatched on main only;
it requires an exact green trusted main run, a synthetic no-key fixture
on that exact source, and the protected `tabs-staging` environment.
Nothing uploads to Play, changes a listing, touches production, enables
the server, or creates a real-device permission grant.

## Policy and Play declaration (not yet approved or published)

The proposed canonical red privacy URL is
**https://jottracker.com/tabs-staging-privacy.html**. It is a new, separate
page, not the current production privacy page. The single source for the
red policy is
`flutter/android/app/src/staging/assets/tabs-staging-privacy.html`.
Review its complete text with the real staging configuration: account
auth, isolated test records, request/security logs and retention,
operator-assisted staging account deletion and backup handling, optional
AI/voice test processing, weather/verification providers, and disabled
analytics/crash/external integrations. The draft deliberately contains the blocking marker
`STAGING_RETENTION_DELETION_REVIEW_REQUIRED`. Verify and implement the actual
stage-specific account deletion workflow and retention/backup cleanup,
including identity verification, timing and operator responsibility; then
replace the draft notice with the accurate published procedure and remove
that marker. The protected archive refuses an unresolved marker even if
all variables were set. The account schema deletion cascade is not proof
of an operational deletion request process. Verify retention/deletion
against actual staging operations before attesting; source does not establish
them. Support contact and general product 13+ wording are verified by the
[current public privacy policy](https://jottracker.com/privacy.html#main)
and repository policy; the red Steps pilot is adult founder-only. The new
separate test account is not linked to purple; no claim is made about
historic staging snapshots. Confirm
actual red Play Data Safety answers and restricted account access.
Do **not** publish this policy, submit a declaration or accept Play terms
without the owner's authorization.

For the actual approved Steps build, publish exactly the reviewed HTML
bytes at the public, HTTPS, unauthenticated URL above (no redirects or
tracking resources). Set the red app's Privacy Policy URL in Play Console
to that same page, not the production link. The candidate's Settings,
consent and signup privacy links use that URL. On-device rationale reads
the identical bundled HTML body offline in a native TextView; no web
navigation, Flutter/bootstrap, authentication or permission access.
The Android 13-and-earlier rationale action is routed to the red
activity; Android 14+ uses the system-protected permission-usage alias.
The original Flutter MainActivity receives only its launcher action in
the candidate manifest. The rationale does not work by opening a health
screen. Verify the actual Health Connect permission sheet's policy link
on-device in both supported OS families, as available. No default red or
purple rationale/permissions change.

App Content → Health apps/Health Connect data type declaration:
request **only READ_STEPS, foreground**. The actual user-benefiting
activity preview is a separate, explicitly confirmed one-time 24-hour
aggregate. Proposed rationale:

> Tabs Staging enables an authorized founder to verify a chosen Android
> Health Connect activity source in a one-time Steps preview. With the
> user's explicit permission, it reads only the Steps total for the prior
> 24 hours, either the Android aggregate or the selected tracker app's
> exported Steps. It displays that total locally to help the tester
> verify the connection. The count and source are not saved, uploaded,
> synchronized, used for analytics, or shared with AI; review metadata
> only goes to the isolated staging server. Granting Android Steps
> permission can activate Android's own supported on-device step
> counting. The user can deny, revoke or close at any point. No write,
> background, history, exercise route or other health type is requested.

This is not an approval or a claim that permission-only fixtures meet
Play requirements. Review the actual signed feature and red listing
before confirming; the user explicitly grants Android permission on the
device. See [Health apps declaration](https://support.google.com/googleplay/android-developer/answer/14738291),
[Health Connect publishing](https://developer.android.com/health-and-fitness/health-connect/publish)
and [Health Connect setup/rationale](https://developer.android.com/health-and-fitness/health-connect/get-started).
Review current Play account deletion requirements and ensure actual
red account deletion access is accurate; do not direct a red tester's
deletion request into the production account deletion route.

## Protected archive procedure

1. Verify the red app package com.notel.notel.staging, actual authorized
   Internal listing and separately registered upload signing cert.
   Preserve the ordinary red no-health archived path and keep purple
   production/Closed Alpha untouched. Review and merge the app/server
   drafts only after separate approval. Confirm the dedicated
   stage server/DB/issuer and static verified founder UUID, no invitation
   reopen, no copied production records/credentials. Leave health flags
   OFF. Confirm reviewed main and workflow source; the exact-main
   Flutter CI plus fixture/default Android checks must be green.
2. Protect GitHub Actions environment `tabs-staging`: deployment branch
   main only, required reviewer who understands the red-only health scope,
   no self-approval/bypass. Confirm existing separate stage secrets:
   `TABS_STAGING_APPROVED_HOST`, `TABS_STAGING_API_URL`,
   `TABS_STAGING_UPLOAD_KEYSTORE_BASE64`,
   `TABS_STAGING_UPLOAD_KEYSTORE_PASSWORD`, and existing approved
   `TABS_STAGING_UPLOAD_CERT_SHA256` variable. Never paste keys or use
   production keys. Verify the approved fingerprint against the actual
   red Play upload certificate; no Google Play publishing key needed.
3. Only after owner/legal/Play/declaration/retention review and the
   actual public page is verified, the protected reviewer sets the
   following environment variables. They must not be set by fixture CI
   or inferred from source:
   - `TABS_STAGING_HEALTH_REVIEWED_SHA`: exact 40-character reviewed main SHA.
   - `TABS_STAGING_HEALTH_PLAY_DECLARATION_CONFIRMED=true` only after actual
     red listing declaration status and policy are confirmed.
   - `TABS_STAGING_HEALTH_PROMPT_COPY_CONFIRMED=true` and
     `TABS_STAGING_HEALTH_LOCAL_PREVIEW_COPY_CONFIRMED=true` only after
     exact versioned in-app/server consent copy is reviewed.
   - `TABS_STAGING_HEALTH_PRIVACY_POLICY_CONFIRMED=true` and
     `TABS_STAGING_HEALTH_DELETION_RETENTION_CONFIRMED=true` only after
     verifying the actual enforceable staging deletion and retention
     workflow and replacing the draft review marker in a newly reviewed SHA.
   - `TABS_STAGING_HEALTH_POLICY_URL=https://jottracker.com/tabs-staging-privacy.html`.
   - `TABS_STAGING_HEALTH_POLICY_SHA256`: exact lowercase SHA-256 of
     reviewed HTML file served at that URL. Compute from reviewed source:
     `sha256sum flutter/android/app/src/staging/assets/tabs-staging-privacy.html`.
   Clear the release-SHA attestation after the one approved archive; a
   later SHA or policy change needs independent review.
4. Verify latest used red version code in Play Console Internal and
   all red listing artifacts. Dispatch the new archive on main with
   exact reviewed SHA and an unused, higher red version code; it does
   not guess from unrelated red or purple workflows. Required environment
   review remains separate. Fixture jobs cannot produce a Play AAB.
5. The protected workflow checks the public privacy page returns
   HTTP 200 without redirects and equals exact bundled source, verifies
   dedicated actual HTTPS origin and separate signing key fingerprint
   before building, and archives only the verified red Steps AAB.
   It checks both actual manifests for exactly READ_STEPS, no additional
   health, history, write, background, calendar, Wear/Firebase, exact
   preview flags, red launcher, rationale handler and package/version;
   verifies both signatures, exact policy asset and rejects bundled
   signing/config secrets. The APK is verification-only; signing files
   are removed before the archive. The workflow has no Play upload step,
   API credentials or automatic publication.
6. Operator reviews the archive and its exact SHA/digest, then separate
   owner-authorized Play Internal upload to the red app only. Do not
   authorize the server simply because an AAB was built. Once actual
   red artifact and declaration are confirmed, and the owner authorizes
   the isolated staging deploy, configure the verified static founder
   UUID `TABS_STAGING_HEALTH_FOUNDER_ID` and the separately reviewed flags:
   `TABS_STAGING_HEALTH_PLAY_DECLARATION_CONFIRMED`,
   `TABS_STAGING_HEALTH_PERMISSION_COPY_CONFIRMED`,
   `TABS_STAGING_HEALTH_PERMISSION_ONLY_ENABLED`,
   `TABS_STAGING_HEALTH_LOCAL_PREVIEW_COPY_CONFIRMED`,
   `TABS_STAGING_HEALTH_LOCAL_PREVIEW_ENABLED` (true, stage only). No
   other account qualifies, and no normal sync/AI/ingest flag exists.
   Verify exact staging health, non-founder denial, no production change.
7. Before personal steps, test the rationale, permission deny/grant,
   revoke and account switch on a separate synthetic device/profile
   supported by Health Connect. Use fictional overlapping Steps from
   two test writer apps (e.g. Health Connect Toolbox and independent
   fixture writer), compare the same exact 24-hour interval and source
   priority in Health Connect, and distinguish no data from true zero.
   Named writer filters must never leak another source. Do not use
   the founder's personal health data in QA. The owner's real device
   requires fresh verified founder sign-in plus their own explicit
   Android OS and local preview consent; no log/sync/AI. Confirm result
   disappears on dismissal, foreground loss, logout or revocation.
8. Rollback: stage operator disables preview/permission feature flags,
   removes founder authorization, and verifies denial; tester can revoke
   Steps in Android Health Connect app permissions. Normal red
   no-health archive remains available; no purple changes.

Current status: source and synthetic fixture only. No live public
policy, declaration, protected attestation, signed release archive,
deployment, Personal Health Connect data or Play publication is
claimed by this document.
