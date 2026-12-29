import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSpikeEvent;
import 'package:tabs_lab/src/data/health_history_store.dart';

/// Store-level proof for the Dec 25, 2026 OOM hotfix: the health
/// history store persists a dense synthetic 400-day history through
/// the real EncryptedFileCache, across refreshes and a cold restart,
/// with owner fencing and logout wipe intact — and no large value
/// ever crosses the legacy secure-storage seam (the mechanism that
/// OOMed in 100321/100325). All data here is synthetic.
class _Legacy {
  final Map<String, String> values = {};
  int maxWriteLength = 0;

  Future<String?> read(String key) async => values[key];

  Future<void> write(String key, String value) async {
    if (value.length > maxWriteLength) maxWriteLength = value.length;
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {
  late Directory dir;
  late _Legacy legacy;

  EncryptedFileCache buildCache() => EncryptedFileCache.forTesting(
        legacyRead: legacy.read,
        legacyWrite: legacy.write,
        legacyDelete: legacy.delete,
        directoryProvider: () async => dir,
      );

  HealthHistoryStore buildStore(EncryptedFileCache cache) {
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: cache.read,
      write: cache.write,
      delete: cache.delete,
    );
    store.debugReset();
    return store;
  }

  /// 400 dense days: every scalar field plus a full top-5 spike
  /// event list per day, generated deterministically.
  List<DailyBiometrics> denseDays(int count) {
    final base = DateTime(2025, 11, 20);
    return [
      for (var i = 0; i < count; i++)
        DailyBiometrics(
          date: _ds(base.add(Duration(days: i))),
          restingHrBpm: 55 + (i % 12),
          sleepMinutes: 380 + (i % 90),
          deepSleepMinutes: 60 + (i % 40),
          caloriesKcal: 1700 + (i % 500),
          hrvRmssdMs: (35 + (i % 25)).toDouble(),
          spikeCount: 20 + (i % 60),
          maxHrBpm: 130 + (i % 40),
          maxHrAtMs: 1760000000000 + i * 86400000,
          minutesOver100: 30 + (i % 120),
          minutesOver120: 5 + (i % 40),
          spikeEvents: [
            for (var e = 0; e < 5; e++)
              HrSpikeEvent(
                startMs: 1760000000000 + i * 86400000 + e * 3600000,
                peakBpm: 125 + ((i + e) % 45),
                durationMinutes: 3 + ((i + e) % 20),
              ),
          ],
        ),
    ];
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('efc_history_test');
    legacy = _Legacy();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('dense 400-day history: refresh, re-refresh, cold restart, '
      'no large legacy write', () async {
    final cache = buildCache();
    final store = buildStore(cache);
    store.bindToAccount('owner@example.com');

    final days = denseDays(400);
    // Multiple refreshes, like real capture passes landing in waves.
    await store.mergeRefresh(days.sublist(0, 150));
    await store.mergeRefresh(days.sublist(150, 300));
    await store.mergeRefresh(days.sublist(300));
    // A later refresh overwrites one day's resting HR.
    final first = days.first;
    await store.mergeRefresh([
      DailyBiometrics(date: first.date, restingHrBpm: 71),
    ]);

    var all = await store.readAll();
    expect(all.length, 400);
    expect(all[first.date]!.restingHrBpm, 71);
    expect(all[first.date]!.sleepMinutes, first.sleepMinutes);
    final last = days.last;
    expect(all[last.date]!.spikeCount, last.spikeCount);
    expect(all[last.date]!.spikeEvents, hasLength(5));
    expect(all[last.date]!.spikeEvents!.first.peakBpm,
        last.spikeEvents!.first.peakBpm);

    // The regression assertion: the whole history crossed the file
    // cache, and the legacy secure-storage seam only ever saw the
    // 44-char data key.
    expect(legacy.maxWriteLength, lessThan(1024));
    expect(
        legacy.values.keys
            .where((k) => k != EncryptedFileCache.keyStorageKey),
        isEmpty);

    // Cold restart: brand-new store + cache instances, same disk.
    final coldStore = buildStore(buildCache());
    final coldAll = await coldStore.readAllForOwner('owner@example.com');
    expect(coldAll, isNotNull);
    all = coldAll!;
    expect(all.length, 400);
    expect(all[first.date]!.restingHrBpm, 71);
    expect(all[last.date]!.spikeEvents, hasLength(5));
  });

  test('pre-hotfix legacy blob migrates through the store untouched',
      () async {
    // Seed the LEGACY seam the way the shipped build left it: the
    // whole history blob under the store's key, produced by a store
    // wired straight to the legacy map.
    final legacyStore = HealthHistoryStore.testInstance();
    legacyStore.debugSetStore(
      read: legacy.read,
      write: legacy.write,
      delete: legacy.delete,
    );
    legacyStore.debugReset();
    legacyStore.bindToAccount('owner@example.com');
    final days = denseDays(120);
    await legacyStore.mergeRefresh(days);
    // That build knew only the shared key.
    final legacyPayload = legacy
        .values[HealthHistoryStore.storageKeyFor('owner@example.com')]!;
    legacy.values
      ..clear()
      ..[HealthHistoryStore.storageKey] = legacyPayload;

    // New build: store wired to the encrypted file cache, whose
    // legacy seam is the same map. First load must adopt the blob
    // verbatim, migrate it, and drop the legacy copy.
    final store = buildStore(buildCache());
    final all = await store.readAll();
    expect(all.length, 120);
    expect(all[days.last.date]!.spikeCount, days.last.spikeCount);
    expect(legacy.values.containsKey(HealthHistoryStore.storageKey),
        isFalse);

    // The migrated record now serves a cold store on its own.
    final coldStore = buildStore(buildCache());
    final coldAll = await coldStore.readAll();
    expect(coldAll.length, 120);
    expect(coldAll[days.first.date]!.restingHrBpm,
        days.first.restingHrBpm);
    // Sanity: the legacy payload really was the history blob.
    expect(legacyPayload.contains(days.first.date), isTrue);
  });

  test('owner fencing and logout wipe survive the new backend',
      () async {
    final cache = buildCache();
    final store = buildStore(cache);
    store.bindToAccount('owner@example.com');
    await store.mergeRefresh(denseDays(30));

    final ownerKey = HealthHistoryStore.storageKeyFor('owner@example.com');
    final ownerBlob = await cache.read(ownerKey);
    expect(ownerBlob, isNotNull);

    // A different account asking for the history gets none of the
    // previous owner's days, and the previous owner's record stays.
    final dropped = await store.clearIfOwnerMismatch('other@example.com');
    expect(dropped, isTrue);
    final after = await store.readAll();
    expect(after, isEmpty);
    expect(await cache.read(ownerKey), ownerBlob);

    // Logout path: clear() removes the record from the backend.
    store.bindToAccount('owner@example.com');
    await store.mergeRefresh(denseDays(10));
    expect(await store.dayCount(), 30);
    expect(await cache.read(ownerKey), isNotNull);
    await store.clear();
    expect(await cache.read(ownerKey), isNull);
  });
}
