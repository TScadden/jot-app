import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_features.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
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
}
