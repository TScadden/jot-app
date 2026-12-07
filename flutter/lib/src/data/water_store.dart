/// Water / Liquid Intake — the on-device store (SPEC water_store).
///
/// One owner-stamped JSON blob in FlutterSecureStorage, following the
/// sibling-store contract (HcCoverageStore / RunStore): warmed
/// pre-frame with the session account, owner-enforced at login /
/// register / restore via [clearIfOwnerMismatch], retained for the
/// SAME account across logout (entries are local-only — the server
/// holds only daily totals — so a wipe on logout would destroy
/// history the user cannot get back), dropped for a different
/// account.
///
/// Rules carried here (ACCEPTANCE):
/// - D9: totals are ALWAYS derived by summing entries per stored
///   Tabs day; there are no counters. Entries keep the Tabs day they
///   were written under. Goal snapshots: a goal set today applies
///   from today forward; history keeps the goal that was in effect.
/// - D6: IV fluids are stored but never summed toward the goal.
/// - D1: amounts stay editable; a user edit makes the amount stated.
/// - D12: the feature switch hides surfaces and stops reminders/sync;
///   it never deletes data.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_parse.dart';

/// Ship marker for the Water feature. It rides a runtime object on
/// the shipped path ([WaterFeatureDecision], the LabsGateDecision /
/// LabsBatchDecision pattern from PR #248): an instance getter +
/// toString() interpolation + a stored static — never a bare const
/// reference, which AOT const-folds away (the `labs_feature_v1`
/// zero-hit lesson).
const String waterIntakeMarker = 'water_intake_v1';

/// The outcome of one tracking-state read. Created and stored on
/// every [WaterStore.featureEnabled] read (Home's summary row, the
/// Water screen, sync and reminders), so [marker] is runtime code.
///
/// Founder amendment (Dec 6, 2026): there is no tracking toggle —
/// [goalSet] (a goal in effect today) IS the switch.
class WaterFeatureDecision {
  final bool goalSet;

  const WaterFeatureDecision({required this.goalSet});

  String get marker => waterIntakeMarker;

  bool get on => marker.isNotEmpty && goalSet;

  @override
  String toString() =>
      'WaterFeatureDecision($marker goalSet=$goalSet on=$on)';
}

/// Records the latest [WaterFeatureDecision] (LabsGate.lastDecision
/// pattern) so the marker path stays reachable from shipped code.
abstract final class WaterFeatureGate {
  static WaterFeatureDecision? lastDecision;
}

class WaterStore extends ChangeNotifier {
  static const String storageKey = 'water_store_v1';

  /// Daily reminder cap (D5).
  static const int reminderDailyCap = 4;

  static final WaterStore instance = WaterStore._internal();
  WaterStore._internal();

  /// A fresh, independent store for tests.
  @visibleForTesting
  factory WaterStore.testInstance({
    DateTime Function()? clock,
    String Function(DateTime)? dayKeyOf,
    WaterUnit defaultUnit = WaterUnit.ml,
  }) {
    final s = WaterStore._internal();
    if (clock != null) s._clock = clock;
    if (dayKeyOf != null) s._dayKeyOf = dayKeyOf;
    s._defaultUnit = defaultUnit;
    s._settings = WaterSettings(displayUnit: defaultUnit);
    return s;
  }

  Future<String?> Function(String key) _read = (key) =>
      const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write = (key, value) =>
      const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete = (key) =>
      const FlutterSecureStorage().delete(key: key);

