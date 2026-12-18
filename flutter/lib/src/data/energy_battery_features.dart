import 'dart:math' as math;

import 'energy_battery.dart';
import 'energy_battery_store.dart' show BatteryDaySummary;
import 'health_data.dart' show HrMinuteBucket, HrSample;
import 'heart_data.dart' show hrMinuteBucketsFromSamples;

const _minuteMs = Duration.millisecondsPerMinute;

typedef BatteryScore = ({int? scoreValue, int legsPresent});

enum BatteryFeatureStat { meanHr, minHr, maxHr, rangeHr, slopeHr, sampleCount }

class BatteryMinuteRow {
  const BatteryMinuteRow({
    required this.bucket,
    required this.slopeHr,
    required this.sampleCount,
    required this.zone,
  });

  final HrMinuteBucket bucket;
  final double? slopeHr;
  final int sampleCount;
  final BatteryZone? zone;

  int get timeMs => bucket.timeMs;
  double get meanHr => bucket.avgBpm;
  int get minHr => bucket.minBpm;
  int get maxHr => bucket.maxBpm;
  int get rangeHr => maxHr - minHr;

  double? valueFor(BatteryFeatureStat stat) => switch (stat) {
    BatteryFeatureStat.meanHr => meanHr,
    BatteryFeatureStat.minHr => minHr.toDouble(),
    BatteryFeatureStat.maxHr => maxHr.toDouble(),
    BatteryFeatureStat.rangeHr => rangeHr.toDouble(),
    BatteryFeatureStat.slopeHr => slopeHr,
    BatteryFeatureStat.sampleCount => sampleCount.toDouble(),
  };

  Map<String, Object?> toJson() => {
    'timeMs': timeMs,
    'meanHr': meanHr,
    'minHr': minHr,
    'maxHr': maxHr,
    'slopeHr': slopeHr,
    'sampleCount': sampleCount,
    'zone': zone?.name,
  };

  factory BatteryMinuteRow.fromJson(Map<String, dynamic> json) =>
      BatteryMinuteRow(
        bucket: HrMinuteBucket(
          timeMs: json['timeMs'] as int,
          avgBpm: (json['meanHr'] as num).toDouble(),
          minBpm: json['minHr'] as int,
          maxBpm: json['maxHr'] as int,
        ),
        slopeHr: (json['slopeHr'] as num?)?.toDouble(),
        sampleCount: json['sampleCount'] as int,
        zone: switch (json['zone']) {
          final String name => BatteryZone.values.byName(name),
          _ => null,
        },
      );
}

class BatteryNormalization {
  const BatteryNormalization({
    required this.mean,
    required this.standardDeviation,
  });

  final double mean;
  final double standardDeviation;

  double zScore(double value) =>
      standardDeviation == 0 ? 0 : (value - mean) / standardDeviation;

  Map<String, double> toJson() => {
    'mean': mean,
    'standardDeviation': standardDeviation,
  };

  factory BatteryNormalization.fromJson(Map<String, dynamic> json) =>
      BatteryNormalization(
        mean: (json['mean'] as num).toDouble(),
        standardDeviation: (json['standardDeviation'] as num).toDouble(),
      );
}

class BatteryFeatureLabels {
  const BatteryFeatureLabels({
    required this.nextDayScoreValue,
    required this.nextDayLegsPresent,
    required this.spikeCount,
    required this.finalSummary,
  });

  final int? nextDayScoreValue;
  final int? nextDayLegsPresent;
  final int? spikeCount;
  final BatteryDaySummary finalSummary;

  int? get startPercent => finalSummary.startPercent;
  BatteryHold get hold => finalSummary.hold;
}

class BatteryFeatureDay {
  BatteryFeatureDay({
    required Iterable<BatteryMinuteRow> rows,
    required Map<BatteryFeatureStat, BatteryNormalization> normalization,
    required this.labels,
  }) : rows = List.unmodifiable(rows),
       normalization = Map.unmodifiable(normalization);

  final List<BatteryMinuteRow> rows;
  final Map<BatteryFeatureStat, BatteryNormalization> normalization;
  final BatteryFeatureLabels labels;

  String get date => labels.finalSummary.date;

  BatteryFeatureDay withLabels(BatteryFeatureLabels labels) =>
      BatteryFeatureDay(
        rows: rows,
        normalization: normalization,
        labels: labels,
      );

  /// The day key refers to the authoritative closed summary in the same store.
  Map<String, Object?> toJson() => {
    'rows': [for (final row in rows) row.toJson()],
    'normalization': {
      for (final entry in normalization.entries)
        entry.key.name: entry.value.toJson(),
    },
    'nextDayScoreValue': labels.nextDayScoreValue,
    'nextDayLegsPresent': labels.nextDayLegsPresent,
    'spikeCount': labels.spikeCount,
  };

