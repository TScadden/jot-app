import 'health_data.dart';
import 'heart_day_series_store.dart';

/// How far behind the clock TODAY's read coverage may be and still
/// count as current.
///
/// 30 minutes, because that is the cadence of the background capture
/// (the daily-score periodic work): on a healthy phone the last clean
/// read is never much older than one period. It also spans the 15-25
/// minutes a watch is routinely behind in reaching Health Connect.
/// Anything older means a capture was missed or failed, and the day
/// has hours that nobody has looked at.
const Duration heartFreshnessSlack = Duration(minutes: 30);

/// One day's heart totals together with how much of the day they
/// cover. Completeness is judged from [coveredThroughMs] and the
/// clock, never from a saved flag: a file written complete-looking
/// in the morning is partial by the afternoon.
class HeartAggregate {
  final String dateStr;

  /// Every sample before this is in hand. Null when nothing is known
  /// about the day's coverage, which always reads as partial.
  final int? coveredThroughMs;

  /// Totals over the samples in hand. Null when there are none.
  final DailyHrSpikeSummary? summary;

  /// When this aggregate was built.
  final DateTime asOf;

  const HeartAggregate({
    required this.dateStr,
    required this.coveredThroughMs,
    required this.summary,
    required this.asOf,
  });

  /// [readAtMs] is a second coverage proof: the moment a clean read
  /// whose totals are held elsewhere (the spike-input ledger)
  /// completed. The later of the two bounds wins.
  factory HeartAggregate.of(
    HeartDaySeries? series, {
    required String dateStr,
    required DateTime now,
    int? readAtMs,
  }) {
    var covered = series?.coveredThroughMs;
    if (readAtMs != null && (covered == null || readAtMs > covered)) {
      covered = readAtMs;
    }
    return HeartAggregate(
      dateStr: dateStr,
      coveredThroughMs: covered,
      summary: series == null
          ? null
          : computeDailyHrSpikeSummary(series.samples),
      asOf: now,
    );
  }

  bool get partial => isPartialAt(asOf);

  /// A past day must be covered to its end. Today must be covered to
  /// within [heartFreshnessSlack] of [now].
  bool isPartialAt(DateTime now) {
    final covered = coveredThroughMs;
    if (covered == null) return true;
    final day = DateTime.parse(dateStr);
    final dayStartMs = day.millisecondsSinceEpoch;
    final dayEndMs =
        DateTime(day.year, day.month, day.day + 1).millisecondsSinceEpoch;
    final nowMs = now.millisecondsSinceEpoch;
    if (nowMs >= dayEndMs) return covered < dayEndMs;
    if (nowMs < dayStartMs) return true;
    return nowMs - covered > heartFreshnessSlack.inMilliseconds;
  }
}

/// Whether [dateStr]'s heart totals must be withheld from a consumer
/// that presents them as the day's total.
///
/// A PAST day with no coverage evidence at all (no saved series: an
/// imported row, another device's row, a pruned day) is left to its
/// history row. TODAY with no evidence is withheld.
bool heartTotalsWithheld(
  HeartDaySeries? series, {
  required String dateStr,
  required DateTime now,
  int? readAtMs,
}) {
  if (series == null && readAtMs == null) {
    final today = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    return dateStr.compareTo(today) >= 0;
  }
  return HeartAggregate.of(series,
          dateStr: dateStr, now: now, readAtMs: readAtMs)
      .partial;
}

/// Where a delta read of a saved day should resume (before the
/// caller's overlap).
///
/// Normally the coverage watermark. But a watch that syncs late
/// delivers readings OLDER than a watermark that a clean, empty read
/// already moved past; a delta from the watermark never sees them and
/// the trace stays stuck at the old last sample. So when the last
/// sample trails the watermark by more than the slack, resume from
/// the last sample.
int heartResumeFromMs(HeartDaySeries series) {
  final covered = series.coveredThroughMs;
  if (series.samples.isEmpty) return covered;
  final last = series.samples.last.timeMs;
  return covered - last > heartFreshnessSlack.inMilliseconds ? last : covered;
}
