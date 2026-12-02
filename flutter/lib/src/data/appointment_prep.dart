import 'dart:convert';

import 'progress_report.dart';
import 'report_generation_journal.dart';
import 'settings_store.dart';
import 'tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

/// Appointment Prep Automation (Package B, Dec 2026) — the armed
/// appointment-prep list that supersedes the legacy single-date
/// appointment reminder.
///
/// Picking an appointment date in the Progress Reports prep
/// sheet ARMS automatic report generation for that day: an entry
/// is persisted immediately (no confirm step), the appointment is
/// linked into Events (see [AppointmentEventLinker]), and when
/// the entry comes due — from the day before at 09:00 local
/// through the end of the appointment day — the automation
/// (appointment_prep_background.dart, mirroring the Weekly
/// precedent) generates the unified report from the entry's
/// snapshotted [ReportRequestIdentity] and posts the ready
/// notification. All mechanism rules are pinned in
/// ~/workspace/build-appointment-prep/ACCEPTANCE.md.
///
/// Marker for the ship gate (greps libapp.so per ABI):
/// appointmentPrepAutoV1
const String appointmentPrepAutoMarker = 'appointmentPrepAutoV1';

/// The canonical Event Counter name for an armed appointment
/// (Juno-ruled final copy, Dec 1, 2026).
const String appointmentEventName = 'Appointment';

/// The legacy single-appointment reminder's notification id
/// (cancelled by the migration; the id itself stays retired).
const int legacyAppointmentReminderId = 770002;

// ── Entry model ────────────────────────────────────────────────

/// One armed appointment day. JSON fields are PINNED by the
/// package contract: `id`, `dateIso`, `identity`,
/// `eventCounterId`, `state`, `generatedAtMs`, `createdAtMs`.
class AppointmentPrepEntry {
  /// Epoch-ms mint, collision-incremented like Event Counter ids.
  final String id;

  /// The appointment day, `yyyy-MM-dd` local.
  final String dateIso;

  /// The report identity snapshotted from the page state at
  /// pick time; generation runs from THIS, never from whatever
  /// the page happens to show when the entry comes due.
  final ReportRequestIdentity identity;

  /// The linked Event Counter's id, or null when the link has
  /// not landed (or the counter was deleted in Settings — a
  /// dangling id is harmless and is never resurrected by prep).
  final String? eventCounterId;

  /// 'armed' | 'generated' | 'reminded'. 'generated' and
  /// 'reminded' are terminal: no further generation attempts and
  /// no further posts for the entry, ever.
  final String state;

  /// When the automatic generation completed (epoch ms).
  final int? generatedAtMs;

  /// When the entry was armed (epoch ms).
  final int createdAtMs;

  const AppointmentPrepEntry({
    required this.id,
    required this.dateIso,
    required this.identity,
    required this.eventCounterId,
    required this.state,
    required this.generatedAtMs,
    required this.createdAtMs,
  });

  static const String stateArmed = 'armed';
  static const String stateGenerated = 'generated';
  static const String stateReminded = 'reminded';

  bool get isArmed => state == stateArmed;

  /// The entry's local calendar day (midnight, calendar
  /// construction), or null when [dateIso] does not parse.
  DateTime? get day => parseAppointmentDay(dateIso);

  AppointmentPrepEntry copyWith({
    ReportRequestIdentity? identity,
    String? eventCounterId,
    bool clearEventCounterId = false,
    String? state,
    int? generatedAtMs,
    bool clearGeneratedAtMs = false,
  }) =>
      AppointmentPrepEntry(
        id: id,
        dateIso: dateIso,
        identity: identity ?? this.identity,
        eventCounterId: clearEventCounterId
            ? null
            : (eventCounterId ?? this.eventCounterId),
        state: state ?? this.state,
        generatedAtMs:
            clearGeneratedAtMs ? null : (generatedAtMs ?? this.generatedAtMs),
        createdAtMs: createdAtMs,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'dateIso': dateIso,
        'identity': identity.toJson(),
        'eventCounterId': eventCounterId,
        'state': state,
        'generatedAtMs': generatedAtMs,
        'createdAtMs': createdAtMs,
      };

