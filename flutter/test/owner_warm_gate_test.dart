import 'dart:async';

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
/// COLDOPEN and VITALS, one root: the pre-frame warm could
/// run with NO known account (the bootstrap session-email
/// read failed or resolved null) and adopt an owned blob
/// unchecked; the restore that later recovered a different
/// account never claimed the Heart cache or the history
/// store before Home/Heart seeded from the residue; and the
/// Heart screen kept a seeded copy in widget state even
/// after its own owner claim wiped the source store.
///
/// The fix, and what these tests pin:
///  * the bootstrap warms the Heart cache and the history
///    store pre-frame only under a known account, and the
///    restore claims both stores for the recovered account
///    before the shell mounts (main.dart — verified by
///    trace in the Vera re-review);
///  * a Heart mount for account B never paints account A's
///    cached day: the claim wipe also clears what the
///    screen seeded into its own state before the claim;
///  * a Heart mount with NO account never adopts an owned
///    disk blob into its paint: the screen's bound warms
///    run only under a known account, so an unidentified
///    session loads live or shows nothing.
/// The stores' no-account warm contract itself (adopt and
/// bind to the blob's owner) is the standing H1-04 /
/// background-path behavior and is NOT changed — the gates
/// live at the bootstrap, restore, and display call sites.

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
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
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
  late _FakeKv kv;
  late HeartDayDetailStore detailStore;
  late HeartDaySeriesStore seriesStore;
  late HealthHistoryStore hist;

  setUp(() {
    kv = _FakeKv();
    HeartDataCache.instance.debugSetStore(
        read: kv.read, write: kv.write, delete: kv.delete);
    HeartDataCache.instance.debugReset();
    final detailFiles = <String, String>{};
    detailStore = HeartDayDetailStore.testInstance();
    detailStore.debugSetIO(
      readDay: (d) async => detailFiles[d],
      writeDay: (d, j) async => detailFiles[d] = j,
      deleteDay: (d) async => detailFiles.remove(d),
      readIndex: () async => detailFiles['index'],
      writeIndex: (j) async => detailFiles['index'] = j,
    );
    final seriesFiles = <String, String>{};
    seriesStore = HeartDaySeriesStore.testInstance();
    seriesStore.debugSetIO(
      readDay: (d) async => seriesFiles[d],
      writeDay: (d, j) async => seriesFiles[d] = j,
      deleteDay: (d) async => seriesFiles.remove(d),
      readIndex: () async => seriesFiles['index'],
      writeIndex: (j) async => seriesFiles['index'] = j,
    );
    final histValues = <String, String>{};
    hist = HealthHistoryStore.testInstance();
    hist.debugSetStore(
      read: (k) async => histValues[k],
      write: (k, v) async => histValues[k] = v,
      delete: (k) async => histValues.remove(k),
    );
  });

  Future<void> pumpHeart(WidgetTester tester, {required String? email}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: HeartScreen(
          email: email,
          healthConnectService: _StalledHc(),
          cache: HeartDataCache.instance,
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
  }

  testWidgets('a Heart mount for account B never paints account '
      'A\'s cached day — the claim wipe clears the seeded state '
      'too', (tester) async {
    // Account A's day sits in the singleton, FRESH — the exact
    // residue a null-account pre-frame warm used to create. The
    // freshness makes the screen's load skip, so only the owner
    // claim can protect the paint.
    HeartDataCache.instance.apply(
      '2026-12-06',
      _daySamples(DateTime(2026, 12, 6)),
      now: DateTime.now(),
      ownerEmail: 'a@b.c',
    );
    await pumpHeart(tester, email: 'b@b.c');
    expect(find.text('Peak 169 bpm'), findsNothing,
        reason: 'account A\'s peak must never paint on account '
            'B\'s Heart screen');
  });

  testWidgets('a Heart mount with NO account never adopts '
      'account A\'s disk blob into its paint', (tester) async {
    // Account A's day is on DISK only (memory reset): the
    // screen's own bound warm is the only path that could
    // bring it in, and it must not run under an unknown
    // account.
    HeartDataCache.instance.apply(
      '2026-12-06',
      _daySamples(DateTime(2026, 12, 6)),
      now: DateTime.now(),
      ownerEmail: 'a@b.c',
    );
    await HeartDataCache.instance.persist();
    HeartDataCache.instance.debugReset();
    await pumpHeart(tester, email: null);
    expect(find.text('Peak 169 bpm'), findsNothing,
        reason: 'an unidentified session must not be shown an '
            'account-bound day');
    expect(HeartDataCache.instance.snapshot('2026-12-06'), isNull,
        reason: 'the blob was never adopted into memory');
    expect(kv.values[HeartDataCache.storageKey], isNotNull,
        reason: 'the blob stays on disk for its owner');
  });

  testWidgets('a Heart mount for the blob\'s owner still paints '
      'the cached day instantly (control)', (tester) async {
    HeartDataCache.instance.apply(
      '2026-12-06',
      _daySamples(DateTime(2026, 12, 6)),
      now: DateTime.now(),
      ownerEmail: 'a@b.c',
    );
    await pumpHeart(tester, email: 'a@b.c');
    expect(find.text('Peak 169 bpm'), findsOneWidget,
        reason: 'the same-owner cold paint is the feature '
            'this batch exists to keep');
  });
}
