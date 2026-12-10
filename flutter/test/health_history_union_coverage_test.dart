// PACKAGE UNION (Dec 9, 2026) — coverage-bounded Health Connect
// leg for the shared history union (HealthHistoryQueries).
//
// The standing rule: a day is FINAL once a clean read has landed
// >= 24 h after its end (hc_coverage.dart, kHcPastDayFinalAfter);
// finalized past days never change and are served from the local
// store, never re-read. The union's HC leg asks Health Connect only
// for DUE days (not final per coverage marks, or missing from the
// store entirely), bounds each request to the due span, and filters
// returned rows to due days so a stale-window row can never
// overwrite a final day's store row.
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

/// A fake whose trailing-N readers return a row for EVERY day of
/// the requested window (like the real bridge), each carrying a
/// distinctive "HC" value, and record the requested day counts.
class _WindowHc extends HealthConnectService {
  final DateTime now;
  _WindowHc(this.now);

  final List<int> sleepDays = [];
  final List<int> hrDays = [];
  int hcSleepMins = 999;
  int hcHrBpm = 99;
  HcReadOutcome<List<({String date, int mins, int deep})>>? sleepOverride;
  HcReadOutcome<List<({String date, int bpm})>>? hrOverride;

  List<String> _window(int days) => [
        for (var i = days - 1; i >= 0; i--)
          hcDateStr(DateTime(now.year, now.month, now.day - i)),
      ];

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) async {
    sleepDays.add(days);
    final o = sleepOverride;
    if (o != null) return o;
    return HcReadOutcome(value: [
      for (final d in _window(days)) (date: d, mins: hcSleepMins, deep: 60),
    ]);
  }

  @override
  Future<HcReadOutcome<List<({String date, int bpm})>>>
      readRestingHrHistoryWithOutcome(int days) async {
    hrDays.add(days);
    final o = hrOverride;
    if (o != null) return o;
    return HcReadOutcome(value: [
      for (final d in _window(days)) (date: d, bpm: hcHrBpm),
    ]);
  }
}

const _owner = 'owner@example.test';

