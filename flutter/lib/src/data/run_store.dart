/// Runs tool (Nov 29, 2026) — the local-only, owner-bound store
/// for imported runs (SPEC.md; Juno JUNO-PRIVACY.md §A).
///
/// Shape cloned from [WorkoutSyncStore]: one encrypted JSON blob
/// in Flutter Secure Storage under `runs_v1`, injectable IO for
/// tests, warmed owner-bound at bootstrap, wiped on logout. An
/// owner mismatch parks the other account's blob under its own key
/// (see [OwnerSlot]) and brings back the current account's.
/// LOCAL-ONLY by decision: there is no server copy, so run records
/// and HR series enter no sharing category, no MCP tool, and no
/// report — by construction.
///
/// HR series and expressly kept GPS geometry are capped. A route has no
/// point-level timestamps or sensor data and never enters the sync outbox.
/// Run JSON is only for this owner-bound encrypted device store.
library;

import 'dart:convert';

import 'package:tabs_lab/src/data/workout_deletion_barrier.dart';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier, visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/owner_slot.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';

/// The History-entry link state of a run record. All three
/// non-null states mean an entry exists (or existed) for the run;
/// [tombstoned] means its entry was deleted in History and must
/// never be recreated (the workout-sync consult reads these
/// windows — SPEC decision 3).
enum RunEntryLinkState { linked, adopted, tombstoned }

/// One imported run, as stored. All distances metres, all times
/// epoch ms; imperial formatting happens at render only.
class RunRecord {
  final String id;
  final String sourceFormat; // 'gpx' | 'tcx' | 'fit'
  final String sourceFileName; // basename only
  final String fileSha256;
  final String fingerprint;
  final String? title;
  final String? sportLabel;
  final int startMs;
  final int endMs;
  final int elapsedSec;
  final int? movingSec;
  final int? timerSec;
  final double distanceMeters;
  final double? paceSecPerMile;
  final int? avgHrBpm;
  final int? maxHrBpm;
  final int? calories;
  final double? elevationGainM;
  final List<HrSample> hrSeries;
  final List<List<RunRoutePoint>> routeSegments;

  /// Per-mile splits in order, empty when the file had no timed track.
  final List<RunSplit> splits;
  final bool elapsedEstimated;
  // Restricted to the in-memory owner of this store; never serialized on a row.
  final String? _routeOwner;
  final int? _routeOwnerGeneration;
  final String? entryId;
  final RunEntryLinkState? entryLinkState;
  final int importedAtMs;

  const RunRecord({
    required this.id,
    required this.sourceFormat,
    required this.sourceFileName,
    required this.fileSha256,
    required this.fingerprint,
    required this.title,
    required this.sportLabel,
    required this.startMs,
    required this.endMs,
    required this.elapsedSec,
    required this.movingSec,
    this.timerSec,
    required this.distanceMeters,
    required this.paceSecPerMile,
    required this.avgHrBpm,
    required this.maxHrBpm,
    required this.calories,
    required this.elevationGainM,
    required this.hrSeries,
    this.routeSegments = const [],
    this.splits = const [],
    this.elapsedEstimated = false,
    this._routeOwner,
    this._routeOwnerGeneration,
    required this.entryId,
    required this.entryLinkState,
    required this.importedAtMs,
  });

  factory RunRecord.fromParsed(
    ParsedRun run, {
    required String id,
    required int importedAtMs,
    String? entryId,
    RunEntryLinkState? entryLinkState,
  }) =>
      RunRecord(
        id: id,
        sourceFormat: run.format.name,
        sourceFileName: run.fileName,
        fileSha256: run.fileSha256,
        fingerprint: run.fingerprint,
        title: run.title,
        sportLabel: run.sportLabel,
        startMs: run.startMs,
        endMs: run.endMs,
        elapsedSec: run.elapsedSec,
        movingSec: run.movingSec,
        timerSec: run.timerSec,
        distanceMeters: run.distanceMeters,
        paceSecPerMile: run.paceSecPerMile,
        avgHrBpm: run.avgHrBpm,
        maxHrBpm: run.maxHrBpm,
        calories: run.calories,
        elevationGainM: run.elevationGainM,
        hrSeries: run.hrSeries,
        routeSegments: run.routeSegments,
        splits: run.splits,
        elapsedEstimated: run.elapsedEstimated,
        entryId: entryId,
        entryLinkState: entryLinkState,
        importedAtMs: importedAtMs,
      );

