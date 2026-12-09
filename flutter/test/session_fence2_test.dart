// VERA-FENCE REVISION (Dec 9, 2026) — fail-first for the
// round-2 findings:
//  S5 a union whose session dies mid-flight exposes NEITHER
//     the entry slice (the dead session's stored values) NOR
//     the fresh rows to its callers — a failure flag alone
//     cannot revoke data already copied into the result maps.
//  S6 finality at the MUTATION on the legacy fallback path:
//     coverage cold at entry (no due plan), then warmed +
//     a final mark + published field land while the read is
//     in flight — the merge must not overwrite the published
//     field, in the store or in the returned union.
//  S7 finality in the recheck-to-mutation window on the
//     awaited path: the capture publishes (mark already
//     final, field absent at recheck time) after the union's
//     merge-time recheck ran but before its store mutation —
//     the published value survives and is what returns.
//  S8 durable ordering: a persist submitted before a clear
//     cannot resurrect the blob after the clear's delete —
//     writes and deletes share one disk chain; a reopened
//     store stays empty.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

class _MemStorage {
  final Map<String, String> values = {};
  Completer<void>? writeGate;
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    final gate = writeGate;
    if (gate != null) await gate.future;
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _WindowHc extends HealthConnectService {
  final DateTime now;
  _WindowHc(this.now);

  int hrCalls = 0;

  Completer<HcReadOutcome<List<({String date, int bpm})>>>? hrGate;
  Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>?
      sleepGate;

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) {
    final gate = sleepGate;
    if (gate != null) return gate.future;
    return Future.value(HcReadOutcome(value: [
      for (var i = days - 1; i >= 0; i--)
        (
          date: hcDateStr(DateTime(now.year, now.month, now.day - i)),
          mins: 999,
          deep: 60
        ),
    ]));
  }

