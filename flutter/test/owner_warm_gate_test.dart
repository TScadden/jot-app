import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

/// Owner-gate revision (Dec 9, 2026) — Vera NO SIGNs on
/// COLDOPEN and VITALS, one root: a warm run with NO known
/// account (the bootstrap session-email read failed or
/// resolved null) adopted an owned blob unchecked, and the
/// restore that later recovered a different account never
/// claimed these stores before Home/Heart seeded from the
/// residue. The rules proven here:
///  * a warm with no known account adopts only an UNOWNED
///    blob; an owned blob stays on disk, unadopted and
///    undeleted, for its owner's next properly-bound warm;
///  * a Heart mount for account B never paints account A's
///    cached day — the owner claim's wipe also clears what
///    the screen seeded into its own state before the claim.

class _FakeKv {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async =>
      values[key] = value;
  Future<void> delete(String key) async => values.remove(key);
}

class _StalledHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() async =>
      const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;

  // The day read never lands: no terminal paint ever replaces
  // the seed, so whatever the screen shows at the end is what
  // its own state seeded and kept (VERA-COLDOPEN: "a stalled
  // or failed refresh need not replace it").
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
  }) =>
      Completer<HcReadOutcome<List<HrSample>>>().future;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome({
    required int startMs,
    required int endMs,
  }) async =>
      HcReadOutcome(
          value: const [], errorCode: 'HR_SAMPLES_READ_FAILED');

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async =>
      HcReadOutcome(
          value: const [], errorCode: 'HR_SAMPLES_READ_FAILED');
}

List<HrSample> _daySamples(DateTime day) {
  final start = DateTime(day.year, day.month, day.day);
  return [
    for (var m = 30; m < 24 * 60; m += 30)
      HrSample(
        timeMs:
            start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        bpm: 70,
      ),
    HrSample(
      timeMs: start.add(const Duration(hours: 14)).millisecondsSinceEpoch,
      bpm: 169,
    ),
  ];
}

