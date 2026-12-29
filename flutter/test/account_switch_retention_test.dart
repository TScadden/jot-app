import 'dart:async';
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

/// The encrypted file cache's contract in memory: every commit and
/// delete moves the key's fence, fenced operations are refused when it
/// moved, and a plain write that fails says nothing.
class _FencedDisk extends _Disk {
  final Map<String, CacheFence> _fences = {};

  /// Each runs once, right after the next write or snapshot of its key:
  /// what another engine does before this one's next step.
  final Map<String, void Function()> afterWriteOf = {};
  final Map<String, void Function()> afterSnapshotOf = {};

  @override
  Future<String?> read(String key) async {
    final value = await super.read(key);
    afterSnapshotOf.remove(key)?.call();
    return value;
  }

  CacheFence fenceOf(String key) => _fences[key] ?? const CacheFence.absent();

  CacheFence commit(String key, String value) {
    values[key] = value;
    return _fences[key] = CacheFence(
      fenceOf(key).generation + 1,
      'sha of $value',
    );
  }

  CacheFence _drop(String key) {
    values.remove(key);
    return _fences[key] = CacheFence(fenceOf(key).generation + 1, null);
  }

  @override
  Future<void> write(String key, String value) async {
    if (key == failWritesOf) return;
    commit(key, value);
    afterWriteOf.remove(key)?.call();
  }

  @override
  Future<void> delete(String key) async {
    _drop(key);
  }

  Future<({String? value, CacheFence fence})?> snapshot(String key) async {
    final snap = (value: values[key], fence: fenceOf(key));
    afterSnapshotOf.remove(key)?.call();
    return snap;
  }

  Future<CacheFence?> writeFenced(
    String key,
    String value,
    CacheFence fence,
  ) async {
    if (key == failWritesOf || fence != fenceOf(key)) return null;
    final committed = commit(key, value);
    afterWriteOf.remove(key)?.call();
    return committed;
  }

  Future<CacheFence?> deleteFenced(String key, CacheFence fence) async =>
      fence == fenceOf(key) ? _drop(key) : null;

  OwnerSlotIo io() => (
    read: read,
    write: write,
    delete: delete,
    snapshotFor: snapshot,
    writeFenced: writeFenced,
    deleteFenced: deleteFenced,
  );

  /// Fenced storage that cannot delete conditionally.
  OwnerSlotIo ioWithoutFencedDelete() => (
    read: read,
    write: write,
    delete: delete,
    snapshotFor: snapshot,
    writeFenced: writeFenced,
    deleteFenced: null,
  );

  /// The same records reached without any fences.
  OwnerSlotIo ioWithoutFences() => (
    read: read,
    write: write,
    delete: delete,
    snapshotFor: null,
    writeFenced: null,
    deleteFenced: null,
  );
}

const _a = 'a@example.test';
const _b = 'b@example.test';
const _c = 'c@example.test';
const _slot = HealthHistoryStore.storageKey;
final _aParked = OwnerSlot.parkedKey(_slot, _a);
final _bParked = OwnerSlot.parkedKey(_slot, _b);

/// A store as a new process would build it over [disk].
HealthHistoryStore _history(_Disk disk) => HealthHistoryStore.testInstance()
  ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete)
  ..debugReset();

HealthHistoryStore _fencedHistory(_FencedDisk disk) =>
    HealthHistoryStore.testInstance()
      ..debugSetStore(
        read: disk.read,
        write: disk.write,
        delete: disk.delete,
        fenceFor: (key) async => disk.fenceOf(key),
        writeFenced: disk.writeFenced,
        deleteFenced: disk.deleteFenced,
        snapshotFor: disk.snapshot,
      )
      ..debugReset();

String _date(int index) => DateTime.utc(
  2023,
  11,
  1,
).add(Duration(days: index)).toIso8601String().substring(0, 10);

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

