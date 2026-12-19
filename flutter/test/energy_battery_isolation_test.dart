import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;

const _owner = 'owner@example.com';
const _anchor = '2026-12-13';
const _d1 = '2026-12-14';
const _d2 = '2026-12-15';
const _batteryKey = EnergyBatteryStore.storageKey;
const _storageTimeout = Duration(seconds: 5);

class _WriteGate {
  final _entered = Completer<void>();
  final _released = Completer<void>();

  Future<void> get entered => _entered.future;

  Future<void> hold() {
    _entered.complete();
    return _released.future;
  }

  void release() {
    if (!_released.isCompleted) _released.complete();
  }
}

class _GatedStorage {
  _GatedStorage(this.disk);

  final Map<String, String> disk;
  _WriteGate? _nextBatteryWrite;

  _WriteGate holdNextBatteryWrite() {
    final gate = _WriteGate();
    _nextBatteryWrite = gate;
    return gate;
  }

  Future<String?> read(String key) async => disk[key];

  Future<void> write(String key, String value) async {
    final gate = _nextBatteryWrite;
    if (key == _batteryKey && gate != null) {
      _nextBatteryWrite = null;
      await gate.hold();
    }
    disk[key] = value;
  }

  Future<void> delete(String key) async => disk.remove(key);

  bool get hasOwnerData {
    final raw = disk[_batteryKey];
    if (raw == null) return false;
    final blob = jsonDecode(raw) as Map<String, dynamic>;
    if (blob['ownerEmail'] != _owner) return false;

    // A tombstone may retain owner and generation metadata.
    const dataFields = [
      'days',
      'live',
      'samples',
      'features',
      'startOverrides',
    ];
    return blob['calibration'] != null ||
        dataFields.any((field) {
          final data = blob[field];
          return data is Map<String, dynamic> && data.isNotEmpty;
        });
  }
}

EnergyBatteryStore _wireStore(_GatedStorage storage, EnergyBatteryStore store) {
  store.debugSetStore(
    read: storage.read,
    write: storage.write,
    delete: storage.delete,
  );
  return store;
}

Future<EnergyBatteryStore> _openStore(
  _GatedStorage storage, {
  String owner = _owner,
}) async {
  final store = _wireStore(storage, EnergyBatteryStore.testInstance());
  await store.warmFromDisk(currentEmail: owner);
  return store;
}

int _time(String date, int minute) =>
    DateTime.parse(date)
        .add(Duration(hours: 11, minutes: minute))
        .millisecondsSinceEpoch;

BatteryDaySummary _summary(String date) => BatteryDaySummary(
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
  euSpent: 0,
  zoneMinutesRest: 0,
  zoneMinutesSteady: 0,
  zoneMinutesHigh: 0,
  zoneMinutesPeak: 0,
  endRemainingPercent: 75,
  crashFlag: false,
  calibrationValidFlag: false,
  computedAtMs: _time(date, 1),
);

Future<void> _finalize(EnergyBatteryStore store, String date) =>
    store.finalizeDay(_summary(date), stamp: store.ownerStamp);

