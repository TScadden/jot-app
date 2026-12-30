import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Offline Daily Summary + History (founder ask, Dec 19, 2026):
/// "when you are offline, you have no Wi-Fi, you can still complete
/// daily summaries and see the history of your logs", and a
/// completion made offline keeps the streak when it happened before
/// the reset.
///
/// Three small account-bound stores, each one JSON blob in
/// flutter_secure_storage with injectable storage for tests (the
/// HomeDataCache pattern):
///
/// - [OfflineSyncSnapshot]: the last pull the server actually
///   answered (log entries, categories, the profile's plan fields)
///   and the last habits list. Read ONLY when the live read fails,
///   so History and the Daily Summary have real data to show with
///   no connection. It never stands in for a successful pull
///   anywhere the distinction matters (the streak record keeps its
///   own pull-succeeded rule).
/// - [HabitLogOutbox]: habit check-ins made with no connection,
///   each with the moment it was tapped. They overlay the habits
///   list until they reach `POST /api/habits/log`, still dated the
///   day they were made, and their History rows carry the original
///   time.
/// - [SummaryCompletionJournal]: every Daily Summary completion
///   with the moment it happened. On the next app-open settlement
///   any day the streak record does not yet show as completed is
///   counted through StreakStore.recordLateCompletions, which gives
///   back a freeze spent covering it.

String? _normalizeOwner(String? email) {
  final e = email?.trim().toLowerCase();
  return (e == null || e.isEmpty) ? null : e;
}

/// Decode a complete server-owned userLists blob. Unlike loose display
/// parsers, malformed JSON returns null and cannot be used as an empty
/// starting point for a full-blob write. A null/blank database value is empty.
List<dynamic>? decodeConfirmedUserLists(dynamic value) {
  if (value == null || (value is String && value.trim().isEmpty)) return [];
  var decoded = value;
  for (var i = 0; i < 3 && decoded is String; i++) {
    try { decoded = jsonDecode(decoded); } catch (_) { return null; }
  }
  if (decoded is List) return List<dynamic>.of(decoded);
  if (decoded is Map) return [decoded];
  return null;
}

/// A display-only, notes-only projection. Never contains ordinary lists or
/// any extra row metadata, and never becomes a profile write source.
List<dynamic> _notesOnly(List<dynamic> rows) => [
  for (final row in rows)
    if (row is Map && row['name'] == '__user_notes__' && row['items'] is List)
      {'name': '__user_notes__', 'items': [
        for (final item in row['items'] as List)
          if (item is String) item,
      ]},
];

/// Shared storage + owner binding for the three stores.
abstract class _OwnedBlobStore {
  String get storageKey;

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) => const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
    debugReset();
    _enabled = true;
  }

  /// Off until [warmFromDisk] runs (main.dart, before the first
  /// frame) or a test injects storage: an unwarmed store serves and
  /// saves nothing and never touches a platform channel, so the
  /// paths that consult it (Home, the Daily Summary, History) behave
  /// exactly as before wherever the app was not started through
  /// main().
  bool _enabled = false;

  /// Whether the store is on (see [_enabled]).
  bool get isEnabled => _enabled;

  /// Pre-frame warm: turns the store on and loads the blob for
  /// [currentEmail] (a blob owned by another account is wiped).
  /// Never throws.
  Future<void> warmFromDisk({String? currentEmail}) async {
    _enabled = true;
    try {
      await _ensureFor(currentEmail);
    } catch (_) {}
  }

  bool _loaded = false;
  String? _owner;
  String? _lastWritten;

  // Cold consumers (Home, Summary and Tools) share the same secure-storage
  // disk read per owner. A binding lease is invalidated synchronously by
  // clear, reset or a request for another owner, before any I/O completes.
  int _bindingGeneration = 0;
  String? _loadingOwner;
  Future<int?>? _loading;

  int _changeBinding() {
    _loadingOwner = null;
    _loading = null;
    return ++_bindingGeneration;
  }

  bool _isCurrentLease(int? lease) =>
      lease != null &&
      lease == _bindingGeneration &&
      _loaded &&
      _owner != null;

  @mustCallSuper
  void debugReset() {
    _changeBinding();
    _loaded = false;
    _owner = null;
    _lastWritten = null;
    resetData();
  }

  void resetData();
  void decodeData(Map<String, dynamic> json);
  Map<String, dynamic> encodeData();

  /// Loads the blob once. A blob owned by another account than
  /// [owner] is wiped and never served. With no readable [owner]
  /// nothing is served (the owner may be anyone).
  ///
  /// The returned lease must still be current after the await: a
  /// simultaneously completed reader must not read or change the
  /// replacement account's memory when the owner changed in between.
  Future<int?> _ensureFor(String? owner) async {
    if (!_enabled) return null;
    final expected = _normalizeOwner(owner);
    if (expected == null) return null;
    final running = _loading;
    if (running != null && _loadingOwner == expected) return running;
    if (_loaded && _owner == expected) return _bindingGeneration;

    final generation = _changeBinding();
    final Future<int?> flight;
    if (_loaded) {
      _owner = expected;
      resetData();
      flight = _wipe().then(
        (_) => _isCurrentLease(generation) ? generation : null,
      );
    } else {
      flight = _hydrateFor(expected, generation);
    }
    _loadingOwner = expected;
    _loading = flight;
    try {
      return await flight;
    } finally {
      if (identical(_loading, flight)) {
        _loadingOwner = null;
        _loading = null;
      }
    }
  }

  Future<int?> _hydrateFor(String expected, int generation) async {
    try {
      final raw = await _read(storageKey);
      // A concurrent owner switch, logout or reset can complete while
      // the secure-storage channel is still answering the old read.
      if (generation != _bindingGeneration) return null;
      final decoded = raw == null || raw.isEmpty ? null : jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        _loaded = true;
        _owner = expected;
        return generation;
      }
      final blobOwner = decoded['ownerEmail'] is String
          ? _normalizeOwner(decoded['ownerEmail'] as String)
          : null;
      if (blobOwner != expected) {
        _loaded = true;
        _owner = expected;
        await _wipe();
        return _isCurrentLease(generation) ? generation : null;
      }
      final body = await assemble(decoded, expected);
      if (generation != _bindingGeneration) return null;
      // Memory is published in one step, never partly loaded.
      _loaded = true;
      _owner = expected;
      decodeData(body);
      _lastWritten = raw;
      afterHydrate();
      return generation;
    } catch (_) {
      // A stale read failure likewise cannot clear a newer binding.
      if (generation == _bindingGeneration) {
        _loaded = false;
        _owner = null;
        _lastWritten = null;
        resetData();
      }
      return null;
    }
  }

  /// Turns the stored root blob into what [decodeData] reads.
  Future<Map<String, dynamic>> assemble(
          Map<String, dynamic> root, String owner) async =>
      root;

  void afterHydrate() {}

  Future<void> _persist() async {
    await _persistConfirmed();
  }

  Future<bool> _persistConfirmed() async {
    final owner = _owner;
    if (owner == null) return false;
    final raw = jsonEncode({'ownerEmail': owner, ...encodeData()});
    if (raw == _lastWritten) return true;
    try {
      await _write(storageKey, raw);
      if (_owner != owner) return false;
      _lastWritten = raw;
      return true;
    } catch (_) {
      // Display memory stands; callers needing durable queue receipts
      // must check the explicit result.
      return false;
    }
  }

  Future<void> _wipe() async {
    _lastWritten = null;
    try {
      await _delete(storageKey);
    } catch (_) {}
  }

  /// Logout / account-deletion hook. Never throws.
  Future<void> clear() async {
    if (!_enabled) return;
    _changeBinding();
    _loaded = true;
    _owner = null;
    resetData();
    await _wipe();
  }
}

