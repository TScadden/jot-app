// VERA-WSNAP / VERA-UNION REVISION (Dec 9, 2026) — fail-first:
//  S1 the history store fences merges by the ownership stamp
//     pinned when the reader started: a previous session's
//     late completion can neither mutate memory nor persist
//     into the current session's store.
//  S2 a union in flight across a logout + account switch
//     merges nothing and overlays nothing from the old
//     session; the durable blob stays clean.
//  S3 the due rule is per-FIELD: a final-marked day whose
//     store row lacks the requested metric's field is DUE
//     for that metric (a sibling field cannot stand in for
//     it); a row carrying the field under a final mark is
//     served from the store with no live read.
//  S4 finality is re-checked at merge time: a day the
//     capture finalized (mark + published row) while the
//     union was in flight keeps the capture's value — the
//     union's older read never overwrites it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

class _MemStorage {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _WindowHc extends HealthConnectService {
  final DateTime now;
  _WindowHc(this.now);

  final List<int> sleepDays = [];
  final List<int> hrDays = [];
  Completer<HcReadOutcome<List<({String date, int bpm})>>>? hrGate;
  Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>?
      sleepGate;

  List<String> _window(int days) => [
        for (var i = days - 1; i >= 0; i--)
          hcDateStr(DateTime(now.year, now.month, now.day - i)),
      ];

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) {
    sleepDays.add(days);
    final gate = sleepGate;
    if (gate != null) return gate.future;
    return Future.value(HcReadOutcome(value: [
      for (final d in _window(days)) (date: d, mins: 999, deep: 60),
    ]));
  }

  @override
  Future<HcReadOutcome<List<({String date, int bpm})>>>
      readRestingHrHistoryWithOutcome(int days) {
    hrDays.add(days);
    final gate = hrGate;
    if (gate != null) return gate.future;
    return Future.value(HcReadOutcome(value: [
      for (final d in _window(days)) (date: d, bpm: 99),
    ]));
  }
}

const _ownerA = 'a@example.test';
const _ownerB = 'b@example.test';