Map<String, Object?> _json(Iterable<DailyBiometrics> rows) => {
  for (final row in rows) row.date: row.toJson(),
};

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
            deleteFenced: cache.deleteFenced,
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

    test(
      'rows that arrive while A\'s history is coming back are kept with it',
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
      },
    );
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

    test(
      'a save made before any account is known leaves it adoptable',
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
      },
    );

    test(
      'rows this build saved with no account known are not adopted',
      () async {
        final disk = _Disk();
        final signedOut = _history(disk);
        await signedOut.mergeRefresh(_rows(3));
        expect(disk.values.containsKey(_slot), isTrue);

        final store = _history(disk);
        await store.warmFromDisk(currentEmail: _a);
        expect(await store.dayCount(), 0);
      },
    );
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

  // The three binding invariants from the review of PR #456.
  group(
    'invariant 1: bindToAccount never relabels another account\'s rows',
    () {
      for (final fenced in [false, true]) {
        final shape = fenced ? 'fenced' : 'unfenced';
        late _Disk disk;
        late HealthHistoryStore store;
        late String aBlob;
        final aRows = _rows(30);

        Future<void> warmAsA() async {
          if (fenced) {
            final d = _FencedDisk();
            disk = d;
            store = _fencedHistory(d);
          } else {
            disk = _Disk();
            store = _history(disk);
          }
          await store.warmFromDisk(currentEmail: _a);
          await store.mergeRefresh(aRows);
          aBlob = disk.values[_slot]!;
        }

        test('$shape: warm as A, bind B, persist', () async {
          await warmAsA();
          store.bindToAccount(_b);
          expect(store.warmedDayCount, 0);
          expect(store.lastCaptureMs, isNull);
          await store.persist();

          final bBlob = jsonDecode(disk.values[_slot]!) as Map;
          expect(bBlob['ownerEmail'], _b);
          expect(bBlob['days'], isEmpty);
          expect(disk.values[_aParked], aBlob);

          final bRows = _rows(5, offset: 7);
          await store.mergeRefresh(bRows);
          await store.clearIfOwnerMismatch(_a);
          expect(await _held(store), _json(aRows));
          store.bindToAccount(_b);
          expect(await _held(store), _json(bRows));
        });

        test(
          '$shape: a bind whose parking fails leaves A\'s blob in the slot',
          () async {
            await warmAsA();
            disk.failWritesOf = _aParked;
            store.bindToAccount(_b);
            await store.persist();
            expect(disk.values[_slot], aBlob);

            disk.failWritesOf = null;
            await store.persist();
            expect(disk.values[_aParked], aBlob);
          },
        );

        test(
          '$shape: B signing out right after the bind keeps A\'s history',
          () async {
            await warmAsA();
            store.bindToAccount(_b);
            await store.clear();
            expect(disk.values[_aParked], aBlob);
            expect(disk.values.containsKey(_slot), isFalse);
          },
        );

        test('$shape: A\'s save still in progress lands under A', () async {
          await warmAsA();
          // Large enough to be encoded in a worker, so the bind lands
          // between the save's start and its write.
          final more = _rows(120);
          final saving = store.mergeRefresh(more);
          await Future<void>.delayed(Duration.zero);
          store.bindToAccount(_b);
          await saving;
          await store.persist();
          final parked = jsonDecode(disk.values[_aParked]!) as Map;
          expect(parked['ownerEmail'], _a);
          expect(parked['days'], hasLength(120));
        });
      }

      test('rows that name no account are kept by the first bind', () async {
        final disk = _Disk();
        final store = _history(disk);
        await store.mergeRefresh(_rows(3));
        store.bindToAccount(_a);
        expect(await store.dayCount(), 3);
      });
    },
  );

  group('invariant 2: a failed owner stamp is unsettled, never committed', () {
    final legacy = _legacyBlob(null, _rows(3));

    Future<void> expectRetried(_Disk disk, OwnerSlot slot) async {
      disk.values[_slot] = legacy;
      disk.failWritesOf = _slot;
      expect(await slot.claim(_a), isNull);
      expect(slot.unsettled, isTrue);
      expect(disk.values, {_slot: legacy});

      disk.failWritesOf = null;
      final record = await slot.claim(_a);
      expect(slot.unsettled, isFalse);
      expect(record?.value, disk.values[_slot]);
      expect(OwnerSlot.ownerOf(OwnerSlot.decode(record?.value)), _a);
    }

    test('fenced: the write is refused', () async {
      final disk = _FencedDisk();
      await expectRetried(disk, OwnerSlot(_slot, disk.io));
    });

    test('unfenced: the write throws', () async {
      final disk = _Disk();
      await expectRetried(
        disk,
        OwnerSlot(
          _slot,
          () => (
            read: disk.read,
            write: disk.write,
            delete: disk.delete,
            snapshotFor: null,
            writeFenced: null,
            deleteFenced: null,
          ),
        ),
      );
    });

    test('unfenced: the write fails without throwing', () async {
      final disk = _FencedDisk();
      await expectRetried(
        disk,
        OwnerSlot(
          _slot,
          () => (
            read: disk.read,
            write: disk.write,
            delete: disk.delete,
            snapshotFor: null,
            writeFenced: null,
            deleteFenced: null,
          ),
        ),
      );
    });

    test(
      'the store still paints, and its next save records the owner',
      () async {
        final disk = _Disk();
        disk.values[_slot] = legacy;
        disk.failWritesOf = _slot;
        final store = _history(disk);
        await store.warmFromDisk(currentEmail: _a);
        expect(store.warmedDayCount, 3);
        await store.persist();
        expect(disk.values, {_slot: legacy});

        disk.failWritesOf = null;
        await store.persist();
        expect((jsonDecode(disk.values[_slot]!) as Map)['ownerEmail'], _a);
        expect(await _held(store), _json(_rows(3)));
      },
    );
  });

  group('invariant 3: a commit that lands mid-replace survives', () {
    final aBlob = _legacyBlob(_a, _rows(3));
    final lateCommit = _legacyBlob(_b, _rows(2, offset: 7));

    test('the claiming account\'s own commit is returned', () async {
      final disk = _FencedDisk()..commit(_slot, aBlob);
      disk.afterWriteOf[_slot] = () {
        expect(disk.values[_slot], isEmpty);
        disk.commit(_slot, lateCommit);
      };
      final slot = OwnerSlot(_slot, disk.io);
      final record = await slot.claim(_b);
      expect(record?.value, lateCommit);
      expect(record?.fence, disk.fenceOf(_slot));
      expect(disk.values, {_slot: lateCommit, _aParked: aBlob});
    });

    test('another account\'s commit is parked for it', () async {
      final cBlob = _legacyBlob(_c, _rows(2));
      final disk = _FencedDisk()..commit(_slot, aBlob);
      disk.afterWriteOf[_slot] = () => disk.commit(_slot, cBlob);
      final slot = OwnerSlot(_slot, disk.io);
      expect((await slot.claim(_b))?.value, isNull);
      expect(slot.unsettled, isFalse);
      expect(disk.values, {
        _aParked: aBlob,
        OwnerSlot.parkedKey(_slot, _c): cBlob,
      });
    });

    test(
      'storage without a conditional delete never gets a plain one',
      () async {
        final disk = _FencedDisk()..commit(_slot, aBlob);
        disk.afterWriteOf[_slot] = () => disk.commit(_slot, lateCommit);
        final slot = OwnerSlot(
          _slot,
          () => (
            read: disk.read,
            write: disk.write,
            delete: disk.delete,
            snapshotFor: disk.snapshot,
            writeFenced: disk.writeFenced,
            deleteFenced: null,
          ),
        );
        await slot.claim(_b);
        expect(disk.values, {_slot: lateCommit, _aParked: aBlob});
      },
    );

    test(
      'a newer parked copy is not deleted with the one brought back',
      () async {
        final disk = _FencedDisk()
          ..commit(_slot, aBlob)
          ..commit(_bParked, _legacyBlob(_b, _rows(1)));
        disk.afterWriteOf[_slot] = () => disk.commit(_bParked, lateCommit);
        await OwnerSlot(_slot, disk.io).claim(_b);
        expect(disk.values[_bParked], lateCommit);
      },
    );

    test(
      'EncryptedFileCache.deleteFenced refuses once the record moved',
      () async {
        final dir = await Directory.systemTemp.createTemp('delete_fenced');
        addTearDown(() => dir.delete(recursive: true));
        final secure = _Disk();
        final cache = EncryptedFileCache.forTesting(
          legacyRead: secure.read,
          legacyWrite: secure.write,
          legacyDelete: secure.delete,
          directoryProvider: () async => dir,
        );
        final first = await cache.writeFenced(
          'k',
          '',
          const CacheFence.absent(),
        );
        final second = await cache.writeFenced('k', 'late commit', first!);
        expect(await cache.deleteFenced('k', first), isNull);
        expect(await cache.read('k'), 'late commit');

        final deleted = await cache.deleteFenced('k', second!);
        expect(deleted, isNotNull);
        expect(await cache.readSnapshot('k'), (value: null, fence: deleted));
        expect(await cache.writeFenced('k', 'next', deleted!), isNotNull);
      },
    );
  });

  // The two binding invariants from the review of PR #459.
  group('invariant 4: parking never overwrites a newer parked history', () {
    final aBlob = _legacyBlob(_a, _rows(3));
    final aNewer = _legacyBlob(_a, _rows(5));
    final bBlob = _legacyBlob(_b, _rows(2, offset: 7));
    final cBlob = _legacyBlob(_c, _rows(2));
    final cParked = OwnerSlot.parkedKey(_slot, _c);

    /// Another engine saves more for A, then switches to B.
    void switchElsewhere(_FencedDisk disk) => disk
      ..commit(_slot, aNewer)
      ..commit(_aParked, aNewer)
      ..commit(_slot, bBlob);

    test('a claim holding a stale read of the slot', () async {
      final disk = _FencedDisk()..commit(_slot, aBlob);
      final SlotRecord stale = (value: aBlob, fence: disk.fenceOf(_slot));
      switchElsewhere(disk);

      final slot = OwnerSlot(_slot, disk.io);
      final record = await slot.claim(_b, known: stale);
      expect(record?.value, bBlob);
      expect(slot.unsettled, isFalse);
      expect(disk.values, {_slot: bBlob, _aParked: aNewer});
    });

    test('unfenced stale claim leaves newer parked bytes intact', () async {
      final disk = _FencedDisk()..commit(_slot, aBlob);
      switchElsewhere(disk);
      final slot = OwnerSlot(_slot, disk.ioWithoutFences);
      final record = await slot.claim(_b, known: (value: aBlob, fence: null));
      expect(record?.value, bBlob);
      expect(disk.values, {_slot: bBlob, _aParked: aNewer});
    });

    test('a switch elsewhere right after the slot was checked', () async {
      final disk = _FencedDisk()..commit(_slot, aBlob);
      final SlotRecord known = (value: aBlob, fence: disk.fenceOf(_slot));
      // With the slot already known, its first snapshot is the check.
      disk.afterSnapshotOf[_slot] = () => switchElsewhere(disk);

      final record = await OwnerSlot(_slot, disk.io).claim(_b, known: known);
      expect(record?.value, bBlob);
      expect(disk.values, {_slot: bBlob, _aParked: aNewer});
    });

    test(
      'losing the replacement to another account keeps the parked copy',
      () async {
        final disk = _FencedDisk()..commit(_slot, aBlob);
        disk.afterWriteOf[_aParked] = () => disk.commit(_slot, cBlob);

        final slot = OwnerSlot(_slot, disk.io);
        expect((await slot.claim(_b))?.value, isNull);
        expect(disk.values, {_aParked: aBlob, cParked: cBlob});
        expect((await slot.claim(_a))?.value, aBlob);
      },
    );

    test(
      'losing the replacement to A\'s own later save parks that save',
      () async {
        final disk = _FencedDisk()..commit(_slot, aBlob);
        disk.afterWriteOf[_aParked] = () => disk.commit(_slot, aNewer);

        await OwnerSlot(_slot, disk.io).claim(_b);
        expect(disk.values, {_aParked: aNewer});
      },
    );

    test('a replacement that never lands loses nobody\'s copy', () async {
      final disk = _FencedDisk()
        ..commit(_slot, aBlob)
        ..commit(_bParked, bBlob)
        ..failWritesOf = _slot;
      final slot = OwnerSlot(_slot, disk.io);
      expect(await slot.claim(_b), isNull);
      expect(slot.unsettled, isTrue);
      expect(disk.values, {_slot: aBlob, _aParked: aBlob, _bParked: bBlob});

      disk.failWritesOf = null;
      expect((await slot.claim(_b))?.value, bBlob);
      expect(disk.values, {_slot: bBlob, _aParked: aBlob});
    });
  });

  group('invariant 5: sign-out never destroys a concurrent commit', () {
    final aBlob = _legacyBlob(_a, _rows(3));
    final aNewer = _legacyBlob(_a, _rows(5));
    final bBlob = _legacyBlob(_b, _rows(2, offset: 7));
    final cBlob = _legacyBlob(_c, _rows(2));
    final shapes = <String, OwnerSlotIo Function() Function(_FencedDisk)>{
      'fenced': (disk) => disk.io,
      'no conditional delete': (disk) => disk.ioWithoutFencedDelete,
      'unfenced': (disk) => disk.ioWithoutFences,
    };
    for (final shape in shapes.entries) {
      for (final departing in [_b, null]) {
        test(
          '${shape.key}: release($departing) preserves a commit after read',
          () async {
            final disk = _FencedDisk()..commit(_slot, bBlob);
            disk.afterSnapshotOf[_slot] = () => disk.commit(_slot, cBlob);
            final slot = OwnerSlot(_slot, shape.value(disk));
            await slot.release(departing);
            expect(disk.values[_slot], cBlob);
            expect(slot.unsettled, isTrue);
          },
        );
      }
      for (final newer in [aNewer, cBlob]) {
        final who = newer == aNewer ? 'same owner' : 'third account';
        test(
          '${shape.key}: _emptyFor preserves $who commit after parking',
          () async {
            final disk = _FencedDisk()..commit(_slot, aBlob);
            disk.afterWriteOf[_aParked] = () => disk.commit(_slot, newer);
            final slot = OwnerSlot(_slot, shape.value(disk));
            await slot.release(_b, verify: true);
            expect(slot.unsettled, isTrue);
            expect(disk.values, {_slot: newer, _aParked: aBlob});
            expect(
              (await slot.claim(_a))?.value,
              newer == aNewer ? aNewer : aBlob,
            );
          },
        );
      }
    }

    test(
      'unfenced release serializes a save during the delete itself',
      () async {
        final disk = _FencedDisk()..commit(_slot, bBlob);
        final deleting = Completer<void>();
        final resume = Completer<void>();
        final slot = OwnerSlot(
          _slot,
          () => (
            read: disk.read,
            write: disk.write,
            delete: (key) async {
              if (key == _slot) {
                deleting.complete();
                await resume.future;
              }
              await disk.delete(key);
            },
            snapshotFor: null,
            writeFenced: null,
            deleteFenced: null,
          ),
        );
        final release = slot.release(_b);
        await deleting.future;
        final save = OwnerSlot(_slot, disk.ioWithoutFences).writeActive(cBlob);
        resume.complete();
        await Future.wait([release, save]);
        expect(disk.values[_slot], cBlob);
      },
    );

    test('release leaves an unreadable active slot intact', () async {
      final disk = _Disk()
        ..values[_slot] = bBlob
        ..failReadsOf = _slot;
      final slot = OwnerSlot(
        _slot,
        () => (
          read: disk.read,
          write: disk.write,
          delete: disk.delete,
          snapshotFor: null,
          writeFenced: null,
          deleteFenced: null,
        ),
      );
      await slot.release(_b);
      expect(slot.unsettled, isTrue);
      expect(disk.values[_slot], bBlob);
    });

    test(
      'a caller sure of the slot still parks what another engine put there',
      () async {
        final disk = _FencedDisk()..commit(_slot, aBlob);
        await OwnerSlot(_slot, disk.io).release(_b);
        expect(disk.values, {_aParked: aBlob});
      },
    );

    test('a blob that cannot be parked stays in the slot', () async {
      final disk = _FencedDisk()
        ..commit(_slot, aBlob)
        ..failWritesOf = _aParked;
      final slot = OwnerSlot(_slot, disk.io);
      await slot.release(_b, verify: true);
      expect(slot.unsettled, isTrue);
      expect(disk.values, {_slot: aBlob});
    });

    test('through the encrypted file cache', () async {
      final dir = await Directory.systemTemp.createTemp('release_race');
      addTearDown(() => dir.delete(recursive: true));
      final secure = _Disk();
      EncryptedFileCache engine() => EncryptedFileCache.forTesting(
        legacyRead: secure.read,
        legacyWrite: secure.write,
        legacyDelete: secure.delete,
        directoryProvider: () async => dir,
      );
      final cache = engine();
      final other = engine();
      await other.write(_slot, aBlob);
      var raced = false;
      final slot = OwnerSlot(
        _slot,
        () => (
          read: cache.read,
          write: cache.write,
          delete: cache.delete,
          snapshotFor: cache.readSnapshot,
          writeFenced: (key, value, fence) async {
            final committed = await cache.writeFenced(key, value, fence);
            if (key == _aParked && !raced) {
              raced = true;
              await other.write(_slot, aNewer);
            }
            return committed;
          },
          deleteFenced: cache.deleteFenced,
        ),
      );
      await slot.release(_b, verify: true);
      expect(raced, isTrue);
      expect(await other.read(_slot), aNewer);
      expect(await other.read(_aParked), aBlob);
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
          read: disk.read,
          write: disk.write,
          delete: disk.delete,
        );
      home
        ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete)
        ..debugReset();
      heart
        ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete)
        ..debugReset();
      quickLog
        ..debugSetStore(read: disk.read, write: disk.write, delete: disk.delete)
        ..debugReset();
    });

    tearDown(() async {
      await home.clear();
      await heart.clear();
      await quickLog.clear();
    });

    final siblings =
        <
          ({
            String name,
            String slot,
            bool adoptsUnowned,
            Future<void> Function(String owner) save,
            Future<void> Function() warm,
            Future<bool> Function(String owner) claim,
            bool Function() showsData,
            void Function() restart,
          })
        >[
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
              heart.apply('2026-12-08', const [
                HrSample(timeMs: 1000, bpm: 64),
              ], ownerEmail: owner);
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
      test(
        '${store.name}: A → B → A keeps A\'s data and hides it from B',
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
        },
      );

      test(
        '${store.name}: A finds their data after a restart in between',
        () async {
          await store.save(_a);
          await store.claim(_b);
          store.restart();
          await store.warm();
          expect(store.showsData(), isFalse);
          await store.claim(_a);
          expect(store.showsData(), isTrue);
        },
      );

      if (!store.adoptsUnowned) continue;
      test(
        '${store.name}: an earlier build\'s unowned blob is adopted once',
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
        },
      );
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
        read: disk.read,
        write: disk.write,
        delete: disk.delete,
      );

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

    test(
      'Runs: a corrupt active blob does not cost A the parked runs',
      () async {
        await runs.warmFromDisk(currentEmail: _a);
        expect(await runs.addRun(run), isTrue);
        await runs.clearIfOwnerMismatch(_b);
        disk.values[RunStore.storageKey] = '{{{ not json';

        runs.debugReset();
        await runs.warmFromDisk(currentEmail: _a);
        expect(runs.runById('run-1'), isNotNull);
      },
    );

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