// ── Last-known pull + habits ────────────────────────────────────────

class OfflineSyncSnapshot extends _OwnedBlobStore {
  static final OfflineSyncSnapshot instance = OfflineSyncSnapshot._();
  OfflineSyncSnapshot._();
  factory OfflineSyncSnapshot.testInstance() = OfflineSyncSnapshot._;

  @override
  String get storageKey => 'offline_sync_snapshot_v1';

  // ── Segmented storage ───────────────────────────────────────────
  //
  // The completion path saves here (check-in, pull, habits list), so
  // no save may serialize the account's history. [storageKey] holds a
  // small manifest. The rows live under their own keys: entries by
  // month, habit check-in days by year, one key per profile field.
  // A save compares each segment with what was last written and
  // serializes only the ones that differ.

  /// Segment values as last written or read, by name.
  final Map<String, Object?> _written = {};

  /// Every segment name the manifest on disk may list.
  Set<String> _listed = {};
  String? _manifest;

  /// The stored root is the old single blob.
  bool _legacyRoot = false;

  /// Bumped by every wipe, so a save in flight cannot restore rows.
  int _wipes = 0;
  Future<void>? _saving;
  Future<void>? _cleanup;

  String _segmentKey(String name) => '$storageKey.$name';

  static int? _timeOf(Object? row) {
    final raw = row is Map ? row['timestamp'] : null;
    final ms = raw is num
        ? (raw.isFinite ? raw.toInt() : null)
        : raw is String ? int.tryParse(raw) : null;
    return ms == null || ms.abs() > 8640000000000000 ? null : ms;
  }

  static String _monthOf(Object? row) {
    final ms = _timeOf(row);
    if (ms == null) return 'unknown';
    final at = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    return '${at.year}-${'${at.month}'.padLeft(2, '0')}';
  }

  /// The server's row order, so reassembly keeps it.
  bool get _entriesAscending {
    final rows = _entries;
    if (rows == null || rows.length < 2) return false;
    return (_timeOf(rows.first) ?? 0) < (_timeOf(rows.last) ?? 0);
  }

