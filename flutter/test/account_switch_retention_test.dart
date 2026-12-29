import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';

/// Account switching must not cost anyone their local data. The probe
/// in docs/orchestrator-reports/app-optimization-baseline.md switched
/// A → B → A and found 0 of 30 and 0 of 1,095 of A's rows left, because
/// every account shared one key and a switch deleted it.
class _Disk {
  final Map<String, String> values = {};
  final List<String> reads = [];
  String? failReadsOf;
  String? failWritesOf;

  Future<String?> read(String key) async {
    reads.add(key);
    if (key == failReadsOf) throw StateError('read failed');
    return values[key];
  }

  Future<void> write(String key, String value) async {
    if (key == failWritesOf) throw StateError('write failed');
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

const _a = 'a@example.test';
const _b = 'b@example.test';
const _shared = HealthHistoryStore.storageKey;
final _aKey = HealthHistoryStore.storageKeyFor(_a);
final _bKey = HealthHistoryStore.storageKeyFor(_b);

/// A store as a new process would build it over [disk].
HealthHistoryStore _history(_Disk disk) {
  final store = HealthHistoryStore.testInstance()
    ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete)
    ..debugReset();
  return store;
}

String _date(int index) => DateTime.utc(2023, 11, 1)
    .add(Duration(days: index))
    .toIso8601String()
    .substring(0, 10);

/// [offset] keeps two accounts' values apart on the same dates.
List<DailyBiometrics> _rows(int count, {int offset = 0}) => [
      for (var i = 0; i < count; i++)
        DailyBiometrics(
          date: _date(i),
          restingHrBpm: 50 + offset + i % 12,
          sleepMinutes: 380 + offset + i % 90,
          deepSleepMinutes: 60 + offset + i % 40,
          caloriesKcal: 1700 + offset + i % 500,
          hrvRmssdMs: 35.5 + offset + i % 25,
          spikeCount: 3 + offset + i % 9,
          maxHrBpm: 120 + offset + i % 40,
          maxHrAtMs: 1700000000000 + i * 86400000,
          minutesOver100: 30 + offset + i % 60,
          minutesOver120: 5 + offset + i % 20,
          spikeEvents: [
            HrSpikeEvent(
              startMs: 1700000000000 + i * 86400000,
              peakBpm: 120 + offset + i % 40,
              durationMinutes: 4 + i % 20,
            ),
          ],
        ),
    ];

Map<String, Object?> _json(Iterable<DailyBiometrics> rows) =>
    {for (final row in rows) row.date: row.toJson()};

Future<Map<String, Object?>> _held(HealthHistoryStore store) async =>
    _json((await store.readAll()).values);

/// The blob earlier builds kept under the shared key.
String _legacyBlob(String? owner, List<DailyBiometrics> rows) => jsonEncode({
      'ownerEmail': owner,
      'lastCaptureMs': 1760000000000,
      'days': _json(rows),
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('health history: A → B → A', () {
    for (final count in [30, 1095]) {
      test('$count rows survive the switch', () async {
        final disk = _Disk();
        final rows = _rows(count);
        final store = _history(disk);
        await store.clearIfOwnerMismatch(_a);
        await store.mergeRefresh(rows);
        final aBlob = disk.values[_aKey];
        expect(aBlob, isNotNull);

        expect(await store.clearIfOwnerMismatch(_b), isTrue);
        expect(await store.dayCount(), 0);
        expect(await store.coverage(), (earliest: null, latest: null));
        expect(disk.values[_aKey], aBlob);

        expect(await store.clearIfOwnerMismatch(_a), isTrue);
        expect(await store.dayCount(), count);
        expect(await _held(store), _json(rows));
      });

      test('$count rows survive a switch across app restarts', () async {
        final disk = _Disk();
        final rows = _rows(count);
        final first = _history(disk);
        await first.warmFromDisk(currentEmail: _a);
        await first.mergeRefresh(rows);

        final second = _history(disk);
        await second.warmFromDisk(currentEmail: _b);
        expect(await second.dayCount(), 0);

        final third = _history(disk);
        await third.warmFromDisk(currentEmail: _a);
        expect(await _held(third), _json(rows));
      });
    }

    test('through the encrypted file cache, with fenced writes', () async {
      final dir = await Directory.systemTemp.createTemp('account_switch');
      addTearDown(() => dir.delete(recursive: true));
      final secure = _Disk();
      HealthHistoryStore start() {
        final cache = EncryptedFileCache.forTesting(
          legacyRead: secure.read,
          legacyWrite: secure.write,
          legacyDelete: secure.delete,
          directoryProvider: () async => dir,
        );
        return HealthHistoryStore.testInstance()
          ..debugSetStore(
            read: cache.read,
            write: cache.write,
            delete: cache.delete,
            fenceFor: cache.fenceFor,
            writeFenced: cache.writeFenced,
            snapshotFor: cache.readSnapshot,
          )
          ..debugReset();
      }

      final aRows = _rows(30);
      final bRows = _rows(5, offset: 7);
      final store = start();
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(aRows);
      await store.clearIfOwnerMismatch(_b);
      expect(await store.dayCount(), 0);
      await store.mergeRefresh(bRows);
      await store.clearIfOwnerMismatch(_a);
      expect(await _held(store), _json(aRows));

      // A can still save after returning.
      final later = DailyBiometrics(date: _date(30), restingHrBpm: 61);
      await store.mergeRefresh([later]);
      final restarted = start();
      await restarted.warmFromDisk(currentEmail: _a);
      expect(await _held(restarted), _json([...aRows, later]));
      await restarted.clearIfOwnerMismatch(_b);
      expect(await _held(restarted), _json(bRows));
    });
  });

  group('health history: data under the shared key', () {
    test('with no recorded owner, the first known account adopts it',
        () async {
      final disk = _Disk();
      final rows = _rows(30);
      disk.values[_shared] = _legacyBlob(null, rows);

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      expect(await _held(store), _json(rows));
      expect(store.ownerEmail, _a);
      expect(disk.values.containsKey(_shared), isFalse);
      expect((jsonDecode(disk.values[_aKey]!) as Map)['ownerEmail'], _a);

      await store.clearIfOwnerMismatch(_b);
      expect(await store.dayCount(), 0);
      await store.clearIfOwnerMismatch(_a);
      expect(await _held(store), _json(rows));
    });

    test('with a recorded owner, it goes to that owner even when another '
        'account loads first', () async {
      final disk = _Disk();
      final rows = _rows(30);
      disk.values[_shared] = _legacyBlob(_a, rows);

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _b);
      expect(await store.dayCount(), 0);
      expect(disk.values.containsKey(_shared), isFalse);
      expect(disk.values.containsKey(_bKey), isFalse);

      await store.clearIfOwnerMismatch(_a);
      expect(await _held(store), _json(rows));
    });

    test('with no account known, it is left as it is and adopted at the '
        'first load that knows one', () async {
      final disk = _Disk();
      final rows = _rows(30);
      final blob = _legacyBlob(null, rows);
      disk.values[_shared] = blob;

      final signedOut = _history(disk);
      await signedOut.warmFromDisk();
      await signedOut.mergeRefresh(
          [DailyBiometrics(date: _date(40), restingHrBpm: 61)]);
      expect(disk.values, {_shared: blob});

      final signedIn = _history(disk);
      await signedIn.warmFromDisk(currentEmail: _a);
      expect(await _held(signedIn), _json(rows));
    });

    test('a move that cannot be written keeps the original, and the next '
        'load finishes it', () async {
      final disk = _Disk();
      final rows = _rows(30);
      final blob = _legacyBlob(_a, rows);
      disk.values[_shared] = blob;
      disk.failWritesOf = _aKey;

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      expect(await _held(store), _json(rows));
      expect(disk.values[_shared], blob);

      disk.failWritesOf = null;
      final next = _history(disk);
      await next.warmFromDisk(currentEmail: _a);
      expect(await _held(next), _json(rows));
      expect(disk.values.containsKey(_shared), isFalse);
      expect(disk.values.containsKey(_aKey), isTrue);
    });

    test('a failed read is not an empty history', () async {
      final disk = _Disk();
      final rows = _rows(30);
      final blob = _legacyBlob(_a, rows);
      disk.values[_shared] = blob;
      disk.failReadsOf = _shared;

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      await store.persist();
      expect(disk.values, {_shared: blob});

      disk.failReadsOf = null;
      expect(await _held(store), _json(rows));
    });

    test('rows this build saved with no account known are not adopted',
        () async {
      final disk = _Disk();
      final signedOut = _history(disk);
      await signedOut.mergeRefresh(_rows(3));
      expect(disk.values.containsKey(_shared), isTrue);

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      expect(await store.dayCount(), 0);
    });
  });

  group('health history: isolation while B is active', () {
    test('A\'s blob is never read, shown, merged or changed', () async {
      final disk = _Disk();
      final aRows = _rows(30);
      final bRows = _rows(10, offset: 7);
      final store = _history(disk);
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(aRows);
      final aBlob = disk.values[_aKey];

      disk.reads.clear();
      await store.clearIfOwnerMismatch(_b);
      expect(await store.readAllForOwner(_a), isNull);
      expect(await store.readRange(_date(0), _date(29)), isEmpty);
      expect(store.peekDay(_date(0)), isNull);

      // Same dates as A's, so a merge would show.
      await store.mergeRefresh(bRows);
      expect(await _held(store), _json(bRows));

      // A background run that knows no account finds B, not A.
      final background = _history(disk);
      await background.warmFromDisk();
      expect(background.ownerEmail, _b);
      expect(await _held(background), _json(bRows));

      expect(disk.reads, isNot(contains(_aKey)));
      expect(disk.values[_aKey], aBlob);

      await store.clearIfOwnerMismatch(_a);
      expect(await _held(store), _json(aRows));
    });

    test('a load with no account known does not fall back to A when B has '
        'no data', () async {
      final disk = _Disk();
      final store = _history(disk);
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(_rows(30));
      await store.clearIfOwnerMismatch(_b);

      final background = _history(disk);
      await background.warmFromDisk();
      expect(await background.dayCount(), 0);
    });

    test('B signing out deletes B\'s blob only', () async {
      final disk = _Disk();
      final aRows = _rows(30);
      final store = _history(disk);
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(aRows);
      final aBlob = disk.values[_aKey];
      await store.clearIfOwnerMismatch(_b);
      await store.mergeRefresh(_rows(10, offset: 7));
      expect(disk.values.containsKey(_bKey), isTrue);

      await store.clear();
      expect(disk.values.containsKey(_bKey), isFalse);
      expect(disk.values[_aKey], aBlob);

      final signedOut = _history(disk);
      await signedOut.warmFromDisk();
      expect(await signedOut.dayCount(), 0);

      final back = _history(disk);
      await back.warmFromDisk(currentEmail: _a);
      expect(await _held(back), _json(aRows));
    });
  });

  group('sibling caches', () {
    late _Disk disk;
    final home = HomeDataCache.instance;
    final heart = HeartDataCache.instance;
    final quickLog = QuickLogCache.instance;

    setUp(() {
      disk = _Disk();
      home
        ..debugSetStore(
            read: disk.read, write: disk.write, delete: disk.delete)
        ..debugReset();
      heart
        ..debugSetStore(
            read: disk.read, write: disk.write, delete: disk.delete)
        ..debugReset();
      quickLog
        ..debugSetStore(
            read: disk.read, write: disk.write, delete: disk.delete)
        ..debugReset();
    });

    tearDown(() async {
      await home.clear();
      await heart.clear();
      await quickLog.clear();
    });

    final siblings = <({
      String name,
      String sharedKey,
      String Function(String owner) keyFor,
      Future<void> Function(String owner) save,
      Future<bool> Function(String owner) claim,
      bool Function() showsData,
      void Function() restart,
    })>[
      (
        name: 'Home',
        sharedKey: HomeDataCache.storageKey,
        keyFor: HomeDataCache.storageKeyFor,
        save: (owner) async {
          home.applyStreak(5, 9, ownerEmail: owner);
          await home.persist(publishWidget: false);
        },
        claim: home.clearIfOwnerMismatch,
        showsData: () => home.snapshot.currentStreak == 5,
        restart: home.debugReset,
      ),
      (
        name: 'Heart',
        sharedKey: HeartDataCache.storageKey,
        keyFor: HeartDataCache.storageKeyFor,
        save: (owner) async {
          heart.apply('2026-12-08', const [HrSample(timeMs: 1000, bpm: 64)],
              ownerEmail: owner);
          await heart.persist();
        },
        claim: heart.clearIfOwnerMismatch,
        showsData: () => heart.hasDate('2026-12-08'),
        restart: heart.debugReset,
      ),
      (
        name: 'Quick Log',
        sharedKey: QuickLogCache.storageKey,
        keyFor: QuickLogCache.storageKeyFor,
        save: (owner) async {
          quickLog.applyLoad(
            categories: const [
              QuickLogCategory(
                id: 'c1',
                name: 'Coffee',
                icon: 'coffee',
                colorHex: '#112233',
                isDefault: false,
                sortOrder: 0,
              ),
            ],
            recentSuggestions: const [],
            todayCount: 1,
            isUnlimited: false,
            isAdmin: false,
            ownerEmail: owner,
          );
          await quickLog.persist();
        },
        claim: quickLog.clearIfOwnerMismatch,
        showsData: () => quickLog.snapshot.categories.isNotEmpty,
        restart: quickLog.debugReset,
      ),
    ];

    for (final cache in siblings) {
      test('${cache.name}: A → B → A keeps A\'s blob and hides it from B',
          () async {
        await cache.save(_a);
        final aBlob = disk.values[cache.keyFor(_a)];
        expect(aBlob, isNotNull);

        disk.reads.clear();
        expect(await cache.claim(_b), isTrue);
        expect(cache.showsData(), isFalse);
        expect(disk.reads, isNot(contains(cache.keyFor(_a))));
        expect(disk.values[cache.keyFor(_a)], aBlob);

        await cache.claim(_a);
        expect(cache.showsData(), isTrue);
      });

      test('${cache.name}: a blob under the shared key goes to its owner',
          () async {
        await cache.save(_a);
        final blob = disk.values[cache.keyFor(_a)]!;
        disk.values
          ..clear()
          ..[cache.sharedKey] = blob;
        cache.restart();

        await cache.claim(_b);
        expect(cache.showsData(), isFalse);
        expect(disk.values.containsKey(cache.sharedKey), isFalse);

        await cache.claim(_a);
        expect(cache.showsData(), isTrue);
      });
    }
  });
}
