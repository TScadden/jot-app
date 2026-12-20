/// Background Health Connect Sync (Dec 1, 2026, DESIGN §1) —
/// the per-day / per-type coverage store.
///
/// One encrypted JSON blob in FlutterSecureStorage under
/// [storageKey] (`hc-coverage-v1` — the shipped-binary marker),
/// owner-bound by normalized email with EXACTLY the sibling
/// stores' discipline (HealthHistoryStore / WorkoutSyncStore):
/// retained for the same account across logout, dropped when a
/// different account signs in, a transient storage read failure
/// leaves the store unwarmed with writes gated off (H1-04 part
/// B), and a populated blob adopted with no verified owner is
/// flagged [warmLoadedUnownedData] so owner-unverified callers
/// treat it as read-only.
///
/// Contents are operational metadata ONLY: per local day, per
/// capture type, the epoch ms of that type's last successful
/// read for that day (see hc_coverage.dart for the due rule that
/// consumes them), plus the most recent pass's diagnostics
/// record (counts only). No health values, no session content,
/// no exception text ever lands here.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/hc_coverage.dart';

class HcCoverageStore {
  static const String storageKey = 'hc-coverage-v1';

  static final HcCoverageStore instance = HcCoverageStore._internal();
  HcCoverageStore._internal();