  Map<String, Object?> _segments() {
    final data = encodeData()..remove('savedAt');
    final out = <String, Object?>{};
    final entries = data.remove('entries');
    if (entries is List) {
      for (final row in entries) {
        (out.putIfAbsent('entries.${_monthOf(row)}', () => <dynamic>[])
            as List).add(row);
      }
    }
    final habits = data.remove('habits');
    if (habits is List) {
      final ids = <String, int>{};
      for (final row in habits) {
        if (row is Map) {
          ids.update('${row['id']}', (n) => n + 1, ifAbsent: () => 1);
        }
      }
      final roster = <dynamic>[];
      for (final row in habits) {
        final logs = row is Map ? row['logs'] : null;
        if (row is! Map || logs is! List || ids['${row['id']}'] != 1) {
          roster.add(row);
          continue;
        }
        roster.add(<String, dynamic>{
          ...row.cast<String, dynamic>(),
          'logs': <dynamic>[],
        });
        for (final day in logs) {
          final text = '$day';
          final year = text.length < 4 ? 'unknown' : text.substring(0, 4);
          final byHabit = out.putIfAbsent(
                  'habitLogs.$year', () => <String, dynamic>{})
              as Map<String, dynamic>;
          (byHabit.putIfAbsent('${row['id']}', () => <dynamic>[]) as List)
              .add(day);
        }
      }
      out['habits'] = roster;
    }
    final profile = data.remove('profile');
    if (profile is Map) {
      for (final e in profile.entries) {
        out['profile.${e.key}'] = e.value;
      }
    }
    out.addAll(data);
    return out;
  }

  String _manifestFor(String owner, Set<String> names) => jsonEncode({
        'ownerEmail': owner,
        'savedAt': ?_savedAtMs,
        'segments': names.toList()..sort(),
        'hasEntries': _entries != null,
        'entriesAscending': _entriesAscending,
        'hasProfile': _profile != null,
      });

