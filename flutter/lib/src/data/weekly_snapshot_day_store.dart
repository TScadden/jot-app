import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'weekly_snapshot.dart';

/// Weekly Snapshot local rolling cache (founder bug package, Dec 8,
/// 2026) — the per-day snapshot value store.
///
/// Why this exists (ACCEPTANCE.md in build-weekly-snapshot-cache):
/// Home's Weekly Snapshot had no persisted source. Every cold open
/// waited on a Health Connect range read contending with the
/// history capture, and a load that outlived the card's 30 s
/// empty-state delay — or a range read that failed — painted
/// "Not enough sleep data yet" while the header pill showed last
/// night's sleep. A past day's snapshot values never change, so
/// this store keeps them locally (the HeartDayDetailStore pattern,
/// VC 100250) and the card paints from it instantly.
///
/// Scope: the four Health Connect metrics — Sleep Hours (minutes),
/// Resting Heart Rate (bpm), HR Spikes (count), Active Calories
/// (kcal). The server-backed metrics (Logs, Habit Completion,
/// Morning Score, Blood Pressure's manual half) can change for a
/// past day after the fact (a backdated entry), so they are not
/// immutable and stay on their own load path.
///
/// Rolling window: today plus the six prior calendar days — the
/// days the card renders. Older days are pruned.
///
/// Two kinds of entry per (metric, day):
/// - LIVE (provisional): today's value from today's live read. It
///   paints instantly on the next open but stays re-readable; a
///   past day still holding a live value is re-read once the day is
///   over, which is how rollover finalizes yesterday.
/// - FINAL: a past day's value from a clean read that ran after the
///   day ended. A final day is never recomputed from Health Connect
///   again and is never overwritten.
///
/// Zero rule (standing): a 0, a negative, a missing value or a
/// failed read is NEVER stored — the write boundary drops it. A day
/// whose reads failed stays genuinely missing (fillable later),
/// never a stored zero and never a stored "no data" verdict.
///
/// Owner-bound like every other health store: one JSON file under
/// the app support directory carries the account's email stamp; a
/// different (or unrecorded) owner at sign-in drops everything.
class WeeklySnapshotDayStore extends ChangeNotifier {
  static final WeeklySnapshotDayStore instance = WeeklySnapshotDayStore._();

  WeeklySnapshotDayStore._();

  /// A fresh, non-singleton instance: tests inject one so stored
  /// days never leak across cases.
  factory WeeklySnapshotDayStore.testInstance() => WeeklySnapshotDayStore._();

  /// Today + the six prior days the card renders.
  static const int windowDays = 7;

  /// Persisted format stamp.
  static const String formatMarker = 'weekly_snapshot_days_v1';

  /// The metrics this store holds.
  static const Set<SnapshotMetric> storedMetrics = {
    SnapshotMetric.sleepHours,
    SnapshotMetric.restingHeartRate,
    SnapshotMetric.hrSpikes,
    SnapshotMetric.calories,
  };

  static bool covers(SnapshotMetric metric) => storedMetrics.contains(metric);

  /// The write-boundary zero rule: only a real, positive value is a
  /// day's value.
  static bool isStorable(int? value) => value != null && value > 0;

  // --- Injectable IO (tests substitute an in-memory file) ---
  Future<String?> Function() _readFile = () async {
    final f = await _file();
    if (f == null || !await f.exists()) return null;
    return f.readAsString();
  };
  Future<void> Function(String json) _writeFile = (json) async {
    final f = await _file();
    if (f == null) return;
    await f.parent.create(recursive: true);
    await f.writeAsString(json, flush: true);
  };
  Future<void> Function() _deleteFile = () async {
    final f = await _file();
    if (f != null && await f.exists()) await f.delete();
  };

