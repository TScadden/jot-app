import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';

/// Heart completion-load deadline (Dec 10, 2026) — hotfix for
/// the founder's VC 100260 report (FOUNDER-DEC9-LOADING.md):
/// a finished past day with no local copy ran the screen's
/// completion read with NO overall deadline — every bridge call
/// bounded at 30 s, the load as a whole unbounded (worst case
/// ~36 min of "Loading heart data..." with no error surface) —
/// and the two local-resolution disk readDay awaits carried no
/// timeout at all, so a wedged storage read could park a load
/// before the read even started.
///
/// FAIL-FIRST STATE on the pre-fix tree: this file compiles
/// (it uses only existing seams), and every test fails for the
/// defect's own reason — (a) the strip is still up after the
/// deadline window because nothing terminates the load, and
/// (b) the Health Connect read never starts because the load
/// is parked on the wedged readDay.

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime _daysAgo(int n) {
  final t = DateTime.now();
  return DateTime(t.year, t.month, t.day - n);
}

/// Half-hourly samples (58 asleep hours, 74 awake), a 117 bpm
/// reading at 00:30 — inside the first six hours — and the
/// day's real peak, 169 bpm at 19:15, which only a whole-day
/// read can see.
List<HrSample> _shapedDay(DateTime day) {
  final out = <HrSample>[];
  final start = DateTime(day.year, day.month, day.day);
  for (var m = 30; m < 24 * 60; m += 30) {
    final hour = m ~/ 60;
    var bpm = (hour < 7 || hour >= 23) ? 58 : 74;
    if (hour == 0 && m == 30) bpm = 117;
    out.add(
      HrSample(
        timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
        bpm: bpm,
      ),
    );
  }
  out.add(
    HrSample(
      timeMs: start
          .add(const Duration(hours: 19, minutes: 15))
          .millisecondsSinceEpoch,
      bpm: 169,
    ),
  );
  out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return out;
}

class _MemSeriesFs {
  final Map<String, String> dayFiles = {};
  String? indexJson;

  HeartDaySeriesStore newStore() {
    final s = HeartDaySeriesStore.testInstance();
    s.debugSetIO(
      readDay: (d) async => dayFiles[d],
      writeDay: (d, j) async => dayFiles[d] = j,
      deleteDay: (d) async => dayFiles.remove(d),
      readIndex: () async => indexJson,
      writeIndex: (j) async => indexJson = j,
    );
    return s;
  }
}

class _MemDetailFs {
  final Map<String, String> dayFiles = {};
  String? indexJson;

  HeartDayDetailStore newStore() {
    final s = HeartDayDetailStore.testInstance();
    s.debugSetIO(
      readDay: (d) async => dayFiles[d],
      writeDay: (d, j) async => dayFiles[d] = j,
      deleteDay: (d) async => dayFiles.remove(d),
      readIndex: () async => indexJson,
      writeIndex: (j) async => indexJson = j,
    );
    return s;
  }
}

/// HC fake over the RANGE path the chunked reader runs on:
/// the first [landCalls] range calls answer immediately with
/// their window's samples; every later call stalls until
/// [release] is called. The reader's own per-window timeouts
/// still fire against the stalled calls (they are timers),
/// so the read makes honest partial progress — windows
/// counted missing — while never terminating inside the
/// test's deadline window.
class _StallHc extends HealthConnectService {
  _StallHc({required this.samplesFor, required this.landCalls});

  final List<HrSample> Function() samplesFor;
  final int landCalls;
  final List<(int, int)> rangeRequests = [];
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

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

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    rangeRequests.add((startMs, endMs));
    if (rangeRequests.length > landCalls) {
      await _gate.future;
    }
    return HcReadOutcome(
      value: samplesFor()
          .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
          .toList(),
    );
  }

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async {
    return HcReadOutcome(value: const []);
  }
}

/// Clean HC fake: every range call answers immediately.
class _CleanHc extends HealthConnectService {
  _CleanHc({required this.samplesFor});

  final List<HrSample> Function() samplesFor;
  final List<(int, int)> rangeRequests = [];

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

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    rangeRequests.add((startMs, endMs));
    return HcReadOutcome(
      value: samplesFor()
          .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
          .toList(),
    );
  }

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async {
    return HcReadOutcome(value: const []);
  }
}