  static bool _same(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map) {
      if (b is! Map || a.length != b.length) return false;
      for (final e in a.entries) {
        if (!b.containsKey(e.key) || !_same(e.value, b[e.key])) return false;
      }
      return true;
    }
    if (a is List) {
      if (b is! List || a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_same(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  /// One save at a time; each writes what memory holds when it starts.
  @override
  Future<bool> _persistConfirmed() async {
    final prior = _saving;
    final done = Completer<void>();
    _saving = done.future;
    try {
      if (prior != null) await prior;
      return await _writeChanged();
    } finally {
      done.complete();
      if (identical(_saving, done.future)) _saving = null;
    }
  }

  Future<bool> _writeChanged() async {
    final cleaning = _cleanup;
    if (cleaning != null) await cleaning;
    final owner = _owner;
    if (owner == null) return false;
    final wipes = _wipes;
    bool current() => wipes == _wipes && _owner == owner;
    Future<bool> put(String key, String value) async {
      await _write(key, value);
      if (current()) return true;
      // Wiped while writing: take the row back out.
      if (wipes != _wipes) await _delete(key);
      return false;
    }

    try {
      final segments = _segments();
      final names = segments.keys.toSet();
      final manifest = _manifestFor(owner, names);
      final removed = _listed.difference(names);
      // New keys are listed before they are written, so a wipe after
      // an interrupted save still finds them. The old single blob is
      // left whole until its segments are all on disk.
      final union = {..._listed, ...names};
      final grew = union.length != _listed.length;
      _listed = union;
      if (grew && !_legacyRoot) {
        final listing = _manifestFor(owner, union);
        if (!await put(storageKey, listing)) return false;
        _manifest = listing;
      }
      for (final e in segments.entries) {
        if (_written.containsKey(e.key) && _same(_written[e.key], e.value)) {
          continue;
        }
        final raw = jsonEncode({'ownerEmail': owner, 'value': e.value});
        if (!await put(_segmentKey(e.key), raw)) return false;
        _written[e.key] = e.value;
      }
      for (final name in removed) {
        await _delete(_segmentKey(name));
        if (!current()) return false;
        _written.remove(name);
      }
      if (manifest != _manifest) {
        if (!await put(storageKey, manifest)) return false;
        _manifest = manifest;
      }
      _listed = names;
      _legacyRoot = false;
      return true;
    } catch (_) {
      // Display memory stands; the next save retries what differs.
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>> assemble(
      Map<String, dynamic> root, String owner) async {
    _written.clear();
    _manifest = null;
    final listed = root['segments'];
    _legacyRoot = listed is! List;
    if (listed is! List) {
      _listed = {};
      return root;
    }
    final names = listed.whereType<String>().toList()..sort();
    _listed = names.toSet();
    final generation = _bindingGeneration;
    final raws = await Future.wait(
        [for (final name in names) _read(_segmentKey(name))]);
    // Superseded while reading: the caller drops this result.
    if (generation != _bindingGeneration) return root;
    final values = <String, Object?>{};
    for (var i = 0; i < names.length; i++) {
      final raw = raws[i];
      if (raw == null) continue;
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['ownerEmail'] == owner) {
        values[names[i]] = decoded['value'];
      }
    }
    _written.addAll(values);

    final months = [
      for (final name in names)
        if (name.startsWith('entries.')) name,
    ];
    final ordered =
        root['entriesAscending'] == true ? months : months.reversed;
    final logs = <String, List<dynamic>>{};
    for (final name in names) {
      final byHabit = values[name];
      if (!name.startsWith('habitLogs.') || byHabit is! Map) continue;
      for (final e in byHabit.entries) {
        if (e.value is List) {
          (logs['${e.key}'] ??= []).addAll(e.value as List);
        }
      }
    }
    final habits = values['habits'];
    return {
      'savedAt': root['savedAt'],
      if (root['hasEntries'] == true)
        'entries': <dynamic>[
          for (final name in ordered)
            if (values[name] case final List rows) ...rows,
        ],
      if (habits is List)
        'habits': <dynamic>[
          for (final row in habits)
            if (row is Map && logs.containsKey('${row['id']}'))
              <String, dynamic>{
                ...row.cast<String, dynamic>(),
                'logs': logs['${row['id']}'],
              }
            else
              row,
        ],
      if (root['hasProfile'] == true)
        'profile': <String, dynamic>{
          for (final e in values.entries)
            if (e.key.startsWith('profile.'))
              e.key.substring('profile.'.length): e.value,
        },
      for (final key in const [
        'categories',
        'notesRows',
        'snapshotBpAt',
        'snapshotBp',
        'snapshotTotalCalories',
      ])
        if (values.containsKey(key)) key: values[key],
    };
  }

  /// Splits the old single blob once, at load, so that one-time
  /// whole-history serialization does not wait for a completion.
  @override
  void afterHydrate() {
    if (_legacyRoot) unawaited(_persist());
  }

  @override
  Future<void> _wipe() async {
    _wipes++;
    final names = {..._listed};
    _listed = {};
    _written.clear();
    _manifest = null;
    _legacyRoot = false;
    // A logout before the first load still has to find every key, so
    // the manifest is read ahead of its delete. Logout does not wait
    // for that read; the next save does.
    final reading = names.isEmpty
        ? _read(storageKey).then<String?>((raw) => raw, onError: (_) => null)
        : null;
    // Every delete is dispatched now: one issued later could remove
    // the next account's row of the same name.
    final deletes = [super._wipe(), _deleteSegments(names)];
    if (reading != null) {
      final prior = _cleanup;
      final cleaning = () async {
        try {
          if (prior != null) await prior;
          final raw = await reading;
          final root = raw == null ? null : jsonDecode(raw);
          if (root is Map && root['segments'] is List) {
            await _deleteSegments(
                (root['segments'] as List).whereType<String>());
          }
        } catch (_) {}
      }();
      _cleanup = cleaning;
      unawaited(cleaning.whenComplete(() {
        if (identical(_cleanup, cleaning)) _cleanup = null;
      }));
    }
    await Future.wait(deletes);
  }

  /// Never throws.
  Future<void> _deleteSegments(Iterable<String> names) async {
    await Future.wait([
      for (final name in names)
        () async {
          try {
            await _delete(_segmentKey(name));
          } catch (_) {}
        }(),
    ]);
  }

  @override
  void debugReset() {
    _listed = {};
    _written.clear();
    _manifest = null;
    _legacyRoot = false;
    _saving = null;
    _cleanup = null;
    super.debugReset();
  }

  /// Account-owned display fields used by Daily Summary and Tools.
  static const List<String> profileKeys = [
    'medications',
    'reminders',
    'habitReminderEnabled',
    'manualBloodPressureLogs',
    'conditions',
    'focusState',
  ];

  List<dynamic>? _entries;
  List<dynamic>? _categories;
  Map<String, dynamic>? _profile;
  List<dynamic>? _notesRows;
  List<dynamic>? _habits;
  int? _savedAtMs;
  List<BpRecord>? _bpWeek;
  DateTime? _bpWeekSavedAt;
  int _bpWeekRead = 0;
  Map<String, int>? _totalCalorieWeek;
  int _totalCalorieWeekRead = 0;
  List<int>? _cachedLogTimestamps;
  List<HabitDto>? _cachedHabits;
  ({List<QuickLogEntry> entries, List<QuickLogCategory> categories})? _cachedMorning;

  @override
  void resetData() {
    _entries = null;
    _categories = null;
    _profile = null;
    _notesRows = null;
    _habits = null;
    _savedAtMs = null;
    _bpWeek = null;
    _bpWeekSavedAt = null;
    _bpWeekRead++;
    _totalCalorieWeek = null;
    _totalCalorieWeekRead++;
    _cachedLogTimestamps = null;
    _cachedHabits = null;
    _cachedMorning = null;
  }

  @override
  void decodeData(Map<String, dynamic> json) {
    _entries = json['entries'] is List ? json['entries'] as List : null;
    _categories =
        json['categories'] is List ? json['categories'] as List : null;
    _profile = json['profile'] is Map<String, dynamic>
        ? json['profile'] as Map<String, dynamic>
        : null;
    final notes = json['notesRows'];
    _notesRows = notes is List ? _notesOnly(notes) : null;
    _habits = json['habits'] is List ? json['habits'] as List : null;
    _savedAtMs = json['savedAt'] is int ? json['savedAt'] as int : null;
    // Separate cache key: the original history caloriesKcal is
    // active-preferred and must never be relabeled as total calories.
    final total = json['snapshotTotalCalories'];
    if (total is Map<String, dynamic>) {
      _totalCalorieWeek = {
        for (final e in total.entries)
          if (e.value is int && (e.value as int) > 0)
            e.key: e.value as int,
      };
    }
    final bp = json['snapshotBp'];
    final bpAt = json['snapshotBpAt'];
    if (bp is List && bpAt is String) {
      _bpWeekSavedAt = DateTime.tryParse(bpAt);
      if (_bpWeekSavedAt != null) _bpWeek = _decodeSnapshotRows(bp, BpRecord.fromJson);
    }
  }

  @override
  Map<String, dynamic> encodeData() => {
        'entries': ?_entries,
        'categories': ?_categories,
        'profile': ?_profile,
        'notesRows': ?_notesRows,
        'habits': ?_habits,
        'savedAt': ?_savedAtMs,
        'snapshotBpAt': ?_bpWeekSavedAt?.toIso8601String(),
        'snapshotTotalCalories': ?_totalCalorieWeek,
        if (_bpWeek case final records?)
          'snapshotBp': [
            for (final row in records)
              {'systolic': row.systolic, 'diastolic': row.diastolic,
               'timeEpochMs': row.timeEpochMs},
          ],
      };

  /// When the snapshot was last refreshed from a live answer.
  DateTime? get savedAt => _savedAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_savedAtMs!);

  /// Records the parts of a successful sync pull the offline views
  /// read. Never throws.
  Future<void> savePull(Map<String, dynamic> body, {String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return;
    final entries = body['entries'];
    final categories = body['categories'];
    final profile = body['profile'];
    if (entries is List) {
      _entries = entries;
      _cachedLogTimestamps = null;
      _cachedMorning = null;
    }
    if (categories is List) {
      _categories = categories;
      _cachedMorning = null;
    }
    if (profile is Map<String, dynamic>) {
      // A partial response is not evidence that an absent or malformed
      // plan field was cleared. Keep each previous confirmed value
      // until a new response explicitly includes that field.
      _profile = {...?_profile, ..._displayProfile(profile)};
      if (profile.containsKey('userLists')) {
        final rows = decodeConfirmedUserLists(profile['userLists']);
        if (rows != null) _notesRows = _notesOnly(rows);
      }
    }
    _savedAtMs = DateTime.now().millisecondsSinceEpoch;
    await _persist();
  }

  /// Display-only tool fields. Do not copy the whole private profile,
  /// arbitrary metadata, or the notes pseudo-list into the Lists view.
  static Map<String, dynamic> _displayProfile(Map<String, dynamic> profile) {
    final out = <String, dynamic>{
      for (final k in profileKeys)
        if (profile.containsKey(k) &&
            (k == 'habitReminderEnabled' || decodeConfirmedUserLists(profile[k]) != null))
          k: profile[k],
    };
    if (profile.containsKey('userLists')) {
      final rows = decodeConfirmedUserLists(profile['userLists']);
      if (rows != null) {
        out['userLists'] = [
          for (final row in rows)
            if (row is Map && row['name'] != '__user_notes__')
              {'name': row['name'], 'items': row['items']}
            else if (row is String && row != '__user_notes__')
              row,
        ];
      }
    }
    return out;
  }

  /// Reflect an acknowledged server profile mutation in the existing
  /// same-owner display snapshot. Call ONLY under the actual mutation's
  /// credential generation + owner fence. This never rebinds an account
  /// from a late network result and is never a source of profile writes.
  Future<void> applyConfirmedProfileFields(Map<String, dynamic> fields,
      {String? owner}) async {
    if (!_ownsSnapshot(owner)) return;
    // The server's partial profile updates coalesce nulls. A null in an
    // acknowledged patch is not proof that a persisted value was cleared.
    final nonNull = {for (final e in fields.entries) if (e.value != null) e.key: e.value};
    final projected = _displayProfile(nonNull);
    final notes = nonNull.containsKey('userLists')
        ? decodeConfirmedUserLists(nonNull['userLists']) : null;
    if (projected.isEmpty && notes == null) return;
    _profile = {...?_profile, ...projected};
    if (notes != null) _notesRows = _notesOnly(notes);
    await _persist();
  }

  /// Last confirmed note rows only. Null means no usable snapshot; a
  /// confirmed empty list remains distinct. This is never a write source.
  Future<List<dynamic>?> notes({String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return null;
    final rows = _notesRows;
    return rows == null ? null : _notesOnly(rows);
  }

  /// Record a confirmed server read or acknowledged note mutation.
  Future<void> saveNotesRows(List<dynamic> rows, {String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return;
    _notesRows = _notesOnly(rows);
    await _persist();
  }

  /// Apply a server-acknowledged check-in to a previously confirmed roster.
  /// Never creates a missing habit or treats an absent roster as empty.
  Future<void> applyConfirmedHabitLog({required String habitId,
    required String date, required bool completed, String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return;
    final rows = _habits;
    if (rows == null) return;
    final matches = rows.whereType<Map<String, dynamic>>()
        .where((row) => '${row['id']}' == habitId).toList();
    if (matches.length != 1) return;
    final row = matches.single;
    HabitDto habit;
    try { habit = HabitDto.fromJson(row); } catch (_) { return; }
    final logs = List<String>.of(habit.logs);
    if (completed) {
      if (!logs.contains(date)) logs.add(date);
    } else {
      logs.remove(date);
    }
    _habits = [for (final raw in rows)
      if (identical(raw, row)) {...row, 'logs': logs} else raw];
    _cachedHabits = null;
    // The server already durably confirmed this action; refresh the local
    // memory immediately and persist without waiting. Only the changed
    // year of check-in days is written.
    unawaited(_persist());
  }

  /// Records a habits list the server actually answered with (the
  /// raw `habits` rows of `GET /api/habits`). Never throws.
  Future<void> saveHabits(List<dynamic> rawHabits, {String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return;
    _habits = rawHabits;
    _cachedHabits = null;
    await _persist();
  }

  /// Read the already hydrated History snapshot without opening storage or
  /// re-binding it. No owner, no snapshot; an empty list is confirmed data.
  ({List<int> timestamps, DateTime? syncedAt})? peekLogWeek(String? owner) {
    final expected = _normalizeOwner(owner);
    final raw = _entries;
    if (!_enabled || !_loaded || expected == null ||
        _owner != expected || raw == null) {
      return null;
    }
    return (timestamps: _cachedLogTimestamps ??= List.unmodifiable(logTimestamps(raw)),
        syncedAt: savedAt);
  }

  /// A read-only view of already hydrated profile data for this owner.
  /// Never rebinds, erases, or consults storage based on a stale screen.
  Map<String, dynamic>? peekSnapshotProfile(String? owner) {
    if (!_ownsSnapshot(owner) || _profile == null) return null;
    // Defensive copy: a display cannot mutate the stored write source.
    return Map<String, dynamic>.from(jsonDecode(jsonEncode(_profile)) as Map);
  }

  /// Already hydrated log rows for read-only Body Info projections.
  List<QuickLogEntry>? peekSnapshotBodyEntries(String? owner) {
    if (!_ownsSnapshot(owner) || _entries == null) return null;
    return List.unmodifiable(_decodeSnapshotRows(_entries!, QuickLogEntry.fromJson));
  }

  List<HabitDto>? peekSnapshotHabits(String? owner) {
    if (!_ownsSnapshot(owner)) return null;
    final raw = _habits;
    if (raw == null) return null;
    return _cachedHabits ??= List.unmodifiable(
        _decodeSnapshotRows(raw, HabitDto.fromJson).where((h) => h.id.isNotEmpty));
  }

  ({List<QuickLogEntry> entries, List<QuickLogCategory> categories})?
      peekSnapshotMorningScore(String? owner) {
    if (!_ownsSnapshot(owner)) return null;
    final entries = _entries;
    final categories = _categories;
    if (entries == null || categories == null) return null;
    return _cachedMorning ??= decodeMorningScoreSources(entries, categories);
  }

  bool _ownsSnapshot(String? owner) {
    final expected = _normalizeOwner(owner);
    return _enabled && _loaded && expected != null && _owner == expected;
  }

  static List<T> _decodeSnapshotRows<T>(List<dynamic> rows,
      T Function(Map<String, dynamic>) parse) {
    final out = <T>[];
    for (final row in rows) {
      if (row is! Map<String, dynamic>) continue;
      try { out.add(parse(row)); } catch (_) {}
    }
    return out;
  }

  static ({List<QuickLogEntry> entries, List<QuickLogCategory> categories})
      decodeMorningScoreSources(List<dynamic> entries, List<dynamic> categories) => (
        entries: List.unmodifiable(_decodeSnapshotRows(entries, QuickLogEntry.fromJson)),
        categories: List.unmodifiable(_decodeSnapshotRows(categories, QuickLogCategory.fromJson)),
      );

  List<BpRecord>? peekSnapshotBloodPressure(String? owner, DateTime now) {
    if (!_ownsSnapshot(owner)) return null;
    final records = _bpWeek;
    final saved = _bpWeekSavedAt?.toLocal();
    if (records == null || saved == null ||
        DateTime.utc(now.year, now.month, now.day).difference(
          DateTime.utc(saved.year, saved.month, saved.day)).inDays >= 7) {
      return null;
    }
    if (records.isEmpty && (now.year != saved.year || now.month != saved.month || now.day != saved.day)) return null;
    return List.unmodifiable(records);
  }

  int? beginSnapshotBloodPressure(String? owner) =>
      _ownsSnapshot(owner) ? ++_bpWeekRead : null;

  Future<void> saveSnapshotBloodPressure(
      String? owner, int? ticket, List<BpRecord> records, DateTime now) async {
    // Never warm or rebind from a network response. The account and
    // its newest refresh must both still match the original read.
    if (ticket == null || ticket != _bpWeekRead || !_ownsSnapshot(owner)) return;
    final oldest = DateTime(now.year, now.month, now.day - 6).millisecondsSinceEpoch;
    final newest = now.millisecondsSinceEpoch;
    _bpWeek = [for (final row in records)
      if (row.timeEpochMs >= oldest && row.timeEpochMs <= newest) row];
    _bpWeekSavedAt = now;
    await _persist();
  }

  Map<String, int>? peekSnapshotTotalCalories(String? owner,
      List<String> dates) {
    if (!_ownsSnapshot(owner) || _totalCalorieWeek == null) return null;
    final values = <String, int>{
      for (final date in dates)
        date: ?_totalCalorieWeek![date],
    };
    return values.isEmpty ? null : Map.unmodifiable(values);
  }

  int? beginSnapshotTotalCalories(String? owner) =>
      _ownsSnapshot(owner) ? ++_totalCalorieWeekRead : null;

  bool isSnapshotTotalCaloriesCurrent(String? owner, int ticket) =>
      ticket == _totalCalorieWeekRead && _ownsSnapshot(owner);

  Future<void> saveSnapshotTotalCalories(String? owner, int? ticket,
      Map<String, int> values, List<String> dates) async {
    if (ticket == null || ticket != _totalCalorieWeekRead ||
        !_ownsSnapshot(owner)) {
      return;
    }
    _totalCalorieWeek = {
      for (final date in dates)
        if ((values[date] ?? 0) > 0) date: values[date]!,
    };
    await _persist();
  }

  static List<int> logTimestamps(List<dynamic> entries) {
    final result = <int>[];
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) continue;
      final raw = entry['timestamp'];
      final time = raw is num
          ? (raw.isFinite ? raw.toInt() : null)
          : raw is String ? int.tryParse(raw) : null;
      if (time != null && time.abs() <= 8640000000000000) result.add(time);
    }
    return result;
  }

  Future<List<QuickLogEntry>?> entries({String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return null;
    final raw = _entries;
    if (raw == null) return null;
    final out = <QuickLogEntry>[];
    for (final e in raw) {
      if (e is Map<String, dynamic>) {
        try {
          out.add(QuickLogEntry.fromJson(e));
        } catch (_) {}
      }
    }
    return out;
  }

  Future<List<QuickLogCategory>?> categories({String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return null;
    final raw = _categories;
    if (raw == null) return null;
    final out = <QuickLogCategory>[];
    for (final c in raw) {
      if (c is Map<String, dynamic>) {
        try {
          out.add(QuickLogCategory.fromJson(c));
        } catch (_) {}
      }
    }
    return out;
  }

  /// The saved profile plan fields, or null when none were saved.
  Future<Map<String, dynamic>?> profile({String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return null;
    final p = _profile;
    return p == null ? null : Map<String, dynamic>.of(p);
  }

  Future<List<HabitDto>?> habits({String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return null;
    final raw = _habits;
    if (raw == null) return null;
    final out = <HabitDto>[];
    for (final h in raw) {
      if (h is Map<String, dynamic>) {
        try {
          final dto = HabitDto.fromJson(h);
          if (dto.id.isNotEmpty) out.add(dto);
        } catch (_) {}
      }
    }
    return out;
  }
}

// ── Offline habit check-ins ─────────────────────────────────────────

/// One habit check-in that has not reached the server yet.
@immutable
class PendingHabitLog {
  final String habitId;
  final String title;

  /// The `yyyy-MM-dd` day the check-in belongs to (the day it was
  /// tapped), sent as `completed_date` when it is delivered.
  final String date;
  final bool completed;

  /// The moment it was tapped.
  final DateTime at;

  const PendingHabitLog({
    required this.habitId,
    required this.title,
    required this.date,
    required this.completed,
    required this.at,
  });

  String get key => '$habitId|$date';

  Map<String, dynamic> toJson() => {
        'habitId': habitId,
        'title': title,
        'date': date,
        'completed': completed,
        'at': at.millisecondsSinceEpoch,
      };

  static PendingHabitLog? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['habitId'];
    final date = j['date'];
    final at = j['at'];
    if (id is! String || date is! String || at is! int) return null;
    return PendingHabitLog(
      habitId: id,
      title: j['title'] is String ? j['title'] as String : '',
      date: date,
      completed: j['completed'] == true,
      at: DateTime.fromMillisecondsSinceEpoch(at),
    );
  }
}

class HabitLogOutbox extends _OwnedBlobStore {
  static final HabitLogOutbox instance = HabitLogOutbox._();
  HabitLogOutbox._();
  factory HabitLogOutbox.testInstance() = HabitLogOutbox._;

  @override
  String get storageKey => 'habit_log_outbox_v1';

  final Map<String, PendingHabitLog> _pending = {};
  final ValueNotifier<int> retryChanges = ValueNotifier(0);
  String? get ownerEmail => _owner;
  bool _flushing = false;

  /// Whether a check-in is queued in memory (warmed before the first
  /// frame, so this is the whole queue for the signed-in account).
  bool get hasPending => _pending.isNotEmpty;

  @override
  void resetData() {
    _pending.clear();
    retryChanges.value++;
  }

  @override
  void decodeData(Map<String, dynamic> json) {
    final list = json['pending'];
    if (list is! List) return;
    for (final row in list) {
      final p = PendingHabitLog.fromJson(row);
      if (p != null) _pending[p.key] = p;
    }
  }

  @override
  Map<String, dynamic> encodeData() => {
        'pending': [for (final p in _pending.values) p.toJson()],
      };

  Future<List<PendingHabitLog>> pending({String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return const [];
    final out = _pending.values.toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    return out;
  }

  /// Queues a check-in. A later toggle of the same habit on the
  /// same day replaces the earlier one (only the final state is
  /// delivered). Returns false when nothing could be queued (no
  /// readable account).
  Future<bool> stage(PendingHabitLog log, {String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return false;
    final previous = _pending[log.key];
    _pending[log.key] = log;
    if (await _persistConfirmed()) {
      retryChanges.value++;
      return true;
    }
    if (identical(_pending[log.key], log)) {
      if (previous == null) {
        _pending.remove(log.key);
      } else {
        _pending[log.key] = previous;
      }
    }
    return false;
  }

  /// The habits list as it will read once every queued check-in has
  /// landed: each queued day is added to (or removed from) its
  /// habit's logs.
  Future<List<HabitDto>> overlay(List<HabitDto> habits,
      {String? owner}) async {
    final queued = await pending(owner: owner);
    if (queued.isEmpty) return habits;
    return [
      for (final h in habits) _overlayOne(h, queued),
    ];
  }

  static HabitDto _overlayOne(HabitDto h, List<PendingHabitLog> queued) {
    final mine = queued.where((p) => p.habitId == h.id);
    if (mine.isEmpty) return h;
    final logs = List<String>.of(h.logs);
    for (final p in mine) {
      if (p.completed) {
        if (!logs.contains(p.date)) logs.add(p.date);
      } else {
        logs.remove(p.date);
      }
    }
    return HabitDto(
      id: h.id,
      title: h.title,
      logs: logs,
      targetTime: h.targetTime,
      color: h.color,
      createdAt: h.createdAt,
    );
  }

  /// Delivers queued check-ins oldest first. Each goes to
  /// `POST /api/habits/log` with the day it was made; once it lands,
  /// [mirror] writes its History row (with the original time). A
  /// refused check-in (the habit was deleted, say) is dropped. Stops
  /// at the first one that gets no answer — still offline. Returns
  /// the number delivered. Never throws.
  Future<int> flush(
    TabsBackend backend, {
    String? owner,
    Future<void> Function(PendingHabitLog log)? mirror,
    bool Function()? mayContinue,
  }) async {
    if (_flushing) return 0;
    _flushing = true;
    var delivered = 0;
    try {
      final session = await backend.captureCoachActionSession();
      if (session == null || session.owner != _normalizeOwner(owner)) return 0;
      Future<bool> stillCurrent() async =>
          await backend.captureCoachActionSession() == session;
      for (final p in await pending(owner: session.owner)) {
        if (mayContinue?.call() == false || !await stillCurrent()) break;
        if (!identical(_pending[p.key], p)) continue;
        HabitWriteOutcome outcome;
        try {
          outcome = await TabsBackend.forSession(session.generation,
              () => backend.logHabitDetailed(
                habitId: p.habitId,
                date: p.date,
                completed: p.completed,
              ));
        } catch (_) {
          outcome = HabitWriteOutcome.noAnswer;
        }
        if (!await stillCurrent() || outcome == HabitWriteOutcome.noAnswer) {
          break;
        }
        final stillLatest = identical(_pending[p.key], p);
        if (stillLatest) {
          _pending.remove(p.key);
          if (!await _persistConfirmed() && !_pending.containsKey(p.key)) {
            _pending[p.key] = p;
          }
          retryChanges.value++;
        }
        if (outcome == HabitWriteOutcome.success) {
          delivered++;
          // A superseding queued action will mirror the final state.
          if (stillLatest && mirror != null && await stillCurrent()) {
            try {
              await TabsBackend.forSession(session.generation, () => mirror(p));
            } catch (_) {
              // The primary habit write has landed; mirror is best effort.
            }
          }
        }
      }
    } finally {
      _flushing = false;
    }
    return delivered;
  }
}

// ── Completion journal ──────────────────────────────────────────────

class SummaryCompletionJournal extends _OwnedBlobStore {
  static final SummaryCompletionJournal instance =
      SummaryCompletionJournal._();
  SummaryCompletionJournal._();
  factory SummaryCompletionJournal.testInstance() =
      SummaryCompletionJournal._;

  @override
  String get storageKey => 'summary_completion_journal_v1';

  /// How long a completion is kept for reconciliation.
  static const Duration retention = Duration(days: 21);

  /// Tabs day → first completion moment (epoch ms).
  final Map<String, int> _completions = {};

  /// Days confirmed counted against a server-answered record.
  final Set<String> _reconciled = {};

  @override
  void resetData() {
    _completions.clear();
    _reconciled.clear();
  }

  @override
  void decodeData(Map<String, dynamic> json) {
    final c = json['completions'];
    if (c is Map) {
      for (final e in c.entries) {
        if (e.key is String && e.value is int) {
          _completions[e.key as String] = e.value as int;
        }
      }
    }
    final r = json['reconciled'];
    if (r is List) _reconciled.addAll(r.whereType<String>());
  }

  @override
  Map<String, dynamic> encodeData() => {
        'completions': Map<String, int>.of(_completions),
        'reconciled': _reconciled.toList()..sort(),
      };

  /// Records that [day]'s Daily Summary completed at [at]. The
  /// earliest moment for a day is kept. Never throws.
  Future<void> record(String day, DateTime at, {String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return;
    final ms = at.millisecondsSinceEpoch;
    final prior = _completions[day];
    if (prior != null && prior <= ms) return;
    _completions[day] = ms;
    _reconciled.remove(day);
    _prune(at);
    await _persist();
  }

  /// Completions not yet confirmed against a server-answered record.
  Future<List<({String day, DateTime completedAt})>> unreconciled(
      {String? owner}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return const [];
    final out = <({String day, DateTime completedAt})>[
      for (final e in _completions.entries)
        if (!_reconciled.contains(e.key))
          (
            day: e.key,
            completedAt: DateTime.fromMillisecondsSinceEpoch(e.value),
          ),
    ]..sort((a, b) => a.day.compareTo(b.day));
    return out;
  }

  Future<void> markReconciled(Iterable<String> days,
      {String? owner, DateTime? now}) async {
    if (!_isCurrentLease(await _ensureFor(owner))) return;
    _reconciled.addAll(days.where(_completions.containsKey));
    _prune(now ?? DateTime.now());
    await _persist();
  }

  void _prune(DateTime now) {
    final cutoff = now.subtract(retention).millisecondsSinceEpoch;
    _completions.removeWhere((_, ms) => ms < cutoff);
    _reconciled.removeWhere((d) => !_completions.containsKey(d));
  }
}
