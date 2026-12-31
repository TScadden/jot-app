import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_score.dart' show computeDailyScore;
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_features.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart' show kHcCoverageTypes;
import 'package:tabs_lab/src/data/hc_coverage_store.dart' show HcCoverageStore;
import 'package:tabs_lab/src/data/health_connect_service.dart'
    show HcReadOutcome, HealthConnectService, HrWindowLedger;
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/health_history_queries.dart'
    show historyDateStr;
import 'package:tabs_lab/src/data/health_history_store.dart'
    show DailyBiometrics, HealthHistoryStore;
import 'package:tabs_lab/src/data/health_history_sync.dart'
    show HealthHistorySync;
import 'package:tabs_lab/src/data/heart_day_series_store.dart'
    show HeartDaySeriesStore;
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

import 'test_helpers.dart' show FakeSessionStore;

const _owner = 'owner@example.com';
const _otherOwner = 'other@example.com';
const _date = '2026-12-15';
const _version = 'energy_battery_v1';

EnergyBatteryStore _wireStore(
  Map<String, String> disk,
  EnergyBatteryStore store,
) {
  store.debugSetStore(
    read: (key) async => disk[key],
    write: (key, value) async => disk[key] = value,
    delete: (key) async => disk.remove(key),
  );
  return store;
}

Future<EnergyBatteryStore> _openStore(
  Map<String, String> disk, {
  String owner = _owner,
}) async {
  final store = _wireStore(disk, EnergyBatteryStore.testInstance());
  await store.warmFromDisk(currentEmail: owner);
  return store;
}

class _FakeAccountBackend extends TabsBackend {
  _FakeAccountBackend(FakeSessionStore session)
    : super(
        sessionStore: session,
        client: MockClient((request) async {
          fail('Unexpected account request: ${request.method}');
        }),
      );

  @override
  Future<bool> logoutAccount() async => true;

  @override
  Future<bool> deleteAccount() async => true;
}

