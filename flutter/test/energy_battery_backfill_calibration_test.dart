import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart' show kHcCoverageTypes;
import 'package:tabs_lab/src/data/hc_coverage_store.dart' show HcCoverageStore;
import 'package:tabs_lab/src/data/health_connect_service.dart'
    show HcReadOutcome, HealthConnectService, HrWindowLedger;
import 'package:tabs_lab/src/data/health_data.dart'
    show HrMinuteBucket, HrSample;
import 'package:tabs_lab/src/data/health_history_store.dart'
    show DailyBiometrics, HealthHistoryStore;
import 'package:tabs_lab/src/data/health_history_sync.dart'
    show HealthHistorySync;
import 'package:tabs_lab/src/data/heart_day_series_store.dart'
    show HeartDaySeriesStore;

import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';

const _owner = 'owner@example.com';

/// Health Connect fake shaped like the capture suite's harness, extended
/// with a switchable aggregate-read failure (the not-connected case).
class _FakeHc extends HealthConnectService {
  _FakeHc({
    this.minuteAggregatesByDate = const {},
    this.aggregateErrorCode,
  });

  final Map<String, List<HrMinuteBucket>> minuteAggregatesByDate;
  final String? aggregateErrorCode;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async =>
      const [];

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)?
    onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) async => HcReadOutcome(value: const []);

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async {
    if (aggregateErrorCode != null) {
      return HcReadOutcome(value: const [], errorCode: aggregateErrorCode);
    }
    final matched = <HrMinuteBucket>[
      for (final buckets in minuteAggregatesByDate.values)
        for (final b in buckets)
          if (b.timeMs >= startMs && b.timeMs < endMs) b,
    ]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return HcReadOutcome(value: matched);
  }
}

/// Minute buckets at a real watch's cadence: one occupied minute every
/// [stepMinutes] from 07:00 across the full waking window. The shipped
/// backfill counted distinct buckets, so anything sparser than one bucket
/// per minute scored under 480 and never counted as a valid day; the
/// battery's own sample path credits each reading with up to five minutes
/// of coverage, so the same day walked from samples is valid.
List<HrMinuteBucket> _watchBuckets(String date, {int stepMinutes = 5}) {
  final start = DateTime.parse(date).add(const Duration(hours: 7));
  return [
    for (var m = 0; m < 16 * 60; m += stepMinutes)
      HrMinuteBucket(
        timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        avgBpm: 72,
        minBpm: 68,
        maxBpm: 76,
      ),
  ];
}

/// One occupied bucket per minute across the whole waking window: the
/// densest shape Health Connect can return.
List<HrMinuteBucket> _denseBuckets(String date) =>
    _watchBuckets(date, stepMinutes: 1);

Future<HcCoverageStore> _coveredPastStore(DateTime now) async {
  final disk = <String, String>{};
  final store = HcCoverageStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await store.warmFromDisk(currentEmail: _owner);
  final todayDate = DateTime.utc(now.year, now.month, now.day);
  final pastDates = [
    for (var i = 1; i <= 180; i++)
      batteryDateKey(todayDate.subtract(Duration(days: i))),
  ];
  final coveredAtMs = now.add(const Duration(days: 2)).millisecondsSinceEpoch;
  for (final type in kHcCoverageTypes) {
    await store.markRead(
      dates: pastDates,
      type: type,
      readAtMs: coveredAtMs,
      now: now,
    );
  }
  return store;
}

HeartDaySeriesStore _emptySeriesStore() {
  final files = <String, String>{};
  String? index;
  final store = HeartDaySeriesStore.testInstance();
  store.debugSetIO(
    readDay: (d) async => files[d],
    writeDay: (d, json) async => files[d] = json,
    deleteDay: (d) async => files.remove(d),
    readIndex: () async => index,
    writeIndex: (json) async => index = json,
  );
  return store;
}

Future<HealthHistoryStore> _historyStoreWithRows(
  List<DailyBiometrics> rows,
  DateTime now,
) async {
  final disk = <String, String>{};
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await store.warmFromDisk(currentEmail: _owner);
  await store.mergeCaptureLeg(
    rows,
    stamp: store.ownerStamp,
    obtainedAtMs: now.millisecondsSinceEpoch,
  );
  return store;
}

/// An empty battery store, optionally carrying a first-bound date from an
/// earlier day (the account-creation date the forward count runs from),
/// written as the store's own persisted blob so the warm path adopts it.
Future<EnergyBatteryStore> _batteryStore({String? firstBoundDate}) async {
  final disk = <String, String>{};
  final store = EnergyBatteryStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  if (firstBoundDate != null) {
    disk['${EnergyBatteryStore.storageKey}_epoch'] = 'bound-epoch';
    disk[EnergyBatteryStore.storageKey] = jsonEncode({
      'ownerEmail': _owner,
      'ownerEpoch': 'bound-epoch',
      'persistedGeneration': 1,
      'days': <String, Object?>{},
      'live': <String, Object?>{},
      'samples': <String, Object?>{},
      'features': <String, Object?>{},
      'startOverrides': <String, Object?>{},
      'calibration': null,
      'firstBoundDate': firstBoundDate,
    });
  }
  await store.warmFromDisk(currentEmail: _owner);
  return store;
}