  String get typeLabel => sportLabel ?? 'Running';
  int get durationMinutes => (elapsedSec / 60).round();
  bool get isTombstoned => entryLinkState == RunEntryLinkState.tombstoned;

  RunRecord copyWith({
    String? entryId,
    RunEntryLinkState? entryLinkState,
    bool clearEntry = false,
    List<HrSample>? hrSeries,
    List<List<RunRoutePoint>>? routeSegments,
    String? routeOwner,
    int? routeOwnerGeneration,
  }) =>
      RunRecord(
        id: id,
        sourceFormat: sourceFormat,
        sourceFileName: sourceFileName,
        fileSha256: fileSha256,
        fingerprint: fingerprint,
        title: title,
        sportLabel: sportLabel,
        startMs: startMs,
        endMs: endMs,
        elapsedSec: elapsedSec,
        movingSec: movingSec,
        timerSec: timerSec,
        distanceMeters: distanceMeters,
        paceSecPerMile: paceSecPerMile,
        avgHrBpm: avgHrBpm,
        maxHrBpm: maxHrBpm,
        calories: calories,
        elevationGainM: elevationGainM,
        hrSeries: hrSeries ?? this.hrSeries,
        routeSegments: routeSegments ?? this.routeSegments,
        splits: splits,
        elapsedEstimated: elapsedEstimated,
        routeOwner: routeOwner ?? _routeOwner,
        routeOwnerGeneration: routeOwnerGeneration ?? _routeOwnerGeneration,
        entryId: clearEntry ? null : (entryId ?? this.entryId),
        entryLinkState:
            clearEntry ? entryLinkState : (entryLinkState ?? this.entryLinkState),
        importedAtMs: importedAtMs,
      );