Future<void> _capture(EnergyBatteryStore store, String date) =>
    store.writeSamples(
      daySeed: _summary(date),
      samples: [
        HrSample(timeMs: _time(date, 0), bpm: 92),
        HrSample(timeMs: _time(date, 1), bpm: 94),
      ],
      computedAtMs: _time(date, 1),
      stamp: store.ownerStamp,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('owner isolation', () {
    late _GatedStorage storage;
    setUp(() {
      storage = _GatedStorage(<String, String>{});
    });

    test('h1 clear during in-flight persist cannot resurrect', () async {
      final fg = await _openStore(storage);
      await _finalize(fg, _anchor);
      final bg = await _openStore(storage);

      final gate = storage.holdNextBatteryWrite();
      await Future.wait([
        _finalize(bg, _d1),
        () async {
          try {
            await gate.entered.timeout(_storageTimeout);
            await fg.clear().timeout(_storageTimeout);
          } finally {
            gate.release();
          }
        }(),
      ]);

      final cold = await _openStore(storage);
      expect(
        (
          hasSummary: await cold.readSummary(_d1) != null,
          hasOwnerData: storage.hasOwnerData,
        ),
        (hasSummary: false, hasOwnerData: false),
        reason: 'A late write must not restore cleared owner data.',
      );
    });

    test('h2 same-generation writes lose nothing', () async {
      final first = await _openStore(storage);
      await _finalize(first, _anchor);
      final second = await _openStore(storage);

      final gate = storage.holdNextBatteryWrite();
      await Future.wait([
        _finalize(second, _d2),
        () async {
          try {
            await gate.entered.timeout(_storageTimeout);
            await Future.wait([
              _finalize(first, _d1),
              // Give the in-memory I/O a turn to interleave. If writes are
              // serialized, releasing the gate still lets both finish.
              Future<void>(gate.release),
            ]);
          } finally {
            gate.release();
          }
        }(),
      ]);

      final cold = await _openStore(storage);
      expect(
        (
          hasD1: await cold.readSummary(_d1) != null,
          hasD2: await cold.readSummary(_d2) != null,
        ),
        (hasD1: true, hasD2: true),
        reason: 'Both dates must survive writes from the same disk generation.',
      );
    });

    test('h3 empty-key-warmed writer cannot create after clear', () async {
      final bg = await _openStore(storage);
      final fg = await _openStore(storage);
      expect(storage.disk, isNot(contains(_batteryKey)));

      await fg.clear();
      await _finalize(bg, _d1);

      final cold = await _openStore(storage);
      expect(
        (
          hasSummary: await cold.readSummary(_d1) != null,
          hasOwnerData: storage.hasOwnerData,
        ),
        (hasSummary: false, hasOwnerData: false),
        reason: 'Clear must revoke sessions warmed before any blob existed.',
      );
    });

    test('h4 rejected-session capture cannot rebind the old owner', () async {
      final fg = await _openStore(storage);
      await _finalize(fg, _anchor);
      final bg = await _openStore(storage);
      expect(await bg.readSummary(_anchor), isNotNull);

      await fg.clear();
      await _capture(bg, _d1);
      await _capture(bg, _d2);

      final cold = await _openStore(storage);
      expect(
        (
          hasD1: cold.peekDay(_d1) != null,
          hasD2: cold.peekDay(_d2) != null,
          hasOwnerData: storage.hasOwnerData,
        ),
        (hasD1: false, hasD2: false, hasOwnerData: false),
        reason: 'A second capture without a new warm must stay revoked.',
      );
    });
  });

  group('calibration cross-instance', () {
    const BatteryScoreInputs noMorningInputs = (
      scoreValue: null,
      legsPresent: 0,
      rhrBaseline: null,
      rhrAboveBaseline: false,
    );

    late _GatedStorage storage;
    setUp(() {
      storage = _GatedStorage(<String, String>{});
    });

    Future<void> seedAggregate(EnergyBatteryStore store) =>
        store.seedAggregateSummaries([
          BatteryDaySummary(
            date: _d1,
            rhrBaselineUsed: null,
            tHigh: null,
            tPeak: null,
            b0InForce: null,
            startPercent: null,
            hold: BatteryHold.none,
            scoreValue: 49,
            legsPresent: 3,
            startTimestampMs: null,
            euSpent: 20,
            zoneMinutesRest: 0,
            zoneMinutesSteady: 0,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: null,
            crashFlag: false,
            calibrationValidFlag: false,
            computedAtMs: _time(_d1, 2),
            aggregateDerived: true,
          ),
        ], stamp: store.ownerStamp);

    Future<void> walkAndFinalize(EnergyBatteryStore store) async {
      await _capture(store, _d1);
      final summaryAfterCapture = store.peekDay(_d1);
      expect(summaryAfterCapture, isNotNull);
      await store.finalizeDay(summaryAfterCapture!, stamp: store.ownerStamp);
    }

    test('h5 first finalization wins across instances', () async {
      final first = await _openStore(storage);
      final second = await _openStore(storage);

      await _finalize(first, _d1);
      await second.finalizeDay(
        BatteryDaySummary(
          date: _d1,
          rhrBaselineUsed: 62,
          tHigh: 92,
          tPeak: 112,
          b0InForce: 60,
          startPercent: 90,
          hold: BatteryHold.none,
          scoreValue: 79,
          legsPresent: 3,
          startTimestampMs: _time(_d1, 0),
          euSpent: 0,
          zoneMinutesRest: 0,
          zoneMinutesSteady: 0,
          zoneMinutesHigh: 0,
          zoneMinutesPeak: 0,
          endRemainingPercent: 90,
          crashFlag: false,
          calibrationValidFlag: false,
          computedAtMs: _time(_d1, 2),
        ),
        stamp: second.ownerStamp,
      );

      final cold = await _openStore(storage);
      final summary = await cold.readSummary(_d1);
      expect(
        (
          start: summary?.startPercent,
          hold: summary?.hold,
          b0: summary?.b0InForce,
        ),
        (start: 75, hold: BatteryHold.overnightHr, b0: 50.0),
        reason: 'The first finalization locks the morning inputs for the day.',
      );
    });

    test('h6 same-date late samples from two instances both survive', () async {
      final first = await _openStore(storage);
      await _finalize(first, _d1);
      final second = await _openStore(storage);

      await _capture(first, _d1);
      await second.writeSamples(
        daySeed: _summary(_d1),
        samples: [
          HrSample(timeMs: _time(_d1, 10), bpm: 112),
          HrSample(timeMs: _time(_d1, 11), bpm: 114),
        ],
        computedAtMs: _time(_d1, 11),
        stamp: second.ownerStamp,
      );

      final cold = await _openStore(storage);
      final summary = await cold.readSummary(_d1);
      // The union has two high minutes and six peak minutes. The first peak
      // sample represents five minutes because the gap exceeds the cap.
      expect(
        (
          high: summary?.zoneMinutesHigh,
          peak: summary?.zoneMinutesPeak,
          spent: summary?.euSpent,
        ),
        (high: 2.0, peak: 6.0, spent: 14.0),
        reason: 'The finalized day must accrue both late HR deltas.',
      );
    });

    test('h7a seed-then-walk serves the walked summary', () async {
      final seeder = await _openStore(storage);
      final walker = await _openStore(storage);

      await seedAggregate(seeder);
      expect((await seeder.readSummary(_d1))?.aggregateDerived, isTrue);
      await walkAndFinalize(walker);

      final cold = await _openStore(storage);
      final summary = await cold.readSummary(_d1);
      expect(
        (
          aggregate: summary?.aggregateDerived,
          start: summary?.startPercent,
          spent: summary?.euSpent,
          morningStart: cold.morningStartFor(_d1, noMorningInputs).startPercent,
        ),
        (aggregate: false, start: 75, spent: 2.0, morningStart: 75),
        reason: 'A real walk supplies the authoritative summary and start.',
      );
    });

    test('h7b walk-then-seed preserves the walked summary', () async {
      final walker = await _openStore(storage);
      final seeder = await _openStore(storage);

      await walkAndFinalize(walker);
      await seedAggregate(seeder);

      final cold = await _openStore(storage);
      final summary = await cold.readSummary(_d1);
      expect(
        (
          aggregate: summary?.aggregateDerived,
          start: summary?.startPercent,
          spent: summary?.euSpent,
        ),
        (aggregate: false, start: 75, spent: 2.0),
        reason: 'A stale seeder must preserve the finalized walk.',
      );
    });

    test('h8 repeated capture preserves landed morning inputs', () async {
      final first = await _openStore(storage);
      await _finalize(first, _anchor);
      final second = await _openStore(storage);

      for (final store in [first, second]) {
        await walkAndFinalize(store);
        await store.recordMorningScore(_d1, (
          scoreValue: 49,
          legsPresent: 3,
        ), stamp: store.ownerStamp);
      }

      final cold = await _openStore(storage);
      final summary = await cold.readSummary(_d1);
      final morning = cold.morningStartFor(_d1, noMorningInputs);
      final previousLabels = (await cold.readFeatureDay(_anchor))?.labels;
      expect(
        (
          aggregate: summary?.aggregateDerived,
          start: summary?.startPercent,
          hold: summary?.hold,
          spent: summary?.euSpent,
          morningStart: morning.startPercent,
          morningHold: morning.hold,
          score: previousLabels?.nextDayScoreValue,
          legs: previousLabels?.nextDayLegsPresent,
        ),
        (
          aggregate: false,
          start: 75,
          hold: BatteryHold.overnightHr,
          spent: 2.0,
          morningStart: 75,
          morningHold: BatteryHold.overnightHr,
          score: 49,
          legs: 3,
        ),
        reason: 'An identical capture keeps the walked day and morning score.',
      );
    });
  });
}
