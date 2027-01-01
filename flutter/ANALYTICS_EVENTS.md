# First-party Analytics Events — allowlist

The historical 15-event allowlist is the internal validation ceiling. The actual first-party aggregate transport is narrower: sends only event names and the optional screen or onboarding step enum. All other properties, including global release/theme/plan metadata, are discarded before the HTTP request. No third-party SDK, direct capture, person profile, provider forwarding or runtime initialization.

## 1.1 The boundary (Juno §1.1)

No event, property key, or property value sent to the first-party aggregate service may
contain, encode, or be derived from: symptom names or symptom
presence; medication names, doses, or schedules; log/note/document
text or titles; Daily Score or any other score; health values of
any kind (HR, HRV, sleep, weight, SpO2, steps-as-health-data);
counts of health objects (entries logged, symptoms tracked, meds
taken); search queries; free text of any origin; file names or
paths; calendar titles; URLs; tokens; email, name, or account ID.
If a proposed event needs any of these to be useful, the event
does not ship.

## 1.2 Permitted events (fixed enum; snake_case; no dynamic interpolation of any user-derived string into a name)

| Event | Meaning | Permitted property keys (beyond the global set) |
|---|---|---|
| `app_opened` | Observed app foreground entry, once per interval after explicit consent | — |
| `app_backgrounded` | Observed app leaves foreground after its captured open, same consent epoch | — |
| `screen_viewed` | An allowlisted screen becomes visible | `screen` (screen enum) |
| `onboarding_step_completed` | A funnel step completes | `step` (step enum) |
| `account_created` | Account creation succeeds | `method` (`email` / `google`) |
| `login_completed` | Sign-in succeeds | `method` (`email` / `google`) |
| `quick_log_started` | Quick Log opened | `method` (`typed` / `voice` / `template`) |
| `quick_log_completed` | A log save succeeds | `method` (same enum) |
| `daily_summary_viewed` | Daily Summary opened | — |
| `report_generated` | A report finishes generating | `report_kind` (`weekly` / `progress`) |
| `coach_opened` | Coach surface opened (never content) | — |
| `paywall_viewed` | Paywall shown | `placement` (placement enum) |
| `subscription_started` | Premium activates | `plan` (`monthly` / `yearly`) |
| `sync_completed` | A sync run finishes | `result` (`success` / `partial` / `failed`), `duration_bucket` |
| `settings_changed` | A non-health setting changes | `setting_key` (non-health settings enum only) |

**Screen enum** (for `screen_viewed.screen`): `home`, `log`,
`summary`, `reports`, `coach`, `settings`, `paywall`,
`onboarding`, `tools`. A screen whose name would itself disclose
health content does not get a `screen_viewed` event.

**Global property keys (internal validation only; not transmitted by aggregate transport)**: `app_version`, `build_number`, `os`
(`android` / `ios`), `language`
(language code only), `theme` (`light` / `dark` / `system`),
`premium` (boolean).

**Value discipline:** every string property value comes from the
enum named in the allowlist — there are **no free-string properties
anywhere in the taxonomy**. Numbers are limited to version/build
values. Sync durations are enum buckets only (`lt_1s`, `1_5s`, `5_30s`,
`gt_30s`); no raw durations, no raw counts. No foreground duration is collected.
An OS kill, app crash, consent change, or missed background callback does not
produce an inferred leave. Use separately reviewed existing Play reporting for
available time-spent summaries; do not infer time from missing lifecycle events.

**Removed device detail:** `os_version` (including raw kernel uname/build
strings), `device_model`, native device IDs, native session IDs, and all
other device metadata are not permitted. The anonymous installation token
required by an eventual verified transport is not a user/account ID, and
must never support person profiles or identify/alias calls. Dashboard metrics are event counts, not unique people, unique installations, retention or individual funnels.

### Populated enums (Bram, Nov 28, 2026 — Juno's binding advisory)