  RunRecord withoutRoute() =>
      routeSegments.isEmpty ? this : copyWith(routeSegments: const []);

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceFormat': sourceFormat,
        'sourceFileName': sourceFileName,
        'fileSha256': fileSha256,
        'fingerprint': fingerprint,
        if (title != null) 'title': title,
        if (sportLabel != null) 'sportLabel': sportLabel,
        'startMs': startMs,
        'endMs': endMs,
        'elapsedSec': elapsedSec,
        if (movingSec != null) 'movingSec': movingSec,
        if (timerSec != null) 'timerSec': timerSec,
        'distanceMeters': distanceMeters,
        if (paceSecPerMile != null) 'paceSecPerMile': paceSecPerMile,
        if (avgHrBpm != null) 'avgHrBpm': avgHrBpm,
        if (maxHrBpm != null) 'maxHrBpm': maxHrBpm,
        if (calories != null) 'calories': calories,
        if (elevationGainM != null) 'elevationGainM': elevationGainM,
        // {timeMs, bpm} only — nothing else rides along (Juno §A).
        'hrSeries': [
          for (final s in hrSeries) {'timeMs': s.timeMs, 'bpm': s.bpm},
        ],
        if (elapsedEstimated) 'elapsedEstimated': true,
        if (splits.isNotEmpty)
          'splits': [for (final split in splits) split.toJson()],
        if (routeSegments.isNotEmpty)
          'routeSegments': [
            for (final segment in compactRunRoute(routeSegments))
              [for (final p in segment) [p.latitude, p.longitude]],
          ],
        if (entryId != null) 'entryId': entryId,
        if (entryLinkState != null) 'entryLinkState': entryLinkState!.name,
        'importedAtMs': importedAtMs,
      };

  /// Lenient parse: a bad shape yields null, never a throw.
  static RunRecord? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    int? asInt(dynamic v) =>
        v is num ? (v.isFinite ? v.toInt() : null) : int.tryParse('$v');
    double? asDouble(dynamic v) {
      final number = v is num ? v.toDouble() : double.tryParse('$v');
      return number != null && number.isFinite ? number : null;
    }
    final id = raw['id'];
    final startMs = asInt(raw['startMs']);
    final endMs = asInt(raw['endMs']);
    final elapsedSec = asInt(raw['elapsedSec']);
    final distance = asDouble(raw['distanceMeters']);
    if (id is! String ||
        id.isEmpty ||
        startMs == null ||
        endMs == null ||
        elapsedSec == null ||
        distance == null) {
      return null;
    }
    final seriesRaw = raw['hrSeries'];
    final series = <HrSample>[];
    if (seriesRaw is List) {
      for (final p in seriesRaw) {
        if (p is Map) {
          final t = asInt(p['timeMs']);
          final b = asInt(p['bpm']);
          // Zero rule on read too: a stored 0 is a failed read.
          if (t != null && b != null && b > 0) {
            series.add(HrSample(timeMs: t, bpm: b));
          }
        }
      }
    }
    final route = <List<RunRoutePoint>>[];
    final rawRoute = raw['routeSegments'];
    if (rawRoute is List) {
      var pointsRead = 0;
      for (final segment in rawRoute.take(64)) {
        if (segment is! List || pointsRead >= kRunRoutePointCap) continue;
        var decoded = <RunRoutePoint>[];
        for (final point in segment.take(kRunRoutePointCap - pointsRead)) {
          pointsRead++;
          if (point is List && point.length == 2) {
            final lat = asDouble(point[0]);
            final lon = asDouble(point[1]);
            if (lat != null && lon != null) {
              final p = RunRoutePoint(latitude: lat, longitude: lon);
              if (p.isValid) {
                decoded.add(p);
                continue;
              }
            }
          }
          if (decoded.length >= 2) route.add(decoded);
          decoded = [];
        }
        if (decoded.length >= 2) route.add(decoded);
      }
    }
    final splits = <RunSplit>[];
    final rawSplits = raw['splits'];
    if (rawSplits is List) {
      for (final entry in rawSplits.take(kRunSplitCap)) {
        final split = RunSplit.fromJson(entry);
        if (split != null) splits.add(split);
      }
    }
    final stateName = '${raw['entryLinkState'] ?? ''}';
    final entryIdRaw = raw['entryId'];
    return RunRecord(
      id: id,
      sourceFormat: '${raw['sourceFormat'] ?? 'gpx'}',
      sourceFileName: '${raw['sourceFileName'] ?? ''}',
      fileSha256: '${raw['fileSha256'] ?? ''}',
      fingerprint: '${raw['fingerprint'] ?? ''}',
      title: raw['title'] is String ? raw['title'] as String : null,
      sportLabel:
          raw['sportLabel'] is String ? raw['sportLabel'] as String : null,
      startMs: startMs,
      endMs: endMs,
      elapsedSec: elapsedSec,
      movingSec: asInt(raw['movingSec']),
      timerSec: asInt(raw['timerSec']),
      distanceMeters: distance,
      paceSecPerMile: asDouble(raw['paceSecPerMile']),
      avgHrBpm: asInt(raw['avgHrBpm']),
      maxHrBpm: asInt(raw['maxHrBpm']),
      calories: asInt(raw['calories']),
      elevationGainM: asDouble(raw['elevationGainM']),
      hrSeries: series,
      routeSegments: compactRunRoute(route),
      splits: splits,
      elapsedEstimated: raw['elapsedEstimated'] == true,
      entryId: entryIdRaw is String && entryIdRaw.isNotEmpty
          ? entryIdRaw
          : null,
      entryLinkState: RunEntryLinkState.values
          .where((s) => s.name == stateName)
          .firstOrNull,
      importedAtMs: asInt(raw['importedAtMs']) ?? 0,
    );
  }
}

