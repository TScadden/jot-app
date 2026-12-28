import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';

void main() {
  group('heartChartPoints (width-bound chart decimation)', () {
    final base = DateTime(2026, 12, 28).millisecondsSinceEpoch;
    // One sample per second for a full day, with isolated one-sample
    // spikes and one trough that averaging would erase.
    const spikes = {5: 150, 30001: 187, 30900: 171, 86398: 162};
    const troughAt = 45000;
    final day = [
      for (var i = 0; i < 86400; i++)
        HrSample(
          timeMs: base + i * 1000,
          bpm: spikes[i] ?? (i == troughAt ? 38 : 60 + i % 30),
        ),
    ];

    test('point count is capped at two per pixel of width', () {
      for (final width in [1.0, 90.0, 320.0, 400.0, 400.5, 411.4, 1024.0]) {
        final out = heartChartPoints(day, width);
        expect(out.length, lessThanOrEqualTo((width * 2).floor()),
            reason: 'width $width');
      }
      expect(heartChartPoints(day, 400).length, greaterThan(700),
          reason: 'uses the width it has');
    });

    test('series maximum and minimum survive at their own times', () {
      final out = heartChartPoints(day, 400);
      final hi = out.reduce((a, b) => a.bpm >= b.bpm ? a : b);
      final lo = out.reduce((a, b) => a.bpm <= b.bpm ? a : b);
      expect(hi.bpm, 187);
      expect(hi.timeMs, base + 30001 * 1000);
      expect(lo.bpm, 38);
      expect(lo.timeMs, base + troughAt * 1000);
    });

    test('each spike keeps its height and timestamp within its bucket', () {
      const width = 400.0;
      final out = heartChartPoints(day, width);
      final buckets = (width * 2).floor() ~/ 2;
      final span = day.last.timeMs - day.first.timeMs;
      int bucketOf(int t) => ((t - base) * buckets) ~/ (span + 1);
      for (final spike in spikes.entries) {
        final t = base + spike.key * 1000;
        final inBucket = out.where((s) => bucketOf(s.timeMs) == bucketOf(t));
        expect(
          inBucket.any((s) => s.timeMs == t && s.bpm == spike.value),
          isTrue,
          reason: 'spike ${spike.value} at second ${spike.key}',
        );
      }
    });

    test('a spike sharing its timestamp with the low is not dropped', () {
      final samples = [
        for (var i = 0; i < 2000; i++)
          HrSample(timeMs: base + i * 1000, bpm: i == 1000 ? 55 : 70),
      ]..insert(1001, HrSample(timeMs: base + 1000 * 1000, bpm: 176));
      final out = heartChartPoints(samples, 400);
      expect(out.map((s) => s.bpm), containsAll([176, 55]));
    });

    test('a series on a single timestamp is still capped', () {
      final samples = [
        for (var i = 0; i < 2000; i++)
          HrSample(timeMs: base, bpm: 60 + i % 100),
      ];
      final out = heartChartPoints(samples, 400);
      // Order within one instant is immaterial: both draw at the same x.
      expect(out.map((s) => s.bpm), unorderedEquals([60, 159]));
    });

    test('a 0 bpm failed read never reaches the chart', () {
      final withZeros = [...day, HrSample(timeMs: base + 500, bpm: 0)];
      expect(heartChartPoints(withZeros, 400).any((s) => s.bpm == 0), isFalse);
      expect(heartChartPoints([HrSample(timeMs: base, bpm: 0)], 400), isEmpty);
    });

    test('minute-aggregate fallback points are capped too', () {
      final points = hrBucketChartPoints([
        for (var i = 0; i < 1440; i++)
          HrMinuteBucket(
            timeMs: base + i * 60000,
            avgBpm: 70,
            minBpm: i == 200 ? 41 : 62,
            maxBpm: i == 631 ? 180 : 90,
          ),
      ]);
      final out = heartChartPoints(points, 400);
      expect(out.length, lessThanOrEqualTo(800));
      expect(out.map((s) => s.bpm), containsAll([180, 41]));
    });

    test('the full series is left untouched', () {
      final before = List.of(day);
      heartChartPoints(day, 400);
      expect(day, orderedEquals(before));
    });
  });
}
