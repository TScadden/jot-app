import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/battery_depletion_notification.dart';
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

class _RecordingBatteryNotifier implements BatteryDepletionNotifier {
  int calls = 0;

  @override
  Future<bool> show({required bool Function() isCurrent}) async {
    if (!isCurrent()) return false;
    calls++;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HealthHistorySync.debugResetFlight();
  });
  tearDown(() {
    HealthHistorySync.debugResetFlight();
  });

  test('background capture alerts once on current real depletion', () async {
    const today = '2026-12-15';
    var now = DateTime(2026, 12, 15, 8, 5);
    final historyStore = await _seedBaselineHistory(
      disk: {}, now: now,
    );
    final batteryStore = await _seedCalibratedBatteryStore(
      disk: {}, setOnDate: today, initialB0: 40.0,
    );
    final samples = <String, List<HrSample>>{
      today: [_hrSample(today, 8, 4, 62)],
    };
    final hc = _FakeCaptureHc(
      rhrRows: const [(date: today, bpm: 62)],
      sleepRows: const [(date: today, mins: 480, deep: 90)],
      hrvSamples: [(t: _dayTimeMs(today, 2), ms: 50.0, tier: 100)],
      samplesByDate: samples,
    );
    final notifier = _RecordingBatteryNotifier();
    final sync = HealthHistorySync.withDeps(
      hc: hc,
      store: historyStore,
      now: () => now,
      coverageStore: await _coveredPastStore(now),
      seriesStore: _emptySeriesStore(),
      batteryStore: batteryStore,
      batteryDepletionNotifier: notifier,
    );
    expect(await sync.captureInBackground(), isTrue);
    expect(batteryStore.peekDay(today)?.endRemainingPercent, greaterThan(0));
    expect(notifier.calls, 0);

    now = DateTime(2026, 12, 15, 8, 40);
    samples[today] = [
      _hrSample(today, 8, 4, 62),
      for (var minute = 5; minute < 40; minute++)
        _hrSample(today, 8, minute, 180),
    ];
    expect(await sync.captureInBackground(), isTrue);
    expect(batteryStore.peekDay(today)?.endRemainingPercent, lessThanOrEqualTo(0));
    expect(notifier.calls, 1);

    now = DateTime(2026, 12, 15, 9, 15);
    expect(await sync.captureInBackground(), isTrue);
    await sync.recoverTodayBatteryFromSavedHeart();
    expect(notifier.calls, 1);
  });

  test('durable episode: exact zero, repeat, restart, recovery and owner fence',
      () async {
    const today = '2026-12-15';
    final disk = <String, String>{};
    var store = await _seedCalibratedBatteryStore(
      disk: disk, setOnDate: today, initialB0: 40.0,
    );
    var calls = 0;
    Future<void> observe(
      List<HrSample> samples, {
      required int clockMinute,
      int start = 25,
      String day = today,
      bool live = true,
      EnergyBatteryStoreStamp? stamp,
    }) => store.writeBatterySamples(
      daySeed: _validDaySummary(day, b0: 40, startPercent: start),
      samples: [
        for (final sample in samples)
          BatteryHrSample(timeMs: sample.timeMs, bpm: sample.bpm),
      ],
      computedAtMs: _dayTimeMs(day, 8, clockMinute),
      stamp: stamp ?? store.ownerStamp,
      depletionObservationClock:
          live ? DateTime(2026, 12, 15, 8, clockMinute) : null,
      onDepleted: () async { calls++; },
    );

    await observe([], clockMinute: 1);
    expect(calls, 0, reason: 'missing data is not an observation');
    await observe([_hrSample(today, 8, 1, 62)], clockMinute: 2);
    expect(store.peekDay(today)?.endRemainingPercent, 25);
    expect(calls, 0);
    final depletion = [
      for (var minute = 2; minute <= 6; minute++)
        _hrSample(today, 8, minute, 180),
    ];
    await observe(depletion, clockMinute: 7);
    expect(store.peekDay(today)?.endRemainingPercent, 0);
    expect(calls, 1);
    await observe(depletion, clockMinute: 8);
    expect(calls, 1);

    final reopened = EnergyBatteryStore.testInstance();
    reopened.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    await reopened.warmFromDisk(currentEmail: _owner);
    store = reopened;
    await observe([_hrSample(today, 8, 7, 180)], clockMinute: 8);
    expect(calls, 1, reason: 'persisted episode survives restart');

    // The corrected morning start is now known positive on NEW evidence.
    await observe([_hrSample(today, 8, 8, 62)], clockMinute: 9, start: 100);
    expect(store.peekDay(today)?.endRemainingPercent, greaterThan(0));
    await observe([
      for (var minute = 9; minute <= 24; minute++)
        _hrSample(today, 8, minute, 180),
    ], clockMinute: 25, start: 100);
    expect(store.peekDay(today)?.endRemainingPercent, lessThanOrEqualTo(0));
    expect(calls, 2, reason: 'known recovery rearms the next depletion');

    final oldStamp = store.ownerStamp;
    await store.warmFromDisk(currentEmail: 'different@example.com');
    await observe([_hrSample(today, 8, 25, 180)], clockMinute: 26, stamp: oldStamp);
    expect(calls, 2, reason: 'old-owner work cannot post');
  });

  test('historical, stale and first-observed zero never send', () async {
    const today = '2026-12-15';
    final store = await _seedCalibratedBatteryStore(
      disk: {}, setOnDate: today, initialB0: 40.0,
    );
    var calls = 0;
    Future<void> write(String day, List<int> bpms, DateTime? observedAt) =>
        store.writeBatterySamples(
          daySeed: _validDaySummary(day, b0: 40, startPercent: 25),
          samples: [
            for (var i = 0; i < bpms.length; i++)
              BatteryHrSample(timeMs: _dayTimeMs(day, 8, i), bpm: bpms[i]),
          ],
          computedAtMs: _dayTimeMs(day, 9),
          stamp: store.ownerStamp,
          samplesAreComplete: day != today,
          depletionObservationClock: observedAt,
          onDepleted: () async { calls++; },
        );
    await write('2026-12-14', List.filled(10, 180), DateTime(2026, 12, 15, 8, 10));
    await write(today, List.filled(10, 180), null); // cache-only rebuild
    await write(today, List.filled(10, 180), DateTime(2026, 12, 15, 10)); // stale
    expect(calls, 0);
    await write(today, [...List.filled(10, 180), 180], DateTime(2026, 12, 15, 8, 11));
    expect(store.peekDay(today)?.endRemainingPercent, lessThanOrEqualTo(0));
    expect(calls, 0, reason: 'a first observation of an already empty battery is not a transition');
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
