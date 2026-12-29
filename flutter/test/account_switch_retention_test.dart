import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/owner_slot.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/run_store.dart';

/// Account switching must not cost anyone their local data. The
/// baseline probe switched A → B → A and found 0 of 30 and 0 of 1,095
/// of A's rows left, because every account shared one key and a switch
/// deleted it.
class _Disk {
  final Map<String, String> values = {};
  String? failReadsOf;
  String? failWritesOf;

  Future<String?> read(String key) async {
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
const _slot = HealthHistoryStore.storageKey;
final _aParked = OwnerSlot.parkedKey(_slot, _a);
final _bParked = OwnerSlot.parkedKey(_slot, _b);

/// A store as a new process would build it over [disk].
HealthHistoryStore _history(_Disk disk) => HealthHistoryStore.testInstance()
  ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete)
  ..debugReset();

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
        final aBlob = disk.values[_slot];
        expect(aBlob, isNotNull);

        expect(await store.clearIfOwnerMismatch(_b), isTrue);
        expect(await store.dayCount(), 0);
        expect(await store.coverage(), (earliest: null, latest: null));
        expect(disk.values[_aParked], aBlob);

        expect(await store.clearIfOwnerMismatch(_a), isTrue);
        expect(store.warmedDayCount, count);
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

    test('rows that arrive while A\'s history is coming back are kept with it',
        () async {
      final disk = _Disk();
      final rows = _rows(30);
      final store = _history(disk);
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(rows);
      await store.clearIfOwnerMismatch(_b);

      final claim = store.clearIfOwnerMismatch(_a);
      final fresh = DailyBiometrics(date: _date(30), restingHrBpm: 61);
      expect(store.applyRefreshMergeNow([fresh]), isTrue);
      await claim;
      await store.persist();
      expect(await _held(store), _json([...rows, fresh]));

      final restarted = _history(disk);
      await restarted.warmFromDisk(currentEmail: _a);
      expect(await _held(restarted), _json([...rows, fresh]));
    });
  });

  group('health history: data an earlier build left', () {
    test('with no recorded owner, the first known account adopts it and no '
        'other account can', () async {
      final disk = _Disk();
      final rows = _rows(30);
      disk.values[_slot] = _legacyBlob(null, rows);

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      expect(await _held(store), _json(rows));
      expect(store.ownerEmail, _a);
      expect((jsonDecode(disk.values[_slot]!) as Map)['ownerEmail'], _a);

      final other = _history(disk);
      await other.warmFromDisk(currentEmail: _b);
      expect(await other.dayCount(), 0);
      await other.clearIfOwnerMismatch(_a);
      expect(await _held(other), _json(rows));
    });

    test('with a recorded owner, it goes to that owner even when another '
        'account loads first', () async {
      final disk = _Disk();
      final rows = _rows(30);
      final blob = _legacyBlob(_a, rows);
      disk.values[_slot] = blob;

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _b);
      expect(await store.dayCount(), 0);
      expect(disk.values, {_aParked: blob});

      await store.clearIfOwnerMismatch(_a);
      expect(await _held(store), _json(rows));
    });

    test('with no account known, it paints, stays as it is on disk, and is '
        'adopted once an account is known', () async {
      final disk = _Disk();
      final rows = _rows(30);
      final blob = _legacyBlob(null, rows);
      disk.values[_slot] = blob;

      final store = _history(disk);
      await store.warmFromDisk();
      expect(store.warmedDayCount, 30);
      expect(store.warmLoadedUnownedData, isTrue);
      expect(disk.values, {_slot: blob});

      expect(await store.clearIfOwnerMismatch(_a), isFalse);
      expect(await _held(store), _json(rows));
      expect((jsonDecode(disk.values[_slot]!) as Map)['ownerEmail'], _a);
    });

    test('a save made before any account is known leaves it adoptable',
        () async {
      final disk = _Disk();
      final rows = _rows(30);
      disk.values[_slot] = _legacyBlob(null, rows);
      final signedOut = _history(disk);
      await signedOut.warmFromDisk();
      await signedOut.persist();

      final signedIn = _history(disk);
      await signedIn.warmFromDisk(currentEmail: _a);
      expect(await _held(signedIn), _json(rows));
    });

    test('rows this build saved with no account known are not adopted',
        () async {
      final disk = _Disk();
      final signedOut = _history(disk);
      await signedOut.mergeRefresh(_rows(3));
      expect(disk.values.containsKey(_slot), isTrue);

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      expect(await store.dayCount(), 0);
    });
  });

  group('health history: storage failures', () {
    test('a blob that cannot be parked is left alone, and a later save '
        'finishes the switch', () async {
      final disk = _Disk();
      final aRows = _rows(30);
      final bRows = _rows(5, offset: 7);
      final blob = _legacyBlob(_a, aRows);
      disk.values[_slot] = blob;
      disk.failWritesOf = _aParked;

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _b);
      await store.mergeRefresh(bRows);
      expect(await _held(store), _json(bRows));
      expect(disk.values, {_slot: blob});

      disk.failWritesOf = null;
      await store.persist();
      expect(disk.values[_aParked], blob);
      await store.clearIfOwnerMismatch(_a);
      expect(await _held(store), _json(aRows));
      await store.clearIfOwnerMismatch(_b);
      expect(await _held(store), _json(bRows));
    });

    test('a failed read is not an empty history', () async {
      final disk = _Disk();
      final rows = _rows(30);
      final blob = _legacyBlob(_a, rows);
      disk.values[_slot] = blob;
      disk.failReadsOf = _slot;

      final store = _history(disk);
      await store.warmFromDisk(currentEmail: _a);
      await store.persist();
      expect(disk.values, {_slot: blob});

      disk.failReadsOf = null;
      expect(await _held(store), _json(rows));
    });
  });

  group('health history: isolation while B is active', () {
    test('A\'s history is never shown, merged or changed', () async {
      final disk = _Disk();
      final aRows = _rows(30);
      final bRows = _rows(10, offset: 7);
      final store = _history(disk);
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(aRows);
      final aBlob = disk.values[_slot];

      await store.clearIfOwnerMismatch(_b);
      expect(await store.readAllForOwner(_a), isNull);
      expect(await store.readRange(_date(0), _date(29)), isEmpty);
      expect(store.peekDay(_date(0)), isNull);

      // Same dates as A's, so a merge would show.
      await store.mergeRefresh(bRows);
      expect(await _held(store), _json(bRows));

      // A run that knows no account finds B, not A.
      final background = _history(disk);
      await background.warmFromDisk();
      expect(background.ownerEmail, _b);
      expect(await _held(background), _json(bRows));
      expect(disk.values[_aParked], aBlob);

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

    test('B signing out deletes B\'s history only, and A finds theirs after '
        'a signed-out restart', () async {
      final disk = _Disk();
      final aRows = _rows(30);
      final store = _history(disk);
      await store.clearIfOwnerMismatch(_a);
      await store.mergeRefresh(aRows);
      final aBlob = disk.values[_slot];
      await store.clearIfOwnerMismatch(_b);
      await store.mergeRefresh(_rows(10, offset: 7));

      await store.clear();
      expect(disk.values.containsKey(_slot), isFalse);
      expect(disk.values.containsKey(_bParked), isFalse);
      expect(disk.values[_aParked], aBlob);

      final restarted = _history(disk);
      await restarted.warmFromDisk();
      expect(await restarted.dayCount(), 0);
      await restarted.clearIfOwnerMismatch(_a);
      expect(await _held(restarted), _json(aRows));
    });
  });

  group('sibling stores', () {
    late _Disk disk;
    late RunStore runs;
    final home = HomeDataCache.instance;
    final heart = HeartDataCache.instance;
    final quickLog = QuickLogCache.instance;

    const run = RunRecord(
      id: 'run-1',
      sourceFormat: 'gpx',
      sourceFileName: 'run.gpx',
      fileSha256: 'sha',
      fingerprint: 'print',
      title: null,
      sportLabel: null,
      startMs: 1000,
      endMs: 61000,
      elapsedSec: 60,
      movingSec: null,
      distanceMeters: 200,
      paceSecPerMile: null,
      avgHrBpm: null,
      maxHrBpm: null,
      calories: null,
      elevationGainM: null,
      hrSeries: [],
      entryId: null,
      entryLinkState: null,
      importedAtMs: 62000,
    );

    setUp(() {
      disk = _Disk();
      runs = RunStore.testInstance()
        ..debugSetStore(
            read: disk.read, write: disk.write, delete: disk.delete);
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
      String slot,
      bool adoptsUnowned,
      Future<void> Function(String owner) save,
      Future<void> Function() warm,
      Future<bool> Function(String owner) claim,
      bool Function() showsData,
      void Function() restart,
    })>[
      (
        name: 'Home',
        slot: HomeDataCache.storageKey,
        adoptsUnowned: true,
        save: (owner) async {
          home.applyStreak(5, 9, ownerEmail: owner);
          await home.persist(publishWidget: false);
        },
        warm: () => home.warmFromDisk(),
        claim: (owner) => home.clearIfOwnerMismatch(owner),
        showsData: () => home.snapshot.currentStreak == 5,
        restart: () => home.debugReset(),
      ),
      (
        name: 'Heart',
        slot: HeartDataCache.storageKey,
        adoptsUnowned: true,
        save: (owner) async {
          heart.apply('2026-12-08', const [HrSample(timeMs: 1000, bpm: 64)],
              ownerEmail: owner);
          await heart.persist();
        },
        warm: () => heart.warmFromDisk(),
        claim: (owner) => heart.clearIfOwnerMismatch(owner),
        showsData: () => heart.hasDate('2026-12-08'),
        restart: () => heart.debugReset(),
      ),
      (
        name: 'Quick Log',
        slot: QuickLogCache.storageKey,
        adoptsUnowned: true,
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
        warm: () => quickLog.warmFromDisk(),
        claim: (owner) => quickLog.clearIfOwnerMismatch(owner),
        showsData: () => quickLog.snapshot.categories.isNotEmpty,
        restart: () => quickLog.debugReset(),
      ),
      (
        name: 'Runs',
        slot: RunStore.storageKey,
        adoptsUnowned: false,
        save: (owner) async {
          await runs.warmFromDisk(currentEmail: owner);
          expect(await runs.addRun(run), isTrue);
        },
        warm: () => runs.warmFromDisk(),
        claim: (owner) => runs.clearIfOwnerMismatch(owner),
        showsData: () => runs.runById('run-1') != null,
        restart: () => runs.debugReset(),
      ),
    ];

    for (final store in siblings) {
      test('${store.name}: A → B → A keeps A\'s data and hides it from B',
          () async {
        await store.save(_a);
        final blob = disk.values[store.slot];
        expect(blob, isNotNull);

        expect(await store.claim(_b), isTrue);
        expect(store.showsData(), isFalse);
        expect(disk.values, {OwnerSlot.parkedKey(store.slot, _a): blob});

        await store.claim(_a);
        expect(store.showsData(), isTrue);
        expect(disk.values, {store.slot: blob});
      });

      test('${store.name}: A finds their data after a restart in between',
          () async {
        await store.save(_a);
        await store.claim(_b);
        store.restart();
        await store.warm();
        expect(store.showsData(), isFalse);
        await store.claim(_a);
        expect(store.showsData(), isTrue);
      });

      if (!store.adoptsUnowned) continue;
      test('${store.name}: an earlier build\'s unowned blob is adopted once',
          () async {
        await store.save(_a);
        final blob = jsonDecode(disk.values[store.slot]!) as Map;
        disk.values[store.slot] = jsonEncode({...blob, 'ownerEmail': null});
        store.restart();

        await store.warm();
        expect(store.showsData(), isTrue);
        expect(await store.claim(_a), isFalse);
        expect(store.showsData(), isTrue);
        await store.claim(_b);
        expect(store.showsData(), isFalse);
        await store.claim(_a);
        expect(store.showsData(), isTrue);
      });
    }

    group('Migraine attacks', () {
      const attack = MigraineAttack(
        id: 1760000000000,
        startTimestamp: 1760000000000,
        endTimestamp: 1760003600000,
        auraPhase: 'VISUAL',
        medsTaken: 'sumatriptan',
        painPeak: 8,
        reliefRating: 3,
        updatedAt: 1760003600000,
      );
      const slot = MigraineAttackStore.storageKey;
      final parkedForA = OwnerSlot.parkedKey(slot, _a);

      /// A store as a new process would build it over [disk].
      MigraineAttackStore start() => MigraineAttackStore.withStorage(
          read: disk.read, write: disk.write, delete: disk.delete);

      test('A → B → A keeps A\'s attacks and hides them from B', () async {
        final store = start();
        await store.clearIfOwnerMismatch(_a);
        await store.save(attack);
        final blob = disk.values[slot];

        expect(await store.clearIfOwnerMismatch(_b), isTrue);
        expect(await store.loadAll(), isEmpty);
        expect(disk.values, {parkedForA: blob});

        final restarted = start();
        await restarted.clearIfOwnerMismatch(_a);
        expect((await restarted.loadAll()).single.toJson(), attack.toJson());
        expect(disk.values, {slot: blob});
      });

      test('a load that meets A\'s attacks under B parks them', () async {
        final store = start();
        await store.clearIfOwnerMismatch(_a);
        await store.save(attack);
        final blob = disk.values[slot]!;
        final other = start();
        disk.values.clear();
        await other.clearIfOwnerMismatch(_b);
        disk.values[slot] = blob;

        expect(await other.loadAll(), isEmpty);
        expect(disk.values, {parkedForA: blob});
      });

      test('attacks that cannot be parked are not overwritten', () async {
        final store = start();
        await store.clearIfOwnerMismatch(_a);
        await store.save(attack);
        final blob = disk.values[slot];
        disk.failWritesOf = parkedForA;

        await store.clearIfOwnerMismatch(_b);
        expect(await store.loadAll(), isEmpty);
        await expectLater(store.save(attack), throwsStateError);
        expect(disk.values, {slot: blob});
      });

      test('B signing out leaves A\'s attacks for A', () async {
        final store = start();
        await store.clearIfOwnerMismatch(_a);
        await store.save(attack);
        final blob = disk.values[slot];
        await store.clearIfOwnerMismatch(_b);
        await store.save(attack);

        await store.clear();
        expect(disk.values, {parkedForA: blob});
        await store.clearIfOwnerMismatch(_a);
        expect(await store.loadAll(), hasLength(1));
      });
    });

    test('Runs: a corrupt active blob does not cost A the parked runs',
        () async {
      await runs.warmFromDisk(currentEmail: _a);
      expect(await runs.addRun(run), isTrue);
      await runs.clearIfOwnerMismatch(_b);
      disk.values[RunStore.storageKey] = '{{{ not json';

      runs.debugReset();
      await runs.warmFromDisk(currentEmail: _a);
      expect(runs.runById('run-1'), isNotNull);
    });

    test('Runs: deleting A\'s account erases the runs parked for A', () async {
      await runs.warmFromDisk(currentEmail: _a);
      expect(await runs.addRun(run), isTrue);
      await runs.clearIfOwnerMismatch(_b);
      expect(await runs.addRun(run), isTrue);
      final bBlob = disk.values[RunStore.storageKey];

      expect(await runs.eraseDeletedAccount(_a), isTrue);
      expect(disk.values, {RunStore.storageKey: bBlob});
      expect(runs.runById('run-1'), isNotNull);
    });
  });
}