void main() {
  final now = DateTime(2026, 12, 9, 10, 30);
  String ago(int n) => hcDateStr(DateTime(now.year, now.month, now.day - n));

  late _MemStorage histDisk;
  late _MemStorage covDisk;
  late HealthHistoryStore store;
  late HcCoverageStore coverage;
  late _WindowHc hc;
  late HealthHistoryQueries queries;

  setUp(() async {
    histDisk = _MemStorage();
    covDisk = _MemStorage();
    store = HealthHistoryStore.testInstance();
    store.debugSetStore(
        read: histDisk.read, write: histDisk.write, delete: histDisk.delete);
    store.debugReset();
    store.bindToAccount(_ownerA);
    await store.warmFromDisk(currentEmail: _ownerA);
    coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
        read: covDisk.read, write: covDisk.write, delete: covDisk.delete);
    coverage.debugReset();
    await coverage.warmFromDisk(currentEmail: _ownerA);
    hc = _WindowHc(now);
    queries = HealthHistoryQueries(
      hc: hc,
      store: store,
      coverage: coverage,
      clock: () => now,
    );
  });

  test('S1: a merge pinned to a dead session is dropped from '
      'memory and disk', () async {
    final stamp = store.ownerStamp;
    // Logout + a different account binds (the switch path:
    // clear, then bind).
    await store.clear();
    store.bindToAccount(_ownerB);
    final rows = [DailyBiometrics(date: ago(1), sleepMinutes: 999)];
    final applied = store.applyRefreshMergeNow(rows, stamp: stamp);
    expect(applied, isTrue,
        reason: 'a fenced write reports handled, not fallback');
    expect(store.peekDay(ago(1)), isNull,
        reason: 'the old session\'s rows never enter memory');
    final result = await store.mergeRefresh(rows, stamp: stamp);
    expect(result.daysTouched, 0);
    expect(store.peekDay(ago(1)), isNull);
    final blob = histDisk.values.values.join('\n');
    expect(blob.contains('999'), isFalse,
        reason: 'nothing from the old session reaches the blob');
    // Positive control: the CURRENT session merges normally.
    final ok = await store.mergeRefresh(rows);
    expect(ok.daysTouched, 1);
    expect(store.peekDay(ago(1))?.sleepMinutes, 999);
  });

  test('S2: a union in flight across a switch merges and '
      'overlays nothing from the old session', () async {
    await store.mergeRefresh([
      DailyBiometrics(date: ago(3), sleepMinutes: 420),
    ]);
    hc.sleepGate =
        Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>();
    final pending = queries.loadRange(
      startDate: ago(5),
      endDate: ago(0),
      metrics: {HistoryMetric.sleep},
    );
    // Let the union read its slice and start the HC leg.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // The session ends mid-flight; a new account binds.
    await store.clear();
    store.bindToAccount(_ownerB);
    hc.sleepGate!.complete(HcReadOutcome(value: [
      for (var i = 5; i >= 0; i--) (date: ago(i), mins: 999, deep: 60),
    ]));
    final union = await pending;
    expect(union.sleepMinutes[ago(3)], isNot(999),
        reason: 'the old session\'s fresh rows never overlay');
    expect(store.peekDay(ago(3)), isNull,
        reason: 'the wiped store is not repopulated');
    final blob = histDisk.values.values.join('\n');
    expect(blob.contains('999'), isFalse,
        reason: 'the durable blob carries none of the old '
            'session\'s read');
  });

  test('S3: a final day whose row lacks the metric field is '
      'due for that metric; a carried field is served', () async {
    // ago(3) carries SLEEP only; both metrics are final-marked.
    await store.mergeRefresh([
      DailyBiometrics(date: ago(3), sleepMinutes: 420, deepSleepMinutes: 50),
    ]);
    await coverage.markRead(
      dates: [ago(3)],
      type: 'restingHr',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    await coverage.markRead(
      dates: [ago(3)],
      type: 'sleep',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    final union = await queries.loadRange(
      startDate: ago(3),
      endDate: ago(3),
      metrics: {HistoryMetric.restingHr},
    );
    expect(hc.hrDays, isNotEmpty,
        reason: 'a sibling-only row cannot stand in for the '
            'missing HR field — the live read must run');
    expect(union.restingHr[ago(3)], 99);
    // Positive control: with the field carried, the final day
    // is served from the store and HC is never asked.
    await store.mergeRefresh([
      DailyBiometrics(date: ago(4), restingHrBpm: 61),
    ]);
    await coverage.markRead(
      dates: [ago(4)],
      type: 'restingHr',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    hc.hrDays.clear();
    final served = await queries.loadRange(
      startDate: ago(4),
      endDate: ago(4),
      metrics: {HistoryMetric.restingHr},
    );
    expect(hc.hrDays, isEmpty,
        reason: 'a final day carrying the field is store-served');
    expect(served.restingHr[ago(4)], 61);
  });

  test('S4: a day finalized mid-flight keeps the capture\'s '
      'published value', () async {
    hc.hrGate = Completer<HcReadOutcome<List<({String date, int bpm})>>>();
    final pending = queries.loadRange(
      startDate: ago(3),
      endDate: ago(3),
      metrics: {HistoryMetric.restingHr},
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // The capture publishes ago(3) and marks it read (final:
    // the read lands > 24 h after the day's end) while the
    // union's read is still in flight.
    await store.mergeRefresh([
      DailyBiometrics(date: ago(3), restingHrBpm: 61),
    ]);
    await coverage.markRead(
      dates: [ago(3)],
      type: 'restingHr',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    hc.hrGate!.complete(HcReadOutcome(value: [
      (date: ago(3), bpm: 99),
    ]));
    final union = await pending;
    expect(union.restingHr[ago(3)], 61,
        reason: 'the capture\'s finalized value stands in the '
            'returned union');
    expect(store.peekDay(ago(3))?.restingHrBpm, 61,
        reason: 'and in the store — the in-flight read never '
            'overwrites a day finalized beneath it');
  });
}
