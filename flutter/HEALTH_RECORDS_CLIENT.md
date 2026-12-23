# Flutter Health Records draft (not wired to live API)

This isolated draft adds an optional More tools route only when a session-bound
repository is explicitly supplied. The signed-in shell discovers availability from verified REST capability. Existing Tools order, navigation and release remain unchanged until server deploy. Do not merge or ship until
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

## REST integration update

Bound against server draft PR #182 contract blob d14c4cf. The signed-in
Tools screen probes the actual verified owner grant route; unsupported,
signed-out, unverified, or failed first discovery does not expose the tile.
No endpoint fallback. Every REST call uses the established
TabsBackend auth generation, with owner checks before and after requests.
Account tombstone invalidates the in-memory repository and editor. No raw
records are persisted on disk. The old snapshot is display-only after a failure.

Pagination uses 200-row pages, verifies each page count and rejects duplicate
IDs rather than presenting a silently partial list. The API's offset ordering
is not a transactionally consistent snapshot when records change concurrently.
Create retry keeps the same immutable draft and UUID while the editor remains
open, including an unknown success response; no automatic new ID/queue. No
durable offline write queue is implemented. Full-replacement PATCH and DELETE
require the revision from the last live read. On conflict, reload.
Provider/facility identity is optional, via the server-supported normalized
private labels; no raw labels are retained in the list or used in aggregates.
Because the original owner response withholds identity keys and PATCH replaces
all fields, existing identity-bearing records are locked against edit until a
server-preserve contract exists. Explicit delete remains available.

Time requires a paired actual start/end plus IANA zone; missing stays null.
DST gaps and ambiguous wall times are rejected instead of picking one.
Duration-only (1–44640 minutes) and date-only entries are supported, explicit
manual or backfill source, never inferred. Separate AI (MCP) opt-in confirms
annual healthcare AND lab counts (not names/values/notes) and uses live server
grant state; unknown never paints OFF, no optimistic revoke success.
The existing app's Wrapped viewer only fetches generated deck payloads at
/api/wrapped/:year. Server #182 alters the MCP preview totals reader, not
generation, so there are no generated cards to defensibly consume here.

## V2 follow-up

The server draft now supports independent PATCH preserve flags. Client requires
an explicit `identity_preservation_supported: true` capability on the live
grant route and revalidates immediately before identity-bearing PATCH. Absent
or false capability leaves edit locked on those rows. The adapter sends
preserve flags only for present identities and omits corresponding fields
entirely. It rejects unexpected cleared identity flags/labels in mutation
responses. No key reconstruction; existing labels are read-only in the
private editor, never in deck/share views.

Generated deck contract now includes four conditional middle cards, field IDs
g15–g18. The app maps g15 to its existing lab glyph and g16–g18 to matching
calendar, scan, clock icons using the same topic art and typography. The
payload parser reads optional counts-only clinicalCoverage and suppresses new
cards unless the matching section is confirmed and headline/required coverage
is positive. It never calculates stats, changes the server-supplied hero/body
or creates cards from preview totals. The server-generated deck is the only
card source. V1 omitted sections remain unchanged.