Future<HealthHistoryStore> _emptyHistoryStore() async {
  final values = <String, String>{};
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => values[k],
    write: (k, v) async => values[k] = v,
    delete: (k) async => values.remove(k),
  );
  store.bindToAccount('a@b.c');
  return store;
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required HealthConnectService hc,
  required HealthHistoryStore store,
  required HeartDaySeriesStore seriesStore,
  required HeartDayDetailStore detailStore,
  required DateTime initialDate,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: HeartScreen(
      email: 'a@b.c',
      healthConnectService: hc,
      cache: HeartDataCache.instance,
      historyStore: store,
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: initialDate,
      staleCaptureTrigger: () async => false,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUp(() {
    HeartDataCache.instance.debugReset();
    // The screen's init AWAITS the cache's disk warm when no
    // seed paints — this package's exact scenario, a day with
    // no local copy anywhere. The cache's default store is
    // the secure-storage channel, which never answers inside
    // a widget test's fake clock (the load would never start:
    // the flutter_test_config coverage-disk trap, same shape).
    // Give the singleton an in-memory disk.
    final disk = <String, String>{};
    HeartDataCache.instance.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
  });

  testWidgets(
      'a stalled completion load terminates through the partial '
      'classification at the deadline instead of spinning',
      (tester) async {
    final day = _daysAgo(3);
    final dStr = _ds(day);
    final samples = _shapedDay(day);
    // Six 1-hour completion slices land (00:00–06:00, peak
    // 117); every later bridge call stalls.
    final hc = _StallHc(samplesFor: () => samples, landCalls: 6);
    final seriesStore = _MemSeriesFs().newStore();
    final detailStore = _MemDetailFs().newStore();
    await _pumpScreen(
      tester,
      hc: hc,
      store: await _emptyHistoryStore(),
      seriesStore: seriesStore,
      detailStore: detailStore,
      initialDate: day,
    );
    // Two minutes in: the read is genuinely still in flight —
    // windows landing, later windows stalling past their own
    // per-call bounds — and the screen is still waiting on it.
    await tester.pump(const Duration(minutes: 2));
    expect(find.text('Updating sync data...'), findsOneWidget);
    expect(hc.rangeRequests.length, greaterThan(6));
    // Past the 5-minute deadline the load must TERMINATE
    // through the existing partial classification: strip
    // gone, landed subset painted, honest banner up.
    await tester.pump(const Duration(minutes: 4));
    await tester.pump();
    expect(find.text('Updating sync data...'), findsNothing);
    expect(find.text(heartLoadingMessage), findsNothing);
    expect(find.text(heartPartialMessage), findsOneWidget);
    expect(find.text('Peak 117 bpm'), findsOneWidget);
    // The terminal outcome persisted like any partial read:
    // the landed samples merged into the day-series store
    // WITHOUT the complete flag, and the day's verdict is
    // refillable — never final (finality rules untouched).
    await tester.pump();
    final series = await seriesStore.readDay(dStr);
    expect(series, isNotNull);
    expect(series!.complete, isFalse);
    expect(series.samples, isNotEmpty);
    final verdict = await detailStore.readDay(dStr);
    expect(verdict, isNotNull);
    expect(verdict!.partial, isTrue);
    expect(verdict.isFinal, isFalse);
    // Cleanup: release the bridge so the detached read can
    // run out its remaining windows and terminate.
    hc.release();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
      'a wedged series readDay cannot park the load: after '
      'the local-resolution timeout the read path fills the day',
      (tester) async {
    final day = _daysAgo(3);
    final dStr = _ds(day);
    final samples = _shapedDay(day);
    // The index knows the day; the day-file read never
    // answers (a wedged storage layer).
    final seriesStore = HeartDaySeriesStore.testInstance();
    seriesStore.debugSetIO(
      readDay: (d) => Completer<String?>().future,
      writeDay: (d, j) async {},
      deleteDay: (d) async {},
      readIndex: () async =>
          jsonEncode({'ownerEmail': 'a@b.c', 'days': [dStr]}),
      writeIndex: (j) async {},
    );
    final hc = _CleanHc(samplesFor: () => samples);
    await _pumpScreen(
      tester,
      hc: hc,
      store: await _emptyHistoryStore(),
      seriesStore: seriesStore,
      detailStore: _MemDetailFs().newStore(),
      initialDate: day,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // The load fell through to Health Connect and painted
    // the whole clean day — peak 169 included, no banner.
    expect(hc.rangeRequests, isNotEmpty);
    expect(find.text(heartPartialMessage), findsNothing);
    expect(find.text('Updating sync data...'), findsNothing);
    expect(find.text('Peak 169 bpm'), findsOneWidget);
  });

  testWidgets(
      'a wedged detail readDay cannot park the load either',
      (tester) async {
    final day = _daysAgo(3);
    final dStr = _ds(day);
    final samples = _shapedDay(day);
    // The detail index knows a verdict for the day; its
    // day-file read never answers.
    final detailStore = HeartDayDetailStore.testInstance();
    detailStore.debugSetIO(
      readDay: (d) => Completer<String?>().future,
      writeDay: (d, j) async {},
      deleteDay: (d) async {},
      readIndex: () async =>
          jsonEncode({'ownerEmail': 'a@b.c', 'days': [dStr]}),
      writeIndex: (j) async {},
    );
    final hc = _CleanHc(samplesFor: () => samples);
    await _pumpScreen(
      tester,
      hc: hc,
      store: await _emptyHistoryStore(),
      seriesStore: _MemSeriesFs().newStore(),
      detailStore: detailStore,
      initialDate: day,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(hc.rangeRequests, isNotEmpty);
    expect(find.text(heartPartialMessage), findsNothing);
    expect(find.text('Updating sync data...'), findsNothing);
    expect(find.text('Peak 169 bpm'), findsOneWidget);
  });
}
