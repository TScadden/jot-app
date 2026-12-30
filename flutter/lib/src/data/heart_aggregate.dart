import 'package:flutter/foundation.dart' show listEquals;

import 'health_data.dart';

/// A completed acquisition can trail the device clock by one ordinary
/// capture interval. The interval is not permission to bridge gaps.
const Duration heartCoverageFreshnessSlack = Duration(minutes: 30);

/// An immutable summary calculated from the exact clean prefix of a
/// local civil day. A late request must re-evaluate freshness with its
/// own clock; a cached flag or a read's completion time is not evidence.
/// Neither count nor detail fields are exposed when coverage is unknown
/// or insufficient.
class CoveredHeartAggregate {
  final String dateStr;
  final int dayStartMs;
  final int dayEndMs;
  final int coveredThroughMs;
  final DailyHrSpikeSummary? _summary;

  const CoveredHeartAggregate._(this._summary, {
    required this.dateStr,
    required this.dayStartMs,
    required this.dayEndMs,
    required this.coveredThroughMs,
  });

  /// `readFromMs` must be the beginning of the actual contiguous prefix
  /// (or a merged prefix with explicit continuity proof). A delta that
  /// starts later is not independently complete. Null coverage, invalid
  /// bounds, and malformed dates fail closed. Samples after the clean
  /// prefix can still be charted elsewhere but do not enter this value.
  static CoveredHeartAggregate? fromCleanPrefix({
    required String dateStr,
    required int? readFromMs,
    required int? coveredThroughMs,
    required List<HrSample> samples,
  }) {
    final day = DateTime.tryParse(dateStr);
    if (day == null || dateStr !=
        '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}') {
      return null;
    }
    final start = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
    final end = DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;
    final through = coveredThroughMs;
    if (readFromMs != start || through == null ||
        through <= start || through > end) {
      return null;
    }
    final prefix = samples.where((sample) =>
        sample.timeMs >= start && sample.timeMs < through).toList();
    return CoveredHeartAggregate._(
      computeDailyHrSpikeSummary(prefix),
      dateStr: dateStr,
      dayStartMs: start,
      dayEndMs: end,
      coveredThroughMs: through,
    );
  }

  bool isCompleteAt(DateTime now) {
    final atMs = now.millisecondsSinceEpoch;
    if (atMs < dayStartMs) return false;
    if (atMs >= dayEndMs) return coveredThroughMs == dayEndMs;
    // Reject a watermark from the future. It cannot prove an
    // acquisition at the earlier instant (including clock rollback).
    if (coveredThroughMs > atMs) return false;
    return atMs - coveredThroughMs <=
        heartCoverageFreshnessSlack.inMilliseconds;
  }

  /// Null for insufficient evidence OR no valid samples. An actual
  /// sampled day with no spikes returns a real zero, not null.
  DailyHrSpikeSummary? summaryAt(DateTime now) =>
      isCompleteAt(now) ? _summary : null;  
  /// Retain an independently verified prefix when an unproven
  /// legacy row arrives. Prefer the longer verified prefix, with
  /// incoming values winning ties. This does not certify the raw row.
  static CoveredHeartAggregate? latest(
      CoveredHeartAggregate? held, CoveredHeartAggregate? incoming) {
    if (incoming == null) return held;
    if (held == null || incoming.coveredThroughMs >= held.coveredThroughMs) {
      return incoming;
    }
    return held;
  }

  /// Compact owner-bound cache payload. This preserves the exact
  /// aggregate and its proof together, never a timestamp pulled
  /// from another row. Raw samples are not duplicated here.
  Map<String, dynamic> toJson() => {
    'version': 1,
    'date': dateStr,
    'startMs': dayStartMs,
    'endMs': dayEndMs,
    'throughMs': coveredThroughMs,
    if (_summary != null) 'summary': {
      'count': _summary.spikeCount,
      'max': _summary.maxBpm,
      'maxAtMs': _summary.maxAtMs,
      'over100': _summary.minutesOver100,
      'over120': _summary.minutesOver120,
      'events': _summary.spikeEvents.map((event) => event.toJson()).toList(),
    },
  };

  static CoveredHeartAggregate? fromJson(dynamic raw) {
    if (raw is! Map || raw['version'] != 1 ||
        raw['date'] is! String || raw['startMs'] is! int ||
        raw['endMs'] is! int || raw['throughMs'] is! int) {
      return null;
    }
    final date = raw['date'] as String;
    final start = raw['startMs'] as int;
    final end = raw['endMs'] as int;
    final through = raw['throughMs'] as int;
    // Reuse the civil-day and explicit-prefix validation. A timezone
    // change makes old civil-day evidence ineligible for reuse.
    final proof = fromCleanPrefix(dateStr: date, readFromMs: start,
        coveredThroughMs: through, samples: const []);
    if (proof == null || proof.dayEndMs != end) return null;
    final rawSummary = raw['summary'];
    if (rawSummary == null) return proof;
    if (rawSummary is! Map) return null;
    final count = rawSummary['count'];
    final max = rawSummary['max'];
    final maxAt = rawSummary['maxAtMs'];
    final over100 = rawSummary['over100'];
    final over120 = rawSummary['over120'];
    final rawEvents = rawSummary['events'];
    if (count is! int || count < 0 || max is! int || max <= 0 ||
        maxAt is! int || maxAt < start || maxAt >= through ||
        over100 is! int || over100 < 0 ||
        over120 is! int || over120 < 0 ||
        rawEvents is! List || rawEvents.length > 5) {
      return null;
    }
    final events = <HrSpikeEvent>[];
    for (final rawEvent in rawEvents) {
      final event = HrSpikeEvent.fromJson(rawEvent);
      if (event == null || event.startMs < start ||
          event.startMs >= through) {
        return null;
      }
      events.add(event);
    }
    return CoveredHeartAggregate._(DailyHrSpikeSummary(
      spikeCount: count, maxBpm: max, maxAtMs: maxAt,
      minutesOver100: over100, minutesOver120: over120,
      spikeEvents: List.unmodifiable(events),
    ), dateStr: date, dayStartMs: start, dayEndMs: end,
       coveredThroughMs: through);
  }

  // The compact aggregate is occasionally compared by the owner-bound
  // store's dirty tracking. Compare data, not reference identity.
  @override
  bool operator ==(Object other) =>
      other is CoveredHeartAggregate &&
      dateStr == other.dateStr &&
      dayStartMs == other.dayStartMs &&
      dayEndMs == other.dayEndMs &&
      coveredThroughMs == other.coveredThroughMs &&
      _summary?.spikeCount == other._summary?.spikeCount &&
      _summary?.maxBpm == other._summary?.maxBpm &&
      _summary?.maxAtMs == other._summary?.maxAtMs &&
      _summary?.minutesOver100 == other._summary?.minutesOver100 &&
      _summary?.minutesOver120 == other._summary?.minutesOver120 &&
      listEquals(_summary?.spikeEvents, other._summary?.spikeEvents);

  @override
  int get hashCode => Object.hash(dateStr, dayStartMs, dayEndMs,
      coveredThroughMs, _summary?.spikeCount, _summary?.maxBpm,
      _summary?.maxAtMs, _summary?.minutesOver100,
      _summary?.minutesOver120, Object.hashAll(_summary?.spikeEvents ?? const []));

}