class RunStore {
  static const String storageKey = 'runs_v1';

  static final RunStore instance = RunStore._internal();
  RunStore._internal();

  /// A fresh, non-singleton instance (the WorkoutSyncStore
  /// .testInstance pattern).
  factory RunStore.testInstance() => RunStore._internal();

  final _deletion = WorkoutDeletionBarrier();

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write = (key, value) =>
      const FlutterSecureStorage().write(key: key, value: value);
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
    _slot.debugStorageReplaced();
    _settling = null;
  }

  /// Runs have always recorded their owner, so an ownerless blob is
  /// discarded, never adopted: nothing says whose GPS routes it holds.
  late final OwnerSlot _slot = OwnerSlot(
    storageKey,
    () => (
      read: _read,
      write: _write,
      delete: _delete,
      snapshotFor: null,
      writeFenced: null,
      deleteFenced: null,
    ),
    adoptUnowned: false,
  );

  Future<void>? _settling;

  /// Parks any other account's blob, then brings back [owner]'s runs.
  Future<void> _settle(String owner, {SlotRecord? known}) {
    late final Future<void> run;
    run = _settleNow(owner, known).whenComplete(() {
      if (identical(_settling, run)) _settling = null;
    });
    return _settling = run;
  }

  Future<void> _settleNow(String owner, SlotRecord? known) async {
    final generation = _ownerGeneration;
    final record = await _slot.claim(owner, known: known);
    if (generation != _ownerGeneration ||
        _ownerEmail != owner ||
        _deletion.blocked) {
      return;
    }
    final map = OwnerSlot.decode(record?.value);
    if (map == null) return;
    _loadRuns(map['runs'], owner);
    _changedRoutes();
  }

  /// The settle to wait for before reading or saving, or null when
  /// memory already holds the bound account's runs.
  Future<void>? _pendingSettle() {
    final running = _settling;
    if (running != null) return running;
    final owner = _ownerEmail;
    if (!_warmed || owner == null) return null;
    return _slot.unsettled || _slot.disposable ? _settle(owner) : null;
  }

  @visibleForTesting
  void debugReset() {
    _slot.debugReset();
    _resetMemory();
  }

  void _resetMemory() {
    _ownerGeneration++;
    _settling = null;
    _runs.clear();
    _reverse.clear();
    _ownerEmail = null;
    _verifiedOwnerForRoutes = null;
    _warmed = false;
    _warmLoadedUnownedData = false;
    _changedRoutes();
  }

  final Map<String, RunRecord> _runs = {};
  final _routeRevision = ValueNotifier<int>(0);

  /// Notify route-only views to obscure and rebuild on any owner/data change.
  ValueListenable<int> get routeChanges => _routeRevision;
  void _changedRoutes() => _routeRevision.value++;

  /// Reverse index entryId → run id, for the History delete hook.
  final Map<String, String> _reverse = {};

  int _ownerGeneration = 0;
  int get ownerGeneration => _ownerGeneration;

  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;
  String? _verifiedOwnerForRoutes;
  bool get canAccessRoutes => _ownerEmail != null &&
      _verifiedOwnerForRoutes == _ownerEmail;

  bool _warmed = false;
  bool get isWarmed => _warmed;

  bool _warmLoadedUnownedData = false;

  /// True when the disk warm adopted populated data with no
  /// verified owner (the H1-04 state): callers that cannot prove
  /// the owner must treat the store as read-only.
  bool get warmLoadedUnownedData =>
      _warmLoadedUnownedData && _ownerEmail == null && _runs.isNotEmpty;

  /// All runs, newest first.
  List<RunRecord> get runs {
    final list = _runs.values.map(_visibleRecord).toList()
      ..sort((a, b) => b.startMs.compareTo(a.startMs));
    return List.unmodifiable(list);
  }

  RunRecord _visibleRecord(RunRecord record) =>
      !canAccessRoutes && record.routeSegments.isNotEmpty
          ? record.copyWith(routeSegments: const [])
          : record;

  RunRecord? runById(String id) {
    final record = _runs[id];
    return record == null ? null : _visibleRecord(record);
  }

  RunRecord? recordForEntry(String entryId) {
    final id = _reverse[entryId];
    return id == null ? null : runById(id);
  }

  RunRecord? findByFileSha(String fileSha256) {
    for (final r in _runs.values) {
      if (r.fileSha256 == fileSha256) return _visibleRecord(r);
    }
    return null;
  }

  RunRecord? findByFingerprint(String fingerprint) {
    for (final r in _runs.values) {
      if (r.fingerprint == fingerprint) return _visibleRecord(r);
    }
    return null;
  }

  /// Windows of runs whose History entry was deleted (link
  /// tombstoned): the workout-sync consult skips HC sessions
  /// whose window matches one of these (SPEC decision 3).
  List<({int startMs, int endMs})> tombstonedWindows() => [
        for (final r in _runs.values)
          if (r.isTombstoned) (startMs: r.startMs, endMs: r.endMs),
      ];

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  // ── Warm / owner binding (WorkoutSyncStore contract) ─────────

  Future<void> warmFromDisk({String? currentEmail}) async {
    if (_deletion.blocked && !await _deletion.ready()) return;
    final generation = _ownerGeneration;
    final expected = _normalizeEmail(currentEmail);
    if (_warmed) {
      if (currentEmail != null) await clearIfOwnerMismatch(currentEmail);
      return;
    }
    String? raw;
    try {
      raw = await _read(storageKey);
    } catch (_) {
      return; // stay unwarmed; persist stays gated (H1-04)
    }
    if (_deletion.blocked || generation != _ownerGeneration) return;
    if (raw == null || raw.isEmpty) {
      _slot.disposable = true;
      _warmed = true;
      if (expected != null) {
        _ownerEmail = expected;
        _verifiedOwnerForRoutes = expected;
        await _settle(expected, known: (value: raw, fence: null));
      }
      return;
    }
    Map<String, dynamic>? map;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) map = decoded;
    } catch (_) {
      map = null;
    }
    if (map == null) {
      _slot.disposable = true;
      _warmed = true;
      if (expected != null) {
        _ownerEmail = expected;
        _verifiedOwnerForRoutes = expected;
        await _settle(expected, known: (value: raw, fence: null));
      }
      return;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    final runsRaw = map['runs'];
    final hasData = runsRaw is Map && runsRaw.isNotEmpty;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || hasData)) {
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      _verifiedOwnerForRoutes = expected;
      await _settle(expected, known: (value: raw, fence: null));
      return;
    }
    _loadRuns(runsRaw, blobOwner);
    _ownerEmail = blobOwner;
    if (expected != null) {
        _ownerEmail = expected;
        _verifiedOwnerForRoutes = expected;
      }
    _warmLoadedUnownedData = _runs.isNotEmpty && _ownerEmail == null;
    _warmed = true;
    _changedRoutes();
  }

  /// Adds the stored runs to memory. A run already there is newer than
  /// its stored copy and wins.
  void _loadRuns(Object? runsRaw, String? blobOwner) {
    if (runsRaw is! Map) return;
    for (final entry in runsRaw.entries) {
      final record = RunRecord.fromJson(entry.value);
      if (record == null || _runs.containsKey(record.id)) continue;
      _runs[record.id] = blobOwner == null && record.routeSegments.isNotEmpty
          ? record.copyWith(routeSegments: const [])
          : record.copyWith(
              routeOwner: blobOwner, routeOwnerGeneration: _ownerGeneration,
            );
      final entryId = record.entryId;
      if (entryId != null && !record.isTombstoned) {
        _reverse[entryId] = record.id;
      }
    }
  }

  Future<void> _ensureWarmed() async {
    if (!_warmed) await warmFromDisk();
    final pending = _pendingSettle();
    if (pending != null) await pending;
  }

  /// Ownership enforcement — the sibling-store contract. Never
  /// throws. Returns true when a populated foreign/unowned store
  /// was dropped from memory; a foreign account's runs stay on disk
  /// under its own key.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    if (_deletion.blocked && !await _deletion.ready()) return false;
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    await _ensureWarmed();
    final hasData = _runs.isNotEmpty;
    if (_ownerEmail == expected) {
      final changed = _verifiedOwnerForRoutes != expected;
      _verifiedOwnerForRoutes = expected;
      if (changed) _changedRoutes();
      return false;
    }
    if (_ownerEmail == null && !hasData) {
      _ownerEmail = expected;
      _verifiedOwnerForRoutes = expected;
      _ownerGeneration++;
      final pending = _pendingSettle();
      if (pending != null) await pending;
      _changedRoutes();
      return false;
    }
    _resetMemory();
    _warmed = true;
    _ownerEmail = expected;
    _verifiedOwnerForRoutes = expected;
    await _settle(expected);
    _changedRoutes();
    return true;
  }

  /// Deletes only the departing account's locally retained workouts,
  /// from the active slot and from the key they wait under while
  /// another account is active.
  Future<bool> eraseDeletedAccount(String email) async {
    final owner = _normalizeEmail(email);
    if (owner == null) return false;
    final settling = _settling;
    if (settling != null) await settling;
    final erased = await _deletion.erase(
      owner: owner,
      currentOwner: _ownerEmail,
      resetMemory: _resetMemory,
      read: () => _read(storageKey),
      delete: () => _delete(storageKey),
      writeEmpty: () => _write(storageKey, ''),
    );
    return await _slot.forget(owner) && erased;
  }

  /// Wipes memory and the active account's runs on disk. Never throws.
  Future<void> clear() async {
    if (_deletion.blocked && !await _deletion.ready()) return;
    final departing = _ownerEmail;
    final verify = !_warmed;
    _resetMemory();
    _warmed = true;
    await _slot.release(departing, verify: verify);
  }

  /// Persists the current memory state. Returns false when the
  /// write failed (or the store never warmed) — callers that
  /// promised the user a stored run MUST surface that honestly
  /// (Juno §A: never a phantom import). Never throws.
  Future<bool> persist() async {
    if (!_warmed || _deletion.blocked) return false;
    final pending = _pendingSettle();
    if (pending != null) {
      final generation = _ownerGeneration;
      await pending;
      if (generation != _ownerGeneration || _deletion.blocked) return false;
    }
    // The slot may still hold another account's only copy.
    if (_slot.unsettled) return false;
    try {
      await _deletion.trackWrite(() => _write(
        storageKey,
        jsonEncode({
          'ownerEmail': _ownerEmail,
          'runs': {
            for (final e in _runs.entries) e.key: e.value.toJson(),
          },
        }),
      ));
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── Mutations ────────────────────────────────────────────────

  bool _routeWriteAllowed(RunRecord record) => record.routeSegments.isEmpty ||
      (canAccessRoutes &&
          (record._routeOwner == null || record._routeOwner == _ownerEmail) &&
          (record._routeOwnerGeneration == null ||
              record._routeOwnerGeneration == _ownerGeneration));

  /// Adds [record] and persists. The HR series is re-capped here
  /// (Juno §A hard cap): bpm > 0 only, downsampled to ≤512.
  /// Returns false — with memory rolled back — when the persist
  /// fails, so an import can never claim a run it did not store.
  Future<bool> addRun(RunRecord record) async {
    final startingGeneration = _ownerGeneration;
    await _ensureWarmed();
    if (_deletion.blocked || startingGeneration != _ownerGeneration) {
      return false;
    }
    if (!_routeWriteAllowed(record)) return false;
    final generation = _ownerGeneration;
    final capped = _boundedRecord(record, _ownerEmail, _ownerGeneration);
    final prior = _runs[capped.id];
    _runs[capped.id] = capped;
    final entryId = capped.entryId;
    if (entryId != null && !capped.isTombstoned) {
      _reverse[entryId] = capped.id;
    }
    final saved = await persist();
    if (generation != _ownerGeneration) return false;
    if (saved) {
      if (capped.routeSegments.isNotEmpty || prior?.routeSegments.isNotEmpty == true) {
        _changedRoutes();
      }
      return true;
    }
    // Roll back: the run is NOT stored.
    if (prior == null) {
      _runs.remove(capped.id);
    } else {
      _runs[capped.id] = prior;
    }
    if (entryId != null) _reverse.remove(entryId);
    if (prior?.entryId != null) _reverse[prior!.entryId!] = capped.id;
    return false;
  }

  /// Permanently removes only GPS from this workout. History, metrics,
  /// and heart-rate data are unchanged, and there is no GPS undo snapshot.
  Future<bool> removeRoute(String id) async {
    final startingGeneration = _ownerGeneration;
    await _ensureWarmed();
    if (_deletion.blocked || startingGeneration != _ownerGeneration) {
      return false;
    }
    if (!canAccessRoutes) return false;
    final prior = _runs[id];
    if (prior == null || prior.routeSegments.isEmpty) return false;
    final generation = _ownerGeneration;
    final updated = prior.withoutRoute();
    _runs[id] = updated;
    _changedRoutes();
    final saved = await persist();
    if (generation != _ownerGeneration) return false;
    if (saved) return true;
    if (identical(_runs[id], updated)) {
      _runs[id] = prior;
      _changedRoutes();
    }
    return false;
  }

  /// Removes the record for [id] and persists; returns the
  /// removed record (the Undo snapshot), or null when absent or
  /// the persist failed (record restored in that case).
  Future<RunRecord?> removeRun(String id) async {
    final startingGeneration = _ownerGeneration;
    await _ensureWarmed();
    if (_deletion.blocked || startingGeneration != _ownerGeneration) {
      return null;
    }
    final generation = _ownerGeneration;
    final prior = _runs[id];
    if (prior == null) return null;
    _runs.remove(id);
    if (prior.routeSegments.isNotEmpty) _changedRoutes();
    final entryId = prior.entryId;
    if (entryId != null) _reverse.remove(entryId);
    final saved = await persist();
    if (generation != _ownerGeneration) return null;
    if (saved) return prior;
    _runs[id] = prior;
    if (prior.routeSegments.isNotEmpty) _changedRoutes();
    if (entryId != null) _reverse[entryId] = id;
    return null;
  }

  /// Restores a record captured by [removeRun] / a delete
  /// snapshot (Undo). Returns the persist result; on a failed
  /// persist memory is rolled back to the prior state, so
  /// memory never claims a restore the durable blob lacks
  /// (Vera condition 2 — the persist-bool discipline).
  Future<bool> restoreRun(RunRecord record) async {
    final startingGeneration = _ownerGeneration;
    await _ensureWarmed();
    if (_deletion.blocked || startingGeneration != _ownerGeneration) {
      return false;
    }
    if (!_routeWriteAllowed(record)) return false;
    final generation = _ownerGeneration;
    record = _boundedRecord(record, _ownerEmail, _ownerGeneration);
    final prior = _runs[record.id];
    _runs[record.id] = record;
    final entryId = record.entryId;
    if (entryId != null && !record.isTombstoned) {
      _reverse[entryId] = record.id;
    }
    final saved = await persist();
    if (generation != _ownerGeneration) return false;
    if (saved) {
      if (record.routeSegments.isNotEmpty || prior?.routeSegments.isNotEmpty == true) {
        _changedRoutes();
      }
      return true;
    }
    // Roll back: the restore is NOT stored.
    if (prior == null) {
      _runs.remove(record.id);
    } else {
      _runs[record.id] = prior;
    }
    if (entryId != null) _reverse.remove(entryId);
    final priorEntryId = prior?.entryId;
    if (priorEntryId != null && !prior!.isTombstoned) {
      _reverse[priorEntryId] = record.id;
    }
    return false;
  }

  /// Sets (or replaces) the History-entry link on a record and
  /// persists. Returns the persist result.
  Future<bool> setEntryLink(
    String runId, {
    required String entryId,
    required RunEntryLinkState state,
  }) async {
    final startingGeneration = _ownerGeneration;
    await _ensureWarmed();
    if (_deletion.blocked || startingGeneration != _ownerGeneration) {
      return false;
    }
    final generation = _ownerGeneration;
    final prior = _runs[runId];
    if (prior == null) return false;
    final oldEntryId = prior.entryId;
    if (oldEntryId != null) _reverse.remove(oldEntryId);
    _runs[runId] = prior.copyWith(entryId: entryId, entryLinkState: state);
    _reverse[entryId] = runId;
    final saved = await persist();
    if (generation != _ownerGeneration) return false;
    if (saved) return true;
    _runs[runId] = prior;
    _reverse.remove(entryId);
    if (oldEntryId != null) _reverse[oldEntryId] = runId;
    return false;
  }

  /// Tombstones the entry link for [entryId] (the History delete
  /// hook): the record stays (Runs is the detail's home), marked
  /// tombstoned with its entry link dropped, so neither a
  /// re-upload nor a later HC sync recreates the entry. Returns
  /// the PRIOR record plus whether the tombstone PERSISTED, or
  /// null when the entry was never linked to a run. On a failed
  /// persist memory is rolled back to the prior record, so a
  /// `persisted: false` result means memory and disk both still
  /// hold the live link — the caller must not proceed as if the
  /// tombstone happened (Vera condition 2: a memory-only
  /// tombstone is lost on restart and reopens the HC-resurrection
  /// path the consult exists to close).
  Future<({RunRecord prior, bool persisted})?> tombstoneForEntry(
      String entryId) async {
    final startingGeneration = _ownerGeneration;
    await _ensureWarmed();
    if (_deletion.blocked || startingGeneration != _ownerGeneration) {
      return null;
    }
    final generation = _ownerGeneration;
    final runId = _reverse[entryId];
    if (runId == null) return null;
    final prior = _runs[runId];
    if (prior == null) return null;
    if (prior.isTombstoned) return (prior: prior, persisted: true);
    _runs[runId] = prior.copyWith(
      clearEntry: true,
      entryLinkState: RunEntryLinkState.tombstoned,
    );
    _reverse.remove(entryId);
    final saved = await persist();
    if (generation != _ownerGeneration) return null;
    if (saved) return (prior: prior, persisted: true);
    // Roll back: the tombstone is NOT stored.
    _runs[runId] = prior;
    _reverse[entryId] = runId;
    return (prior: prior, persisted: false);
  }

  /// Restores a record captured by [tombstoneForEntry] or
  /// [removeRun] exactly (delete-failure / Undo symmetry).
  /// Returns the persist result — false means the restore is
  /// not durable and memory was rolled back to match disk
  /// (Vera condition 2).
  Future<bool> restoreRecord(RunRecord prior) async {
    return restoreRun(prior);
  }
}

RunRecord _boundedRecord(RunRecord record, String? owner, int generation) {
  final hr = record.hrSeries;
  return record.copyWith(
    hrSeries: hr.length > kRunHrSeriesCap || hr.any((s) => s.bpm <= 0)
        ? downsampleHrForChart(validHrSamples(hr), kRunHrSeriesCap)
        : hr,
    routeSegments: compactRunRoute(record.routeSegments),
    routeOwner: owner,
    routeOwnerGeneration: generation,
  );
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
