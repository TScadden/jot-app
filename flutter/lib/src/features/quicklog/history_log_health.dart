import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';

/// A log's historical context, using existing owner-bound records only.
class HistoryLogHealth {
  final HrSample? heartRate;
  final int? calories;
  final int? spikes;
  final HealthHistoryStoreStamp? stamp;

  const HistoryLogHealth({
    this.heartRate, this.calories, this.spikes, this.stamp,
  });

  /// Find a real, nearby measurement, never manufacture one or use the
  /// daily average. The series is sorted by time. Prefer the earlier
  /// sample on a tie; do not report a distant sample as contemporaneous.
  static HrSample? nearestSample(List<HrSample> samples, int logMs) {
    var lo = 0;
    var hi = samples.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (samples[mid].timeMs < logMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    HrSample? best;
    for (final i in [lo - 1, lo]) {
      if (i < 0 || i >= samples.length) continue;
      final sample = samples[i];
      if (sample.bpm <= 0 ||
          (sample.timeMs - logMs).abs() > const Duration(minutes: 5).inMilliseconds) {
        continue;
      }
      if (best == null ||
          (sample.timeMs - logMs).abs() < (best.timeMs - logMs).abs()) {
        best = sample;
      }
    }
    return best;
  }

  static Future<HistoryLogHealth> read({
    required int logMs,
    required String owner,
    required Future<bool> Function() isCurrent,
    HealthHistoryStore? history,
    HeartDaySeriesStore? heart,
  }) async {
    final h = history ?? HealthHistoryStore.instance;
    final s = heart ?? HeartDaySeriesStore.instance;
    if (owner.isEmpty || h.ownerEmail != owner || !h.isWarmed ||
        !await isCurrent()) {
      return const HistoryLogHealth();
    }
    final stamp = h.ownerStamp;
    if (stamp.email != owner || !h.isWarmed) return const HistoryLogHealth();
    final key = tabsDayFormat(DateTime.fromMillisecondsSinceEpoch(logMs));
    final day = h.peekDay(key);
    HeartDaySeries? series;
    // The in-memory verified prefix is an owner-stamped acquisition;
    // older chart-only cache rows must not be attributed to this log.
    if (s.ownerEmail == owner) {
      series = s.peekDay(key);
      if (series == null || !series.hasVerifiedPrefix) {
        // One bounded day read off the UI path, not a health history scan.
        series = await s.readSavedDayForSync(key, owner).timeout(
          const Duration(seconds: 3), onTimeout: () => null,
        );
      }
      if (s.ownerEmail != owner) series = null;
    }
    if (!h.stampIsCurrent(stamp) || !await isCurrent() ||
        !h.stampIsCurrent(stamp)) {
      return const HistoryLogHealth();
    }
    final candidate = series != null && series.hasVerifiedPrefix &&
        logMs >= series.verifiedFromMs! &&
        logMs < series.verifiedThroughMs!
        ? nearestSample(series.samples, logMs)
        : null;
    final sample = candidate != null && series != null &&
        candidate.timeMs >= series.verifiedFromMs! &&
        candidate.timeMs < series.verifiedThroughMs!
        ? candidate : null;
    return HistoryLogHealth(
      heartRate: sample,
      calories: day?.caloriesKcal,
      spikes: day?.spikeCount,
      stamp: stamp,
    );
  }
}
