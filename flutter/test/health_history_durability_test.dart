import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/metrics_csv_import.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'a@example.com';
  const a = '2026-10-14';
  const b = '2026-10-15';
  const c = '2026-10-16';
  late HealthHistoryStore store;
  late String disk;
  late CacheFence fence;
  late bool fail;

  void inject() {
    fence = const CacheFence(2, 'other');
    disk = jsonEncode({
      'ownerEmail': owner,
      'lastCaptureMs': 500,
      'days': {
        a: const DailyBiometrics(
          date: a,
          restingHrBpm: 70,
          sleepMinutes: 420,
          dailyScore: 85,
        ).toJson(),
        c: const DailyBiometrics(
          date: c,
          restingHrBpm: 72,
          dailyScore: 66,
        ).toJson(),
      },
      'scoreMeta': {
        c: {'source': 'auto', 'computedAt': 123},
      },
    });
  }

  setUp(() async {
    fail = false;
    fence = const CacheFence(1, 'base');
    disk = jsonEncode({
      'ownerEmail': owner,
      'days': {
        a: const DailyBiometrics(date: a, restingHrBpm: 60).toJson(),
        b: const DailyBiometrics(
          date: b,
          restingHrBpm: 61,
          dailyScore: 50,
        ).toJson(),
      },
      'scoreMeta': {
        b: {'source': 'auto', 'computedAt': 1},
      },
    });
    store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (_) async => disk,
      write: (_, value) async => disk = value,
      snapshotFor: (_) async => (value: disk, fence: fence),
      writeFenced: (_, value, expected) async {
        if (fail) throw StateError('disk full');
        if (expected != fence) return null;
        disk = value;
        return fence = CacheFence(fence.generation + 1, 'local');
      },
    );
    await store.warmFromDisk(currentEmail: owner);
  });

  for (final error in [false, true]) {
    final mode = error ? 'write error' : 'stale fence';
    test(
      'multi-day injection reconciles all rows, provenance and capture time after $mode',
      () async {
        inject();
        fail = error;
        expect(
          await store.persistScore(
            a,
            dailyScore: 90,
            scoreSource: 'auto',
            scoreComputedAt: 99,
          ),
          isFalse,
        );
        expect(store.peekDay(a)?.dailyScore, 85);
        expect(store.scoreMetaFor(a), isNull);
        expect(store.peekDay(b), isNull);
        expect(store.scoreMetaFor(b), isNull);
        expect(store.peekDay(c)?.dailyScore, 66);
        expect(store.scoreMetaFor(c)?.computedAt, 123);
        expect(store.lastCaptureMs, 500);
        fail = false;
        final before = jsonDecode(disk);
        await store.persist();
        expect(jsonDecode(disk)['days'], before['days']);
      },
    );
    test('CSV import reports $mode and can retry the refused fill', () async {
      if (error) {
        fail = true;
      } else {
        inject();
      }
      Future<MetricsImportOutcome> run() => importMetricsCsv(
        store: store,
        csvText: 'Date,Average HR (BPM),Sleep Duration,Deep Sleep,Spikes (count)\n2026-10-16,63,6h 25m,No data,24',
      );
      expect(await run(), isA<MetricsImportError>());
      expect(store.peekDay(c)?.sleepMinutes, isNull);
      fail = false;
      expect(await run(), isA<MetricsImportOk>());
      expect(jsonDecode(disk)['days'][c]['sleepMinutes'], 385);
    });
  }

  test(
    'owner change during warm barrier refuses scores and gap fills',
    () async {
      final before = disk;
      final score = store.persistScore(a, dailyScore: 90);
      final replacement = store.replaceScore(b, dailyScore: 99);
      final fill = store.mergeFillGaps(const [
        DailyBiometrics(date: c, restingHrBpm: 62),
      ]);
      store.bindToAccount('different@example.com');
      expect(await score, isFalse);
      expect(await replacement, isFalse);
      expect((await fill).saved, isFalse);
      expect(disk, before);
      expect(store.peekDay(c), isNull);
    },
  );

  test(
    'existing-day capture equal to cache survives a competing change',
    () async {
      inject();
      expect(
        await store.mergeCaptureLeg(const [
          DailyBiometrics(date: a, restingHrBpm: 60),
        ], stamp: store.ownerStamp),
        isFalse,
      );
      expect(store.peekDay(a)?.restingHrBpm, 60);
      expect(store.peekDay(a)?.dailyScore, 85);
    },
  );

  test(
    'multi-day refresh replays unchanged and changed readings together',
    () async {
      inject();
      await store.mergeRefresh(const [
        DailyBiometrics(date: a, restingHrBpm: 60),
        DailyBiometrics(date: c, sleepMinutes: 390),
      ]);
      expect(store.peekDay(a)?.restingHrBpm, 60);
      expect(store.peekDay(a)?.dailyScore, 85);
      expect(store.peekDay(c)?.sleepMinutes, 390);
      expect(store.peekDay(c)?.dailyScore, 66);
      expect(store.peekDay(b), isNull);
    },
  );

  test('queued snapshots cannot reuse the fence from recovery', () async {
    inject();
    final score = store.persistScore(a, dailyScore: 99);
    final replacement = store.replaceScore(b, dailyScore: 77);
    expect(await score, isFalse);
    expect(await replacement, isFalse);
    expect(jsonDecode(disk)['days'][b], isNull);
    expect(store.peekDay(a)?.dailyScore, 85);
  });

  test('failed replacement restores durable score and provenance', () async {
    fail = true;
    expect(
      await store.replaceScore(
        b,
        dailyScore: 99,
        scoreSource: 'manual_refresh',
        scoreComputedAt: 9,
      ),
      isFalse,
    );
    expect(store.peekDay(b)?.dailyScore, 50);
    expect(store.scoreMetaFor(b)?.computedAt, 1);
  });

  test('existing-day refresh merges fresh fields over conflict without reviving stale days', () async {
    inject();
    expect(
      await store.mergeCaptureLeg(const [
        DailyBiometrics(date: a, restingHrBpm: 64),
        DailyBiometrics(date: '2026-10-17', restingHrBpm: 65),
      ], stamp: store.ownerStamp),
      isFalse,
    );
    expect(store.peekDay(a)?.restingHrBpm, 64);
    expect(store.peekDay(a)?.sleepMinutes, 420);
    expect(store.peekDay(a)?.dailyScore, 85);
    expect(store.peekDay(b), isNull);
    await store.persist();
    final days = jsonDecode(disk)['days'];
    expect(days[a]['restingHrBpm'], 64);
    expect(days['2026-10-17']['restingHrBpm'], 65);
  });

  test('sync reports refused server fill after successful POST', () async {
    var fetched = false;
    final sync = DailyBiometricsSync.withDeps(
      store: store,
      poster: (_) async => true,
      ownerProvider: () async => owner,
      fetcher: () async {
        fetched = true;
        inject();
        return const [DailyBiometrics(date: c, sleepMinutes: 400)];
      },
    );
    expect(await sync.syncAfterCapture(), isFalse);
    expect(fetched, isTrue);
    expect(store.peekDay(c)?.sleepMinutes, isNull);
  });
}
