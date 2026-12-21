import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';

String timingDayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Compact, device-local counts from the complete event segmentation of
/// one successful capture read, not the top-five peak-ranked subset.
/// "Clean" means the read landed cleanly, not that the person had
/// continuous heart-rate recording throughout every clock hour.
class SpikeCaptureTimingDay {
  final String date;
  final int dayStartMs;
  final int dayEndMs;
  final int throughMs;
  final int capturedAtMs;
  final List<int> hourStarts;

  const SpikeCaptureTimingDay._({
    required this.date,
    required this.dayStartMs,
    required this.dayEndMs,
    required this.throughMs,
    required this.capturedAtMs,
    required this.hourStarts,
  });

  int get eventCount => hourStarts.fold<int>(0, (a, b) => a + b);

  /// Exclude a row if the device's local day boundaries have moved (for
  /// example, after travel). Do not reinterpret captured clock buckets.
  bool matchesLocalDay(DateTime day) =>
      date == timingDayKey(day) &&
      dayStartMs == DateTime(day.year, day.month, day.day).millisecondsSinceEpoch &&
      dayEndMs == DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;

  static SpikeCaptureTimingDay? fromStarts({
    required DateTime day,
    required int throughMs,
    required int capturedAtMs,
    required List<int> starts,
  }) {
    final date = timingDayKey(day);
    final startMs = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
    final endMs = DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;
    if (throughMs <= startMs || throughMs > endMs ||
        capturedAtMs < throughMs) {
      return null;
    }
    final hours = List.filled(24, 0);
    for (final start in starts) {
      // Do not certify a partial/inconsistent bucket set.
      if (start < startMs || start >= endMs || start > throughMs) return null;
      final local = DateTime.fromMillisecondsSinceEpoch(start);
      if (timingDayKey(local) != date) return null;
      hours[local.hour]++;
    }
    return SpikeCaptureTimingDay._(
      date: date, dayStartMs: startMs, dayEndMs: endMs,
      throughMs: throughMs, capturedAtMs: capturedAtMs,
      hourStarts: List.unmodifiable(hours),
    );
  }

  Map<String, dynamic> toJson() => {
    'date': date,
    'dayStartMs': dayStartMs,
    'dayEndMs': dayEndMs,
    'throughMs': throughMs,
    'capturedAtMs': capturedAtMs,
    'hourStarts': hourStarts,
  };

  static SpikeCaptureTimingDay? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final date = raw['date'];
    final start = raw['dayStartMs'];
    final end = raw['dayEndMs'];
    final through = raw['throughMs'];
    final capture = raw['capturedAtMs'];
    final hours = raw['hourStarts'];
    if (date is! String || start is! int || end is! int ||
        through is! int || capture is! int || hours is! List ||
        hours.length != 24 || hours.any((e) => e is! int || e < 0) ||
        start >= end || through <= start || through > end ||
        capture < through) {
      return null;
    }
    return SpikeCaptureTimingDay._(
      date: date, dayStartMs: start, dayEndMs: end,
      throughMs: through, capturedAtMs: capture,
      hourStarts: List.unmodifiable(hours.cast<int>()),
    );
  }
}

/// Separate local encrypted cache: not part of biometrics sync payload,
/// raw samples, or the top-five persisted event contract. The auth/session
/// commit lock fences every read and merge across isolates. A failed write
/// only loses this optional derived view, never health capture or history.
class SpikeCaptureTimingStore {
  static final instance = SpikeCaptureTimingStore();
  static const storageKey = 'spike_capture_timing_v1';
  static const _version = 1;
  static const _retentionDays = 30;
  final FlutterSecureStorage _storage;

  SpikeCaptureTimingStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  static Future<PatternsCacheEpoch?> captureForOwner(String owner) async {
    try {
      final epoch = await PatternsCacheSession.capture();
      return epoch?.owner == owner ? epoch : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, SpikeCaptureTimingDay>> _readForOwner(String owner) async {
    final raw = await _storage.read(key: storageKey);
    if (raw == null) return {};
    final map = jsonDecode(raw);
    if (map is! Map || map['version'] != _version ||
        map['owner'] != owner || map['days'] is! List) {
      return {};
    }
    final rows = <String, SpikeCaptureTimingDay>{};
    for (final rawDay in map['days'] as List) {
      final day = SpikeCaptureTimingDay.fromJson(rawDay);
      if (day != null) rows[day.date] = day;
    }
    return rows;
  }

  Future<Map<String, SpikeCaptureTimingDay>?> readForEpoch(
      PatternsCacheEpoch epoch) async {
    try {
      return await PatternsCacheSession.read<Map<String, SpikeCaptureTimingDay>?>((current) async {
        if (current != epoch || current.owner == null) return null;
        return _readForOwner(current.owner!);
      });
    } catch (_) {
      return null;
    }
  }

  Future<void> recordBatch(PatternsCacheEpoch epoch,
      List<SpikeCaptureTimingDay> days, {required DateTime now}) async {
    final owner = epoch.owner;
    if (owner == null || days.isEmpty) return;
    try {
      await PatternsCacheSession.runIfCurrent(epoch, () async {
        final recent = {
          for (var i = 0; i < _retentionDays; i++)
            timingDayKey(DateTime(now.year, now.month, now.day - i)),
        };
        final rows = await _readForOwner(owner);
        rows.removeWhere((date, _) => !recent.contains(date));
        for (final day in days) {
          if (!recent.contains(day.date)) continue;
          final existing = rows[day.date];
          if (existing == null || day.capturedAtMs >= existing.capturedAtMs) {
            rows[day.date] = day;
          }
        }
        await _storage.write(key: storageKey, value: jsonEncode({
          'version': _version, 'owner': owner,
          'days': [for (final row in rows.values) row.toJson()],
        }));
      });
    } catch (_) {}
  }
}
