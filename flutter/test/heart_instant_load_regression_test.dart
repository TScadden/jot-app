import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';

/// Heart Instant Load (Dec 6, 2026) — ACCEPTANCE G: the
/// no-regression gate. The founder-shaped fixture day (37,091
/// valid samples, the Dec 5 count from
/// build-heart-rider-3/EVIDENCE-2026-12-05.md) derives EXACTLY
/// the values the BASE tree (51fba61a, pre-package) derived —
/// goldens captured on the base tree by
/// zz_golden_capture_test.dart before the first edit, pinned
/// here as TZ-invariant values (offsets from local midnight,
/// never absolute ms). The same goldens must hold for the
/// series that round-trips through the new day-series store
/// (G2), proving the store neither gains nor loses a sample.

class _Rng {
  int _s;
  _Rng(this._s);
  int next(int n) {
    _s = (_s * 1103515245 + 12345) & 0x7fffffff;
    return _s % n;
  }
}

/// The harness fixture, identical to the measurement harness
/// in the package's EVIDENCE.md (same seed, same shape).
List<HrSample> founderDay({int validCount = 37091, int zeroCount = 300}) {
  final rng = _Rng(20261205);
  final dayStart = DateTime(2026, 12, 5).millisecondsSinceEpoch;
  final out = <HrSample>[];
  var t = dayStart + 23 * 60 * 1000;
  final dayEnd = dayStart + 24 * 3600 * 1000;
  const spikeStarts = [33120000, 42420000, 54180000, 70680000];
  var made = 0;
  while (made < validCount && t < dayEnd - 60000) {
    final intoDay = t - dayStart;
    final hour = intoDay / 3600000.0;
    var base = 63 + 6 * (hour > 7 && hour < 23 ? 1 : -1);
    if (hour >= 7 && hour < 9) base += 6;
    var bpm = base + rng.next(9) - 4;
    for (final s in spikeStarts) {
      final d = intoDay - s;
      if (d >= 0 && d < 9 * 60000) {
        final lift = d < 3 * 60000
            ? (67 * d / (3 * 60000)).round()
            : (67 * (1 - (d - 3 * 60000) / (6 * 60000))).round();
        if (lift > 0 && 62 + lift > bpm) bpm = 62 + lift;
      }
    }
    if (bpm < 41) bpm = 41;
    out.add(HrSample(timeMs: t, bpm: bpm));
    made++;
    final remaining = validCount - made;
    if (remaining <= 0) break;
    final meanStep = (dayEnd - 60000 - t) ~/ remaining;
    var step = (meanStep * (0.6 + rng.next(80) / 100)).round();
    if (step < 200) step = 200;
    if (intoDay > 27600000 && intoDay < 28200000) step += 600000;
    if (intoDay > 78900000 && intoDay < 79500000) step += 540000;
    t += step;
  }
  for (var i = 0; i < zeroCount; i++) {
    final at = dayStart + rng.next(86000000) + 60000;
    out.add(HrSample(timeMs: at, bpm: 0));
  }
  out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return out;
}

void _expectGoldens(List<HrSample> raw, String label) {
  final dayStartMs = DateTime(2026, 12, 5).millisecondsSinceEpoch;
  final valid = validHrSamples(raw);
  expect(valid.length, 37091, reason: '$label valid count');
  final data = HeartDayData.fromSamples(raw);
  expect(data.awakeAvg, 70, reason: '$label awake');
  expect(data.asleepAvg, 57, reason: '$label asleep');
  expect(data.peakBpm, 129, reason: '$label peak');
  expect(data.latest?.bpm, 53, reason: '$label latest bpm');
  expect((data.latest?.timeMs ?? 0) - dayStartMs, 86339810,
      reason: '$label latest offset');
  expect(data.spikesCard.spikeCount, 4, reason: '$label card count');
  expect(data.spikesCard.maxBpm, 129, reason: '$label card max');
  expect(data.spikesCard.maxDelta, 74, reason: '$label card delta');
  expect(data.spikesCard.baselineP10, 55, reason: '$label card p10');
  expect(
    data.spikeEvents
        .map((e) => (e.startTimeMs - dayStartMs, e.endTimeMs - dayStartMs,
            e.peakBpm, e.jumpDelta, e.durationMins))
        .toList(),
    [
      (33222309, 33458373, 129, 74, 3),
      (42522054, 42756882, 129, 74, 3),
      (54281705, 54515830, 129, 74, 3),
      (70782326, 71017629, 129, 74, 3),
    ],
    reason: '$label card events',
  );
  final summary = computeDailyHrSpikeSummary(raw);
  expect(summary, isNotNull, reason: '$label summary exists');
  expect(summary!.spikeCount, 4, reason: '$label summary count');
  expect(summary.maxBpm, 129, reason: '$label summary max');
  expect(summary.maxAtMs - dayStartMs, 33298991,
      reason: '$label summary maxAt offset');
  expect(summary.minutesOver100, 15, reason: '$label over100');
  expect(summary.minutesOver120, 5, reason: '$label over120');
  expect(summary.spikeEvents.length, 4, reason: '$label summary events');
  final chart = downsampleHrForChart(valid, 600);
  expect(chart.length, 593, reason: '$label chart points');
  expect(chart.first.bpm, 53, reason: '$label chart first bpm');
  expect(chart.first.timeMs - dayStartMs, 1395733,
      reason: '$label chart first offset');
  expect(chart.last.bpm, 53, reason: '$label chart last bpm');
  expect(chart.last.timeMs - dayStartMs, 86066025,
      reason: '$label chart last offset');
}

void main() {
  group('Heart Instant Load regression (ACCEPTANCE G)', () {
    test('G1: founder fixture derives the base-tree goldens', () {
      _expectGoldens(founderDay(), 'direct');
    });

    test('G2: the same goldens after a day-series store round-trip',
        () async {
      final dayFiles = <String, String>{};
      String? indexJson;
      final store = HeartDaySeriesStore.testInstance();
      store.debugSetIO(
        readDay: (d) async => dayFiles[d],
        writeDay: (d, j) async => dayFiles[d] = j,
        deleteDay: (d) async => dayFiles.remove(d),
        readIndex: () async => indexJson,
        writeIndex: (j) async => indexJson = j,
      );
      final raw = founderDay();
      final dayEndMs =
          DateTime(2026, 12, 6).millisecondsSinceEpoch;
      await store.writeDay(
        dateStr: '2026-12-05',
        samples: raw,
        coveredThroughMs: dayEndMs,
        complete: true,
      );
      final back = await store.readDay('2026-12-05');
      expect(back, isNotNull);
      expect(back!.complete, isTrue);
      expect(back.coveredThroughMs, dayEndMs);
      // The stored series is valid-only: exactly the 37,091.
      expect(back.samples.length, 37091);
      _expectGoldens(back.samples, 'round-trip');
    });

    test('D: bucket chart points carry only HC-computed values',
        () {
      final buckets = [
        HrMinuteBucket(
            timeMs: 60000, avgBpm: 66.4, minBpm: 51, maxBpm: 118),
        HrMinuteBucket(
            timeMs: 120000, avgBpm: 70.5, minBpm: 55, maxBpm: 121),
      ];
      final points = hrBucketChartPoints(buckets);
      expect(points.length, 6);
      expect(points.map((p) => p.bpm).toList(),
          [66, 118, 51, 71, 121, 55]);
      // The painter's peak over bucket points is the day's true
      // bucket max — a real measured value, never an estimate.
      expect(points.map((p) => p.bpm).reduce((a, b) => a > b ? a : b),
          121);
    });
  });
}
