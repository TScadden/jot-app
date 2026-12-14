import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_features.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart' show kHcCoverageTypes;
import 'package:tabs_lab/src/data/hc_coverage_store.dart' show HcCoverageStore;
import 'package:tabs_lab/src/data/health_connect_service.dart'
    show HcReadOutcome, HealthConnectService, HrWindowLedger;
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/health_history_store.dart'
    show DailyBiometrics, HealthHistoryStore;
import 'package:tabs_lab/src/data/health_history_sync.dart'
    show HealthHistorySync;
import 'package:tabs_lab/src/data/heart_day_series_store.dart'
    show HeartDaySeriesStore;
import 'package:tabs_lab/src/data/tabs_backend.dart';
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
  _CaptureHc({this.samplesByDate = const {}});

  final Map<String, List<HrSample>> samplesByDate;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      const [];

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
  }) async {
    final dateStr = batteryDateKey(DateTime.utc(day.year, day.month, day.day));
    return HcReadOutcome(value: samplesByDate[dateStr] ?? const []);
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
    for (var i = 10; i >= 1; i--)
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
    readDay: (d) async => seriesFiles[d],
    writeDay: (d, json) async => seriesFiles[d] = json,
    deleteDay: (d) async => seriesFiles.remove(d),
    readIndex: () async => seriesIndex,
    writeIndex: (json) async => seriesIndex = json,
  );

  return HealthHistorySync.withDeps(
    hc: _CaptureHc(samplesByDate: samplesByDate),
    store: historyStore,
    now: () => now,
    coverageStore: coverageStore,
    seriesStore: seriesStore,
    batteryStore: batteryStore,
  );
}

void main() {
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
}