void main() {
  group('HeartDataCache owner-gated warm', () {
    late _FakeKv kv;

    setUp(() {
      kv = _FakeKv();
      HeartDataCache.instance.debugSetStore(
          read: kv.read, write: kv.write, delete: kv.delete);
      HeartDataCache.instance.debugReset();
    });

    Future<void> seedOwnedBlob() async {
      HeartDataCache.instance.apply(
        '2026-12-06',
        _daySamples(DateTime(2026, 12, 6)),
        now: DateTime.now(),
        ownerEmail: 'a@b.c',
      );
      await HeartDataCache.instance.persist();
      expect(kv.values[HeartDataCache.storageKey], isNotNull);
      HeartDataCache.instance.debugReset();
    }

    test('an owned blob is not adopted when the warm has no '
        'account — and is left on disk for its owner', () async {
      await seedOwnedBlob();
      await HeartDataCache.instance.warmFromDisk();
      expect(HeartDataCache.instance.snapshot('2026-12-06'), isNull,
          reason: 'an owned blob must not enter memory under an '
              'unknown account');
      expect(kv.values[HeartDataCache.storageKey], isNotNull,
          reason: 'the blob is not deleted — its owner may be '
              'the returning session');
    });

    test('the same blob is adopted when the warm names its '
        'owner (control)', () async {
      await seedOwnedBlob();
      await HeartDataCache.instance
          .warmFromDisk(currentEmail: 'a@b.c');
      final snap = HeartDataCache.instance.snapshot('2026-12-06');
      expect(snap, isNotNull);
      expect(snap!.peakBpm, 169);
    });

    test('an unowned blob is still adopted under an unknown '
        'account (legacy pre-account shape)', () async {
      HeartDataCache.instance.apply(
        '2026-12-06',
        _daySamples(DateTime(2026, 12, 6)),
        now: DateTime.now(),
      );
      await HeartDataCache.instance.persist();
      HeartDataCache.instance.debugReset();
      await HeartDataCache.instance.warmFromDisk();
      expect(HeartDataCache.instance.snapshot('2026-12-06'),
          isNotNull);
    });
  });

  group('HealthHistoryStore owner-gated warm', () {
    late _FakeKv kv;

    HealthHistoryStore storeOver() {
      final s = HealthHistoryStore.testInstance();
      s.debugSetStore(read: kv.read, write: kv.write, delete: kv.delete);
      return s;
    }

    setUp(() => kv = _FakeKv());

    test('an owned blob is not adopted when the warm has no '
        'account — and is left on disk for its owner', () async {
      final seed = storeOver();
      await seed.mergeRefresh(const [
        DailyBiometrics(
            date: '2026-12-06', sleepMinutes: 446, restingHrBpm: 58),
      ]);
      seed.bindToAccount('a@b.c');
      await seed.persist();
      final blob = kv.values[HealthHistoryStore.storageKey]!;
      expect(jsonDecode(blob)['ownerEmail'], 'a@b.c');

      final unknownWarm = storeOver();
      await unknownWarm.warmFromDisk();
      expect(unknownWarm.peekDay('2026-12-06'), isNull,
          reason: 'an owned blob must not enter memory under an '
              'unknown account');
      expect(kv.values[HealthHistoryStore.storageKey], blob,
          reason: 'the blob is byte-identical — not deleted, '
              'not rewritten');

      final ownerWarm = storeOver();
      await ownerWarm.warmFromDisk(currentEmail: 'a@b.c');
      expect(ownerWarm.peekDay('2026-12-06')?.sleepMinutes, 446,
          reason: 'the owner adopts the same blob (control)');

      final foreignWarm = storeOver();
      await foreignWarm.warmFromDisk(currentEmail: 'b@b.c');
      expect(foreignWarm.peekDay('2026-12-06'), isNull,
          reason: 'a different account drops it by the standing '
              'owner rule');
    });
  });

  testWidgets('a Heart mount for account B never paints account '
      'A\'s cached day — the claim wipe clears the seeded state '
      'too', (tester) async {
    final kv = _FakeKv();
    final cache = HeartDataCache.instance;
    cache.debugSetStore(read: kv.read, write: kv.write, delete: kv.delete);
    cache.debugReset();
    // Account A's day sits in the singleton, FRESH — the exact
    // residue a null-account pre-frame warm used to create. The
    // freshness makes the screen's load skip, so only the owner
    // claim can protect the paint.
    cache.apply(
      '2026-12-06',
      _daySamples(DateTime(2026, 12, 6)),
      now: DateTime.now(),
      ownerEmail: 'a@b.c',
    );
    final detailFiles = <String, String>{};
    final detailStore = HeartDayDetailStore.testInstance();
    detailStore.debugSetIO(
      readDay: (d) async => detailFiles[d],
      writeDay: (d, j) async => detailFiles[d] = j,
      deleteDay: (d) async => detailFiles.remove(d),
      readIndex: () async => detailFiles['index'],
      writeIndex: (j) async => detailFiles['index'] = j,
    );
    final seriesFiles = <String, String>{};
    final seriesStore = HeartDaySeriesStore.testInstance();
    seriesStore.debugSetIO(
      readDay: (d) async => seriesFiles[d],
      writeDay: (d, j) async => seriesFiles[d] = j,
      deleteDay: (d) async => seriesFiles.remove(d),
      readIndex: () async => seriesFiles['index'],
      writeIndex: (j) async => seriesFiles['index'] = j,
    );
    final histValues = <String, String>{};
    final hist = HealthHistoryStore.testInstance();
    hist.debugSetStore(
      read: (k) async => histValues[k],
      write: (k, v) async => histValues[k] = v,
      delete: (k) async => histValues.remove(k),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: HeartScreen(
          email: 'b@b.c',
          healthConnectService: _StalledHc(),
          cache: cache,
          historyStore: hist,
          seriesStore: seriesStore,
          detailStore: detailStore,
          initialDate: DateTime(2026, 12, 6),
          staleCaptureTrigger: () async => false,
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Peak 169 bpm'), findsNothing,
        reason: 'account A\'s peak must never paint on account '
            'B\'s Heart screen');
  });
}
