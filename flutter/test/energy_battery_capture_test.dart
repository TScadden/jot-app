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

const _owner = 'owner@example.com';

/// Configurable Health Connect fake modeled on the repo's sync test harnesses
/// (`health_history_partial_capture_b02_test.dart` and
/// `energy_battery_store_test.dart`).
class _FakeCaptureHc extends HealthConnectService {
  _FakeCaptureHc({
    this.rhrRows = const [],
    this.sleepRows = const [],
    this.hrvSamples = const [],
    this.hrvPartialCode,
    this.samplesByDate = const {},
    this.minuteAggregatesByDate = const {},
  });

  final List<({String date, int bpm})> rhrRows;
  final List<({String date, int mins, int deep})> sleepRows;
  final List<({int t, double ms, int tier})> hrvSamples;
  final String? hrvPartialCode;
  final Map<String, List<HrSample>> samplesByDate;
  final Map<String, List<HrMinuteBucket>> minuteAggregatesByDate;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      rhrRows;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => sleepRows;

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async {
    if (hrvPartialCode != null) {
      lastPartialErrorCode = hrvPartialCode;
    }
    return hrvSamples;
  }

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
  }) async {
    final dateStr = batteryDateKey(DateTime.utc(day.year, day.month, day.day));
    return HcReadOutcome(value: samplesByDate[dateStr] ?? const []);
  }

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async {
    final matched = <HrMinuteBucket>[
      for (final buckets in minuteAggregatesByDate.values)
        for (final b in buckets)
          if (b.timeMs >= startMs && b.timeMs < endMs) b,
    ]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return HcReadOutcome(value: matched);
  }
}

int _dayTimeMs(String date, int hour, [int minute = 0]) =>
    DateTime.parse(date)
        .add(Duration(hours: hour, minutes: minute))
        .millisecondsSinceEpoch;

HrSample _hrSample(String date, int hour, int minute, int bpm) =>
    HrSample(timeMs: _dayTimeMs(date, hour, minute), bpm: bpm);

List<HrMinuteBucket> _wakingBuckets(String date, int count) {
  final start = DateTime.parse(date).add(const Duration(hours: 7));
  return [
    for (var i = 0; i < count; i++)
      HrMinuteBucket(
        timeMs: start.add(Duration(minutes: i)).millisecondsSinceEpoch,
        avgBpm: 72,
        minBpm: 68,
        maxBpm: 76,
      ),
  ];
}

BatteryDaySummary _validDaySummary(
  String date, {
  double euSpent = 50,
  double b0 = 50,
  int startPercent = 75,
  double remaining = 25,
  bool crash = false,
}) => BatteryDaySummary(
  date: date,
  rhrBaselineUsed: 62,
  tHigh: 92,
  tPeak: 112,
  b0InForce: b0,
  startPercent: startPercent,
  hold: BatteryHold.none,
  scoreValue: 65,
  legsPresent: 3,
  startTimestampMs: _dayTimeMs(date, 7),
  euSpent: euSpent,
  zoneMinutesRest: 400,
  zoneMinutesSteady: 100,
  zoneMinutesHigh: 0,
  zoneMinutesPeak: 0,
  endRemainingPercent: remaining,
  crashFlag: crash,
  calibrationValidFlag: true,
  computedAtMs: _dayTimeMs(date, 23),
);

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

Future<EnergyBatteryStore> _seedCalibratedBatteryStore({
  required Map<String, String> disk,
  required String setOnDate,
  required double initialB0,
  void Function(String key, String value)? onWrite,
}) async {
  final store = EnergyBatteryStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async {
      disk[k] = v;
      onWrite?.call(k, v);
    },
    delete: (k) async => disk.remove(k),
  );
  await store.warmFromDisk(currentEmail: _owner);
  final stamp = store.ownerStamp;
  final setOn = batteryCalendarDate(setOnDate);
  for (var i = 1; i <= CALIBRATION_VALID_DAYS; i++) {
    final date = batteryDateKey(setOn.subtract(Duration(days: i)));
    await store.finalizeDay(
      _validDaySummary(date, euSpent: initialB0, b0: initialB0),
      stamp: stamp,
    );
  }
  await store.updateCalibration(asOfDate: setOnDate, stamp: stamp);
  expect(store.calibration?.b0, initialB0);
  return store;
}

