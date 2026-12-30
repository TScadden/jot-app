import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_aggregate.dart';

void main() {
  final day = DateTime(2026, 12, 30);
  final dayEnd = DateTime(2026, 12, 31);
  final morning = DateTime(2026, 12, 30, 6, 15);
  final afternoon = DateTime(2026, 12, 30, 14);
  const date = '2026-12-30';
  final zeroSpike = HrSample(
      timeMs: day.add(const Duration(minutes: 3)).millisecondsSinceEpoch,
      bpm: 70);
  CoveredHeartAggregate? aggregate(int? start, int? through,
      [List<HrSample>? samples]) =>
      CoveredHeartAggregate.fromCleanPrefix(
          dateStr: date, readFromMs: start, coveredThroughMs: through,
          samples: samples ?? [zeroSpike]);

  test('the exact 06:15 clean read is partial in the afternoon', () {
    final a = aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch)!;
    expect(a.summaryAt(morning)?.spikeCount, 0);
    expect(a.isCompleteAt(afternoon), isFalse);
    expect(a.summaryAt(afternoon), isNull);
  });

  test('cold start and historical day without proof both fail closed', () {
    expect(aggregate(null, null), isNull);
    expect(aggregate(day.millisecondsSinceEpoch, null), isNull);
    expect(aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch)!.summaryAt(dayEnd), isNull);
  });

  test('a standalone delta cannot certify the full day', () {
    expect(aggregate(morning.millisecondsSinceEpoch,
        afternoon.millisecondsSinceEpoch), isNull);
  });

  test('only samples in the exact prefix can contribute details', () {
    final later = HrSample(timeMs: afternoon.millisecondsSinceEpoch, bpm: 180);
    final a = aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch, [zeroSpike, later])!;
    expect(a.summaryAt(morning)?.maxBpm, 70);
    expect(a.summaryAt(morning)?.spikeCount, 0);
  });

  test('genuine zero, empty coverage, past complete, clock rollback', () {
    final a = aggregate(day.millisecondsSinceEpoch,
        dayEnd.millisecondsSinceEpoch)!;
    expect(a.summaryAt(dayEnd)?.spikeCount, 0);
    expect(a.summaryAt(afternoon), isNull);
    final empty = aggregate(day.millisecondsSinceEpoch,
        dayEnd.millisecondsSinceEpoch, [])!;
    expect(empty.isCompleteAt(dayEnd), isTrue);
    expect(empty.summaryAt(dayEnd), isNull);
  });
  // The application-row serialization, wire and Wear integration tests
  // remain on the broader producer/consumer draft until those contracts
  // exist on this branch. This foundation tests only the proof codec.
  test('proof codec round-trips its exact value and civil-day bounds', () {
    final proof = aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch)!;
    final restored = CoveredHeartAggregate.fromJson(proof.toJson());
    expect(restored, proof);
    expect(restored?.summaryAt(morning)?.spikeCount, 0);
    expect(restored?.summaryAt(afternoon), isNull);
    final unsafe = {...proof.toJson(), 'throughMs': dayEnd.millisecondsSinceEpoch + 1};
    expect(CoveredHeartAggregate.fromJson(unsafe), isNull);
  });
}
