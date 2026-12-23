# Flutter Health Records draft (not wired to live API)

This isolated draft adds an optional More tools route only when a session-bound
repository is explicitly supplied. Production shell supplies none; existing
Tools order, navigation and release are unchanged. Do not merge or ship until
server contract, permission checks, adapter and integration tests are complete.

## Audit
- `lib/src/data/appointment_prep.dart`: armed/generated/reminded indicate
  automated report preparation and notification, not attendance.
- `lib/src/features/settings/settings_screen.dart` Event Counters and Past
  Counters are scheduled dates/counter history, not verified care events.
- `lib/src/features/tools/reminders_screen.dart`: reminder profile blob and
  alarms only, not evidence of completion.
- `lib/src/features/tools/tools_screen.dart`: searchable, reorderable More
  tools entry with full-screen SlidePageRoute. No additional bottom dock.
- `lib/src/data/patterns_cache_session.dart`: existing account generation
  and cross-engine safe persistence authority; `labs_offline_cache.dart`
  documents encrypted, owner-bound, display-only fallback.

## Draft contract, required integration work
The repository interface is intentionally not a wire contract. Model represents
a user-confirmed completed encounter with type, local calendar date, optional
controlled category, time as minutes-of-day (missing distinct from midnight),
optional verified IANA time zone and actual duration (missing distinct from 0).
No diagnoses, provider, facility, text notes, results, attachments, appointment
linkage or automatic import are collected by the draft.

Future authenticated adapter: bind owner + generation at creation, fence
network authorization, reads, mutations and late replies; invalidate view and
open editor on account exit. Use the session authority directly, not a
user-supplied owner. Read success with zero rows means confirmed empty; a
failed read without valid own-generation cache means unavailable. Only an
authenticated live snapshot can permit edits. Retain no snapshot on account
exit; encrypt and register any future disk snapshot for generation cleanup.
Saved snapshots and missing fields never become observed zeros or outcomes.
Mutation errors mean unconfirmed (not necessarily not saved), disable repeated
submissions and refresh first. Wire stable record identity, idempotent creation,
revision/conflict handling and explicit deletion to Muse's contract. Require
server and client validation; only server-validated IANA identifiers may reach
timing analytics. No raw health records are in logs, tests or CI fixtures.

Before adding adapter to production shell: verify stale token, account switch
at each await, revoked grant, offline list and no cached write, conflict and
duplicate retry, date-only/DST cases; test actual Tools entry, create/edit/delete
and cold restart against synthetic staging. Never infer attendance from
appointment dates, reminders, generated reports, notes or logs. No new
permissions, external contacts, release, or server endpoint in this draft.