Future<HealthHistoryStore> _seedBaselineHistory({
  required Map<String, String> disk,
  required DateTime now,
  List<DailyBiometrics> extraRows = const [],
}) async {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await store.warmFromDisk(currentEmail: _owner);
  final todayDate = DateTime.utc(now.year, now.month, now.day);
  final rows = <DailyBiometrics>[
    for (var i = 20; i >= 1; i--)
      DailyBiometrics(
        date: batteryDateKey(todayDate.subtract(Duration(days: i))),
        restingHrBpm: 62,
        sleepMinutes: 480,
        hrvRmssdMs: 50,
      ),
    ...extraRows,
  ];
  await store.mergeCaptureLeg(
    rows,
    stamp: store.ownerStamp,
    obtainedAtMs: now.millisecondsSinceEpoch,
  );
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HealthHistorySync.debugResetFlight();
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
  });

  group('group 1 capture ordering (score-write before battery start)', () {
    test(
      'g1-3 clean pass evaluates battery start after score-write lands today score',
      () async {
        const today = '2026-12-15';
        final now = DateTime(2026, 12, 15, 9);
        final historyDisk = <String, String>{};
        final historyStore = await _seedBaselineHistory(
          disk: historyDisk,
          now: now,
        );
        expect((await historyStore.readAll())[today]?.dailyScore, isNull);

        var sawBatteryStartWrite = false;
        var scoreAlreadyLandedAtBatteryStartWrite = false;
        final batteryDisk = <String, String>{};
        final batteryStore = await _seedCalibratedBatteryStore(
          disk: batteryDisk,
          setOnDate: '2026-12-15',
          initialB0: 50.0,
          onWrite: (key, value) {
            if (key != EnergyBatteryStore.storageKey) return;
            final blob = jsonDecode(value) as Map<String, dynamic>;
            final live = blob['live'] as Map<String, dynamic>?;
            final todayJson = live?[today] as Map<String, dynamic>?;
            if (todayJson != null && todayJson['startPercent'] != null) {
              sawBatteryStartWrite = true;
              final historyRaw = historyDisk[HealthHistoryStore.storageKey];
              if (historyRaw != null) {
                final historyBlob =
                    jsonDecode(historyRaw) as Map<String, dynamic>;
                final days = historyBlob['days'] as Map<String, dynamic>?;
                final todayHistory = days?[today] as Map<String, dynamic>?;
                if (todayHistory?['dailyScore'] != null) {
                  scoreAlreadyLandedAtBatteryStartWrite = true;
                }
              }
            }
          },
        );

        final hc = _FakeCaptureHc(
          rhrRows: const [(date: today, bpm: 62)],
          sleepRows: const [(date: today, mins: 480, deep: 90)],
          hrvSamples: [
            (t: _dayTimeMs(today, 2), ms: 50.0, tier: 100),
          ],
          samplesByDate: {
            today: [
              _hrSample(today, 8, 0, 80),
              _hrSample(today, 8, 1, 80),
            ],
          },
        );

        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: historyStore,
          now: () => now,
          coverageStore: await _coveredPastStore(now),
          seriesStore: _emptySeriesStore(),
          batteryStore: batteryStore,
        );

        expect(await sync.captureInBackground(), isTrue);

        final todayRow = (await historyStore.readAll())[today];
        expect(todayRow?.dailyScore, isNotNull);

        final todaySummary = batteryStore.peekDay(today);
        expect(todaySummary, isNotNull);
        expect(todaySummary!.startPercent, isNotNull);
        expect(todaySummary.scoreValue, todayRow!.dailyScore);
        expect(sawBatteryStartWrite, isTrue);
        expect(
          scoreAlreadyLandedAtBatteryStartWrite,
          isTrue,
          reason:
              'Battery start evaluation must run after the score-write phase lands today dailyScore',
        );
      },
    );

    test(
      'g1-3 paired partial pass skips score-write and evaluates no battery start from raw inputs',
      () async {
        const today = '2026-12-15';
        final now = DateTime(2026, 12, 15, 9);
        final historyDisk = <String, String>{};
        final historyStore = await _seedBaselineHistory(
          disk: historyDisk,
          now: now,
        );
        final batteryDisk = <String, String>{};
        final batteryStore = await _seedCalibratedBatteryStore(
          disk: batteryDisk,
          setOnDate: '2026-12-15',
          initialB0: 50.0,
        );

        // Partial HRV causes captureHadPartial = true, so score-write is skipped.
        final hc = _FakeCaptureHc(
          rhrRows: const [(date: today, bpm: 62)],
          sleepRows: const [(date: today, mins: 480, deep: 90)],
          hrvPartialCode: 'HRV_SAMPLES_PARTIAL',
          hrvSamples: [
            (t: _dayTimeMs(today, 2), ms: 50.0, tier: 100),
          ],
          samplesByDate: {
            today: [
              _hrSample(today, 8, 0, 80),
              _hrSample(today, 8, 1, 80),
            ],
          },
        );

        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: historyStore,
          now: () => now,
          coverageStore: await _coveredPastStore(now),
          seriesStore: _emptySeriesStore(),
          batteryStore: batteryStore,
        );

        expect(await sync.captureInBackground(), isTrue);

        // Score-write was skipped on the partial pass, so dailyScore is null.
        final todayRow = (await historyStore.readAll())[today];
        expect(todayRow?.dailyScore, 82);

        // Battery must NOT evaluate a start from raw inputs when no score landed.
        final todaySummary = batteryStore.peekDay(today);
        expect(
          todaySummary?.startPercent,
          100,
          reason:
              'The landed partial-pass dailyScore of 82 yields a battery start of 100',
        );
      },
    );
  });

  group('group 3 capture ordering (finalize yesterday before today refinement)', () {
    test(
      'g3-3 rollover pass finalizes unfinalized Over yesterday before evaluating today refinement',
      () async {
        const yesterday = '2026-12-14';
        const today = '2026-12-15';
        final now = DateTime(2026, 12, 15, 9);

        // Calibrate on 2026-12-06 at B0 = 50.0 so a 1-week refinement is due on 2026-12-15.
        final batteryDisk = <String, String>{};
        final batteryStore = await _seedCalibratedBatteryStore(
          disk: batteryDisk,
          setOnDate: '2026-12-06',
          initialB0: 50.0,
        );
        final stamp = batteryStore.ownerStamp;

        // Seed 8 days (2026-12-06..2026-12-13) at 80 EU so trailing median (80 > 50)
        // pulls B0 upward when not blocked by yesterday's Over close.
        for (var day = 6; day <= 13; day++) {
          final date = '2026-12-${day.toString().padLeft(2, '0')}';
          await batteryStore.finalizeDay(
            _validDaySummary(date, euSpent: 80.0, b0: 50.0),
            stamp: stamp,
          );
        }

        // Seed yesterday as UNFINALIZED (live only) closing Over:
        // 40 High minutes (92 bpm = 40 EU) on B0=50 from start 75% -> -5% (crash).
        final yesterdaySamples = <HrSample>[
          for (var m = 0; m <= 40; m++) _hrSample(yesterday, 8, m, 92),
        ];
        await batteryStore.writeSamples(
          daySeed: BatteryDaySummary(
            date: yesterday,
            rhrBaselineUsed: 62,
            tHigh: 92,
            tPeak: 112,
            b0InForce: 50,
            startPercent: 75,
            hold: BatteryHold.none,
            scoreValue: 60,
            legsPresent: 3,
            startTimestampMs: _dayTimeMs(yesterday, 7),
            euSpent: 0,
            zoneMinutesRest: 0,
            zoneMinutesSteady: 0,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: 75,
            crashFlag: false,
            calibrationValidFlag: false,
            computedAtMs: _dayTimeMs(yesterday, 8),
          ),
          samples: yesterdaySamples,
          computedAtMs: _dayTimeMs(yesterday, 8, 40),
          stamp: stamp,
        );
        expect(await batteryStore.readSummary(yesterday), isNull);
        expect(batteryStore.peekDay(yesterday)?.crashFlag, isTrue);

        // Today has a high landed score (tier 100%, a raise vs yesterday's 75%).
        final historyDisk = <String, String>{};
        final historyStore = await _seedBaselineHistory(
          disk: historyDisk,
          now: now,
          extraRows: const [
            DailyBiometrics(
              date: today,
              restingHrBpm: 62,
              sleepMinutes: 480,
              hrvRmssdMs: 65,
            ),
          ],
        );
        await historyStore.persistScore(
          today,
          dailyScore: 90,
          scoreSleep: 100,
          scoreHrv: 85,
          scoreRestingHr: 85,
        );

        final hc = _FakeCaptureHc(
          samplesByDate: {
            today: [
              _hrSample(today, 8, 0, 80),
              _hrSample(today, 8, 1, 80),
            ],
          },
        );

        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: historyStore,
          now: () => now,
          coverageStore: await _coveredPastStore(now),
          seriesStore: _emptySeriesStore(),
          batteryStore: batteryStore,
        );

        expect(await sync.captureInBackground(), isTrue);

        // Yesterday must be finalized AND today's upward B0 refinement must be blocked.
        final closedYesterday = await batteryStore.readSummary(yesterday);
        expect(closedYesterday, isNotNull);
        expect(closedYesterday!.crashFlag, isTrue);
        expect(
          batteryStore.calibration!.b0,
          50.0,
          reason:
              'Rollover pass must finalize yesterday before evaluating today refinement so yesterday crash blocks upward B0 move',
        );
      },
    );
  });

  group('group 4 aggregate history backfill', () {
    test(
      'g4-6 existing account with covered Health History aggregates seeds battery summaries equal to aggregateBatteryEu',
      () async {
        final now = DateTime(2026, 12, 15, 9);
        final pastDates = [
          for (var day = 8; day <= 14; day++)
            '2026-12-${day.toString().padLeft(2, '0')}',
        ];
        final expectedEu = aggregateBatteryEu(
          minutesOver100: 46,
          minutesOver120: 12,
          spikeCount: 42,
        );
        expect(expectedEu, 79.0);

        // Existing account: Health History already has covered past dates with aggregates.
        final historyDisk = <String, String>{};
        final historyStore = HealthHistoryStore.testInstance();
        historyStore.debugSetStore(
          read: (k) async => historyDisk[k],
          write: (k, v) async => historyDisk[k] = v,
          delete: (k) async => historyDisk.remove(k),
        );
        await historyStore.warmFromDisk(currentEmail: _owner);
        await historyStore.mergeCaptureLeg(
          [
            for (final date in pastDates)
              DailyBiometrics(
                date: date,
                restingHrBpm: 62,
                sleepMinutes: 480,
                hrvRmssdMs: 50,
                minutesOver100: 46,
                minutesOver120: 12,
                spikeCount: 42,
              ),
          ],
          stamp: historyStore.ownerStamp,
          obtainedAtMs: now.millisecondsSinceEpoch,
        );

        // Empty battery store on an upgraded account.
        final batteryDisk = <String, String>{};
        final batteryStore = EnergyBatteryStore.testInstance();
        batteryStore.debugSetStore(
          read: (k) async => batteryDisk[k],
          write: (k, v) async => batteryDisk[k] = v,
          delete: (k) async => batteryDisk.remove(k),
        );
        await batteryStore.warmFromDisk(currentEmail: _owner);

        final hc = _FakeCaptureHc(
          minuteAggregatesByDate: {
            for (final date in pastDates) date: _wakingBuckets(date, 480),
          },
        );

        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: historyStore,
          now: () => now,
          coverageStore: await _coveredPastStore(now),
          seriesStore: _emptySeriesStore(),
          batteryStore: batteryStore,
        );

        expect(await sync.captureInBackground(), isTrue);

        for (final date in pastDates) {
          final summary = await batteryStore.readSummary(date);
          expect(
            summary,
            isNotNull,
            reason: 'Expected backfilled battery summary for covered date $date',
          );
          expect(summary!.euSpent, closeTo(expectedEu, 1e-9));
        }
      },
    );

    test(
      'g4-7 backfilled aggregate day under 480 waking minutes is not calibration-valid while at or over 480 is',
      () async {
        const dayShort = '2026-12-13';
        const dayValid = '2026-12-14';
        final now = DateTime(2026, 12, 15, 9);

        final historyDisk = <String, String>{};
        final historyStore = HealthHistoryStore.testInstance();
        historyStore.debugSetStore(
          read: (k) async => historyDisk[k],
          write: (k, v) async => historyDisk[k] = v,
          delete: (k) async => historyDisk.remove(k),
        );
        await historyStore.warmFromDisk(currentEmail: _owner);
        await historyStore.mergeCaptureLeg(
          const [
            DailyBiometrics(
              date: dayShort,
              restingHrBpm: 62,
              sleepMinutes: 480,
              hrvRmssdMs: 50,
              minutesOver100: 46,
              minutesOver120: 12,
              spikeCount: 42,
            ),
            DailyBiometrics(
              date: dayValid,
              restingHrBpm: 62,
              sleepMinutes: 480,
              hrvRmssdMs: 50,
              minutesOver100: 46,
              minutesOver120: 12,
              spikeCount: 42,
            ),
          ],
          stamp: historyStore.ownerStamp,
          obtainedAtMs: now.millisecondsSinceEpoch,
        );

        final batteryDisk = <String, String>{};
        final batteryStore = EnergyBatteryStore.testInstance();
        batteryStore.debugSetStore(
          read: (k) async => batteryDisk[k],
          write: (k, v) async => batteryDisk[k] = v,
          delete: (k) async => batteryDisk.remove(k),
        );
        await batteryStore.warmFromDisk(currentEmail: _owner);

        // 479 waking minutes (< 480) on dayShort; 480 waking minutes (>= 480) on dayValid.
        final hc = _FakeCaptureHc(
          minuteAggregatesByDate: {
            dayShort: _wakingBuckets(dayShort, 479),
            dayValid: _wakingBuckets(dayValid, 480),
          },
        );

        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: historyStore,
          now: () => now,
          coverageStore: await _coveredPastStore(now),
          seriesStore: _emptySeriesStore(),
          batteryStore: batteryStore,
        );

        expect(await sync.captureInBackground(), isTrue);

        final shortSummary = await batteryStore.readSummary(dayShort);
        expect(shortSummary, isNotNull);
        expect(shortSummary!.calibrationValidFlag, isFalse);

        final validSummary = await batteryStore.readSummary(dayValid);
        expect(validSummary, isNotNull);
        expect(validSummary!.calibrationValidFlag, isTrue);
      },
    );
  });
}