  DateTime Function() _clock = DateTime.now;
  String Function(DateTime) _dayKeyOf = TabsDayBoundary.instance.key;
  WaterUnit? _defaultUnit;

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
  }

  @visibleForTesting
  void debugReset() {
    _resetMemory();
    notifyListeners();
  }

  // ── State ─────────────────────────────────────────────────────

  WaterSettings _settings = const WaterSettings();
  final Map<String, WaterEntry> _entries = {};

  /// Goal snapshots per Tabs day (D9). A key present with a null
  /// value is an explicit "no goal from this day".
  final Map<String, int?> _goals = {};

  /// Derived drinks the user deleted in the Water screen, keyed by
  /// log entry id → the fingerprint they were derived from. An
  /// unchanged log entry never resurrects them; an edited one
  /// re-derives (ACCEPTANCE "an edit of the log entry re-derives").
  final Map<String, String> _dismissed = {};

  /// Days whose totals changed since the last confirmed push →
  /// revision (so a push only clears the revision it sent).
  final Map<String, int> _dirty = {};
  int _rev = 0;

  /// Log entry ids whose mirror delete (water log mirror, Dec 5,
  /// 2026) was attempted and failed — the server DELETE did not
  /// land. Retried by the mirror service on attach / app open
  /// until it lands; a successful delete through any funnel
  /// removes the id.
  final Set<String> _mirrorPendingDeletes = {};

  /// Reminder fire instants (epoch ms) armed, for the daily cap.
  final List<int> _reminderFires = [];

  /// Tabs days whose goal was reached at any point that day (D5,
  /// Dex fix round M10). The latch is per-day and one-way: once a
  /// day's total reaches its goal, later edits (deleting or reducing
  /// a drink, raising the goal) do NOT un-stop that day's reminders.
  final Set<String> _goalHitDays = {};

  String? _ownerEmail;
  bool _warmed = false;

  bool get isWarmed => _warmed;
  String? get ownerEmail => _ownerEmail;

  void _resetMemory() {
    _settings = WaterSettings(displayUnit: _defaultUnit ?? WaterUnit.ml);
    _entries.clear();
    _goals.clear();
    _dismissed.clear();
    _dirty.clear();
    _mirrorPendingDeletes.clear();
    _reminderFires.clear();
    _goalHitDays.clear();
    _ownerEmail = null;
    _warmed = false;
  }

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  // ── Warm / owner binding (sibling-store contract) ─────────────

  Future<void>? _warmInFlight;

  Future<void> warmFromDisk({String? currentEmail}) {
    final inFlight = _warmInFlight;
    if (inFlight != null) return inFlight;
    late final Future<void> future;
    future = _warmImpl(currentEmail: currentEmail).whenComplete(() {
      if (identical(_warmInFlight, future)) _warmInFlight = null;
    });
    _warmInFlight = future;
    return future;
  }

  Future<void> _warmImpl({String? currentEmail}) async {
    final expected = _normalizeEmail(currentEmail);
    if (_warmed) {
      if (currentEmail != null) await clearIfOwnerMismatch(currentEmail);
      return;
    }
    _defaultUnit ??= defaultUnitForLocale();
    String? raw;
    try {
      raw = await _read(storageKey);
    } catch (_) {
      return; // stay unwarmed: persist stays gated (no clobber)
    }
    Map<String, dynamic>? map;
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) map = decoded;
      } catch (_) {
        map = null;
      }
    }
    if (map == null) {
      _settings = WaterSettings(displayUnit: _defaultUnit!);
      if (expected != null) _ownerEmail = expected;
      _warmed = true;
      notifyListeners();
      return;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    final entriesRaw = map['entries'];
    final hasData = entriesRaw is List && entriesRaw.isNotEmpty;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || hasData)) {
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      try {
        await _delete(storageKey);
      } catch (_) {}
      notifyListeners();
      return;
    }
    _applyBlob(map);
    _ownerEmail = expected ?? blobOwner;
    _warmed = true;
    notifyListeners();
  }

  void _applyBlob(Map<String, dynamic> map) {
    _settings = WaterSettings.fromJson(
      map['settings'],
      defaultUnit: _defaultUnit,
    );
    _entries.clear();
    final entries = map['entries'];
    if (entries is List) {
      for (final raw in entries) {
        final e = WaterEntry.fromJson(raw);
        if (e != null) _entries[e.id] = e;
      }
    }
    _goals.clear();
    final goals = map['goals'];
    if (goals is Map) {
      for (final g in goals.entries) {
        final v = g.value;
        if (v == null) {
          _goals['${g.key}'] = null;
        } else if (v is num && v > 0 && v <= kMaxGoalMl) {
          _goals['${g.key}'] = v.toInt();
        }
      }
    }
    _dismissed.clear();
    final dismissed = map['dismissed'];
    if (dismissed is Map) {
      for (final d in dismissed.entries) {
        if (d.value is String) _dismissed['${d.key}'] = d.value as String;
      }
    }
    _dirty.clear();
    final dirty = map['dirty'];
    if (dirty is List) {
      for (final d in dirty) {
        if (d is String) _dirty[d] = ++_rev;
      }
    }
    _reminderFires
      ..clear()
      ..addAll([
        for (final f
            in (map['reminderFires'] is List
                ? map['reminderFires'] as List
                : const []))
          if (f is num) f.toInt(),
      ]);
    _goalHitDays
      ..clear()
      ..addAll([
        for (final d
            in (map['goalHitDays'] is List
                ? map['goalHitDays'] as List
                : const []))
          if (d is String) d,
      ]);
    _mirrorPendingDeletes
      ..clear()
      ..addAll([
        for (final d
            in (map['mirrorPendingDeletes'] is List
                ? map['mirrorPendingDeletes'] as List
                : const []))
          if (d is String) d,
      ]);
  }

  Future<void> _ensureWarmed() async {
    if (!_warmed) await warmFromDisk();
  }

  /// Login/register/restore ownership enforcement.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    await _ensureWarmed();
    if (_ownerEmail == expected) return false;
    if (_ownerEmail == null && _entries.isEmpty && _goals.isEmpty) {
      _ownerEmail = expected;
      return false;
    }
    await clear();
    _ownerEmail = expected;
    return true;
  }

  /// Drops everything (memory first, synchronously) and the blob.
  Future<void> clear() async {
    _resetMemory();
    _warmed = true; // memory is authoritative-empty until next write
    notifyListeners();
    try {
      await _delete(storageKey);
    } catch (_) {}
  }

  Future<void> _persist() async {
    if (!_warmed) return;
    try {
      await _write(storageKey, jsonEncode(_toJson()));
    } catch (_) {
      // Memory stays; disk just won't have this change.
    }
  }

  Map<String, dynamic> _toJson() {
    final entries = _entries.values.toList()
      ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return {
      'v': 1,
      'ownerEmail': _ownerEmail,
      'settings': _settings.toJson(),
      'entries': [for (final e in entries) e.toJson()],
      'goals': _goals,
      'dismissed': _dismissed,
      'dirty': _dirty.keys.toList()..sort(),
      'reminderFires': _reminderFires,
      'goalHitDays': _goalHitDays.toList()..sort(),
      if (_mirrorPendingDeletes.isNotEmpty)
        'mirrorPendingDeletes': _mirrorPendingDeletes.toList()..sort(),
    };
  }

  /// Notify listeners, then persist the new state.
  Future<void> _commit() {
    notifyListeners();
    return _persist();
  }

  // ── Clock / days ───────────────────────────────────────────────

  DateTime now() => _clock();

  String dayKeyFor(DateTime t) => _dayKeyOf(t);

  String get todayKey => _dayKeyOf(_clock());

  // ── Settings ───────────────────────────────────────────────────

  WaterSettings get settings => _settings;
  WaterServings get servings => _settings.servings;
  WaterUnit get displayUnit => _settings.displayUnit;

  /// Whether water tracking is on, read through the
  /// marker-carrying runtime decision. Founder amendment
  /// (Dec 6, 2026): the goal is the switch — tracking is on
  /// exactly when a goal is in effect today ([todayGoal]).
  /// There is no separate toggle anywhere. Clearing the goal
  /// turns every tracking surface off and disarms reminders;
  /// logged data is never deleted by a clear.
  bool get featureEnabled {
    final decision = WaterFeatureDecision(goalSet: todayGoal != null);
    WaterFeatureGate.lastDecision = decision;
    return decision.on;
  }

  Future<void> setServings(WaterServings servings) async {
    await _ensureWarmed();
    _settings = _settings.copyWith(servings: servings);
    await _commit();
  }

  Future<void> setDisplayUnit(WaterUnit unit) async {
    await _ensureWarmed();
    _settings = _settings.copyWith(displayUnit: unit);
    await _commit();
  }

  Future<void> setReminder(WaterReminderSettings reminder) async {
    await _ensureWarmed();
    _settings = _settings.copyWith(reminder: reminder);
    await _commit();
  }

  // ── Goals (D7 / D9) ───────────────────────────────────────────

  /// The goal in effect on [dayKey]: the snapshot stored for that day,
  /// else the latest snapshot stored before it, else none.
  int? goalForDay(String dayKey) {
    if (_goals.containsKey(dayKey)) return _goals[dayKey];
    String? best;
    for (final k in _goals.keys) {
      if (k.compareTo(dayKey) < 0 && (best == null || k.compareTo(best) > 0)) {
        best = k;
      }
    }
    return best == null ? null : _goals[best];
  }

  int? get todayGoal => goalForDay(todayKey);

  /// Sets (or clears, with null) the goal from the current Tabs day
  /// forward. Past days keep the goal that was in effect (D9).
  Future<void> setGoal(int? goalMl) async {
    if (goalMl != null && (goalMl <= 0 || goalMl > kMaxGoalMl)) {
      throw ArgumentError.value(goalMl, 'goalMl');
    }
    await _ensureWarmed();
    final today = todayKey;
    // Explicit future snapshots (none are written today, but a clock
    // change could leave one) must not override the new goal.
    _goals.removeWhere((k, _) => k.compareTo(today) > 0);
    _goals[today] = goalMl;
    _markDirty(today);
    await _commit();
  }

  /// Stores the day's snapshot explicitly on first write (ACCEPTANCE
  /// data model: "stored explicitly per day on first read/write").
  void _materializeSnapshot(String dayKey) {
    if (_goals.containsKey(dayKey)) return;
    final g = goalForDay(dayKey);
    if (g != null) _goals[dayKey] = g;
  }

  // ── Entries ────────────────────────────────────────────────────

  List<WaterEntry> get allEntries =>
      _entries.values.toList()
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

  WaterEntry? entryById(String id) => _entries[id];

  /// Entries stored under [dayKey], oldest first.
  List<WaterEntry> entriesForDay(String dayKey) =>
      _entries.values.where((e) => e.tabsDay == dayKey).toList()
        ..sort((a, b) => a.timestampMs.compareTo(b.timestampMs));

  /// Sum of drinks that count toward the goal on [dayKey] (IV
  /// excluded) — always summed, never stored (D9).
  int totalForDay(String dayKey) => _entries.values
      .where((e) => e.tabsDay == dayKey && e.countsTowardGoal)
      .fold(0, (sum, e) => sum + e.amountMl);

  WaterDayTotal dayTotal(String dayKey) {
    var total = 0;
    var count = 0;
    var assumed = 0;
    var assumedMl = 0;
    for (final e in _entries.values) {
      if (e.tabsDay != dayKey || !e.countsTowardGoal) continue;
      total += e.amountMl;
      count++;
      if (e.isAssumed) {
        assumed++;
        assumedMl += e.amountMl;
      }
    }
    final result = WaterDayTotal(
      dayKey: dayKey,
      totalMl: total,
      goalMl: goalForDay(dayKey),
      entryCount: count,
      assumedCount: assumed,
      assumedMl: assumedMl,
    );
    // M10 latch: the first computation that sees the goal reached
    // latches the day for the rest of the day (D5). Memory first;
    // the persist rides along so a restart keeps the latch.
    if (result.goalHit && _goalHitDays.add(dayKey) && _warmed) {
      unawaited(_persist());
    }
    return result;
  }

  /// Whether [dayKey]'s goal was reached at any point that day
  /// (the D5 reminder latch, M10) — edits after the fact do not
  /// clear it.
  bool goalHitLatched(String dayKey) => _goalHitDays.contains(dayKey);

  WaterDayTotal get today => dayTotal(todayKey);

  /// The last [days] Tabs days ending today, oldest first.
  List<WaterDayTotal> history(int days) {
    final today = todayKey;
    final parts = today.split('-').map(int.parse).toList();
    final out = <WaterDayTotal>[];
    // Step back from TODAY'S Tabs-day key by calendar construction
    // (not Duration arithmetic), so a DST day never skips or repeats
    // a key and the legacy 04:00 rule's "today" anchors the range.
    for (var i = days - 1; i >= 0; i--) {
      final d = DateTime(parts[0], parts[1], parts[2] - i, 12);
      out.add(dayTotal(tabsDayFormat(d)));
    }
    return out;
  }

  /// True when today has any logged drink (goal or not) — part of the
  /// Daily Summary row's visibility rule (D7).
  bool get hasDrinkToday => _entries.values.any((e) => e.tabsDay == todayKey);

  Future<WaterEntry> addEntry({
    required int amountMl,
    required DrinkType drinkType,
    required AmountSource amountSource,
    required RouteSource route,
    DateTime? at,
    String? logEntryId,
    String? sourceFingerprint,
  }) async {
    if (amountMl <= 0 || amountMl > kMaxDrinkMl) {
      throw ArgumentError.value(amountMl, 'amountMl');
    }
    await _ensureWarmed();
    final ts = (at ?? _clock());
    final entry = WaterEntry(
      id: generateUuidV4(),
      timestampMs: ts.millisecondsSinceEpoch,
      tabsDay: _dayKeyOf(ts),
      amountMl: amountMl,
      amountSource: amountSource,
      drinkType: drinkType,
      sourceRoute: route,
      logEntryId: logEntryId,
      sourceFingerprint: sourceFingerprint,
      updatedAt: _clock().millisecondsSinceEpoch,
    );
    _entries[entry.id] = entry;
    _materializeSnapshot(entry.tabsDay);
    _markDirty(entry.tabsDay);
    await _commit();
    return entry;
  }

  /// Edits an entry's amount and/or type. A user-edited amount is a
  /// stated amount (D1). The Tabs day never changes (D9).
  Future<WaterEntry?> updateEntry(
    String id, {
    int? amountMl,
    DrinkType? drinkType,
  }) async {
    if (amountMl != null && (amountMl <= 0 || amountMl > kMaxDrinkMl)) {
      throw ArgumentError.value(amountMl, 'amountMl');
    }
    await _ensureWarmed();
    final existing = _entries[id];
    if (existing == null) return null;
    final amountChanged = amountMl != null && amountMl != existing.amountMl;
    final updated = existing.copyWith(
      amountMl: amountMl,
      drinkType: drinkType,
      amountSource: amountChanged ? AmountSource.stated : null,
      updatedAt: _clock().millisecondsSinceEpoch,
    );
    _entries[id] = updated;
    _markDirty(updated.tabsDay);
    await _commit();
    return updated;
  }

  /// Deletes an entry and returns it (for Undo via [restoreEntry]).
  /// A derived drink deleted here is remembered as dismissed for its
  /// log text, so an unchanged log entry never resurrects it.
  Future<WaterEntry?> deleteEntry(String id) async {
    await _ensureWarmed();
    final removed = _entries.remove(id);
    if (removed == null) return null;
    final log = removed.logEntryId;
    final fp = removed.sourceFingerprint;
    if (log != null && fp != null) _dismissed[log] = fp;
    _markDirty(removed.tabsDay);
    await _commit();
    return removed;
  }

  /// Puts a deleted entry back exactly (Undo).
  Future<void> restoreEntry(WaterEntry entry) async {
    await _ensureWarmed();
    // M13: if the entry's log entry re-derived a replacement while
    // this one was deleted, the restore REPLACES that replacement
    // (same logEntryId) — inserting alongside it would double-count
    // one log entry as two drinks.
    final log = entry.logEntryId;
    if (log != null) {
      final replacedDays = <String>{};
      _entries.removeWhere((id, e) {
        final match = id != entry.id && e.logEntryId == log;
        if (match) replacedDays.add(e.tabsDay);
        return match;
      });
      replacedDays.forEach(_markDirty);
    }
    _entries[entry.id] = entry;
    if (log != null && _dismissed[log] == entry.sourceFingerprint) {
      _dismissed.remove(log);
    }
    _markDirty(entry.tabsDay);
    await _commit();
  }

  // ── Log derivation support (SPEC water_derivation) ─────────────

  /// The fingerprint the current derived drink for [logEntryId] was
  /// built from, or null when none exists.
  String? derivedFingerprint(String logEntryId) {
    for (final e in _entries.values) {
      if (e.logEntryId == logEntryId) return e.sourceFingerprint;
    }
    return null;
  }

  String? dismissedFingerprint(String logEntryId) => _dismissed[logEntryId];

  /// Replaces whatever was derived from [logEntryId] with [result]
  /// (null = derive nothing). The log entry itself is never touched.
  ///
  /// [expectedOwner] (Dex fix round B2): when the caller captured
  /// the store's owner at the start of a multi-step pass, a write
  /// stamped with that owner is REFUSED if the store has since been
  /// rebound to a different account — a stale pass must never write
  /// one account's drinks into another account's store.
  Future<void> replaceDerived({
    required String logEntryId,
    required String fingerprint,
    required DateTime loggedAt,
    required WaterParseResult? result,
    String? expectedOwner,
  }) async {
    await _ensureWarmed();
    if (expectedOwner != null && expectedOwner != _ownerEmail) return;
    final removedDays = <String>{};
    String? existingDay;
    _entries.removeWhere((_, e) {
      final match = e.logEntryId == logEntryId;
      if (match) {
        removedDays.add(e.tabsDay);
        existingDay = e.tabsDay;
      }
      return match;
    });
    if (_dismissed[logEntryId] != fingerprint) _dismissed.remove(logEntryId);
    removedDays.forEach(_markDirty);
    if (result != null) {
      final entry = WaterEntry(
        id: generateUuidV4(),
        timestampMs: loggedAt.millisecondsSinceEpoch,
        // M15 (D9): a re-derive replaces the drink for the SAME log
        // entry, whose stored Tabs day is preserved — the day is
        // never recomputed from the current boundary/timezone.
        tabsDay: existingDay ?? _dayKeyOf(loggedAt),
        amountMl: result.amountMl,
        amountSource: result.amountSource,
        drinkType: result.drinkType,
        sourceRoute: RouteSource.logParse,
        logEntryId: logEntryId,
        sourceFingerprint: fingerprint,
        updatedAt: _clock().millisecondsSinceEpoch,
      );
      _entries[entry.id] = entry;
      _materializeSnapshot(entry.tabsDay);
      _markDirty(entry.tabsDay);
    }
    if (removedDays.isEmpty && result == null) return;
    await _commit();
  }

  /// The log entry was deleted: its derived drink goes with it (D11),
  /// and any dismissal is forgotten.
  Future<void> removeDerived(String logEntryId) async {
    await _ensureWarmed();
    final removedDays = <String>{};
    _entries.removeWhere((_, e) {
      final match = e.logEntryId == logEntryId;
      if (match) removedDays.add(e.tabsDay);
      return match;
    });
    final hadDismissal = _dismissed.remove(logEntryId) != null;
    if (removedDays.isEmpty && !hadDismissal) return;
    removedDays.forEach(_markDirty);
    await _commit();
  }

  // ── Log mirror support (water_log_mirror, Dec 5, 2026) ───────

  /// The entry mirrored into log entry [logEntryId], or null.
  WaterEntry? entryByMirrorLogId(String logEntryId) {
    for (final e in _entries.values) {
      if (e.mirrorLogEntryId == logEntryId) return e;
    }
    return null;
  }

  /// Records (or replaces) the mirror link + content fingerprint
  /// for entry [entryId]. Totals do not change, so no day is
  /// marked dirty. No-op for a missing entry or a derived drink
  /// (derived drinks are never mirrored).
  Future<void> setMirrorLink(
    String entryId, {
    required String logEntryId,
    required String fingerprint,
  }) async {
    await _ensureWarmed();
    final existing = _entries[entryId];
    if (existing == null || existing.logEntryId != null) return;
    if (existing.mirrorLogEntryId == logEntryId &&
        existing.mirrorFingerprint == fingerprint) {
      return;
    }
    _entries[entryId] = existing.withMirror(logEntryId, fingerprint);
    await _commit();
  }

  /// Log ids whose mirror delete still owes the server a DELETE.
  List<String> get pendingMirrorDeletes =>
      _mirrorPendingDeletes.toList()..sort();

  Future<void> addPendingMirrorDelete(String logEntryId) async {
    await _ensureWarmed();
    if (_mirrorPendingDeletes.add(logEntryId)) await _persist();
  }

  Future<void> removePendingMirrorDelete(String logEntryId) async {
    await _ensureWarmed();
    if (_mirrorPendingDeletes.remove(logEntryId)) await _persist();
  }

  // ── Sync support (SPEC water_sync) ─────────────────────────────

  void _markDirty(String dayKey) => _dirty[dayKey] = ++_rev;

  bool get hasDirtyDays => _dirty.isNotEmpty;

  /// The dirty days with the revision each was captured at.
  Map<String, int> dirtySnapshot() => Map.of(_dirty);

  /// Clears days whose revision still matches what was pushed (a day
  /// changed mid-push stays dirty).
  Future<void> markSynced(Map<String, int> pushed) async {
    var changed = false;
    for (final e in pushed.entries) {
      if (_dirty[e.key] == e.value) {
        _dirty.remove(e.key);
        changed = true;
      }
    }
    if (changed) await _persist();
  }

  // ── Reminder cap support (SPEC water_reminders) ────────────────

  /// The latest drink time today (IV fluids are not a drink), or null.
  DateTime? lastDrinkToday() {
    int? best;
    final today = todayKey;
    for (final e in _entries.values) {
      if (e.tabsDay != today || !e.countsTowardGoal) continue;
      if (best == null || e.timestampMs > best) best = e.timestampMs;
    }
    return best == null ? null : DateTime.fromMillisecondsSinceEpoch(best);
  }

  /// Whether a reminder firing at [fireAt] stays inside the daily cap.
  /// Armed instants still in the future at [now] were replaced by
  /// this re-arm (they never fired), so they are dropped first.
  bool reminderAllowed(DateTime fireAt, DateTime now) {
    _reminderFires.removeWhere((ms) => ms > now.millisecondsSinceEpoch);
    final day = _dayKeyOf(fireAt);
    final fired = _reminderFires
        .where(
          (ms) => _dayKeyOf(DateTime.fromMillisecondsSinceEpoch(ms)) == day,
        )
        .length;
    return fired < reminderDailyCap;
  }

  Future<void> recordReminderArmed(DateTime fireAt) async {
    _reminderFires.add(fireAt.millisecondsSinceEpoch);
    // Keep only the last two days of instants.
    final floor = _clock()
        .subtract(const Duration(days: 2))
        .millisecondsSinceEpoch;
    _reminderFires.removeWhere((ms) => ms < floor);
    await _persist();
  }

  /// Whether a reminder armed by this store is still pending at [now].
  bool hasArmedReminderAfter(DateTime now) =>
      _reminderFires.any((ms) => ms > now.millisecondsSinceEpoch);

  /// Forgets armed instants after [now] (a cancel).
  Future<void> forgetFutureReminders(DateTime now) async {
    final before = _reminderFires.length;
    _reminderFires.removeWhere((ms) => ms > now.millisecondsSinceEpoch);
    if (_reminderFires.length != before) await _persist();
  }
}