  static Future<File?> _file() async {
    try {
      final support = await getApplicationSupportDirectory();
      return File('${support.path}/$formatMarker.json');
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  void debugSetIO({
    required Future<String?> Function() read,
    required Future<void> Function(String json) write,
    required Future<void> Function() delete,
  }) {
    _readFile = read;
    _writeFile = write;
    _deleteFile = delete;
  }

  @visibleForTesting
  void debugReset() {
    _days.clear();
    _ownerEmail = null;
    _warmed = false;
    _warming = null;
    _writeChain = Future.value();
  }

  final Map<SnapshotMetric, Map<String, WeeklySnapshotDayValue>> _days = {};
  String? _ownerEmail;
  bool _warmed = false;
  Future<void>? _warming;
  Future<void> _writeChain = Future.value();

  /// Bumped by every wipe: a warm that read the file before a wipe
  /// landed must not repopulate memory with the wiped values.
  int _wipeEpoch = 0;

  bool get isWarmed => _warmed;
  String? get ownerEmail => _ownerEmail;

  /// The tail of the serialized disk-write chain. Writes are
  /// fire-and-forget for callers; tests await this to observe the
  /// disk state deterministically.
  Future<void> get pendingWrites => _writeChain;

  static String? _normEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// Local calendar day, `YYYY-MM-DD`.
  static String dateStrOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// The oldest day the window keeps — calendar construction, never
  /// epoch stepping (DST-safe).
  static String _windowStart(DateTime now) =>
      dateStrOf(DateTime(now.year, now.month, now.day - (windowDays - 1)));

  static final RegExp _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// Synchronous memory read — no warm, no disk.
  WeeklySnapshotDayValue? peek(SnapshotMetric metric, String dateStr) =>
      _days[metric]?[dateStr];

  /// True when [dateStr]'s value for [metric] is final.
  bool isFinal(SnapshotMetric metric, String dateStr) =>
      _days[metric]?[dateStr]?.finalized ?? false;

  /// The stored values for [metric] over [dates] (absent days are
  /// absent — never zero-filled).
  Map<String, int> valuesFor(SnapshotMetric metric, Iterable<String> dates) {
    final byDay = _days[metric];
    if (byDay == null) return const {};
    return {
      for (final d in dates)
        if (byDay[d] != null) d: byDay[d]!.value,
    };
  }

  /// Records today's LIVE value for [metric]. Dropped (returns
  /// false) when the value is not storable, the day already holds a
  /// final value, or nothing changed.
  bool recordLive(
    SnapshotMetric metric,
    String dateStr,
    int? value, {
    DateTime? now,
  }) {
    if (!covers(metric) || !isStorable(value)) return false;
    if (!_datePattern.hasMatch(dateStr)) return false;
    final at = now ?? DateTime.now();
    if (dateStr.compareTo(_windowStart(at)) < 0) return false;
    final byDay = _days.putIfAbsent(metric, () => {});
    final existing = byDay[dateStr];
    if (existing != null && (existing.finalized || existing.value == value)) {
      return false;
    }
    byDay[dateStr] = WeeklySnapshotDayValue(value: value!, finalized: false);
    _afterWrite(at);
    return true;
  }

  /// Finalizes a PAST day's value for [metric]. Today never
  /// finalizes (it can still change); a final day is never
  /// overwritten; a non-storable value is dropped and the day stays
  /// missing. Returns true when the day was finalized.
  bool finalizeDay(
    SnapshotMetric metric,
    String dateStr,
    int? value, {
    DateTime? now,
  }) {
    if (!covers(metric) || !isStorable(value)) return false;
    if (!_datePattern.hasMatch(dateStr)) return false;
    final at = now ?? DateTime.now();
    if (dateStr.compareTo(dateStrOf(at)) >= 0) return false;
    if (dateStr.compareTo(_windowStart(at)) < 0) return false;
    final byDay = _days.putIfAbsent(metric, () => {});
    if (byDay[dateStr]?.finalized ?? false) return false;
    byDay[dateStr] = WeeklySnapshotDayValue(value: value!, finalized: true);
    _afterWrite(at);
    return true;
  }

  void _afterWrite(DateTime now) {
    _prune(now);
    unawaited(_persist());
    notifyListeners();
  }

  void _prune(DateTime now) {
    final start = _windowStart(now);
    for (final byDay in _days.values) {
      byDay.removeWhere((d, _) => d.compareTo(start) < 0);
    }
    _days.removeWhere((_, byDay) => byDay.isEmpty);
  }

  /// Loads the persisted window once. Owner enforcement mirrors the
  /// other health stores: a file recorded under a different account
  /// is wiped, never served. Concurrent callers share one warm.
  Future<void> warmFromDisk({String? currentEmail}) {
    if (_warmed) {
      return currentEmail == null
          ? Future.value()
          : clearIfOwnerMismatch(currentEmail);
    }
    return _warming ??= _warm(currentEmail);
  }

  /// Warm without an account hint (the repository's load path; the
  /// app-start warm and the sign-in hooks carry the owner).
  Future<void> ensureWarm() => warmFromDisk();

  Future<void> _warm(String? currentEmail) async {
    final email = _normEmail(currentEmail);
    final epoch = _wipeEpoch;
    try {
      final raw = await _readFile();
      if (epoch != _wipeEpoch) return;
      if (raw == null) {
        if (email != null) _ownerEmail ??= email;
        return;
      }
      final map = jsonDecode(raw);
      if (map is! Map || map['format'] != formatMarker) return;
      final storedOwner = _normEmail(map['ownerEmail'] as String?);
      if (email != null && storedOwner != email) {
        // A different account's week — or an unrecorded owner —
        // is dropped, never served.
        _ownerEmail = email;
        unawaited(_deleteQueued());
        return;
      }
      _ownerEmail = email ?? storedOwner;
      final days = map['days'];
      if (days is Map) {
        for (final metric in storedMetrics) {
          final perMetric = days[metric.stableKey];
          if (perMetric is! Map) continue;
          for (final e in perMetric.entries) {
            final date = e.key;
            final entry = e.value;
            if (date is! String || !_datePattern.hasMatch(date)) continue;
            if (entry is! List || entry.length < 2) continue;
            final v = entry[0];
            final f = entry[1];
            if (v is! num || v.toInt() != v || !isStorable(v.toInt())) {
              continue;
            }
            // Memory wins over disk: a write that landed while the
            // warm was in flight is newer than the file.
            _days
                .putIfAbsent(metric, () => {})
                .putIfAbsent(
                  date,
                  () => WeeklySnapshotDayValue(
                    value: v.toInt(),
                    finalized: f == 1,
                  ),
                );
          }
        }
      }
      _prune(DateTime.now());
    } catch (_) {
      // A failed warm leaves memory as it is; the load path refills.
    } finally {
      _warmed = true;
      _warming = null;
      if (_days.isNotEmpty) notifyListeners();
    }
  }

  /// Binds the store to [email] when unbound.
  void bindToAccount(String? email) {
    final e = _normEmail(email);
    if (e != null && _ownerEmail == null) _ownerEmail = e;
  }

  /// Sign-in ownership enforcement (parity with the other health
  /// stores): values bound to a different account — or held with no
  /// recorded owner — are dropped and the new account is bound.
  Future<void> clearIfOwnerMismatch(String? currentEmail) async {
    final email = _normEmail(currentEmail);
    if (email == null) return;
    if (_ownerEmail == email) return;
    if (_ownerEmail == null && _days.isEmpty) {
      _ownerEmail = email;
      return;
    }
    _wipeEpoch++;
    _days.clear();
    _ownerEmail = email;
    notifyListeners();
    await _deleteQueued();
  }

  /// Drops every value in memory and on disk (session expiry,
  /// logout, account deletion). Never throws.
  Future<void> clear() async {
    _wipeEpoch++;
    _days.clear();
    _ownerEmail = null;
    _warmed = true; // memory is authoritative-empty until next write
    notifyListeners();
    await _deleteQueued();
  }

  Future<void> _deleteQueued() {
    final task = _writeChain.then((_) async {
      try {
        await _deleteFile();
      } catch (_) {}
    });
    _writeChain = task;
    return task;
  }

  Future<void> _persist() {
    final task = _writeChain.then((_) async {
      try {
        await _writeFile(
          jsonEncode({
            'format': formatMarker,
            'ownerEmail': _ownerEmail,
            'days': {
              for (final e in _days.entries)
                e.key.stableKey: {
                  for (final d in e.value.entries)
                    d.key: [d.value.value, d.value.finalized ? 1 : 0],
                },
            },
          }),
        );
      } catch (_) {
        // A failed persist loses only the local copy; the load path
        // remains the fallback.
      }
    });
    _writeChain = task;
    return task;
  }
}

/// One stored day value for one metric. [value] is always > 0.
class WeeklySnapshotDayValue {
  final int value;
  final bool finalized;

  const WeeklySnapshotDayValue({required this.value, required this.finalized});
}