  /// Tolerant parse: a malformed row returns null (the loader
  /// drops it) rather than throwing — a corrupt list must never
  /// wedge the prep surface.
  static AppointmentPrepEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    try {
      final id = raw['id'];
      final dateIso = raw['dateIso'];
      final identity = ReportRequestIdentity.fromJson(raw['identity']);
      if (id is! String || id.isEmpty) return null;
      if (dateIso is! String || parseAppointmentDay(dateIso) == null) {
        return null;
      }
      if (identity == null) return null;
      final state = raw['state'];
      return AppointmentPrepEntry(
        id: id,
        dateIso: dateIso,
        identity: identity,
        eventCounterId:
            raw['eventCounterId'] is String ? raw['eventCounterId'] as String : null,
        state: state is String &&
                (state == stateArmed ||
                    state == stateGenerated ||
                    state == stateReminded)
            ? state
            : stateArmed,
        generatedAtMs:
            raw['generatedAtMs'] is num ? (raw['generatedAtMs'] as num).toInt() : null,
        createdAtMs:
            raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AppointmentPrepEntry &&
      other.id == id &&
      other.dateIso == dateIso &&
      other.eventCounterId == eventCounterId &&
      other.state == state &&
      other.generatedAtMs == generatedAtMs &&
      other.createdAtMs == createdAtMs &&
      other.identity.kind == identity.kind &&
      other.identity.focusKey == identity.focusKey &&
      other.identity.last30Days == identity.last30Days &&
      other.identity.forceRaw == identity.forceRaw &&
      other.identity.rangeStart == identity.rangeStart &&
      other.identity.rangeEnd == identity.rangeEnd &&
      other.identity.rangeAllTime == identity.rangeAllTime &&
      _listEquals(other.identity.categoryIds, identity.categoryIds);

  @override
  int get hashCode => Object.hash(id, dateIso, eventCounterId, state,
      generatedAtMs, createdAtMs, identity.focusKey, identity.kind);
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// ── Day math (calendar construction — DST-safe) ────────────────
//
// Every day boundary below is built with the DateTime(y, m, d)
// constructor, NEVER by adding 24-hour durations: across a DST
// transition a local day is 23 or 25 hours, and duration math
// lands an hour off the true local boundary (the background-sync
// C-V1 lesson). Proven under TZ=America/Denver in
// test/appointment_prep_model_test.dart.

/// `yyyy-MM-dd` for [d]'s local calendar day.
String appointmentIsoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Parses a `yyyy-MM-dd` day into LOCAL MIDNIGHT by calendar
/// construction. Null when the string is not a valid day.
DateTime? parseAppointmentDay(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(iso.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final day = DateTime(y, mo, d);
  // DateTime normalizes overflows (e.g. Feb 31 → Mar 3); a
  // normalized result is not the day that was written.
  if (day.year != y || day.month != mo || day.day != d) return null;
  return day;
}

/// Whole days since the Unix epoch for [day]'s local calendar
/// day, computed on the UTC-normalized date so the value is
/// timezone- and DST-independent.
int appointmentEpochDay(DateTime day) =>
    DateTime.utc(day.year, day.month, day.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;

/// The instant the entry for [day] becomes due: the day before
/// at 09:00 local (calendar construction).
DateTime appointmentDueStart(DateTime day) =>
    DateTime(day.year, day.month, day.day - 1, 9);

/// The end of the due window: the appointment day's end — the
/// next local midnight (calendar construction), exclusive.
DateTime appointmentDueEnd(DateTime day) =>
    DateTime(day.year, day.month, day.day + 1);

/// The due rule (contract rule 4): an ARMED entry is due from
/// the day before 09:00 local through the appointment day's
/// end. Terminal entries ('generated' / 'reminded') are never
/// due again.
bool appointmentEntryIsDue(AppointmentPrepEntry entry, DateTime now) {
  if (!entry.isArmed) return false;
  final day = entry.day;
  if (day == null) return false;
  return !now.isBefore(appointmentDueStart(day)) &&
      now.isBefore(appointmentDueEnd(day));
}

/// This package's notification id block: 840000–849999
/// (grep-verified disjoint over lib/ + android/ + test/ before
/// first use — see the package stage log; known taken blocks:
/// 700000–799998 event counters, 800000–839999 sync-time
/// projections in 10k blocks, 900000 habit-time, singles
/// 7301/7303/7304/7305/770001/770002/1003/1004).
/// Per-entry id = 840000 + (epochDay % 10000) — date-derived, so
/// re-arming the same day reuses the id and cancel/replace is
/// idempotent.
int appointmentNotificationId(DateTime day) =>
    840000 + (appointmentEpochDay(day) % 10000);

// ── Fuzzy name match (PINNED rule, contract rule 5) ────────────

/// Normalization: lowercase, trim, collapse internal whitespace
/// to single spaces, strip punctuation (anything that is not a
/// letter, digit, or space).
String normalizeAppointmentName(String name) {
  final lowered = name.toLowerCase().trim();
  final stripped = lowered.replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
  return stripped.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Classic Levenshtein edit distance.
int levenshteinDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var best = prev[j] + 1; // delete
      final insert = cur[j - 1] + 1;
      if (insert < best) best = insert;
      final subst = prev[j - 1] + cost;
      if (subst < best) best = subst;
      cur[j] = best;
    }
    prev = cur;
  }
  return prev[b.length];
}

/// The pinned fuzzy rule: two names match iff their normalized
/// forms are equal, OR one contains the other, OR their
/// Levenshtein distance is ≤ 2 when BOTH normalized lengths
/// are ≥ 6.
bool appointmentNamesMatch(String a, String b) {
  final na = normalizeAppointmentName(a);
  final nb = normalizeAppointmentName(b);
  if (na.isEmpty || nb.isEmpty) return false;
  if (na == nb) return true;
  if (na.contains(nb) || nb.contains(na)) return true;
  if (na.length >= 6 && nb.length >= 6) {
    return levenshteinDistance(na, nb) <= 2;
  }
  return false;
}

/// Epoch-ms id mint with collision increment — the Event
/// Counter id discipline: start at [nowMs], increment while the
/// candidate is already taken.
String mintEpochMsId(Set<String> taken, int nowMs) {
  var candidate = nowMs;
  while (taken.contains('$candidate')) {
    candidate++;
  }
  return '$candidate';
}

// ── List load / save + migration + prune ───────────────────────

/// Injected side effects for a list load: the Events link (on
/// migration) and notification cancellation (legacy id on
/// migration, per-entry ids on prune). Both default to no-ops so
/// pure readers stay pure; production wiring (the page and the
/// background runner) passes the real effects.
typedef AppointmentLinkFn = Future<String?> Function(
    AppointmentPrepEntry entry);
typedef AppointmentCancelFn = Future<void> Function(int notificationId);

/// The armed-list store: owns the `reportAppointmentsV1` JSON in
/// [SettingsStore], the legacy single-date migration, and the
/// day-pass prune. Every load migrates (once) and prunes.
class AppointmentPrepStore {
  AppointmentPrepStore(this._settings);

  final SettingsStore _settings;

  static String encodeEntries(List<AppointmentPrepEntry> entries) =>
      jsonEncode([for (final e in entries) e.toJson()]);

  static List<AppointmentPrepEntry> decodeEntries(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final row in decoded) ?AppointmentPrepEntry.fromJson(row),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Loads the armed list as of [now]:
  ///
  /// 1. MIGRATION (first read only — the v1 key absent): a
  ///    legacy single date that is today or later becomes ONE
  ///    entry (identity = the legacy type as focus, empty
  ///    categoryIds so generation resolves the focus preset),
  ///    the Events link runs for it, BOTH legacy keys are
  ///    cleared, and legacy notification 770002 is cancelled. A
  ///    past legacy date is cleared only. Idempotent: once the
  ///    v1 key exists, the legacy keys are never consulted
  ///    again.
  /// 2. PRUNE (every load): entries whose day is before today
  ///    are dropped and their per-entry notification ids
  ///    cancelled. Events are NEVER touched by pruning.
  ///
  /// The pruned/migrated list is persisted when it changed.
  Future<List<AppointmentPrepEntry>> load({
    required DateTime now,
    AppointmentLinkFn? linkEvent,
    AppointmentCancelFn? cancelNotification,
  }) async {
    final today = DateTime(now.year, now.month, now.day);
    var entries = <AppointmentPrepEntry>[];
    var dirty = false;

    final raw = await _settings.getReportAppointmentsV1();
    if (raw != null) {
      entries = decodeEntries(raw).toList();
    } else {
      // Migration path.
      final legacyIso = await _settings.getReportAppointmentDate();
      if (legacyIso != null) {
        final legacyDay = parseAppointmentDay(legacyIso);
        if (legacyDay != null && !legacyDay.isBefore(today)) {
          final legacyType = await _settings.getReportAppointmentType();
          var entry = AppointmentPrepEntry(
            id: mintEpochMsId(const {}, now.millisecondsSinceEpoch),
            dateIso: appointmentIsoDay(legacyDay),
            identity: ReportRequestIdentity(
              kind: 'standard',
              focusKey: ReportFocus.fromKey(legacyType).key,
              last30Days: false,
              categoryIds: const [],
            ),
            eventCounterId: null,
            state: AppointmentPrepEntry.stateArmed,
            generatedAtMs: null,
            createdAtMs: now.millisecondsSinceEpoch,
          );
          if (linkEvent != null) {
            try {
              final linkedId = await linkEvent(entry);
              if (linkedId != null) {
                entry = entry.copyWith(eventCounterId: linkedId);
              }
            } catch (_) {
              // A failed link never blocks the migration: the
              // entry arms unlinked and a later re-pick re-runs
              // the link.
            }
          }
          entries = [entry];
        }
        await _settings.clearReportAppointmentLegacy();
        if (cancelNotification != null) {
          try {
            await cancelNotification(legacyAppointmentReminderId);
          } catch (_) {}
        }
        dirty = true;
      }
    }

    // Day-pass prune (every load).
    final kept = <AppointmentPrepEntry>[];
    for (final e in entries) {
      final day = e.day;
      if (day != null && day.isBefore(today)) {
        dirty = true;
        if (cancelNotification != null) {
          try {
            await cancelNotification(appointmentNotificationId(day));
          } catch (_) {}
        }
      } else {
        kept.add(e);
      }
    }
    entries = kept;

    if (dirty) {
      await save(entries);
    }
    return entries;
  }

  Future<void> save(List<AppointmentPrepEntry> entries) =>
      _settings.setReportAppointmentsV1(encodeEntries(entries));

  /// Arms [day] (contract rule 3): an already-armed day UPDATES
  /// its entry's identity snapshot in place (state re-arms, any
  /// stale generation stamp clears) and re-runs the link; a new
  /// day appends one entry. Never two entries for the same day.
  /// The Events link runs on every arm; a link failure leaves
  /// the entry armed with its previous link state.
  Future<List<AppointmentPrepEntry>> arm({
    required DateTime day,
    required ReportRequestIdentity identity,
    required DateTime now,
    AppointmentLinkFn? linkEvent,
    AppointmentCancelFn? cancelNotification,
  }) async {
    final entries = await load(
      now: now,
      linkEvent: linkEvent,
      cancelNotification: cancelNotification,
    );
    final iso = appointmentIsoDay(day);
    final idx = entries.indexWhere((e) => e.dateIso == iso);
    AppointmentPrepEntry entry;
    if (idx >= 0) {
      // Coordinator ruling (Dec 1, 2026; Vera condition C2): resetting a
      // terminal ('generated'/'reminded') entry back to 'armed' here is
      // INTENDED under contract rule 3/B8 — an explicit re-pick is the
      // user asking for a fresh prep with the current page snapshot.
      // The date-derived notification id replaces rather than stacks,
      // and re-arm after 'reminded' is the recovery path if the user
      // subscribes mid-window.
      entry = entries[idx].copyWith(
        identity: identity,
        state: AppointmentPrepEntry.stateArmed,
        clearGeneratedAtMs: true,
      );
      entries[idx] = entry;
    } else {
      entry = AppointmentPrepEntry(
        id: mintEpochMsId(
            entries.map((e) => e.id).toSet(), now.millisecondsSinceEpoch),
        dateIso: iso,
        identity: identity,
        eventCounterId: null,
        state: AppointmentPrepEntry.stateArmed,
        generatedAtMs: null,
        createdAtMs: now.millisecondsSinceEpoch,
      );
      entries.add(entry);
    }
    if (linkEvent != null) {
      try {
        final linkedId = await linkEvent(entry);
        if (linkedId != null && linkedId != entry.eventCounterId) {
          entry = entry.copyWith(eventCounterId: linkedId);
          final i = entries.indexWhere((e) => e.id == entry.id);
          if (i >= 0) entries[i] = entry;
        }
      } catch (_) {
        // Armed is the durable fact; the link is best-effort.
      }
    }
    entries.sort((a, b) => a.dateIso.compareTo(b.dateIso));
    await save(entries);
    return entries;
  }

  /// Prep-side delete: removes the entry and cancels its
  /// per-entry notification. NEVER touches Events (contract
  /// rule 5) — the linked counter survives byte-for-byte.
  Future<List<AppointmentPrepEntry>> remove(
    String entryId, {
    required DateTime now,
    AppointmentCancelFn? cancelNotification,
  }) async {
    final entries = await load(now: now, cancelNotification: cancelNotification);
    final idx = entries.indexWhere((e) => e.id == entryId);
    if (idx < 0) return entries;
    final removed = entries.removeAt(idx);
    final day = removed.day;
    if (day != null && cancelNotification != null) {
      try {
        await cancelNotification(appointmentNotificationId(day));
      } catch (_) {}
    }
    await save(entries);
    return entries;
  }
}

// ── Events link (contract rule 5) ──────────────────────────────

/// The Events link: on arm (and on migration), fresh-pull the
/// profile; among ACTIVE counters ([EventCounterItem.isActive] —
/// never isArchived alone) whose targetDate falls on the
/// entry's local day, find a name match against the canonical
/// name under the pinned fuzzy rule. Match ⇒ link (create
/// nothing). No match ⇒ create the canonical counter
/// (autoUp: true, local-midnight target) and link it.
///
/// The save follows the SAME fresh-transform profile push
/// discipline Settings' `_saveCounters` uses — invalidate the
/// pull cache, fresh pull, apply the locally persisted delete
/// tombstones, transform the FRESH counter list, push
/// `eventCounters` via postSyncProfile, invalidate again. This
/// class IS that discipline extracted for the prep surface (the
/// Settings screen keeps its UI-bound wrapper); there is no
/// second counter-save path.
class AppointmentEventLinker {
  AppointmentEventLinker({
    required this._backend,
    required this._settings,
  });

  final TabsBackend _backend;
  final SettingsStore _settings;

  /// Returns the linked counter's id (matched or created), or
  /// null when the link could not land (offline / push failed) —
  /// the caller keeps the entry armed regardless.
  Future<String?> link(AppointmentPrepEntry entry) async {
    try {
      final day = entry.day;
      if (day == null) return null;
      _backend.invalidateSyncPull();
      final body = await _backend.fetchSyncPull();
      if (body == null) return null;
      var data = SettingsProfileData.fromPull(body);
      data = await _applyTombstones(data);
      final counters =
          data.eventCounters.map(EventCounterItem.fromMap).toList();

      for (final c in counters) {
        if (!c.isActive) continue;
        final target = DateTime.fromMillisecondsSinceEpoch(c.targetDate);
        if (target.year != day.year ||
            target.month != day.month ||
            target.day != day.day) {
          continue;
        }
        if (appointmentNamesMatch(c.name, appointmentEventName)) {
          return c.id;
        }
      }

      final id = mintEpochMsId(
        counters.map((c) => c.id).toSet(),
        DateTime.now().millisecondsSinceEpoch,
      );
      final created = EventCounterItem(
        id: id,
        name: appointmentEventName,
        targetDate: day.millisecondsSinceEpoch,
        autoUp: true,
      );
      final raw =
          jsonEncode([...counters, created].map((c) => c.toMap()).toList());
      final ok = await _backend.postSyncProfile({'eventCounters': raw});
      if (!ok) return null;
      _backend.invalidateSyncPull();
      return id;
    } catch (_) {
      return null;
    }
  }

  /// The Settings screen's tombstone discipline (its
  /// `_applyCounterTombstones`): locally deleted counters are
  /// filtered out of the fresh pull before the transform, so a
  /// prep push can never resurrect a counter the user deleted.
  Future<SettingsProfileData> _applyTombstones(
      SettingsProfileData data) async {
    try {
      final owner = await _backend.readEmail();
      final tombstones =
          await _settings.getDeletedCounterIds(ownerEmail: owner);
      if (tombstones.isEmpty) return data;
      final rawCounters = data.eventCounters;
      final serverIds = rawCounters.map((m) => '${m['id'] ?? ''}').toSet();
      final stillNeeded = pruneCounterTombstones(tombstones, serverIds);
      if (stillNeeded.length != tombstones.length) {
        await _settings.setDeletedCounterIds(stillNeeded, ownerEmail: owner);
      }
      if (stillNeeded.isEmpty) return data;
      final filtered = rawCounters
          .where((m) => !stillNeeded.contains('${m['id'] ?? ''}'))
          .toList();
      if (filtered.length == rawCounters.length) return data;
      return data.copyWith(eventCountersRaw: jsonEncode(filtered));
    } catch (_) {
      return data;
    }
  }
}
