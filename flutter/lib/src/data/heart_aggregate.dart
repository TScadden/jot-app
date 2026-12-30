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

  const CoveredHeartAggregate._({
    required this.dateStr,
    required this.dayStartMs,
    required this.dayEndMs,
    required this.coveredThroughMs,
    required DailyHrSpikeSummary? summary,
  }) : _summary = summary;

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
      dateStr: dateStr,
      dayStartMs: start,
      dayEndMs: end,
      coveredThroughMs: through,
      summary: computeDailyHrSpikeSummary(prefix),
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
}
