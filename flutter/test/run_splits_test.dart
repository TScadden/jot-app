import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_store.dart';

/// A straight track: one sample every [stepMeters], at [secPerMile] pace.
List<RunTrackSample> _track({
  required double totalMeters,
  double stepMeters = 10,
  double secPerMile = 540, // 9:00/mi
  int startMs = 1700000000000,
  int? hr,
  double? climbPerStep,
}) {
  final samples = <RunTrackSample>[];
  final secPerMeter = secPerMile / kRunSplitMeters;
  var distance = 0.0;
  var elevation = 100.0;
  while (distance <= totalMeters) {
    samples.add(RunTrackSample(
      timeMs: startMs + (distance * secPerMeter * 1000).round(),
      cumulativeMeters: distance,
      hr: hr,
      elevationM: climbPerStep == null ? null : elevation,
    ));
    distance += stepMeters;
    if (climbPerStep != null) elevation += climbPerStep;
  }
  return samples;
}

void main() {
  group('computeRunSplits', () {
    test('cuts one split per mile and keeps the short tail', () {
      final splits = computeRunSplits(_track(totalMeters: 2.5 * kRunSplitMeters));
      expect(splits, hasLength(3));
      expect(splits[0].index, 1);
      expect(splits[0].distanceMeters, closeTo(kRunSplitMeters, 0.01));
      expect(splits[0].isPartial(), isFalse);
      expect(splits[2].isPartial(), isTrue);
      expect(splits[2].distanceMeters, closeTo(0.5 * kRunSplitMeters, 20));
    });

    test('pace matches the pace that was run', () {
      // A few metres past the second mile mark, so both splits are full ones.
      final splits = computeRunSplits(
          _track(totalMeters: 2 * kRunSplitMeters + 20, secPerMile: 480));
      expect(splits.where((s) => !s.isPartial()), hasLength(2));
      for (final split in splits.where((s) => !s.isPartial())) {
        expect(split.paceSecPerMile, closeTo(480, 2));
        expect(split.durationSec, closeTo(480, 2));
      }
    });

    test('interpolates the boundary between two far-apart samples', () {
      // One sample a mile and a half apart: the mile mark falls between them.
      final splits = computeRunSplits([
        const RunTrackSample(timeMs: 1000000, cumulativeMeters: 0),
        const RunTrackSample(
            timeMs: 1000000 + 900 * 1000, cumulativeMeters: 2 * kRunSplitMeters),
      ]);
      expect(splits, hasLength(2));
      expect(splits.first.durationSec, closeTo(450, 1));
    });

    test('averages HR and sums elevation gain inside a split', () {
      final splits = computeRunSplits(_track(
        totalMeters: kRunSplitMeters,
        hr: 150,
        climbPerStep: 1.5,
      ));
      expect(splits, hasLength(1));
      expect(splits.single.avgHrBpm, 150);
      // 1.5 m per 10 m step over a mile — every step clears the 1 m rule.
      expect(splits.single.elevationGainM, greaterThan(200));
    });

    test('a track with no distance or one point yields nothing', () {
      expect(computeRunSplits(const []), isEmpty);
      expect(
        computeRunSplits([
          const RunTrackSample(timeMs: 1000, cumulativeMeters: 0),
        ]),
        isEmpty,
      );
      expect(computeRunSplits(_track(totalMeters: 20)), isEmpty);
    });

    test('a very long run stops at the split cap', () {
      final splits =
          computeRunSplits(_track(totalMeters: 150 * kRunSplitMeters, stepMeters: 100));
      expect(splits, hasLength(kRunSplitCap));
    });
  });

  group('splits survive storage', () {
    test('a stored run reads its splits back', () {
      final splits = computeRunSplits(_track(totalMeters: 2 * kRunSplitMeters));
      final record = RunRecord(
        id: 'r1',
        sourceFormat: 'gpx',
        sourceFileName: 'run.gpx',
        fileSha256: 'sha',
        fingerprint: 'fp',
        title: 'Morning run',
        sportLabel: 'Running',
        startMs: 1700000000000,
        endMs: 1700000000000 + 1080000,
        elapsedSec: 1080,
        movingSec: 1080,
        distanceMeters: 2 * kRunSplitMeters,
        paceSecPerMile: 540,
        avgHrBpm: null,
        maxHrBpm: null,
        calories: null,
        elevationGainM: null,
        hrSeries: const [],
        splits: splits,
        entryId: null,
        entryLinkState: null,
        importedAtMs: 1700000000000,
      );
      final round = RunRecord.fromJson(record.toJson());
      expect(round, isNotNull);
      expect(round!.splits, hasLength(splits.length));
      expect(round.splits.first.durationSec, splits.first.durationSec);
      expect(round.splits.first.distanceMeters,
          closeTo(splits.first.distanceMeters, 0.01));
    });

    test('a damaged split row is dropped, not thrown', () {
      final json = {
        'id': 'r2',
        'startMs': 1700000000000,
        'endMs': 1700000001000,
        'elapsedSec': 1,
        'distanceMeters': 100.0,
        'splits': [
          {'index': 1, 'distanceMeters': 1609.344, 'durationSec': 540, 'startMs': 1700000000000},
          {'index': 0, 'distanceMeters': -5, 'durationSec': 0, 'startMs': 0},
          'nonsense',
        ],
      };
      final record = RunRecord.fromJson(json);
      expect(record, isNotNull);
      expect(record!.splits, hasLength(1));
      expect(record.splits.single.index, 1);
    });
  });
}