  /// A fresh, non-singleton instance (the sibling stores'
  /// `.testInstance` pattern): tests inject one so seeded marks
  /// never leak across cases through the shared singleton.
  factory HcCoverageStore.testInstance() => HcCoverageStore._internal();

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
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
  }

  @visibleForTesting
  void debugReset() => _resetMemory();

  void _resetMemory() {
    _generation++;
    _marks.clear();
    _importTimes.clear();
    _ownerEmail = null;
    _lastPass = null;
    _warmed = false;
    _warmLoadedUnownedData = false;
    importRevision.value++;
  }

  /// date → type → last successful read epoch ms.
  final Map<String, Map<String, int>> _marks = {};

  HcPassDiagnostics? _lastPass;

  static const importTypes = {'sleep', 'restingHr', 'hrv', 'calories', 'spikeSummary'};
  final Map<String, int> _importTimes = {};
  final importRevision = ValueNotifier(0);

  static Map<String, int> _parseImportTimes(Object? raw) => raw is Map
      ? {
          for (final entry in raw.entries)
            if (importTypes.contains(entry.key) &&
                entry.value is int &&
                (entry.value as int) > 0 &&
                (entry.value as int) <= 8640000000000000)
              entry.key as String: entry.value as int,
        }
      : const {};

  /// Local receipts only: a checked but empty provider read is not an import.
  Map<String, int> importsFor(String? expectedOwner) {
    final owner = _normalizeEmail(expectedOwner);
    if (!_warmed || owner == null || owner != _ownerEmail) return const {};
    return Map.unmodifiable(_importTimes);
  }

  /// Picks up a completed background import without binding ownership or
  /// re-reading the health provider. Never adopts an unowned/foreign receipt.
  Future<void> refreshImportsFromDisk(String? expectedOwner) async {
    final owner = _normalizeEmail(expectedOwner);
    if (!_warmed || owner == null || owner != _ownerEmail) return;
    final generation = _generation;
    try {
      final raw = await _read(storageKey);
      if (raw == null || owner != _ownerEmail || generation != _generation) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || _normalizeEmail(decoded['ownerEmail']?.toString()) != owner) return;
      var changed = false;
      for (final entry in _parseImportTimes(decoded['lastImports']).entries) {
        if (entry.value <= (_importTimes[entry.key] ?? 0)) continue;
        _importTimes[entry.key] = entry.value;
        changed = true;
      }
      if (changed) importRevision.value++;
    } catch (_) {
      // The same-owner memory receipts remain valid if disk is unavailable.
    }
  }

  /// The most recent completed due-days pass's diagnostics
  /// (counts only), or null when no pass has recorded one.
  HcPassDiagnostics? get lastPass => _lastPass;

  bool _warmed = false;

  /// Whether a warm from disk has completed in this isolate.
  bool get isWarmed => _warmed;

  bool _warmLoadedUnownedData = false;

  /// True when the disk warm adopted populated data with no
  /// verified owner and the store is still unbound with data
  /// (the H1-04 state): a persist from this state would
  /// re-stamp `ownerEmail: null` over the blob, so an
  /// owner-unverified caller must treat the store as read-only.
  bool get warmLoadedUnownedData =>
      _warmLoadedUnownedData && _ownerEmail == null && _marks.isNotEmpty;

  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  void bindToAccount(String? email) {
    final normalized = _normalizeEmail(email);
    if (normalized == null || normalized == _ownerEmail) return;
    _importTimes.clear();
    _ownerEmail = normalized;
    importRevision.value++;
  }

  /// A deep, unmodifiable snapshot of the coverage marks
  /// (date → type → read ms) for the pure due computation.
  Map<String, Map<String, int>> get marks => {
        for (final e in _marks.entries) e.key: Map.unmodifiable(e.value),
      };

  /// The last successful read ms for one (day, type), or null.
  int? markFor(String date, String type) => _marks[date]?[type];

  // ── Warm / owner binding (sibling-store contract) ───────────

  /// Concurrent bootstrap and capture callers share one disk read.
  Future<void>? _warmInFlight;

  /// Cold-start warm from the disk blob. Never throws — a
  /// missing or corrupt blob starts empty. When [currentEmail]
  /// is known, a blob owned by a different account (or by no
  /// recorded account while carrying marks) is dropped exactly
  /// as the sibling stores do it. A storage READ failure is
  /// neither missing nor corrupt (H1-04 part B): the warm does
  /// not complete, the store stays unwarmed, and [persist]
  /// stays gated off. Concurrent calls share one attempt.
  Future<void> warmFromDisk({String? currentEmail}) {
    final inFlight = _warmInFlight;
    if (inFlight != null) return inFlight;
    late final Future<void> future;
    future = _warmFromDiskImpl(currentEmail: currentEmail).whenComplete(() {
      if (identical(_warmInFlight, future)) _warmInFlight = null;
    });
    _warmInFlight = future;
    return future;
  }

  Future<void> _warmFromDiskImpl({String? currentEmail}) async {
    final expected = _normalizeEmail(currentEmail);
    if (_warmed) {
      if (currentEmail != null) await clearIfOwnerMismatch(currentEmail);
      return;
    }
    String? raw;
    try {
      raw = await _read(storageKey);
    } catch (_) {
      return; // stay unwarmed; persist stays gated (see doc)
    }
    if (raw == null || raw.isEmpty) {
      if (expected != null) _ownerEmail = expected;
      _warmed = true;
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
      // Corrupt blob: provably unusable — same as missing.
      if (expected != null) _ownerEmail = expected;
      _warmed = true;
      return;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    final marksRaw = map['marks'];
    final importTimes = _parseImportTimes(map['lastImports']);
    final hasData = (marksRaw is Map && marksRaw.isNotEmpty) || importTimes.isNotEmpty;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || hasData)) {
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      try {
        await _chainDisk(() => _delete(storageKey));
      } catch (_) {}
      return;
    }
    if (marksRaw is Map) {
      for (final dayEntry in marksRaw.entries) {
        final date = dayEntry.key.toString();
        final perTypeRaw = dayEntry.value;
        if (perTypeRaw is! Map) continue;
        for (final typeEntry in perTypeRaw.entries) {
          final type = typeEntry.key.toString();
          // Parse validation re-admits only known types (the
          // Cusp discipline): a foreign type name never enters
          // the due computation.
          if (!kHcCoverageTypes.contains(type)) continue;
          final ms = typeEntry.value;
          if (ms is num) {
            (_marks[date] ??= {})[type] = ms.toInt();
          }
        }
      }
    }
    if (blobOwner != null) _importTimes.addAll(importTimes);
    _lastPass = HcPassDiagnostics.fromJson(map['lastPass']);
    _ownerEmail = blobOwner;
    if (expected != null) _ownerEmail = expected;
    _warmLoadedUnownedData = _marks.isNotEmpty && _ownerEmail == null;
    _warmed = true;
    if (_importTimes.isNotEmpty) importRevision.value++;
  }

  /// Coverage generation (RESUME round 3, Dec 9, 2026 —
  /// VERA-RESUME2 finding 3): bumped on every memory reset
  /// ([clear], an owner-mismatch drop, [debugReset]). A disk
  /// read pinned to an older generation belongs to a dead
  /// session and is dropped whole — even when the store was
  /// re-bound to the SAME account in between.
  int _generation = 0;

  /// PACKAGE RESUME round 3 (Dec 9, 2026): a generation-
  /// pinned, read-only snapshot of the DISK blob's coverage
  /// marks (the background isolate's capture marks land there
  /// while the app is away). Nothing is applied here — the
  /// resume chain (`adoptBackgroundCaptureFromDisk`) adopts
  /// marks through [adoptMarks], and only for the (day, type)
  /// pairs whose history values the foreground actually
  /// adopted or already agreed with.
  ///
  /// The owner AND the generation are captured at entry and
  /// re-validated after the (bounded, 2 s) read: a read that
  /// lands after a [clear] — even one followed by a
  /// same-account [bindToAccount] — or after an owner change
  /// returns null. Null on any failure. Never throws.
  Future<HcCoverageDiskMarks?> readMarksFromDisk() async {
    if (!_warmed || _ownerEmail == null) return null;
    final ownerAtEntry = _ownerEmail;
    final generationAtEntry = _generation;
    final String? raw;
    try {
      raw = await _read(storageKey)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
    if (_generation != generationAtEntry || _ownerEmail != ownerAtEntry) {
      return null;
    }
    if (raw == null || raw.isEmpty) return null;
    final Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      map = decoded;
    } catch (_) {
      return null;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    if (blobOwner == null || blobOwner != ownerAtEntry) return null;
    final marksRaw = map['marks'];
    if (marksRaw is! Map) return null;
    final marks = <String, Map<String, int>>{};
    for (final dayEntry in marksRaw.entries) {
      final date = dayEntry.key.toString();
      final perTypeRaw = dayEntry.value;
      if (perTypeRaw is! Map) continue;
      for (final typeEntry in perTypeRaw.entries) {
        final type = typeEntry.key.toString();
        if (!kHcCoverageTypes.contains(type)) continue;
        final ms = typeEntry.value;
        if (ms is! num) continue;
        (marks[date] ??= {})[type] = ms.toInt();
      }
    }
    return HcCoverageDiskMarks._(ownerAtEntry!, generationAtEntry, marks);
  }

  /// Adopts [snapshot]'s marks into memory, per (day, type)
  /// taking the LATER mark, but ONLY for pairs [certified]
  /// accepts (the resume chain passes the history adoption's
  /// certification: a mark is never adopted for a field whose
  /// disk value the foreground refused or never adopted —
  /// VERA-RESUME2 findings 1–2). Synchronous; re-validates the
  /// snapshot's owner and generation pin against the store
  /// first, so a snapshot from a dead session applies nothing.
  /// Marks only move forward. Memory only (the next mark
  /// persist carries them; the disk blob already holds them).
  /// Returns true when any mark advanced.
  bool adoptMarks(
    HcCoverageDiskMarks snapshot, {
    required bool Function(String date, String type) certified,
  }) {
    if (!_warmed ||
        _ownerEmail == null ||
        snapshot._owner != _ownerEmail ||
        snapshot._generation != _generation) {
      return false;
    }
    var changed = false;
    for (final dayEntry in snapshot._marks.entries) {
      final date = dayEntry.key;
      for (final typeEntry in dayEntry.value.entries) {
        final type = typeEntry.key;
        final ms = typeEntry.value;
        final current = _marks[date]?[type];
        if (current != null && ms <= current) continue;
        if (!certified(date, type)) continue;
        (_marks[date] ??= {})[type] = ms;
        changed = true;
      }
    }
    return changed;
  }

  Future<void> _ensureWarmed() async {
    if (!_warmed) await warmFromDisk();
  }

  /// An unwarmed store skips best-effort marks so the next pass can
  /// retry without overwriting the existing disk snapshot.
  bool get _readyToMark => _warmed;

  /// Ownership enforcement — the sibling-store contract.
  /// Never throws. Returns true when a populated foreign /
  /// unowned store was dropped.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    await _ensureWarmed();
    final hasData = _marks.isNotEmpty;
    if (_ownerEmail == expected) return false;
    if (_ownerEmail == null && !hasData) {
      _ownerEmail = expected;
      return false;
    }
    await clear();
    _ownerEmail = expected;
    return true;
  }

  // A pre-clear snapshot must reach disk before the clear's delete.
  Future<void> _diskChain = Future<void>.value();

  /// Ops submitted to [_diskChain] that have not finished yet.
  int _diskOpsPending = 0;

  Future<void> _chainDisk(Future<void> Function() operation) {
    Future<void> body() async {
      try {
        await operation();
      } catch (_) {
      } finally {
        _diskOpsPending--;
      }
    }

    // CI regressions fix (Dec 10, 2026) — see
    // HealthHistoryStore._chainDisk: an idle chain starts in the
    // caller's zone, never off a completed tail retained from an
    // earlier zone. Pending ops still serialize in submission order.
    final run = _diskOpsPending == 0
        ? Future<void>.microtask(body)
        : _diskChain.then((_) => body());
    _diskOpsPending++;
    _diskChain = run;
    return run;
  }

  /// Wipes memory + disk (logout / account-deletion hook).
  /// Never throws.
  Future<void> clear() async {
    _resetMemory();
    _warmed = true; // memory is authoritative-empty until next write
    await _chainDisk(() => _delete(storageKey));
  }

  /// Persists the current memory state. Never throws. Gated on
  /// a completed warm (H1-04 part B), exactly like the sibling
  /// stores: after a transient read failure the in-memory image
  /// may be incomplete, and writing it would erase marks the
  /// failed read never loaded.
  Future<void> persist() async {
    if (!_warmed) return;
    try {
      final dates = _marks.keys.toList()..sort();
      final payload = jsonEncode({
        'ownerEmail': _ownerEmail,
        'marks': {
          for (final d in dates)
            d: {
              for (final e in (_marks[d]!.entries.toList()
                    ..sort((a, b) => a.key.compareTo(b.key))))
                e.key: e.value,
            },
        },
        if (_lastPass != null) 'lastPass': _lastPass!.toJson(),
        if (_ownerEmail != null && _importTimes.isNotEmpty)
          'lastImports': _importTimes,
      });
      await _chainDisk(() => _write(storageKey, payload));
    } catch (_) {
      // Memory stays; disk just won't have this refresh.
    }
  }

  // ── Mutations ────────────────────────────────────────────────

  /// Marks (day, type) pairs as successfully read at [readAtMs]
  /// and persists. A mark only ever moves FORWARD (max of the
  /// existing mark and [readAtMs]): a successful read proves
  /// coverage as of its own time, and an out-of-order clock must
  /// never un-close a day a later read already closed. Dates
  /// older than the prune floor (the widest window, DESIGN §2)
  /// are dropped on the way in, and stored dates that age past
  /// the floor are pruned in the same write. Never throws.
  /// Skipped entirely (days stay due) while the store is
  /// unwarmed — see [_readyToMark].
  Future<void> markRead({
    required Iterable<String> dates,
    required String type,
    required int readAtMs,
    required DateTime now,
    int? importedAtMs,
  }) async {
    if (!_readyToMark) return;
    final floor = hcPruneFloor(now: now);
    var changed = false;
    for (final date in dates) {
      if (date.compareTo(floor) < 0) continue;
      final perType = _marks[date] ??= {};
      final existing = perType[type];
      if (existing == null || readAtMs > existing) {
        perType[type] = readAtMs;
        changed = true;
      }
    }
    // Prune beyond the widest window (DESIGN §2).
    final stale = _marks.keys.where((d) => d.compareTo(floor) < 0).toList();
    for (final d in stale) {
      _marks.remove(d);
      changed = true;
    }
    final importTime = importedAtMs ?? 0;
    final didImport = _ownerEmail != null &&
        importTypes.contains(type) &&
        importTime > (_importTimes[type] ?? 0);
    if (didImport) {
      _importTimes[type] = importTime;
      importRevision.value++;
    }
    if (changed || didImport) await persist();
  }

  /// Records one completed pass's diagnostics (counts only)
  /// and persists. Never throws (goes through [persist]).
  /// Same warm gate as [markRead]: an unwarmed store skips
  /// the record rather than blocking the pass on a warm.
  Future<void> recordPass(HcPassDiagnostics diagnostics) async {
    if (!_readyToMark) return;
    _lastPass = diagnostics;
    await persist();
  }
}

/// A generation-pinned snapshot of the DISK coverage marks
/// ([HcCoverageStore.readMarksFromDisk]); applied only through
/// [HcCoverageStore.adoptMarks], which re-validates the pin.
class HcCoverageDiskMarks {
  HcCoverageDiskMarks._(this._owner, this._generation, this._marks);

  final String _owner;
  final int _generation;
  final Map<String, Map<String, int>> _marks;

  /// The disk mark for one (day, type), or null.
  int? markFor(String date, String type) => _marks[date]?[type];
}