  @override
  Future<HcReadOutcome<List<({String date, int bpm})>>>
      readRestingHrHistoryWithOutcome(int days) {
    hrCalls++;
    final gate = hrGate;
    if (gate != null) return gate.future;
    return Future.value(HcReadOutcome(value: [
      for (var i = days - 1; i >= 0; i--)
        (date: hcDateStr(DateTime(now.year, now.month, now.day - i)), bpm: 99),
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

  HealthHistoryQueries queriesFor(HcCoverageStore cov) =>
      HealthHistoryQueries(hc: hc, store: store, coverage: cov, clock: () => now);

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
  });

  test('S5: a union whose session dies mid-flight returns '
      'neither the old slice nor the fresh rows', () async {
    await store.mergeRefresh([
      DailyBiometrics(date: ago(3), sleepMinutes: 420),
    ]);
    hc.sleepGate =
        Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>();
    final pending = queriesFor(coverage).loadRange(
      startDate: ago(5),
      endDate: ago(0),
      metrics: {HistoryMetric.sleep},
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    await store.clear();
    store.bindToAccount(_ownerB);
    hc.sleepGate!.complete(HcReadOutcome(value: [
      for (var i = 5; i >= 0; i--) (date: ago(i), mins: 999, deep: 60),
    ]));
    final union = await pending;
    expect(union.failedMetrics, contains(HistoryMetric.sleep));
    expect(union.sleepMinutes[ago(3)], isNull,
        reason: 'the dead session\'s stored 420 must not be '
            'exposed to callers behind a failure flag');
    expect(union.sleepMinutes.values, isNot(contains(999)),
        reason: 'the dead session\'s fresh rows are not '
            'exposed either');
    expect(union.sleepMinutes.values, isNot(contains(420)));
  });

  test('S6: cold-coverage fallback — finality published '
      'during the read is honored at the mutation', () async {
    // The capture's published row is already in the store.
    await store.mergeRefresh([
      DailyBiometrics(date: ago(3), restingHrBpm: 61),
    ]);
    // A COLD coverage store: never warmed, so the union
    // takes the legacy full-window path with no due plan.
    final cold = HcCoverageStore.testInstance();
    cold.debugSetStore(
        read: covDisk.read, write: covDisk.write, delete: covDisk.delete);
    cold.debugReset();
    hc.hrGate =
        Completer<HcReadOutcome<List<({String date, int bpm})>>>();
    final pending = queriesFor(cold).loadRange(
      startDate: ago(3),
      endDate: ago(3),
      metrics: {HistoryMetric.restingHr},
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // Coverage warms and the day finalizes WHILE the read
    // is in flight.
    await cold.warmFromDisk(currentEmail: _ownerA);
    await cold.markRead(
      dates: [ago(3)],
      type: 'restingHr',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    hc.hrGate!.complete(HcReadOutcome(value: [
      (date: ago(3), bpm: 99),
    ]));
    final union = await pending;
    expect(store.peekDay(ago(3))?.restingHrBpm, 61,
        reason: 'the mutation itself refuses a field that '
            'is final + published by merge time');
    expect(union.restingHr[ago(3)], 61,
        reason: 'the returned union serves the published '
            'value, not the stale read');
  });

  test('S7: capture publication between the recheck and '
      'the awaited mutation survives', () async {
    // Final mark in place; the row carries a SIBLING field
    // only, so the day is due for resting HR (per-field).
    await store.mergeRefresh([
      DailyBiometrics(date: ago(3), sleepMinutes: 420),
    ]);
    await coverage.markRead(
      dates: [ago(3)],
      type: 'restingHr',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    hc.hrGate =
        Completer<HcReadOutcome<List<({String date, int bpm})>>>();
    final pending = queriesFor(coverage).loadRange(
      startDate: ago(3),
      endDate: ago(3),
      metrics: {HistoryMetric.restingHr},
    );
    // Pin the union AT the gated read before staging the
    // interleave — the capture microtask below must queue
    // ahead of the gate's continuation deterministically.
    for (var i = 0; i < 50 && hc.hrCalls == 0; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(hc.hrCalls, greaterThan(0),
        reason: 'the union reached the gated HR read');
    // The capture publishes AFTER the union's recheck will
    // have run (it queues ahead of the union's store
    // mutation — see the calibration note in the brief):
    // a microtask queued before the gate completes runs
    // its merge's apply between the union's recheck and
    // the union's own apply.
    scheduleMicrotask(() {
      store.mergeRefresh([
        DailyBiometrics(date: ago(3), restingHrBpm: 61),
      ]);
    });
    hc.hrGate!.complete(HcReadOutcome(value: [
      (date: ago(3), bpm: 99),
    ]));
    final union = await pending;
    // Let the capture's merge settle too.
    await Future<void>.delayed(Duration.zero);
    expect(store.peekDay(ago(3))?.restingHrBpm, 61,
        reason: 'the published field is never overwritten '
            'by the in-flight read');
    expect(union.restingHr[ago(3)], 61);
  });

  test('S8: a persist submitted before a clear cannot '
      'resurrect the blob after the delete', () async {
    histDisk.writeGate = Completer<void>();
    final pendingMerge = store.mergeRefresh([
      DailyBiometrics(date: ago(1), sleepMinutes: 555),
    ]);
    // Let the merge apply and SUBMIT its persist (the write
    // is now held inside the gated storage) before the
    // clear submits its delete — chain order is submission
    // order.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final clearing = store.clear();
    histDisk.writeGate!.complete();
    await clearing;
    await pendingMerge;
    // Drain any chained disk work.
    await store.persist();
    final reopened = HealthHistoryStore.testInstance();
    reopened.debugSetStore(
        read: histDisk.read, write: histDisk.write, delete: histDisk.delete);
    reopened.debugReset();
    await reopened.warmFromDisk();
    expect(reopened.peekDay(ago(1)), isNull,
        reason: 'the held write landed before the delete '
            'in chain order — nothing resurrects on reopen');
    expect(await reopened.dayCount(), 0);
  });
}
