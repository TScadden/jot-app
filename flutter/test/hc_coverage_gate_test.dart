import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// Coverage correctness gate: a day is marked covered only on a
/// valid value, or when a clean read said nothing about it at all
/// (explicit empty). A zero is a failed read, never data.
class _Disk {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async => values[key] = value;
  Future<void> delete(String key) async => values.remove(key);
}

class _Hc extends HealthConnectService {
  List<({String date, int bpm})> hr = const [];
  List<({String date, int mins, int deep})> sleep = const [];
  List<({String date, int kcal})> cal = const [];
  List<({int t, double ms, int tier})> hrv = const [];

  /// Samples for TODAY's chunked day read; other days read empty.
  List<HrSample> todayHr = const [];
  int todayStartMs = 0;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      hr;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      sleep;

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      cal;

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      hrv;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
          {required int startMs, required int endMs}) async =>
      HcReadOutcome(value: [
        for (final s in todayHr)
          if (s.timeMs >= startMs && s.timeMs < endMs) s,
      ]);
}

void main() {
  const owner = 'a@example.com';
  const today = '2026-12-09';
  const yesterday = '2026-12-08';
  final now = DateTime(2026, 12, 9, 12);
  final todayMorning = DateTime(2026, 12, 9, 8).millisecondsSinceEpoch;
  const scalarTypes = ['restingHr', 'sleep', 'hrv', 'calories'];
  const spikeTypes = ['spikeSummary', 'spikeCounts'];

  late HcCoverageStore coverage;
  late HealthHistorySync sync;
  late _Hc hc;

  setUp(() async {
    HealthHistorySync.debugResetFlight();
    HealthHistorySync.debugResetPassDiagnostics();
    final historyDisk = _Disk();
    final coverageDisk = _Disk();
    final store = HealthHistoryStore.testInstance()
      ..debugSetStore(
          read: historyDisk.read,
          write: historyDisk.write,
          delete: historyDisk.delete);
    coverage = HcCoverageStore.testInstance()
      ..debugSetStore(
          read: coverageDisk.read,
          write: coverageDisk.write,
          delete: coverageDisk.delete);
    await store.warmFromDisk(currentEmail: owner);
    await coverage.warmFromDisk(currentEmail: owner);
    hc = _Hc();
    sync = HealthHistorySync.withDeps(
      hc: hc,
      store: store,
      now: () => now,
      coverageStore: coverage,
    );
  });

  void zeroOnly() {
    hc.hr = const [(date: yesterday, bpm: 0)];
    hc.sleep = const [(date: yesterday, mins: 0, deep: 0)];
    hc.cal = const [(date: yesterday, kcal: 0)];
    hc.hrv = [
      (
        t: DateTime(2026, 12, 8, 12).millisecondsSinceEpoch,
        ms: 0,
        tier: 100
      ),
    ];
    hc.todayHr = [HrSample(timeMs: todayMorning, bpm: 0)];
  }

  void valid() {
    hc.hr = const [(date: yesterday, bpm: 60)];
    hc.sleep = const [(date: yesterday, mins: 420, deep: 60)];
    hc.cal = const [(date: yesterday, kcal: 500)];
    hc.hrv = [
      (
        t: DateTime(2026, 12, 8, 12).millisecondsSinceEpoch,
        ms: 55,
        tier: 100
      ),
    ];
    hc.todayHr = [HrSample(timeMs: todayMorning, bpm: 72)];
  }

  test('zero-only dates stay uncovered and count as failed', () async {
    zeroOnly();
    await sync.captureInBackground();

    for (final type in scalarTypes) {
      expect(coverage.markFor(yesterday, type), isNull, reason: type);
    }
    for (final type in spikeTypes) {
      expect(coverage.markFor(today, type), isNull, reason: type);
    }
    for (final type in [...scalarTypes, ...spikeTypes]) {
      expect(coverage.lastPass!.perType[type]!.failed, 1, reason: type);
    }
  });

  test('valid dates become covered', () async {
    valid();
    await sync.captureInBackground();

    for (final type in scalarTypes) {
      expect(coverage.markFor(yesterday, type), now.millisecondsSinceEpoch,
          reason: type);
    }
    for (final type in spikeTypes) {
      expect(coverage.markFor(today, type), now.millisecondsSinceEpoch,
          reason: type);
    }
  });

  test('explicit-empty dates become covered', () async {
    await sync.captureInBackground();

    for (final type in [...scalarTypes, ...spikeTypes]) {
      expect(coverage.markFor(yesterday, type), now.millisecondsSinceEpoch,
          reason: type);
    }
  });

  test('an out-of-range HRV day stays uncovered', () async {
    hc.hrv = [
      (
        t: DateTime(2026, 12, 8, 12).millisecondsSinceEpoch,
        ms: 501,
        tier: 100
      ),
    ];
    await sync.captureInBackground();

    expect(coverage.markFor(yesterday, 'hrv'), isNull);
  });

  test('a later successful read covers a previously zero-only date', () async {
    zeroOnly();
    await sync.captureInBackground();
    expect(coverage.markFor(yesterday, 'restingHr'), isNull);

    valid();
    HealthHistorySync.debugResetFlight();
    await sync.captureInBackground();

    for (final type in scalarTypes) {
      expect(coverage.markFor(yesterday, type), now.millisecondsSinceEpoch,
          reason: type);
    }
    for (final type in spikeTypes) {
      expect(coverage.markFor(today, type), now.millisecondsSinceEpoch,
          reason: type);
    }
  });
}