  factory BatteryFeatureDay.fromJson(
    Map<String, dynamic> json,
    BatteryDaySummary summary,
  ) {
    final stats = json['normalization'] as Map<String, dynamic>;
    return BatteryFeatureDay(
      rows: [
        for (final row in json['rows'] as List<dynamic>)
          BatteryMinuteRow.fromJson(row as Map<String, dynamic>),
      ],
      normalization: {
        for (final entry in stats.entries)
          BatteryFeatureStat.values.byName(
            entry.key,
          ): BatteryNormalization.fromJson(
            entry.value as Map<String, dynamic>,
          ),
      },
      labels: BatteryFeatureLabels(
        nextDayScoreValue: json['nextDayScoreValue'] as int?,
        nextDayLegsPresent: json['nextDayLegsPresent'] as int?,
        spikeCount: json['spikeCount'] as int?,
        finalSummary: summary,
      ),
    );
  }
}

List<BatteryMinuteRow> buildBatteryMinuteRows({
  required List<HrSample> samples,
  required num? rhrBaseline,
}) {
  final buckets = hrMinuteBucketsFromSamples(samples);
  final counts = <int, int>{};
  final zoneMsByMinute = <int, List<int>>{};
  final valid = samples.where((sample) => sample.bpm > 0);
  for (final sample in valid) {
    final minute = sample.timeMs - sample.timeMs % _minuteMs;
    counts.update(minute, (count) => count + 1, ifAbsent: () => 1);
  }
  if (rhrBaseline != null && rhrBaseline > 0) {
    for (final (timeMs, zone, representedMs) in batteryAccrualSegments(
      valid.map((s) => BatteryHrSample(timeMs: s.timeMs, bpm: s.bpm)),
      batteryThresholds(rhrBaseline),
    )) {
      final minute = timeMs - timeMs % _minuteMs;
      final zoneMs = zoneMsByMinute.putIfAbsent(
        minute,
        () => List.filled(BatteryZone.values.length, 0),
      );
      zoneMs[zone.index] += representedMs;
    }
  }

  final rows = <BatteryMinuteRow>[];
  HrMinuteBucket? previous;
  for (final bucket in buckets) {
    final zoneMs = zoneMsByMinute[bucket.timeMs];
    // A mixed minute takes the zone with the most represented time.
    final zone = zoneMs == null
        ? null
        : BatteryZone.values.reduce(
            (a, b) => zoneMs[a.index] > zoneMs[b.index] ? a : b,
          );
    rows.add(
      BatteryMinuteRow(
        bucket: bucket,
        slopeHr:
            previous != null && bucket.timeMs - previous.timeMs == _minuteMs
            ? bucket.avgBpm - previous.avgBpm
            : null,
        sampleCount: counts[bucket.timeMs]!,
        zone: zone,
      ),
    );
    previous = bucket;
  }
  return rows;
}

BatteryFeatureDay buildBatteryFeatureDay({
  required BatteryDaySummary summary,
  required List<HrSample> samples,
  required Map<String, List<BatteryMinuteRow>> previousRowsByDate,
  required Map<String, BatteryScore> scoresByDate,
  required int? spikeCount,
}) {
  final date = batteryCalendarDate(summary.date);
  final first = batteryDateKey(
    date.subtract(
      Duration(days: EnergyBatteryConfig.defaults.normalizationWindowDays),
    ),
  );
  final next = batteryDateKey(date.add(const Duration(days: 1)));
  final historicalRows = [
    for (final entry in previousRowsByDate.entries)
      if (entry.key.compareTo(first) >= 0 &&
          entry.key.compareTo(summary.date) < 0)
        ...entry.value,
  ];
  final nextScore = scoresByDate[next];
  return BatteryFeatureDay(
    rows: buildBatteryMinuteRows(
      samples: samples,
      rhrBaseline: summary.rhrBaselineUsed,
    ),
    normalization: {
      for (final stat in BatteryFeatureStat.values)
        stat: ?_normalization(historicalRows, stat),
    },
    labels: BatteryFeatureLabels(
      nextDayScoreValue: nextScore?.scoreValue,
      nextDayLegsPresent: nextScore?.legsPresent,
      spikeCount: spikeCount,
      finalSummary: summary,
    ),
  );
}

BatteryNormalization? _normalization(
  Iterable<BatteryMinuteRow> rows,
  BatteryFeatureStat stat,
) {
  var count = 0;
  var mean = 0.0;
  var squaredDeviations = 0.0;
  for (final value in rows.map((row) => row.valueFor(stat)).nonNulls) {
    count++;
    final delta = value - mean;
    mean += delta / count;
    squaredDeviations += delta * (value - mean);
  }
  if (count == 0) return null;
  return BatteryNormalization(
    mean: mean,
    standardDeviation: math.sqrt(squaredDeviations / count),
  );
}
