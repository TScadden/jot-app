import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_aggregate.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';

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
  test('proof round-trips locally, but is never sent as a wire field', () {
    final proof = aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch)!;
    final row = DailyBiometrics(date: date, heartAggregate: proof,
        spikeCount: 123, maxHrBpm: 200);
    expect(row.toJson().containsKey('heartAggregate'), isFalse);
    final local = row.toJson(includeLocalHeartCoverage: true);
    expect(DailyBiometrics.fromJson(local)?.heartAggregate, isNull);
    final restored = DailyBiometrics.fromJson(local,
        allowLocalHeartCoverage: true)!;
    expect(restored.heartAggregate, proof);
    expect(restored.heartAggregate?.summaryAt(morning)?.spikeCount, 0);
  });

  test('wire payload rejects stale details and unrelated legacy totals', () {
    final proof = aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch)!;
    final row = DailyBiometrics(date: date, heartAggregate: proof,
        sleepMinutes: 420, spikeCount: 99, maxHrBpm: 200);
    final current = DailyBiometricsSync.verifiedPayload(row, morning);
    expect(current['spikeCount'], 0);
    expect(current['maxHrBpm'], 70);
    final stale = DailyBiometricsSync.verifiedPayload(row, afternoon);
    expect(stale.keys, unorderedEquals(['date', 'sleepMinutes']));
    final unknown = DailyBiometricsSync.verifiedPayload(
        DailyBiometrics(date: date, spikeCount: 5), afternoon);
    expect(unknown.keys, unorderedEquals(['date']));
  });

  test('wear count follows exact proof, not standalone fallback values', () {
    final proof = aggregate(day.millisecondsSinceEpoch,
        morning.millisecondsSinceEpoch)!;
    final row = DailyBiometrics(date: date, heartAggregate: proof,
        spikeCount: 123);
    expect(buildWearTodayPayload(scoreRow: row, dayDetail: null,
        seriesSpikes: 55, captureSpikes: 77, now: morning).spikes, 0);
    expect(buildWearTodayPayload(scoreRow: row, dayDetail: null,
        seriesSpikes: 55, captureSpikes: 77, now: afternoon).spikes, isNull);
  });
}
