import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

void main() {
  const owner = 'fixture@example.test';
  final today = DateTime.now().toIso8601String().substring(0, 10);
  late HealthHistoryStore store;
  setUp(() async {
    final values = <String,String>{};
    store = HealthHistoryStore.testInstance();
    store.debugSetStore(read: (k) async => values[k],
      write: (k,v) async => values[k] = v, delete: (k) async => values.remove(k));
    await store.warmFromDisk(currentEmail: owner);
  });

  test('count-only fast post sends exact zero then notifies after receipt', () async {
    final order = <String>[];
    final sync = DailyBiometricsSync.withDeps(store: store,
      ownerProvider: () async => owner, fetcher: () async => [],
      rowPoster: (rows) async {
        expect(rows, [{'date': today, 'spikeCount': 0}]);
        order.add('post'); return true;
      },
      watchHint: (date, at) async { expect(date,today); order.add('hint'); });
    expect(await sync.sendFreshTodaySpikes(today, spikeCount: 0, highMs: null,
      stamp: store.ownerStamp, readAtMs: 1), isTrue);
    expect(order, ['post','hint']);
    expect(store.peekDay(today)?.spikeCount, 0);
    expect(await sync.sendFreshTodaySpikes(today, spikeCount: 0, highMs: null,
      stamp: store.ownerStamp, readAtMs: 2), isTrue);
    expect(order, ['post','hint']);
  });

  test('failed POST sends no watch hint and retry succeeds', () async {
    var attempts = 0; var hints = 0;
    final sync = DailyBiometricsSync.withDeps(store: store,
      ownerProvider: () async => owner, fetcher: () async => [],
      rowPoster: (_) async => ++attempts == 2,
      watchHint: (_,__) async { hints++; });
    Future<bool> send(int at) => sync.sendFreshTodaySpikes(today,
      spikeCount: 3, highMs: [1,2], stamp: store.ownerStamp, readAtMs: at);
    expect(await send(1), isFalse); expect(hints, 0);
    expect(await send(2), isTrue); expect(hints, 1);
    expect(sync.spikeInputs.highMsFor(today), [1,2]);
  });

  test('old date and foreign session never send', () async {
    var posts = 0;
    final sync = DailyBiometricsSync.withDeps(store: store,
      ownerProvider: () async => 'other@example.test', fetcher: () async => [],
      rowPoster: (_) async { posts++; return true; });
    for (final date in ['2000-01-01', today]) {
      expect(await sync.sendFreshTodaySpikes(date, spikeCount: 3, highMs: [1],
        stamp: store.ownerStamp, readAtMs: 1), isFalse);
    }
    expect(posts, 0);
  });

  test('fast count does not wait for a held historical batch', () async {
    await store.mergeRefresh([DailyBiometrics(date: today, spikeCount: 1),
      const DailyBiometrics(date: '2000-01-01', spikeCount: 1)]);
    final oldStarted = Completer<void>();
    final releaseOld = Completer<bool>();
    final hint = Completer<void>();
    final calls = <Map<String,dynamic>>[];
    final sync = DailyBiometricsSync.withDeps(store: store,
      ownerProvider: () async => owner, fetcher: () async => [],
      rowPoster: (rows) async {
        calls.addAll(rows);
        if (rows.single['date'] == '2000-01-01') {
          oldStarted.complete(); return releaseOld.future;
        }
        return true;
      }, watchHint: (_,__) async { hint.complete(); });
    final bulk = sync.syncAfterCapture();
    await oldStarted.future.timeout(const Duration(seconds: 2));
    final fresh = sync.sendFreshTodaySpikes(today, spikeCount: 3, highMs: [1,2,3],
      stamp: store.ownerStamp, readAtMs: 10);
    expect(await fresh.timeout(const Duration(seconds: 2)), isTrue);
    expect(hint.isCompleted, isTrue);
    expect(calls.last, {'date':today,'spikeCount':3});
    releaseOld.complete(true);
    expect(await bulk, isTrue);
    expect(calls.where((r)=>r['date']==today).last['spikeCount'], 3);
  });
}