void _mockSecureStorage() {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final platformDisk = <String, String>{};
  messenger.setMockMethodCallHandler(channel, (call) async {
    final args = call.arguments as Map<Object?, Object?>?;
    final key = args?['key'] as String?;
    switch (call.method) {
      case 'read':
        return platformDisk[key];
      case 'readAll':
        return Map<String, String>.of(platformDisk);
      case 'containsKey':
        return platformDisk.containsKey(key);
      case 'write':
        platformDisk[key!] = args?['value'] as String;
        return null;
      case 'delete':
        platformDisk.remove(key);
        return null;
      case 'deleteAll':
        platformDisk.clear();
        return null;
    }
    fail('Unexpected secure storage method: ${call.method}');
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

int _time(String date, int minute, [int seconds = 0]) =>
    DateTime.parse(date)
        .add(Duration(hours: 11, minutes: minute, seconds: seconds))
        .millisecondsSinceEpoch;

HrSample _sample(String date, int minute, int bpm, [int seconds = 0]) =>
    HrSample(timeMs: _time(date, minute, seconds), bpm: bpm);

BatteryDaySummary _summary({
  String date = _date,
  double euSpent = 50.5,
  double rest = 441.25,
  double steady = 64,
  double high = 14.5,
  double peak = 10,
  double remaining = -26,
  bool crash = true,
  bool calibrationValid = true,
}) => BatteryDaySummary(
  date: date,
  rhrBaselineUsed: 62,
  tHigh: 92,
  tPeak: 112,
  b0InForce: 50,
  startPercent: 75,
  hold: BatteryHold.overnightHr,
  scoreValue: 49,
  legsPresent: 3,
  startTimestampMs: _time(date, 0),
  euSpent: euSpent,
  zoneMinutesRest: rest,
  zoneMinutesSteady: steady,
  zoneMinutesHigh: high,
  zoneMinutesPeak: peak,
  endRemainingPercent: remaining,
  crashFlag: crash,
  calibrationValidFlag: calibrationValid,
  computedAtMs: _time('2026-12-16', 0),
  version: _version,
);

BatteryDaySummary _emptyDay() => _summary(
  euSpent: 0,
  rest: 0,
  steady: 0,
  high: 0,
  peak: 0,
  remaining: 75,
  crash: false,
  calibrationValid: false,
);

Map<String, Object?> _fields(BatteryDaySummary summary) => {
  'date': summary.date,
  'rhrBaselineUsed': summary.rhrBaselineUsed,
  'tHigh': summary.tHigh,
  'tPeak': summary.tPeak,
  'b0InForce': summary.b0InForce,
  'startPercent': summary.startPercent,
  'hold': summary.hold.name,
  'scoreValue': summary.scoreValue,
  'legsPresent': summary.legsPresent,
  'startTimestampMs': summary.startTimestampMs,
  'euSpent': summary.euSpent,
  'zoneMinutesRest': summary.zoneMinutesRest,
  'zoneMinutesSteady': summary.zoneMinutesSteady,
  'zoneMinutesHigh': summary.zoneMinutesHigh,
  'zoneMinutesPeak': summary.zoneMinutesPeak,
  'endRemainingPercent': summary.endRemainingPercent,
  'crashFlag': summary.crashFlag,
  'calibrationValidFlag': summary.calibrationValidFlag,
  'computedAtMs': summary.computedAtMs,
  'version': summary.version,
};

Map<String, dynamic> _blob(Map<String, String> disk) =>
    jsonDecode(disk[EnergyBatteryStore.storageKey]!) as Map<String, dynamic>;

Future<List<HrSample>> _unexpectedSamples(String date) async =>
    throw StateError('Closed day $date requested raw HR');

class _CaptureHc extends HealthConnectService {
  _CaptureHc({this.samplesByDate = const {}, this.unavailableDates = const {},
      this.rangeOnlyDates = const {}, this.nativeGate});
  final Completer<void>? nativeGate;

  final Map<String, List<HrSample>> samplesByDate;
  final Set<String> unavailableDates;

  /// Dates whose whole-day read times out the way the founder's
  /// dense day does, while a bounded range read of the same day
  /// still lands. This is the shape the Battery's catch-up walk
  /// exists for.
  final Set<String> rangeOnlyDates;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async {
    await nativeGate?.future;
    return const [];
  }

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => const [];

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async =>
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
    await nativeGate?.future;
    final dateStr = batteryDateKey(DateTime.utc(day.year, day.month, day.day));
    if (unavailableDates.contains(dateStr)) {
      return const HcReadOutcome(value: [], errorCode: 'SYNTHETIC_HR_TIMEOUT');
    }
    final all = samplesByDate[dateStr] ?? const <HrSample>[];
    if (rangeOnlyDates.contains(dateStr)) {
      final from = fromMs;
      final until = untilMs;
      if (from == null || until == null ||
          until - from > const Duration(minutes: 70).inMilliseconds) {
        return const HcReadOutcome(
            value: [], errorCode: 'SYNTHETIC_HR_TIMEOUT');
      }
      return HcReadOutcome(
        value: all
            .where((h) => h.timeMs >= from && h.timeMs < until)
            .toList(),
        coveredThroughMs: until,
      );
    }
    return HcReadOutcome(value: all);
  }
}

Future<EnergyBatteryStore> _seedCalibratedStore({
  required Map<String, String> disk,
  required double initialB0,
  required String setOnDate,
  required double recentEuSpent,
  required BatteryDaySummary yesterday,
}) async {
  final store = await _openStore(disk);
  final stamp = store.ownerStamp;
  final setOn = batteryCalendarDate(setOnDate);
  // Seed 7 valid calibration days before setOnDate so initial B0 = initialB0.
  for (var i = 1; i <= CALIBRATION_VALID_DAYS; i++) {
    final date = batteryDateKey(setOn.subtract(Duration(days: i)));
    await store.finalizeDay(
      _summary(
        date: date,
        euSpent: initialB0,
        remaining: 25,
        crash: false,
        calibrationValid: true,
      ),
      stamp: stamp,
    );
  }
  await store.updateCalibration(asOfDate: setOnDate, stamp: stamp);
  expect(store.calibration?.b0, initialB0);

  // Seed recent valid days between setOnDate and yesterday so the trailing
  // 28-day median pulls refinement toward recentEuSpent.
  final yDate = batteryCalendarDate(yesterday.date);
  for (
    var d = setOn;
    d.isBefore(yDate);
    d = d.add(const Duration(days: 1))
  ) {
    final date = batteryDateKey(d);
    await store.finalizeDay(
      _summary(
        date: date,
        euSpent: recentEuSpent,
        remaining: 25,
        crash: false,
        calibrationValid: true,
      ),
      stamp: stamp,
    );
  }
  await store.finalizeDay(yesterday, stamp: stamp);
  return store;
}

Future<HealthHistorySync> _buildCaptureSync({
  required EnergyBatteryStore batteryStore,
  required DateTime now,
  required DailyBiometrics todayBiometrics,
  Map<String, List<HrSample>> samplesByDate = const {},
  Set<String> cachedHeartDays = const {},
  Set<String> unavailableHeartDays = const {},
  Set<String> rangeOnlyHeartDays = const {},
  /// Dates whose series file read from disk is too slow to land
  /// inside the capture's bound — the shape of a dense day whose
  /// JSON decode runs long on a worker isolate.
  Set<String> stalledSeriesDiskReads = const {},
  Duration todayCacheLag = Duration.zero,
  int baselineDays = 10,
  Completer<void>? nativeGate,
}) async {
  final historyDisk = <String, String>{};
  final historyStore = HealthHistoryStore.testInstance();
  historyStore.debugSetStore(
    read: (k) async => historyDisk[k],
    write: (k, v) async => historyDisk[k] = v,
    delete: (k) async => historyDisk.remove(k),
  );
  await historyStore.warmFromDisk(currentEmail: _owner);

  // Seed 10 prior days of baseline biometrics so computeDailyScore has a
  // valid RHR baseline (62 bpm) and HRV baseline (50 ms).
  final todayDate = DateTime.utc(now.year, now.month, now.day);
  final rows = <DailyBiometrics>[
    for (var i = baselineDays; i >= 1; i--)
      DailyBiometrics(
        date: batteryDateKey(todayDate.subtract(Duration(days: i))),
        restingHrBpm: 62,
        sleepMinutes: 480,
        hrvRmssdMs: 50,
      ),
    todayBiometrics,
  ];
  await historyStore.mergeCaptureLeg(
    rows,
    stamp: historyStore.ownerStamp,
    obtainedAtMs: now.millisecondsSinceEpoch,
  );
  // Group 1 landed-score gate: persist the seeded day's Daily Score so the
  // battery capture reads a landed score rather than recomputing raw legs.
  final computed = computeDailyScore(
    await historyStore.readAll(),
    todayBiometrics.date,
  );
  if (computed != null) {
    await historyStore.persistScore(
      todayBiometrics.date,
      dailyScore: computed.dailyScore,
      scoreSleep: computed.sleepScoreRounded,
      scoreHrv: computed.hrvScoreRounded,
      scoreRestingHr: computed.restingHrScoreRounded,
    );
  }

  // Mark all past days covered so the capture seam walks only today.
  final coverageDisk = <String, String>{};
  final coverageStore = HcCoverageStore.testInstance();
  coverageStore.debugSetStore(
    read: (k) async => coverageDisk[k],
    write: (k, v) async => coverageDisk[k] = v,
    delete: (k) async => coverageDisk.remove(k),
  );
  await coverageStore.warmFromDisk(currentEmail: _owner);
  final pastDates = [
    for (var i = 1; i <= 180; i++)
      batteryDateKey(todayDate.subtract(Duration(days: i))),
  ];
  final coveredAtMs = now.add(const Duration(days: 2)).millisecondsSinceEpoch;
  for (final type in kHcCoverageTypes) {
    await coverageStore.markRead(
      dates: pastDates,
      type: type,
      readAtMs: coveredAtMs,
      now: now,
    );
  }

  final seriesFiles = <String, String>{};
  String? seriesIndex;
  final seriesStore = HeartDaySeriesStore.testInstance();
  seriesStore.debugSetIO(
    readDay: (d) async {
      if (stalledSeriesDiskReads.contains(d)) {
        await Future<void>.delayed(const Duration(seconds: 5));
      }
      return seriesFiles[d];
    },
    writeDay: (d, json) async => seriesFiles[d] = json,
    deleteDay: (d) async => seriesFiles.remove(d),
    readIndex: () async => seriesIndex,
    writeIndex: (json) async => seriesIndex = json,
    decodeOnWorker: nativeGate != null,
  );

  await seriesStore.warmFromDisk(currentEmail: _owner);
  for (final date in cachedHeartDays) {
    final day = DateTime.parse(date);
    final nextMidnight = DateTime(day.year, day.month, day.day + 1);
    await seriesStore.writeDay(
      dateStr: date,
      samples: samplesByDate[date]!,
      coveredThroughMs: date == historyDateStr(now)
          ? now.subtract(todayCacheLag).millisecondsSinceEpoch
          : nextMidnight.millisecondsSinceEpoch,
      complete: date != historyDateStr(now),
      ownerEmail: _owner,
    );
  }
  await seriesStore.pendingWrites;

  return HealthHistorySync.withDeps(
    hc: _CaptureHc(
      samplesByDate: samplesByDate,
      unavailableDates: unavailableHeartDays,
      rangeOnlyDates: rangeOnlyHeartDays,
      nativeGate: nativeGate,
    ),
    store: historyStore,
    now: () => now,
    coverageStore: coverageStore,
    seriesStore: seriesStore,
    batteryStore: batteryStore,
  );
}

void main() {
  test('dense worker path accrues 21600 samples, remains event-loop responsive and round-trips', () async {
    final workerDisk = <String, String>{};
    final worker = EnergyBatteryStore.testInstance();
    worker.debugSetStore(
      read: (key) async => workerDisk[key],
      write: (key, value) async => workerDisk[key] = value,
      delete: (key) async => workerDisk.remove(key),
      useWorkerIsolates: true,
    );
    await worker.warmFromDisk(currentEmail: _owner);
    final referenceDisk = <String, String>{};
    final reference = await _openStore(referenceDisk);
    final start = DateTime.parse(_date).millisecondsSinceEpoch;
    final samples = [
      for (var i = 0; i < 21600; i++)
        HrSample(timeMs: start + 1000 * i, bpm: 60 + (i % 70)),
    ];
    final atMs = start + 21600000;
    final seed = _emptyDay();
    var ticks = 0;
    var longestGapMs = 0;
    final watch = Stopwatch()..start();
    var lastTick = 0;
    final ticker = Timer.periodic(const Duration(milliseconds: 2), (_) {
      final elapsed = watch.elapsedMilliseconds;
      longestGapMs = math.max(longestGapMs, elapsed - lastTick);
      lastTick = elapsed;
      ticks++;
    });
    try {
      await worker.writeSamples(daySeed: seed, samples: samples,
        computedAtMs: atMs, stamp: worker.ownerStamp,
        samplesAreComplete: true);
      expect(ticks, greaterThan(0),
        reason: 'foreground event loop should run during dense processing');
      await worker.adoptCommitted(worker.ownerStamp);
      final cold = EnergyBatteryStore.testInstance();
      cold.debugSetStore(
        read: (key) async => workerDisk[key],
        write: (key, value) async => workerDisk[key] = value,
        delete: (key) async => workerDisk.remove(key),
        useWorkerIsolates: true,
      );
      await cold.warmFromDisk(currentEmail: _owner);
      expect(_fields(cold.peekDay(_date)!), _fields(worker.peekDay(_date)!));
    } finally {
      ticker.cancel();
      watch.stop();
    }
    // Informational host timing, not a device frame-rate assertion.
    debugPrint('Battery dense worker: ${watch.elapsedMilliseconds} ms wall, '
        '$ticks timer ticks, $longestGapMs ms max observed timer gap');
    await reference.writeSamples(daySeed: seed, samples: samples,
      computedAtMs: atMs, stamp: reference.ownerStamp,
      samplesAreComplete: true);
    expect(_fields(worker.peekDay(_date)!), _fields(reference.peekDay(_date)!));
    expect((_blob(workerDisk)['samples'] as Map)[_date], hasLength(21600));
    expect(_blob(workerDisk)['samples'], _blob(referenceDisk)['samples']);

    // A real worker decode/accrual can yield to account revocation. A queued
    // late write carrying the old stamp must never resurrect the sample blob.
    final staleStamp = worker.ownerStamp;
    final late = worker.writeSamples(daySeed: seed, samples: samples,
      computedAtMs: atMs + 1, stamp: staleStamp);
    await Future<void>.delayed(Duration.zero);
    await worker.clear();
    await late;
    expect(workerDisk, isNot(contains(EnergyBatteryStore.storageKey)));
    expect(worker.stampIsCurrent(staleStamp), isFalse);
    await worker.warmFromDisk(currentEmail: _otherOwner);
    expect(worker.peekDay(_date), isNull);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> disk;
  late EnergyBatteryStore store;
  setUp(() async {
    disk = <String, String>{};
    store = await _openStore(disk, owner: ' Owner@Example.com ');
  });

  test(
    's1 a cold summary round trip preserves every field and payload byte',
    () async {
      final summary = _summary();
      await store.finalizeDay(summary, stamp: store.ownerStamp);
      final blob = _blob(disk);
      expect(blob['ownerEmail'], _owner);
      final storedSummary = (blob['days'] as Map<String, dynamic>)[_date];
      expect(storedSummary, _fields(summary));

      final coldStore = await _openStore(disk);
      final loaded = (await coldStore.readSummary(_date))!;
      expect(_fields(loaded), _fields(summary));
      expect(loaded.version, _version);
      expect(
        utf8.encode(jsonEncode(loaded.toJson())),
        orderedEquals(utf8.encode(jsonEncode(storedSummary))),
      );
    },
  );

  test('s1 the load path refuses an unknown summary version', () async {
    await store.finalizeDay(_summary(), stamp: store.ownerStamp);
    final blob = _blob(disk);
    final days = blob['days'] as Map<String, dynamic>;
    (days[_date] as Map<String, dynamic>)['version'] = 'energy_battery_v999';
    disk[EnergyBatteryStore.storageKey] = jsonEncode(blob);

    final coldStore = await _openStore(disk);
    expect(await coldStore.readSummary(_date), isNull);
  });

  test('s2 a closed day builds its full view from the summary alone', () async {
    final summary = _summary();
    await store.finalizeDay(summary, stamp: store.ownerStamp);

    final coldStore = await _openStore(disk);
    final view = (await coldStore.loadDay(
      _date,
      sampleProvider: _unexpectedSamples,
    ))!;
    expect(view.isClosed, isTrue);
    expect(_fields(view.summary), _fields(summary));
  });

  test(
    's3 late samples change a closed summary through the write path only',
    () async {
      final first = [_sample(_date, 0, 92), _sample(_date, 1, 92)];
      final late = [_sample(_date, 2, 112), _sample(_date, 3, 80)];
      final seed = _emptyDay();
      await store.writeSamples(
        daySeed: seed,
        samples: first,
        computedAtMs: _time(_date, 1),
        stamp: store.ownerStamp,
      );
      final finalized = _summary(
        euSpent: 2,
        rest: 0,
        steady: 0,
        high: 2,
        peak: 0,
        remaining: 71,
        crash: false,
        calibrationValid: false,
      );
      await store.finalizeDay(finalized, stamp: store.ownerStamp);
      final before = Map<String, String>.of(disk);

      var providerCalls = 0;
      final view = (await store.loadDay(
        _date,
        sampleProvider: (date) async {
          providerCalls++;
          return [...first, ...late];
        },
      ))!;
      expect(providerCalls, 0);
      expect(_fields(view.summary), _fields(finalized));
      expect(disk, before);

      final updatedAt = _time('2026-12-16', 1);
      await store.writeSamples(
        daySeed: seed,
        samples: late,
        computedAtMs: updatedAt,
        stamp: store.ownerStamp,
      );
      final coldStore = await _openStore(disk);
      final updatedView = (await coldStore.loadDay(
        _date,
        sampleProvider: _unexpectedSamples,
      ))!;
      expect(updatedView.isClosed, isTrue);
      expect(_fields(updatedView.summary), {
        ..._fields(finalized),
        'euSpent': 4.25,
        'zoneMinutesSteady': 1.0,
        'zoneMinutesPeak': 1.0,
        'endRemainingPercent': 66.5,
        'computedAtMs': updatedAt,
      });
    },
  );

  test(
    's4 two live batches accrue exactly as one across the batch boundary',
    () async {
      final singleStore = await _openStore(<String, String>{});
      final first = [_sample(_date, 0, 72), _sample(_date, 1, 92)];
      final second = [_sample(_date, 3, 112), _sample(_date, 11, 80)];
      final seed = _emptyDay();
      final end = _time(_date, 11);
      await store.writeSamples(
        daySeed: seed,
        samples: first,
        computedAtMs: _time(_date, 1),
        stamp: store.ownerStamp,
      );
      await store.writeSamples(
        daySeed: seed,
        samples: second,
        computedAtMs: end,
        stamp: store.ownerStamp,
      );
      await singleStore.writeSamples(
        daySeed: seed,
        samples: [...first, ...second],
        computedAtMs: end,
        stamp: singleStore.ownerStamp,
      );

      final incremental = (await store.loadDay(
        _date,
        sampleProvider: (_) async => [],
      ))!;
      final single = (await singleStore.loadDay(
        _date,
        sampleProvider: (_) async => [],
      ))!;
      expect(incremental.isClosed, isFalse);
      expect(single.isClosed, isFalse);
      expect(_fields(incremental.summary), _fields(single.summary));
      expect(incremental.summary.euSpent, 6.25);
      expect(incremental.summary.zoneMinutesRest, 1.0);
      expect(incremental.summary.zoneMinutesSteady, 5.0);
      expect(incremental.summary.zoneMinutesHigh, 1.0);
      expect(incremental.summary.zoneMinutesPeak, 2.0);
    },
  );

  test(
    's5 a second owner cannot read either of the first owner’s summaries',
    () async {
      const previousDate = '2026-12-14';
      final ({String? email, int generation}) stamp = store.ownerStamp;
      expect(stamp.email, _owner);
      await store.finalizeDay(_summary(date: previousDate), stamp: stamp);
      await store.finalizeDay(_summary(), stamp: stamp);
      final ownerReplay = await _openStore(disk);
      for (final date in [previousDate, _date]) {
        expect(await ownerReplay.readSummary(date), isNotNull);
      }

      final other = await _openStore(disk, owner: _otherOwner);
      expect(other.ownerStamp.email, _otherOwner);
      for (final date in [previousDate, _date]) {
        expect(await other.readSummary(date), isNull);
      }
      expect(
        await other.loadDay(_date, sampleProvider: (_) async => []),
        isNull,
      );
    },
  );

  for (final deleteAccount in [false, true]) {
    final action = deleteAccount ? 'account deletion' : 'logout';
    test(
      's5 $action clears the summary and invalidates the owner stamp',
      () async {
        _mockSecureStorage();
        final singleton = _wireStore(disk, EnergyBatteryStore.instance);
        await singleton.clear();
        await singleton.warmFromDisk(currentEmail: _owner);
        final stamp = singleton.ownerStamp;
        final summary = _summary();
        await singleton.finalizeDay(summary, stamp: stamp);
        expect(await singleton.readSummary(_date), isNotNull);
        expect(disk, contains(EnergyBatteryStore.storageKey));

        final session = FakeSessionStore()..email = _owner;
        final actions = AccountActions(
          backend: _FakeAccountBackend(session),
          sessionStore: session,
        );
        final succeeded = deleteAccount
            ? await actions.deleteAccount()
            : await actions.logout();
        expect(succeeded, isTrue);
        expect(session.email, isNull);
        expect(singleton.ownerStamp.email, isNull);
        expect(singleton.ownerStamp.generation, isNot(stamp.generation));
        expect(await singleton.readSummary(_date), isNull);
        expect(disk, isNot(contains(EnergyBatteryStore.storageKey)));

        await singleton.finalizeDay(summary, stamp: stamp);
        final coldStore = await _openStore(disk);
        expect(await coldStore.readSummary(_date), isNull);
      },
    );
  }

  test('s6 feature rows, trailing normalization and next-day labels coexist '
      'on the correct day', () {
    const earliest = '2026-12-01';
    const latest = '2026-12-14';
    const tooOld = '2026-11-30';
    const future = '2026-12-16';
    final summary = _summary();
    final day = buildBatteryFeatureDay(
      summary: summary,
      samples: [
        _sample(_date, 3, 112, 32),
        _sample(_date, 0, 74, 10),
        _sample(_date, 1, 92, 5),
        _sample(_date, 0, 78, 30),
        _sample(_date, 1, 96, 15),
        _sample(_date, 1, 100, 20),
      ],
      previousRowsByDate: {
        earliest: buildBatteryMinuteRows(
          samples: [
            _sample(earliest, 0, 60),
            _sample(earliest, 0, 64, 30),
            _sample(earliest, 1, 68),
            _sample(earliest, 1, 72, 30),
          ],
          rhrBaseline: 62,
        ),
        latest: buildBatteryMinuteRows(
          samples: [_sample(latest, 0, 76), _sample(latest, 1, 80)],
          rhrBaseline: 62,
        ),
        for (final ignored in [tooOld, _date, future])
          ignored: buildBatteryMinuteRows(
            samples: [_sample(ignored, 0, 160), _sample(ignored, 1, 180)],
            rhrBaseline: 62,
          ),
      },
      scoresByDate: const {
        _date: (scoreValue: 49, legsPresent: 3),
        future: (scoreValue: 82, legsPresent: 2),
        '2026-12-17': (scoreValue: 51, legsPresent: 1),
      },
      spikeCount: 5,
    );

    expect(day.date, _date);
    expect(
      day.rows.map(
        (row) => (
          row.timeMs,
          row.meanHr,
          row.minHr,
          row.maxHr,
          row.rangeHr,
          row.sampleCount,
          row.zone,
        ),
      ),
      orderedEquals([
        (_time(_date, 0), 76.0, 74, 78, 4, 2, BatteryZone.steady),
        (_time(_date, 1), 96.0, 92, 100, 8, 3, BatteryZone.high),
        (_time(_date, 3), 112.0, 112, 112, 0, 1, BatteryZone.peak),
      ]),
    );
    expect(day.rows[1].slopeHr, 20.0);

    // Prior means are 62, 70, 76 and 80. Only the adjacent observed
    // minutes contribute slopes, 8 and 4. Variances use population N.
    final expected = {
      BatteryFeatureStat.meanHr: (72.0, math.sqrt(46)),
      BatteryFeatureStat.minHr: (71.0, math.sqrt(59)),
      BatteryFeatureStat.maxHr: (73.0, math.sqrt(35)),
      BatteryFeatureStat.rangeHr: (2.0, 2.0),
      BatteryFeatureStat.slopeHr: (6.0, 2.0),
      BatteryFeatureStat.sampleCount: (1.5, 0.5),
    };
    expect(day.normalization.keys, unorderedEquals(expected.keys));
    for (final entry in expected.entries) {
      final (mean, sd) = entry.value;
      final stat = day.normalization[entry.key]!;
      expect(stat.mean, closeTo(mean, 1e-9), reason: entry.key.name);
      expect(stat.standardDeviation, closeTo(sd, 1e-9), reason: entry.key.name);
    }

    expect(day.labels.nextDayScoreValue, 82);
    expect(day.labels.nextDayLegsPresent, 2);
    expect(day.labels.spikeCount, 5);
    expect(_fields(day.labels.finalSummary), _fields(summary));
    expect(day.labels.startPercent, 75);
    expect(day.labels.hold, BatteryHold.overnightHr);
  });

  test('s6 feature source has no network client identifiers or imports', () {
    final source = File('lib/src/data/energy_battery_features.dart')
        .readAsStringSync();
    final code = source.replaceAll(RegExp(r'/\*[\s\S]*?\*/|//[^\r\n]*'), '');
    final forbiddenIdentifiers = RegExp(
      r'\b(?:TabsBackend|AuthApiClient|WeatherApiClient|http\s*\.\s*Client)\b',
    );
    final forbiddenImport = RegExp(
      r'''['"](?:[^'"]*/)?(?:tabs_backend|auth_api|weather_api)\.dart['"]|'''
      r'''['"]package:(?:http/|firebase_)''',
    );
    expect(forbiddenIdentifiers.firstMatch(code)?.group(0), isNull);
    for (final directive in RegExp(r'\bimport\s+[^;]+;').allMatches(code)) {
      expect(
        forbiddenImport.hasMatch(directive.group(0)!),
        isFalse,
        reason: directive.group(0),
      );
    }
  });

  test('rebuilds Battery from already-covered recent Heart days', () async {
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final battery = await _openStore(disk);
    final samplesByDate = <String, List<HrSample>>{};
    for (var ago = 1; ago <= 7; ago++) {
      final day = DateTime(now.year, now.month, now.day - ago);
      final key = historyDateStr(day);
      if (ago <= 3) {
        await battery.finalizeDay(
          _summary(
            date: key,
            euSpent: 40,
            remaining: 25,
            crash: false,
            calibrationValid: true,
          ),
          stamp: battery.ownerStamp,
        );
      } else {
        final waking = DateTime(day.year, day.month, day.day, 7);
        samplesByDate[key] = [
          for (var minute = 0; minute <= 500; minute += 5)
            HrSample(
              timeMs: waking.add(Duration(minutes: minute)).millisecondsSinceEpoch,
              bpm: 85,
            ),
        ];
      }
    }
    expect(battery.validCalibrationDayCount(beforeDate: today), 3);
    final sync = await _buildCaptureSync(
      batteryStore: battery,
      now: now,
      todayBiometrics: DailyBiometrics(
        date: today,
        restingHrBpm: 62,
        sleepMinutes: 480,
        hrvRmssdMs: 50,
      ),
      samplesByDate: samplesByDate,
      cachedHeartDays: samplesByDate.keys.toSet(),
      unavailableHeartDays: {today},
      baselineDays: 18,
    );
    await sync.captureInBackground();
    expect(battery.validCalibrationDayCount(beforeDate: today), 7);
    expect(battery.calibration, isNotNull);
    expect(battery.peekDay(today), isNull);
    final awaiting = resolveTodayBattery(
      store: battery, today: today, expectedOwnerEmail: _owner,
      scoreInputs: (
        scoreValue: 70, legsPresent: 2,
        rhrBaseline: 62.0, rhrAboveBaseline: false,
      ), now: now,
    );
    expect(awaiting.stackState.mode, BatteryStackMode.active,
        reason: 'The battery shows as soon as the Daily Score sets a start, '
            'before today’s heart-rate readings have been walked.');
    expect(awaiting.stackState.remainingPercent,
        awaiting.breakdownData.startPercent!.toDouble(),
        reason: 'Nothing is spent yet, so it sits at the starting percent.');
    expect(awaiting.breakdownData.spentPercent, 0.0);

    // The same calendar day, with current Heart data now available.
    final resumed = await _buildCaptureSync(
      batteryStore: battery,
      now: now.add(const Duration(minutes: 1)),
      todayBiometrics: DailyBiometrics(
        date: today,
        restingHrBpm: 62,
        sleepMinutes: 480,
        hrvRmssdMs: 50,
      ),
      samplesByDate: {
        today: [
          for (var minute = 0; minute <= 30; minute += 5)
            HrSample(
              timeMs: DateTime(now.year, now.month, now.day, 8, minute)
                  .millisecondsSinceEpoch,
              bpm: 90,
            ),
        ],
      },
      baselineDays: 18,
    );
    await resumed.captureInBackground();
    final summary = battery.peekDay(today)!;
    final display = resolveTodayBattery(
      store: battery,
      today: today,
      expectedOwnerEmail: _owner,
      scoreInputs: (
        scoreValue: summary.scoreValue,
        legsPresent: summary.legsPresent,
        rhrBaseline: summary.rhrBaselineUsed,
        rhrAboveBaseline: false,
      ),
      now: now.add(const Duration(minutes: 1)),
    );
    expect(display.stackState.mode, BatteryStackMode.active);
    expect(display.stackState.remainingPercent, isNotNull);
  });

  test('Battery retry joins pending history but independently recovers clean dense Heart cache', () async {
    HealthHistorySync.debugResetFlight();
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final yesterday = historyDateStr(DateTime(now.year, now.month, now.day - 1));
    final battery = await _seedCalibratedStore(
      disk: disk, initialB0: 40, setOnDate: today, recentEuSpent: 40,
      yesterday: _summary(date: yesterday, euSpent: 40, remaining: 25,
        crash: false, calibrationValid: true),
    );
    final start = DateTime(now.year, now.month, now.day, 5).millisecondsSinceEpoch;
    final samples = [
      for (var i = 0; i < 21600; i++)
        HrSample(timeMs: start + i * 1000, bpm: 70 + (i % 40)),
    ];
    final gate = Completer<void>();
    final sync = await _buildCaptureSync(
      batteryStore: battery, now: now, nativeGate: gate,
      todayBiometrics: DailyBiometrics(date: today, restingHrBpm: 62,
        sleepMinutes: 480, hrvRmssdMs: 50),
      samplesByDate: {today: samples}, cachedHeartDays: {today},
      unavailableHeartDays: {today}, baselineDays: 18,
      todayCacheLag: const Duration(minutes: 1),
    );
    final flight = sync.capture(force: true);
    try {
      expect(sync.captureInFlight, isTrue);
      expect(sync.captureForBatteryHistory(canStart: () => true), same(flight));
      expect(sync.captureForBatteryHistory(canStart: () => true), same(flight));
      await sync.recoverTodayBatteryFromSavedHeart();
      expect(gate.isCompleted, isFalse);
      final summary = battery.peekDay(today);
      expect(summary, isNotNull);
      expect(summary!.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
      final display = resolveTodayBattery(store: battery, today: today,
        scoreInputs: (scoreValue: summary.scoreValue, legsPresent: summary.legsPresent,
          rhrBaseline: summary.rhrBaselineUsed, rhrAboveBaseline: false), now: now);
      expect(display.stackState.mode, BatteryStackMode.active);
    } finally {
      gate.complete();
      await flight;
      HealthHistorySync.debugResetFlight();
    }
  });

  test('calibrated Battery recovers usable current Heart cache despite provider failure', () async {
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final yesterday = historyDateStr(DateTime(now.year, now.month, now.day - 1));
    final battery = await _seedCalibratedStore(
      disk: disk, initialB0: 40, setOnDate: today, recentEuSpent: 40,
      yesterday: _summary(date: yesterday, euSpent: 40, remaining: 25,
        crash: false, calibrationValid: true),
    );
    final samples = [
      for (var i = 0; i <= 30; i += 5)
        HrSample(timeMs: DateTime(now.year, now.month, now.day, 8, i)
          .millisecondsSinceEpoch, bpm: 90),
    ];
    Future<HealthHistorySync> build(Duration lag) => _buildCaptureSync(
      batteryStore: battery, now: now,
      todayBiometrics: DailyBiometrics(date: today, restingHrBpm: 62,
        sleepMinutes: 480, hrvRmssdMs: 50),
      samplesByDate: {today: samples}, cachedHeartDays: {today},
      unavailableHeartDays: {today}, baselineDays: 18, todayCacheLag: lag,
    );
    // Dec 30, 2026: an older prefix is not current, but it is real.
    // Battery counts the minutes it evidences rather than throwing
    // the morning away for not being this minute.
    final incomplete = await build(const Duration(hours: 3));
    await incomplete.captureInBackground();
    final morning = battery.peekDay(today);
    expect(morning, isNotNull,
        reason: 'an older contiguous prefix still evidences its own minutes');
    expect(morning!.zoneMinutesRest + morning.zoneMinutesSteady +
        morning.zoneMinutesHigh + morning.zoneMinutesPeak, greaterThan(0));
    final recovered = await build(const Duration(minutes: 1));
    await recovered.captureInBackground();
    final summary = battery.peekDay(today);
    expect(summary, isNotNull);
    expect(summary!.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
    expect(summary.computedAtMs, now.subtract(const Duration(minutes: 1))
        .millisecondsSinceEpoch);
    final display = resolveTodayBattery(store: battery, today: today,
      scoreInputs: (scoreValue: summary.scoreValue, legsPresent: summary.legsPresent,
        rhrBaseline: summary.rhrBaselineUsed, rhrAboveBaseline: false), now: now);
    expect(display.stackState.mode, BatteryStackMode.active);
  });

  // Founder report, Dec 27, 2026: "why is it waiting for heart if
  // it's already in the heart tab". His Pixel Watch reaches Health
  // Connect through Google Health on its own schedule, so today's
  // newest reading is routinely twenty minutes old. The Battery
  // used to require coverage within FIVE minutes of now and threw
  // the whole day away for being behind — 0m in every zone, beside
  // a Heart tab painting the same day in full.
  test('a watch running twenty minutes behind still sets the zone minutes',
      () async {
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final yesterday = historyDateStr(DateTime(now.year, now.month, now.day - 1));
    final battery = await _seedCalibratedStore(
      disk: disk, initialB0: 40, setOnDate: today, recentEuSpent: 40,
      yesterday: _summary(date: yesterday, euSpent: 40, remaining: 25,
        crash: false, calibrationValid: true),
    );
    final samples = [
      for (var i = 0; i <= 30; i += 5)
        HrSample(timeMs: DateTime(now.year, now.month, now.day, 8, i)
          .millisecondsSinceEpoch, bpm: 90),
    ];
    final sync = await _buildCaptureSync(
      batteryStore: battery, now: now,
      todayBiometrics: DailyBiometrics(date: today, restingHrBpm: 62,
        sleepMinutes: 480, hrvRmssdMs: 50),
      samplesByDate: {today: samples}, cachedHeartDays: {today},
      unavailableHeartDays: {today}, baselineDays: 18,
      todayCacheLag: const Duration(minutes: 20),
    );
    await sync.captureInBackground();
    final summary = battery.peekDay(today);
    expect(summary, isNotNull,
        reason: 'coverage from twenty minutes ago is coverage');
    expect(summary!.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
    expect(summary.computedAtMs, now.subtract(const Duration(minutes: 20))
        .millisecondsSinceEpoch,
        reason: 'the window ends where the coverage ends, and the next '
            'pass extends it');
  });

  test('an ordinary pass walks today\'s coverage up to the clock an hour '
      'at a time', () async {
    // Founder report, Dec 27 2026: "this hasn't really updated all
    // day" — 2h49m of zone time counted fourteen hours into the
    // day. Today's whole-day heart read times out on his device, so
    // coverage never advanced, and the zone minutes are a sum over
    // covered time. The catch-up walk reads the uncovered part of
    // the day in hour-long windows instead, on every pass.
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final yesterday = historyDateStr(DateTime(now.year, now.month, now.day - 1));
    final battery = await _seedCalibratedStore(
      disk: disk, initialB0: 40, setOnDate: today, recentEuSpent: 40,
      yesterday: _summary(date: yesterday, euSpent: 40, remaining: 25,
        crash: false, calibrationValid: true),
    );
    final samples = [
      for (var m = 0; m < 4 * 60; m += 5)
        HrSample(
          timeMs: DateTime(now.year, now.month, now.day, 8)
              .add(Duration(minutes: m)).millisecondsSinceEpoch,
          bpm: 90,
        ),
    ];
    final sync = await _buildCaptureSync(
      batteryStore: battery, now: now,
      todayBiometrics: DailyBiometrics(date: today, restingHrBpm: 62,
        sleepMinutes: 480, hrvRmssdMs: 50),
      samplesByDate: {today: samples}, cachedHeartDays: {today},
      rangeOnlyHeartDays: {today}, baselineDays: 18,
      todayCacheLag: const Duration(hours: 4),
    );
    await sync.captureInBackground();
    final summary = battery.peekDay(today);
    expect(summary, isNotNull,
        reason: 'four hours of uncovered day is four one-hour windows, '
            'not a reason to show nothing');
    expect(summary!.computedAtMs, now.millisecondsSinceEpoch,
        reason: 'the walk runs until coverage reaches the clock');
    expect(summary.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
  });

  test('a day whose series file is too slow to read still uses the series '
      'already in memory', () async {
    // Founder report, Dec 27 2026, on the build meant to fix this:
    // the Battery still read the same 2h49m seven hours later. The
    // recovery read today's series from DISK under a one-second
    // bound, and on a day holding tens of thousands of readings
    // that decode does not finish in a second. A timed-out read
    // was treated as no coverage at all, so every pass threw away
    // the coverage it had and started from midnight. The series is
    // resident in memory — the capture just wrote it — so take it
    // from there.
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final yesterday = historyDateStr(DateTime(now.year, now.month, now.day - 1));
    final battery = await _seedCalibratedStore(
      disk: disk, initialB0: 40, setOnDate: today, recentEuSpent: 40,
      yesterday: _summary(date: yesterday, euSpent: 40, remaining: 25,
        crash: false, calibrationValid: true),
    );
    final samples = [
      for (var i = 0; i <= 30; i += 5)
        HrSample(timeMs: DateTime(now.year, now.month, now.day, 8, i)
          .millisecondsSinceEpoch, bpm: 90),
    ];
    final sync = await _buildCaptureSync(
      batteryStore: battery, now: now,
      todayBiometrics: DailyBiometrics(date: today, restingHrBpm: 62,
        sleepMinutes: 480, hrvRmssdMs: 50),
      samplesByDate: {today: samples}, cachedHeartDays: {today},
      unavailableHeartDays: {today}, baselineDays: 18,
      stalledSeriesDiskReads: {today},
      todayCacheLag: const Duration(minutes: 20),
    );
    await sync.captureInBackground();
    final summary = battery.peekDay(today);
    expect(summary, isNotNull,
        reason: 'a slow file read is not a reason to forget the day');
    expect(summary!.computedAtMs, now.subtract(const Duration(minutes: 20))
        .millisecondsSinceEpoch);
    expect(summary.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
  });

  /// Dec 30, 2026 — this used to assert the opposite. At 6:16 PM the
  /// founder's Battery read 0m in every zone while Home counted 34 HR
  /// spikes for the same day, because a partial spike pass stores the
  /// day's readings without advancing the coverage watermark, and the
  /// recovery refused everything behind a 45-minute lag. Counting the
  /// time we can account for beats counting none of it.
  test('coverage from hours ago is counted, not refused', () async {
    final clock = DateTime.now();
    final now = DateTime(clock.year, clock.month, clock.day, 12);
    final today = historyDateStr(now);
    final yesterday = historyDateStr(DateTime(now.year, now.month, now.day - 1));
    final battery = await _seedCalibratedStore(
      disk: disk, initialB0: 40, setOnDate: today, recentEuSpent: 40,
      yesterday: _summary(date: yesterday, euSpent: 40, remaining: 25,
        crash: false, calibrationValid: true),
    );
    final samples = [
      for (var i = 0; i <= 30; i += 5)
        HrSample(timeMs: DateTime(now.year, now.month, now.day, 6, i)
          .millisecondsSinceEpoch, bpm: 90),
    ];
    final sync = await _buildCaptureSync(
      batteryStore: battery, now: now,
      todayBiometrics: DailyBiometrics(date: today, restingHrBpm: 62,
        sleepMinutes: 480, hrvRmssdMs: 50),
      samplesByDate: {today: samples}, cachedHeartDays: {today},
      unavailableHeartDays: {today}, baselineDays: 18,
      todayCacheLag: const Duration(hours: 3),
    );
    await sync.captureInBackground();
    final summary = battery.peekDay(today);
    expect(summary, isNotNull,
        reason: 'this morning is part of today, and it really happened');
    expect(summary!.zoneMinutesRest + summary.zoneMinutesSteady +
        summary.zoneMinutesHigh + summary.zoneMinutesPeak, greaterThan(0));
  });

  test(
    'g3-1 crash yesterday with flat tier today blocks upward B0 refinement and records crash hold',
    () async {
      const yesterday = '2026-12-14';
      const today = '2026-12-15';
      final seeded = await _seedCalibratedStore(
        disk: disk,
        initialB0: 50.0,
        setOnDate: '2026-12-08',
        recentEuSpent: 80.0,
        yesterday: BatteryDaySummary(
          date: yesterday,
          rhrBaselineUsed: 62,
          tHigh: 92,
          tPeak: 112,
          b0InForce: 50,
          startPercent: 75,
          hold: BatteryHold.none,
          scoreValue: 60,
          legsPresent: 3,
          startTimestampMs: _time(yesterday, 0),
          euSpent: 80,
          zoneMinutesRest: 400,
          zoneMinutesSteady: 80,
          zoneMinutesHigh: 0,
          zoneMinutesPeak: 0,
          endRemainingPercent: -5,
          crashFlag: true,
          calibrationValidFlag: true,
          computedAtMs: _time(yesterday, 60),
        ),
      );

      // Sleep 250m + baseline RHR 62 + HRV 42 -> score in 50..64 (tier 75, flat vs 75).
      final sync = await _buildCaptureSync(
        batteryStore: seeded,
        now: DateTime(2026, 12, 15, 9),
        todayBiometrics: const DailyBiometrics(
          date: today,
          restingHrBpm: 62,
          sleepMinutes: 250,
          hrvRmssdMs: 42,
        ),
        samplesByDate: {today: [_sample(today, 0, 80)]},
      );

      await sync.captureInBackground();

      final todaySummary = seeded.peekDay(today)!;
      expect(todaySummary.scoreValue, inInclusiveRange(50, 64));
      expect(todaySummary.startPercent, 75);
      expect(todaySummary.hold, BatteryHold.crash);
      expect(seeded.calibration!.b0, 50.0);
    },
  );

  test(
    'g3-2 crash yesterday with cut tier today still blocks upward B0 refinement',
    () async {
      const yesterday = '2026-12-14';
      const today = '2026-12-15';
      final seeded = await _seedCalibratedStore(
        disk: disk,
        initialB0: 50.0,
        setOnDate: '2026-12-08',
        recentEuSpent: 80.0,
        yesterday: BatteryDaySummary(
          date: yesterday,
          rhrBaselineUsed: 62,
          tHigh: 92,
          tPeak: 112,
          b0InForce: 50,
          startPercent: 90,
          hold: BatteryHold.none,
          scoreValue: 75,
          legsPresent: 3,
          startTimestampMs: _time(yesterday, 0),
          euSpent: 80,
          zoneMinutesRest: 400,
          zoneMinutesSteady: 80,
          zoneMinutesHigh: 0,
          zoneMinutesPeak: 0,
          endRemainingPercent: -5,
          crashFlag: true,
          calibrationValidFlag: true,
          computedAtMs: _time(yesterday, 60),
        ),
      );

      // Sleep 180m + baseline RHR 62 + HRV 36 -> score in 35..49 (tier 60, cut vs 90).
      final sync = await _buildCaptureSync(
        batteryStore: seeded,
        now: DateTime(2026, 12, 15, 9),
        todayBiometrics: const DailyBiometrics(
          date: today,
          restingHrBpm: 62,
          sleepMinutes: 180,
          hrvRmssdMs: 36,
        ),
        samplesByDate: {today: [_sample(today, 0, 80)]},
      );

      await sync.captureInBackground();

      final todaySummary = seeded.peekDay(today)!;
      expect(todaySummary.scoreValue, inInclusiveRange(35, 49));
      expect(todaySummary.startPercent, 60);
      expect(seeded.calibration!.b0, 50.0);
    },
  );

  test(
    'g3-4 day closing at exact zero persists crashFlag and applies crash hold next morning',
    () async {
      const yesterday = '2026-12-14';
      const today = '2026-12-15';
      final seeded = await _seedCalibratedStore(
        disk: disk,
        initialB0: 50.0,
        setOnDate: '2026-12-08',
        recentEuSpent: 80.0,
        yesterday: BatteryDaySummary(
          date: yesterday,
          rhrBaselineUsed: 62,
          tHigh: 92,
          tPeak: 112,
          b0InForce: 50,
          startPercent: 75,
          hold: BatteryHold.none,
          scoreValue: 60,
          legsPresent: 3,
          startTimestampMs: _time(yesterday, 0),
          euSpent: 0,
          zoneMinutesRest: 0,
          zoneMinutesSteady: 0,
          zoneMinutesHigh: 0,
          zoneMinutesPeak: 0,
          endRemainingPercent: 75,
          crashFlag: false,
          calibrationValidFlag: false,
          computedAtMs: _time(yesterday, 0),
        ),
      );

      // 37 High min (92 bpm = 37 EU) + 2 Steady min (80 bpm = 0.5 EU) = 37.5 EU.
      // 75 - 37.5 / 50 * 100 == 0.0 exactly.
      final exactZeroSamples = <HrSample>[
        for (var m = 0; m < 37; m++) _sample(yesterday, m, 92),
        _sample(yesterday, 37, 80),
        _sample(yesterday, 38, 80),
      ];
      await seeded.writeSamples(
        daySeed: seeded.peekDay(yesterday)!,
        samples: exactZeroSamples,
        computedAtMs: _time(yesterday, 38),
        stamp: seeded.ownerStamp,
        samplesAreComplete: true,
      );

      final closedYesterday = (await seeded.readSummary(yesterday))!;
      expect(closedYesterday.endRemainingPercent, 0.0);
      expect(closedYesterday.crashFlag, isTrue);

      // Next morning: high score (>= 80 -> tier 100) should be capped at 75
      // with BatteryHold.crash and upward B0 refinement blocked.
      final sync = await _buildCaptureSync(
        batteryStore: seeded,
        now: DateTime(2026, 12, 15, 9),
        todayBiometrics: const DailyBiometrics(
          date: today,
          restingHrBpm: 62,
          sleepMinutes: 480,
          hrvRmssdMs: 65,
        ),
        samplesByDate: {today: [_sample(today, 0, 80)]},
      );

      await sync.captureInBackground();

      final todaySummary = seeded.peekDay(today)!;
      expect(todaySummary.scoreValue, greaterThanOrEqualTo(80));
      expect(todaySummary.startPercent, 75);
      expect(todaySummary.hold, BatteryHold.crash);
      expect(seeded.calibration!.b0, 50.0);
    },
  );

  test(
    'g3-8 downward refinement on a crash morning moves B0 by no more than 5 percent',
    () async {
      const yesterday = '2026-12-14';
      const today = '2026-12-15';
      final seeded = await _seedCalibratedStore(
        disk: disk,
        initialB0: 80.0,
        setOnDate: '2026-12-08',
        recentEuSpent: 20.0,
        yesterday: BatteryDaySummary(
          date: yesterday,
          rhrBaselineUsed: 62,
          tHigh: 92,
          tPeak: 112,
          b0InForce: 80,
          startPercent: 75,
          hold: BatteryHold.none,
          scoreValue: 60,
          legsPresent: 3,
          startTimestampMs: _time(yesterday, 0),
          euSpent: 64,
          zoneMinutesRest: 400,
          zoneMinutesSteady: 80,
          zoneMinutesHigh: 0,
          zoneMinutesPeak: 0,
          endRemainingPercent: -5,
          crashFlag: true,
          calibrationValidFlag: true,
          computedAtMs: _time(yesterday, 60),
        ),
      );

      // Flat tier (75 == 75) on a crash morning with downward refinement pressure
      // (median 20 EU < current B0 80 EU -> capped at -5% = 76.0 EU).
      final sync = await _buildCaptureSync(
        batteryStore: seeded,
        now: DateTime(2026, 12, 15, 9),
        todayBiometrics: const DailyBiometrics(
          date: today,
          restingHrBpm: 62,
          sleepMinutes: 250,
          hrvRmssdMs: 42,
        ),
        samplesByDate: {today: [_sample(today, 0, 80)]},
      );

      await sync.captureInBackground();

      final todaySummary = seeded.peekDay(today)!;
      expect(todaySummary.scoreValue, inInclusiveRange(50, 64));
      expect(todaySummary.hold, BatteryHold.crash);
      expect(seeded.calibration!.b0, closeTo(76.0, 1e-9));
    },
  );

  test(
    'g4-4 initial calibration and learning count admit only trailing 28-day summaries',
    () async {
      const asOfDate = '2026-12-15';
      final asOf = batteryCalendarDate(asOfDate);
      final stamp = store.ownerStamp;

      // 7 valid days dated 29 to 35 days ago (outside trailing 28 days).
      for (var daysAgo = 29; daysAgo <= 35; daysAgo++) {
        final date = batteryDateKey(asOf.subtract(Duration(days: daysAgo)));
        await store.finalizeDay(
          _summary(date: date, euSpent: 60, calibrationValid: true),
          stamp: stamp,
        );
      }

      // 6 valid days inside the trailing 28 days.
      for (var daysAgo = 1; daysAgo <= 6; daysAgo++) {
        final date = batteryDateKey(asOf.subtract(Duration(days: daysAgo)));
        await store.finalizeDay(
          _summary(date: date, euSpent: 40, calibrationValid: true),
          stamp: stamp,
        );
      }

      expect(store.validCalibrationDayCount(beforeDate: asOfDate), 6);

      await store.updateCalibration(asOfDate: asOfDate, stamp: stamp);
      expect(store.calibration, isNull);
    },
  );

  test(
    'g4-5 refinement candidate uses trailing 28-day summaries only (regression pin)',
    () async {
      const setOnDate = '2026-12-08';
      const asOfDate = '2026-12-15';
      final asOf = batteryCalendarDate(asOfDate);
      final stamp = store.ownerStamp;

      // Calibrate at 80.0 EU on 2026-12-08 using 7 valid days just before setOn.
      final setOn = batteryCalendarDate(setOnDate);
      for (var i = 1; i <= CALIBRATION_VALID_DAYS; i++) {
        final date = batteryDateKey(setOn.subtract(Duration(days: i)));
        await store.finalizeDay(
          _summary(date: date, euSpent: 80.0, calibrationValid: true),
          stamp: stamp,
        );
      }
      await store.updateCalibration(asOfDate: setOnDate, stamp: stamp);
      expect(store.calibration?.b0, 80.0);

      // Seed 15 extreme days dated 29..43 days before asOfDate (outside 28-day window).
      for (var daysAgo = 29; daysAgo <= 43; daysAgo++) {
        final date = batteryDateKey(asOf.subtract(Duration(days: daysAgo)));
        await store.finalizeDay(
          _summary(date: date, euSpent: 180.0, calibrationValid: true),
          stamp: stamp,
        );
      }

      // Update calibration on 2026-12-15 (1 full week elapsed): only the 7
      // in-window 80.0 EU days qualify, so B0 stays at 80.0.
      await store.updateCalibration(asOfDate: asOfDate, stamp: stamp);
      expect(store.calibration!.b0, 80.0);
    },
  );

  group('group 1 landed-score gate (scoreInputsFromHistory)', () {
    Map<String, DailyBiometrics> priorBaselineRows(String anchor) {
      final anchorDate = batteryCalendarDate(anchor);
      return {
        for (var i = 28; i >= 1; i--)
          batteryDateKey(anchorDate.subtract(Duration(days: i))):
              DailyBiometrics(
                date: batteryDateKey(anchorDate.subtract(Duration(days: i))),
                restingHrBpm: 62,
                sleepMinutes: 480,
                hrvRmssdMs: 50,
              ),
      };
    }

    test(
      'g1-1 two calculable raw legs with null landed dailyScore reports no landed score',
      () {
        final rows = <String, DailyBiometrics>{
          ...priorBaselineRows(_date),
          // Raw sleep + HRV inputs are enough for computeDailyScore to produce
          // a 2-leg score, but the landed DailyBiometrics.dailyScore is null.
          _date: const DailyBiometrics(
            date: _date,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
          ),
        };

        final inputs = EnergyBatteryStore.scoreInputsFromHistory(rows, _date);
        expect(inputs.scoreValue, isNull);
        expect(store.morningStartFor(_date, inputs).startPercent, isNull);
      },
    );

    test(
      'g1-2 landed dailyScore is consumed as-is instead of recomputing raw legs',
      () {
        final rows = <String, DailyBiometrics>{
          ...priorBaselineRows(_date),
          // Raw legs (sleep 480, HRV 65, RHR 56 vs 480/50/62 baselines) would
          // recompute to ~100 (tier 100%), while the landed dailyScore is 42
          // (tier 60%). The battery must consume the landed value.
          _date: const DailyBiometrics(
            date: _date,
            sleepMinutes: 480,
            hrvRmssdMs: 65,
            restingHrBpm: 56,
            dailyScore: 42,
            scoreSleep: 40,
            scoreHrv: 45,
            scoreRestingHr: 41,
          ),
        };

        final inputs = EnergyBatteryStore.scoreInputsFromHistory(rows, _date);
        expect(inputs.scoreValue, 42);
        expect(inputs.legsPresent, 3);
        expect(store.morningStartFor(_date, inputs).startPercent, 60);
      },
    );

    test(
      'g1-6 landed score without today RHR resolves RHR baseline from history',
      () {
        final rows = <String, DailyBiometrics>{
          ...priorBaselineRows(_date),
          // Landed 2-leg score (sleep + HRV), today's restingHrBpm is absent,
          // while 10 prior days carry restingHrBpm: 62.
          _date: const DailyBiometrics(
            date: _date,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
            dailyScore: 86,
            scoreSleep: 100,
            scoreHrv: 70,
          ),
        };

        final inputs = EnergyBatteryStore.scoreInputsFromHistory(rows, _date);
        expect(inputs.scoreValue, 86);
        expect(inputs.legsPresent, 2);
        expect(inputs.rhrBaseline, isNotNull);
        expect(inputs.rhrBaseline, closeTo(62.0, 1e-9));
        expect(inputs.rhrAboveBaseline, isFalse);

        final zones = batteryThresholds(inputs.rhrBaseline!);
        expect(zones.tHigh, closeTo(92.0, 1e-9));
        expect(zones.tPeak, closeTo(112.0, 1e-9));
      },
    );
  });

  group('group 2 production owner isolation (two isolates over shared backend)', () {
    test(
      'g2-4 background pending update after foreground logout does not resurrect A blob',
      () async {
        const dayInitial = '2026-12-14';
        const dayPending = '2026-12-15';
        final sharedDisk = <String, String>{};

        // Foreground instance seeds account A blob on shared backend.
        final fg = await _openStore(sharedDisk, owner: _owner);
        await fg.finalizeDay(_summary(date: dayInitial), stamp: fg.ownerStamp);
        expect(sharedDisk, contains(EnergyBatteryStore.storageKey));

        // Background isolate loads account A blob and holds its stamp + pending update.
        final bg = await _openStore(sharedDisk, owner: _owner);
        final bgStamp = bg.ownerStamp;
        expect(await bg.readSummary(dayInitial), isNotNull);

        // Foreground logout clears the shared backend.
        await fg.clear();
        expect(sharedDisk, isNot(contains(EnergyBatteryStore.storageKey)));

        // Background persists its pending day update using its warmed instance.
        await bg.finalizeDay(_summary(date: dayPending), stamp: bgStamp);

        // Shared backend must NOT contain A's blob afterward (no resurrection).
        expect(
          sharedDisk,
          isNot(contains(EnergyBatteryStore.storageKey)),
          reason:
              'Warmed background writer must not resurrect account A blob after foreground clear',
        );
      },
    );

    test(
      'g2-5 foreground day X and stale background day Y both survive in persisted blob',
      () async {
        const dayAnchor = '2026-12-13';
        const dayX = '2026-12-14';
        const dayY = '2026-12-15';
        final sharedDisk = <String, String>{};

        // Seed initial account A blob and warm both isolates from it.
        final fg = await _openStore(sharedDisk, owner: _owner);
        await fg.finalizeDay(_summary(date: dayAnchor), stamp: fg.ownerStamp);
        final bg = await _openStore(sharedDisk, owner: _owner);

        // Foreground persists a summary for day X.
        await fg.finalizeDay(
          _summary(date: dayX, euSpent: 44.0),
          stamp: fg.ownerStamp,
        );

        // Stale background instance persists a summary for day Y.
        await bg.finalizeDay(
          _summary(date: dayY, euSpent: 55.0),
          stamp: bg.ownerStamp,
        );

        // Cold read of the shared backend must contain BOTH day X and day Y.
        final cold = await _openStore(sharedDisk, owner: _owner);
        final loadedX = await cold.readSummary(dayX);
        final loadedY = await cold.readSummary(dayY);
        expect(
          loadedX,
          isNotNull,
          reason: 'Background write for day Y must not drop foreground day X',
        );
        expect(loadedX!.euSpent, 44.0);
        expect(loadedY, isNotNull);
        expect(loadedY!.euSpent, 55.0);
      },
    );

    test(
      'g2-6 background late-sample update on closed day and foreground newer day both survive',
      () async {
        const dayClosed = '2026-12-14';
        const dayNewer = '2026-12-15';
        final sharedDisk = <String, String>{};

        // Foreground writes initial samples and finalizes dayClosed.
        final fg = await _openStore(sharedDisk, owner: _owner);
        final first = [_sample(dayClosed, 0, 92), _sample(dayClosed, 1, 92)];
        final late = [_sample(dayClosed, 2, 112), _sample(dayClosed, 3, 80)];
        final seed = _summary(
          date: dayClosed,
          euSpent: 0,
          rest: 0,
          steady: 0,
          high: 0,
          peak: 0,
          remaining: 75,
          crash: false,
          calibrationValid: false,
        );
        await fg.writeSamples(
          daySeed: seed,
          samples: first,
          computedAtMs: _time(dayClosed, 1),
          stamp: fg.ownerStamp,
        );
        await fg.finalizeDay(
          _summary(
            date: dayClosed,
            euSpent: 2,
            rest: 0,
            steady: 0,
            high: 2,
            peak: 0,
            remaining: 71,
            crash: false,
            calibrationValid: false,
          ),
          stamp: fg.ownerStamp,
        );

        // Background isolate loads the blob with dayClosed finalized.
        final bg = await _openStore(sharedDisk, owner: _owner);

        // Foreground persists a newer summary for dayNewer.
        await fg.finalizeDay(
          _summary(date: dayNewer, euSpent: 61.5),
          stamp: fg.ownerStamp,
        );

        // Background persists its late-sample update for dayClosed.
        await bg.writeSamples(
          daySeed: seed,
          samples: late,
          computedAtMs: _time('2026-12-16', 1),
          stamp: bg.ownerStamp,
        );

        // Cold read of the shared backend must preserve dayNewer AND land the late samples on dayClosed.
        final cold = await _openStore(sharedDisk, owner: _owner);
        final loadedNewer = await cold.readSummary(dayNewer);
        final loadedClosed = await cold.readSummary(dayClosed);
        expect(
          loadedNewer,
          isNotNull,
          reason:
              'Late-sample update on closed day must not drop foreground dayNewer',
        );
        expect(loadedNewer!.euSpent, 61.5);
        expect(loadedClosed, isNotNull);
        expect(loadedClosed!.euSpent, 4.25);
      },
    );

    testWidgets(
      'g2-2 store loaded and bound to account A serves none of A summaries or calibration to account B through production refresh/bind path',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final todayDate = batteryCalendarDate(today);
        final sharedDisk = <String, String>{};

        // Load and bind store to account A with calibration + today summary.
        final aStore = await _openStore(sharedDisk, owner: _owner);
        final aStamp = aStore.ownerStamp;
        for (var i = 1; i <= CALIBRATION_VALID_DAYS; i++) {
          final date = batteryDateKey(todayDate.subtract(Duration(days: i)));
          await aStore.finalizeDay(
            _summary(date: date, euSpent: 50, calibrationValid: true),
            stamp: aStamp,
          );
        }
        await aStore.updateCalibration(asOfDate: today, stamp: aStamp);
        await aStore.finalizeDay(
          _summary(date: today, euSpent: 20, remaining: 35, crash: false),
          stamp: aStamp,
        );
        expect(aStore.isLoaded, isTrue);
        expect(aStore.ownerEmail, _owner);
        expect(aStore.calibration, isNotNull);
        expect(aStore.peekDay(today), isNotNull);

        // Account B has its own HealthHistoryStore with B's landed score.
        final bHistoryDisk = <String, String>{};
        final bHistory = HealthHistoryStore.testInstance();
        bHistory.debugSetStore(
          read: (k) async => bHistoryDisk[k],
          write: (k, v) async => bHistoryDisk[k] = v,
          delete: (k) async => bHistoryDisk.remove(k),
        );
        await bHistory.warmFromDisk(currentEmail: _otherOwner);
        await bHistory.mergeCaptureLeg(
          [
            for (var i = 10; i >= 1; i--)
              DailyBiometrics(
                date: batteryDateKey(todayDate.subtract(Duration(days: i))),
                restingHrBpm: 60,
                sleepMinutes: 480,
                hrvRmssdMs: 50,
              ),
            DailyBiometrics(
              date: today,
              restingHrBpm: 60,
              sleepMinutes: 480,
              hrvRmssdMs: 50,
            ),
          ],
          stamp: bHistory.ownerStamp,
          obtainedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        await bHistory.persistScore(
          today,
          dailyScore: 85,
          scoreSleep: 100,
          scoreHrv: 70,
          scoreRestingHr: 70,
        );

        final weatherApi = WeatherApiClient(
          client: MockClient((request) async {
            if (request.url.host == 'ipinfo.io') {
              return http.Response(
                '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
                200,
              );
            }
            return http.Response(
              '{"current":{"temperature_2m":55.0,"weather_code":2,"is_day":1}}',
              200,
            );
          }),
        );

        // Drive the production Home refresh/bind path for account B with the A-loaded store.
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: HomeScreen(
                email: _otherOwner,
                weatherApi: weatherApi,
                healthHistoryStore: bHistory,
                energyBatteryStore: aStore,
                dailyScoreSnapshotCapture: ({bool force = false}) async => true,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        // The refresh/bind path must rebind the store to B and serve none of A's
        // calibration or summaries.
        expect(aStore.ownerEmail, _otherOwner);
        expect(aStore.calibration, isNull);
        expect(aStore.peekDay(today), isNull);
        expect(
          await aStore.readSummary(
            batteryDateKey(todayDate.subtract(const Duration(days: 1))),
          ),
          isNull,
        );
      },
    );
  });
}
