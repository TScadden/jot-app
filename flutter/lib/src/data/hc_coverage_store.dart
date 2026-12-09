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

import 'package:flutter/foundation.dart' show visibleForTesting;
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
    _marks.clear();
    _ownerEmail = null;
    _lastPass = null;
    _warmed = false;
    _warmLoadedUnownedData = false;
  }

  /// date → type → last successful read epoch ms.
  final Map<String, Map<String, int>> _marks = {};

  HcPassDiagnostics? _lastPass;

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
    if (normalized != null) _ownerEmail = normalized;
  }

  /// A deep, unmodifiable snapshot of the coverage marks
  /// (date → type → read ms) for the pure due computation.
  Map<String, Map<String, int>> get marks => {
        for (final e in _marks.entries) e.key: Map.unmodifiable(e.value),
      };

  /// The last successful read ms for one (day, type), or null.
  int? markFor(String date, String type) => _marks[date]?[type];

  // ── Warm / owner binding (sibling-store contract) ───────────

  /// An in-flight warm, shared by concurrent callers: the
  /// capture pass starts its warm without blocking its first
  /// read on the storage round trip, and the mark/persist paths
  /// join the SAME attempt through [_ensureWarmed] instead of
  /// issuing a second read.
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
    final hasData = marksRaw is Map && marksRaw.isNotEmpty;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || hasData)) {
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      try {
        await _delete(storageKey);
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
    _lastPass = HcPassDiagnostics.fromJson(map['lastPass']);
    _ownerEmail = blobOwner;
    if (expected != null) _ownerEmail = expected;
    _warmLoadedUnownedData = _marks.isNotEmpty && _ownerEmail == null;
    _warmed = true;
  }

  /// PACKAGE RESUME revision (Dec 9, 2026): merge the
  /// disk blob's coverage marks into memory, per
  /// (day, type) taking the LATER mark. The background
  /// isolate's capture marks land in this blob while the
  /// app is away; without this, the foreground's coverage
  /// stays stale after a resume and an in-flight union can
  /// overwrite a field the background already finalized
  /// (VERA-RESUME finding 4 — with the mark adopted, the
  /// union's mutation-time finality guard protects the
  /// adopted field). Marks only ever move forward and the
  /// merge is owner-checked, so adoption cannot roll
  /// anything back. Bounded read; quiet no-op on any
  /// failure. Returns true when any mark advanced.
  Future<bool> refreshMarksFromDisk() async {
    if (!_warmed || _ownerEmail == null) return false;
    final String? raw;
    try {
      raw = await _read(storageKey)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return false;
    }
    if (raw == null || raw.isEmpty) return false;
    final Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return false;
      map = decoded;
    } catch (_) {
      return false;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    if (blobOwner == null || blobOwner != _ownerEmail) return false;
    final marksRaw = map['marks'];
    if (marksRaw is! Map) return false;
    var changed = false;
    for (final dayEntry in marksRaw.entries) {
      final date = dayEntry.key.toString();
      final perTypeRaw = dayEntry.value;
      if (perTypeRaw is! Map) continue;
      for (final typeEntry in perTypeRaw.entries) {
        final type = typeEntry.key.toString();
        if (!kHcCoverageTypes.contains(type)) continue;
        final ms = typeEntry.value;
        if (ms is! num) continue;
        final current = _marks[date]?[type];
        if (current == null || ms.toInt() > current) {
          (_marks[date] ??= {})[type] = ms.toInt();
          changed = true;
        }
      }
    }
    return changed;
  }

  Future<void> _ensureWarmed() async {
    if (!_warmed) await warmFromDisk();
  }

  /// The mark/record paths' warm gate: fail-open, never
  /// blocking. Marking is best-effort by design (an unmarked
  /// day simply stays due and is re-read next pass), so a
  /// capture must never wait on a warm whose storage read is
  /// slow — or, in a wedged-channel environment, never lands
  /// at all. Marks applied over an unloaded blob would be
  /// clobbered by the warm's load (and must never persist
  /// over it, H1-04), so an unwarmed store SKIPS the mark
  /// entirely. Warming is owned by the bootstrap, the
  /// background runner's warm seam, and the pass head, which
  /// starts (but does not await) a warm on every pass — on a
  /// real device the warm lands long before the first leg
  /// finishes reading, so marks apply from the first pass.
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

  /// Wipes memory + disk (logout / account-deletion hook).
  /// Never throws.
  Future<void> clear() async {
    _resetMemory();
    _warmed = true; // memory is authoritative-empty until next write
    try {
      await _delete(storageKey);
    } catch (_) {}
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
      await _write(
        storageKey,
        jsonEncode({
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
        }),
      );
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
    if (changed) await persist();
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