void main() {
  // A fixed mid-morning local clock: day boundaries are local, so
  // the suite is run under TZ=America/Denver AND TZ=UTC.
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
    store.bindToAccount(_owner);
    coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
        read: covDisk.read, write: covDisk.write, delete: covDisk.delete);
    coverage.debugReset();
    await coverage.warmFromDisk(currentEmail: _owner);
    hc = _WindowHc(now);
    queries = HealthHistoryQueries(
      hc: hc,
      store: store,
      coverage: coverage,
      clock: () => now,
    );
  });

  /// Seeds store sleep rows (420 min) for days ago(from)..ago(to)
  /// except [skip], and marks every day in that span read at `now`
  /// for [type] — which makes every day ago(2) and older FINAL
  /// (now >= day end + 24 h) and leaves ago(1) / today due.
  Future<void> seedFinal({
    required int from,
    String type = 'sleep',
    Set<int> skipStoreRow = const {},
    bool restingHr = false,
  }) async {
    await store.mergeRefresh([
      for (var i = from; i >= 0; i--)
        if (!skipStoreRow.contains(i))
          DailyBiometrics(
            date: ago(i),
            sleepMinutes: 420,
            deepSleepMinutes: 50,
            restingHrBpm: restingHr ? 55 : null,
          ),
    ]);
    await coverage.markRead(
      dates: [for (var i = from; i >= 0; i--) ago(i)],
      type: type,
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
  }

  test('sanity: the seeded marks make ago(2)+ final, ago(1)/today due', () {
    expect(
        hcIsDue(
            date: ago(2),
            markMs: now.millisecondsSinceEpoch,
            now: now),
        isFalse);
    expect(
        hcIsDue(
            date: ago(1),
            markMs: now.millisecondsSinceEpoch,
            now: now),
        isTrue);
  });

  test(
      '(a) 90-day sleep union with all-but-2 days final asks HC only for '
      'the 2 due days and merges HC rows only for them', () async {
    await seedFinal(from: 89);
    final union = await queries.loadDays(90,
        end: now, metrics: {HistoryMetric.sleep});

    // Bounded request: the due span is ago(1)..today = 2 days.
    expect(hc.sleepDays, [2]);
    // HC rows merged ONLY for the 2 due days.
    expect(union.sleepMinutes[ago(0)], 999);
    expect(union.sleepMinutes[ago(1)], 999);
    // Every final night served from the store, untouched.
    for (var i = 2; i <= 89; i++) {
      expect(union.sleepMinutes[ago(i)], 420, reason: 'night ago($i)');
    }
    expect(union.sleepMinutes.length, 90);
    expect(union.failedMetrics, isEmpty);
    expect(union.partialMetrics, isEmpty);
  });

  test(
      '(b) a final-marked day MISSING from the store is still fetched '
      '(never serve a hole)', () async {
    await seedFinal(from: 89, skipStoreRow: {60});
    final union = await queries.loadDays(90,
        end: now, metrics: {HistoryMetric.sleep});

    // Trailing-N shape: the span reaches back to the oldest due
    // day, ago(60) => 61 days.
    expect(hc.sleepDays, [61]);
    expect(union.sleepMinutes[ago(60)], 999); // hole filled from HC
    expect(union.sleepMinutes[ago(0)], 999);
    expect(union.sleepMinutes[ago(1)], 999);
    // ...and the hole's fresh row was persisted to the store.
    expect((await store.readAll())[ago(60)]!.sleepMinutes, 999);
  });

  test(
      '(c) a final day\'s store row is never overwritten by an HC row '
      'for the same day — in the union or in the store', () async {
    await seedFinal(from: 89, skipStoreRow: {60});
    // The widened 61-day window returns HC rows for final days
    // ago(2)..ago(59) too; they must be filtered out.
    final union = await queries.loadDays(90,
        end: now, metrics: {HistoryMetric.sleep});
    for (var i = 2; i <= 89; i++) {
      if (i == 60) continue;
      expect(union.sleepMinutes[ago(i)], 420, reason: 'union ago($i)');
      expect(union.deepSleepMinutes[ago(i)], 50, reason: 'deep ago($i)');
    }
    final stored = await store.readAll();
    for (var i = 2; i <= 89; i++) {
      if (i == 60) continue;
      expect(stored[ago(i)]!.sleepMinutes, 420, reason: 'store ago($i)');
    }
  });

  test(
      '(d) partial HC read still unions store rows and surfaces the '
      'partial outcome; a failed metric still unions store rows and '
      'surfaces failure + detail', () async {
    await seedFinal(from: 89, restingHr: true);
    await coverage.markRead(
      dates: [for (var i = 89; i >= 0; i--) ago(i)],
      type: 'restingHr',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );
    // Sleep: PARTIAL — only today's chunk landed, but the (stale)
    // window also carries a row for final day ago(5).
    hc.sleepOverride = HcReadOutcome(
      value: [
        (date: ago(0), mins: 999, deep: 60),
        (date: ago(5), mins: 111, deep: 11),
      ],
      partialCode: 'PARTIAL_WINDOWS',
    );
    // Resting HR: FAILED read.
    hc.hrOverride = const HcReadOutcome(
      value: [],
      errorCode: 'READ_FAILED',
      errorDetails: 'SecurityException',
    );
    final union = await queries.loadDays(90, end: now, metrics: {
      HistoryMetric.sleep,
      HistoryMetric.restingHr,
    });

    expect(hc.sleepDays, [2]);
    expect(hc.hrDays, [2]);
    expect(union.partialMetrics, {HistoryMetric.sleep});
    expect(union.failed(HistoryMetric.sleep), isFalse);
    expect(union.sleepMinutes[ago(0)], 999); // partial rows are data
    expect(union.sleepMinutes[ago(5)], 420); // final day: store wins
    expect(union.sleepMinutes[ago(1)], 420); // due, not returned: store
    expect(union.sleepMinutes.length, 90);
    expect(union.failedMetrics, {HistoryMetric.restingHr});
    expect(union.failedWithSecurityException(HistoryMetric.restingHr),
        isTrue);
    expect(union.restingHr.length, 90); // store still serves
    expect(union.restingHr[ago(0)], 55);
  });

  test('every day final with store rows: NO HC read at all', () async {
    await seedFinal(from: 89);
    final union = await queries.loadRange(
      startDate: ago(89),
      endDate: ago(2),
      metrics: {HistoryMetric.sleep},
    );
    expect(hc.sleepDays, isEmpty);
    expect(union.sleepMinutes.length, 88);
    expect(union.failedMetrics, isEmpty);
    expect(union.partialMetrics, isEmpty);
  });

  test('coverage owned by a DIFFERENT account is ignored: everything due '
      '(legacy full-window read)', () async {
    await seedFinal(from: 89);
    store.bindToAccount('someone-else@example.test');
    final union = await queries.loadDays(90,
        end: now, metrics: {HistoryMetric.sleep});
    expect(hc.sleepDays, [90]);
    expect(union.sleepMinutes[ago(50)], 999);
  });

  test('unwarmed coverage store: everything due (legacy behavior)',
      () async {
    final cold = HcCoverageStore.testInstance();
    cold.debugReset();
    queries = HealthHistoryQueries(
        hc: hc, store: store, coverage: cold, clock: () => now);
    await store.mergeRefresh(
        [DailyBiometrics(date: ago(10), sleepMinutes: 420)]);
    final union = await queries.loadDays(14,
        end: now, metrics: {HistoryMetric.sleep});
    expect(hc.sleepDays, [14]);
    expect(union.sleepMinutes[ago(10)], 999); // fresh wins, as before
  });

  test('store-only mode (fetchFromHealthConnect:false) is unchanged',
      () async {
    await seedFinal(from: 89, skipStoreRow: {60});
    final union = await queries.loadDays(90,
        end: now,
        metrics: {HistoryMetric.sleep},
        fetchFromHealthConnect: false);
    expect(hc.sleepDays, isEmpty);
    expect(union.sleepMinutes.length, 89);
    expect(union.sleepMinutes.containsKey(ago(60)), isFalse);
  });

  test('every union HC read carries the service readTimeout by default',
      () async {
    final slow = _SlowHc();
    queries = HealthHistoryQueries(
        hc: slow, store: store, coverage: coverage, clock: () => now);
    final f = queries.loadDays(3, end: now, metrics: {HistoryMetric.sleep});
    // The fake never completes; the union must classify the read as
    // a TimeoutException failure at the service read bound.
    final union = await f.timeout(
        HealthConnectService.readTimeout + const Duration(seconds: 5));
    expect(union.failed(HistoryMetric.sleep), isTrue);
    expect(union.failureDetails[HistoryMetric.sleep], 'TimeoutException');
  }, timeout: const Timeout(Duration(seconds: 60)));
}

class _SlowHc extends HealthConnectService {
  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) =>
          Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>()
              .future;
}