DailyBiometrics _historyRow(String date) => DailyBiometrics(
  date: date,
  restingHrBpm: 62,
  sleepMinutes: 480,
  hrvRmssdMs: 50,
  minutesOver100: 46,
  minutesOver120: 12,
  spikeCount: 42,
);

List<DailyBiometrics> _rowsFor(Iterable<String> dates) => [
  for (final date in dates) _historyRow(date),
];

Future<bool> _runCapture({
  required HealthHistoryStore historyStore,
  required EnergyBatteryStore batteryStore,
  required _FakeHc hc,
  required DateTime now,
}) async {
  final sync = HealthHistorySync.withDeps(
    hc: hc,
    store: historyStore,
    now: () => now,
    coverageStore: await _coveredPastStore(now),
    seriesStore: _emptySeriesStore(),
    batteryStore: batteryStore,
  );
  return sync.captureInBackground();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HealthHistorySync.debugResetFlight();
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
  });

  group('Tyson calibration ruling (Dec 17, 2026)', () {
    test(
      'case 1: 7 valid Health Connect days inside the last 7 calibrate on the first capture pass',
      () async {
        final now = DateTime(2026, 12, 17, 21);
        const today = '2026-12-17';
        final lastSeven = [
          for (var day = 10; day <= 16; day++) '2026-12-$day',
        ];
        // Established account: biometrics history runs well past the
        // calibration window; the last 7 days carry full spike aggregates.
        final rows = _rowsFor([
          for (var day = 27; day <= 30; day++) '2026-11-$day',
          for (var day = 1; day <= 16; day++)
            '2026-12-${day.toString().padLeft(2, '0')}',
        ]);
        final historyStore = await _historyStoreWithRows(rows, now);
        final batteryStore = await _batteryStore();
        final hc = _FakeHc(
          minuteAggregatesByDate: {
            for (final date in lastSeven) date: _watchBuckets(date),
          },
        );

        expect(
          await _runCapture(
            historyStore: historyStore,
            batteryStore: batteryStore,
            hc: hc,
            now: now,
          ),
          isTrue,
        );

        expect(
          batteryStore.validCalibrationDayCount(beforeDate: today),
          CALIBRATION_VALID_DAYS,
          reason:
              'The learning counter must see the backfilled valid days, not zero',
        );
        expect(
          batteryStore.calibration,
          isNotNull,
          reason:
              'An account whose Health Connect history covers the last 7 days '
              'calibrates immediately; it does not start at Day 1 of 7',
        );
        // Every day carries the same aggregates (46 / 12 / 42), so the
        // median after dropping the single highest is the aggregate EU.
        expect(
          batteryStore.calibration!.b0,
          aggregateBatteryEu(
            minutesOver100: 46,
            minutesOver120: 12,
            spikeCount: 42,
          ),
        );
      },
    );

    test('seven covered zero-exertion days are valid history', () async {
      final now = DateTime(2026, 12, 17, 21);
      final dates = [for (var day = 10; day <= 16; day++) '2026-12-$day'];
      final historyStore = await _historyStoreWithRows([
        for (final date in dates)
          DailyBiometrics(date: date, restingHrBpm: 62,
            minutesOver100: 0, minutesOver120: 0, spikeCount: 0),
      ], now);
      final batteryStore = await _batteryStore();
      await _runCapture(historyStore: historyStore, batteryStore: batteryStore,
        hc: _FakeHc(minuteAggregatesByDate: {
          for (final date in dates) date: _watchBuckets(date),
        }), now: now);
      expect(batteryStore.validCalibrationDayCount(beforeDate: '2026-12-17'), 7);
      expect(batteryStore.calibration, isNotNull);
      expect(batteryStore.calibration!.b0, EnergyBatteryConfig.defaults.b0Floor);
    });

    test(
      'case 1b: recent valid days inside the last 7 count toward the 7 while the rest top up going forward',
      () async {
        final now = DateTime(2026, 12, 17, 21);
        const today = '2026-12-17';
        final freshDays = [
          '2026-12-13',
          '2026-12-14',
          '2026-12-15',
          '2026-12-16',
        ];
        final rows = _rowsFor([
          for (var day = 27; day <= 30; day++) '2026-11-$day',
          for (var day = 1; day <= 16; day++)
            '2026-12-${day.toString().padLeft(2, '0')}',
        ]);
        final historyStore = await _historyStoreWithRows(rows, now);
        final batteryStore = await _batteryStore();
        final before = resolveTodayBattery(
          store: batteryStore, today: today, expectedOwnerEmail: _owner,
        );
        expect(before.stackState.historyStatus, 'Waiting for history');
        // Only four of the last 7 days have full waking coverage.
        final hc = _FakeHc(
          minuteAggregatesByDate: {
            for (final date in freshDays) date: _watchBuckets(date),
          },
        );

        expect(
          await _runCapture(
            historyStore: historyStore,
            batteryStore: batteryStore,
            hc: hc,
            now: now,
          ),
          isTrue,
        );

        expect(
          batteryStore.validCalibrationDayCount(beforeDate: today),
          4,
          reason: 'The four fresh valid days count; the wait is for 3 more',
        );
        final rebuilt = resolveTodayBattery(
          store: batteryStore, today: today, expectedOwnerEmail: _owner,
        );
        expect(rebuilt.stackState.validDays, 4);
        expect(rebuilt.stackState.historyStatus, isNull);
        final other = resolveTodayBattery(
          store: batteryStore, today: today, expectedOwnerEmail: 'other@example.com',
        );
        expect(other.stackState.mode, BatteryStackMode.noData);
        expect(batteryStore.calibration, isNull);
      },
    );

    test(
      'case 2: history older than a week does not count; the 7 days count forward from account creation',
      () async {
        final now = DateTime(2026, 12, 17, 21);
        const today = '2026-12-17';
        // Newest Health Connect data is 8 to 14 days old: complete rows and
        // dense buckets, but nothing inside the last 7 days.
        final staleDays = [
          for (var day = 3; day <= 9; day++) '2026-12-0$day',
        ];
        final rows = _rowsFor([
          for (var day = 27; day <= 30; day++) '2026-11-$day',
          for (var day = 1; day <= 9; day++) '2026-12-0$day',
        ]);
        final historyStore = await _historyStoreWithRows(rows, now);
        // The battery bound to this account today (fresh install of the
        // battery): none of the stale days are its to count.
        final batteryStore = await _batteryStore();
        final hc = _FakeHc(
          minuteAggregatesByDate: {
            for (final date in staleDays) date: _denseBuckets(date),
          },
        );

        expect(
          await _runCapture(
            historyStore: historyStore,
            batteryStore: batteryStore,
            hc: hc,
            now: now,
          ),
          isTrue,
        );

        expect(
          batteryStore.validCalibrationDayCount(beforeDate: today),
          0,
          reason:
              'Stale history inside the old 28-day window must not count '
              'toward calibration',
        );
        expect(
          batteryStore.calibration,
          isNull,
          reason:
              'Calibration waits for 7 valid days counted forward from '
              'account creation when the stored history is stale',
        );
      },
    );

    test(
      'case 2b: days counted forward from an earlier account creation calibrate once 7 valid days accumulate',
      () async {
        final now = DateTime(2026, 12, 17, 21);
        const today = '2026-12-17';
        // The account was created on Dec 5. Valid days landed on Dec 5..11:
        // older than the fresh window, but counted forward from creation.
        final forwardDays = [
          for (var day = 5; day <= 11; day++)
            '2026-12-${day.toString().padLeft(2, '0')}',
        ];
        final rows = _rowsFor([
          for (var day = 27; day <= 30; day++) '2026-11-$day',
          for (var day = 1; day <= 11; day++)
            '2026-12-${day.toString().padLeft(2, '0')}',
        ]);
        final historyStore = await _historyStoreWithRows(rows, now);
        final batteryStore = await _batteryStore(
          firstBoundDate: '2026-12-05',
        );
        final hc = _FakeHc(
          minuteAggregatesByDate: {
            for (final date in forwardDays) date: _denseBuckets(date),
          },
        );

        expect(
          await _runCapture(
            historyStore: historyStore,
            batteryStore: batteryStore,
            hc: hc,
            now: now,
          ),
          isTrue,
        );

        expect(
          batteryStore.validCalibrationDayCount(beforeDate: today),
          CALIBRATION_VALID_DAYS,
        );
        expect(batteryStore.calibration, isNotNull);
      },
    );

    test(
      'case 3: Health Connect not connected holds the pre-start form',
      () async {
        final now = DateTime(2026, 12, 17, 21);
        const today = '2026-12-17';
        final rows = _rowsFor([
          for (var day = 27; day <= 30; day++) '2026-11-$day',
          for (var day = 1; day <= 16; day++)
            '2026-12-${day.toString().padLeft(2, '0')}',
        ]);
        final historyStore = await _historyStoreWithRows(rows, now);
        final batteryStore = await _batteryStore();
        // The aggregate read fails the way a missing grant fails it: the
        // battery can seed nothing and must sit in its pre-start form.
        final hc = _FakeHc(aggregateErrorCode: 'NO_CHANNEL');

        expect(
          await _runCapture(
            historyStore: historyStore,
            batteryStore: batteryStore,
            hc: hc,
            now: now,
          ),
          isTrue,
        );

        expect(batteryStore.validCalibrationDayCount(beforeDate: today), 0);
        expect(batteryStore.calibration, isNull);
        for (var day = 10; day <= 16; day++) {
          expect(await batteryStore.readSummary('2026-12-$day'), isNull);
        }
      },
    );
  });
}