Three enums are named but not value-listed in Juno's ruling or in
the prep §1 table: `step`, `placement`, and `setting_key`. Per
JUNO-ALLOWLIST-REVIEW.md §4, they are populated here — inside the
§1.1 boundary only, from the real surfaces in the app at the build
head — and land in this file in the same change for Juno's review.

**`step`** (for `onboarding_step_completed`) — the real
`OnboardingStep` sequence in `onboarding_flow.dart` at this head:
`consent`, `profile_setup`, `conditions`, `connections`, `gems`,
`membership`, `setup_loading`.

**`placement`** (for `paywall_viewed`) — the two real paywall
surfaces at this head: `settings_membership` (Settings →
Membership page), `onboarding_membership` (the onboarding
membership step).

**`setting_key`** (for `settings_changed`) — non-health settings
with a live call site only: `nav_labels` (Show Navigation Bar
Labels), `nav_bar_style` (Navigation Bar Style),
`checkin_reminder` (check-in reminder toggle),
`user_context_hidden` (Personal Context visibility toggle),
`theme_mode` (Appearance theme picker — Light / Dark / System;
admitted by Juno's enum ruling, November 28, 2026, after the
picker shipped in VC 100199 and `SettingsStore.setThemeMode`
gained live call sites). Wire values are taxonomy labels, not
`SettingsStore` storage keys: the `settings_show_nav_labels` /
`settings_nav_bar_style` / `settings_theme_mode` storage-key
strings are never sent.

**Excluded-ambiguous list** — candidates considered for
`setting_key` and deliberately NOT included, with the reason:

- `theme_mode` — previously excluded (picker disabled, no live
  call site at the build head); the exclusion's stated fact
  ceased to hold when theme mode shipped in VC 100199, and the
  value is admitted by Juno's enum ruling, November 28, 2026 —
  see the `setting_key` list above.
- `usage_analytics` — the optional analytics consent toggle itself; Juno §5:
  the toggle state is never sent as an event property.
- `google_calendar_connected`, `google_account_connected`,
  `apple_account_connected` — account-identity settings; wiring
  them would tie events to account linkage, across the §1.1
  boundary.
- `last_sync_time` — a timestamp the app stamps itself, not a
  user setting change.
- Deleted event counters, intake targets/presets, and report
  preferences — health-adjacent configuration (event counters and
  intake are health-object configuration); excluded under the
  §1.1 boundary's caution.

Also excluded from the event taxonomy at this head, for the
record: Sign in with Apple exists in the app, but the filed
`method` enum for `account_created` / `login_completed` is
`email` / `google` only, so Apple sign-ins fire no auth event;
`sync_completed`'s `partial` result is in the enum but the
sync-pull pipeline at this head has no partial state, so it is
never emitted; `subscription_started` fires only on a NEW
purchase that activates Premium — restores and already-processed
replays are excluded.

## 1.3 Denylist (enforced, non-exhaustive)

Any property key — or key substring — on this list is dropped by
the scrubber and fails review if proposed: `symptom`, `med`,
`drug`, `dose`, `note`, `text`, `title`, `name`, `score`, `value`,
`amount`, `query`, `search`, `url`, `path`, `file`, `email`,
`account`, `user_id`, `health`, `hr`, `hrv`, `sleep`, `weight`,
`spo2`, `bp`, `calendar`, `document`, `token`, `id` (any key
ending in `_id` — there are no permitted ID keys).

## 1.4 Enforcement

1. No provider SDK in shipping dependency graph, native plugin registration or manifest.
2. Wrapper-side schema validation in Analytics.capture.
3. Pure second-pass scrub validates names and values, drops all provider-specific, user-derived or unknown properties without adding provider metadata. First-party transport minimizes actual request to event name and optional screen/step only.
4. Independent hard environment holds, versioned optional consent, explicit one-use private staging enrollment, no account identifiers or retrospective reconstruction, no real collection until approved ingress, retention, disclosure and device wire checks. See ANALYTICS_ACTIVATION_GATE.md and ANALYTICS_FIRST_PARTY_CANARY.md.
