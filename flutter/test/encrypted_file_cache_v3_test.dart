import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/migration_bundle.dart';
import 'package:tabs_lab/src/data/owner_scoped_storage.dart';
import 'package:tabs_lab/src/data/posix_file_lock.dart';

/// Revision-3 tests for the Dec 25, 2026 OOM hotfix, written
/// against the founder's second review of PR #411:
///
/// (A) The cross-engine lock is now flock(2) on an open file
/// description (Dart's File.lock is process-owned fcntl — it
/// cannot separate isolates inside one process). Proven with
/// GENUINE spawned isolates and barriers, not two objects: the
/// critical section cannot overlap, key creation converges
/// across isolates, and committed generations are unique under
/// cross-isolate contention, including a large worker-isolate
/// write. A lock that cannot be acquired fails the operation —
/// nothing ever executes unlocked.
///
/// (B) The legacy-migration TOCTOU is closed: the fence is
/// captured before the legacy read and the migration commits
/// through writeFenced, proven with a legacy read paused
/// mid-flight while a newer commit / a logout lands. Delete
/// never reads the legacy value, persists a verified tombstone
/// even for an absent record, and fails (record intact) when
/// the tombstone cannot persist. Snapshots return payload and
/// generation from one scan, and an indeterminate disk state
/// yields NO snapshot — never a fabricated absent fence.
class _Rig {
  final Map<String, String> legacy = {};
  final Map<String, int> readsByKey = {};
  bool failLegacyDeletes = false;

  int get legacyReads => readsByKey.values.fold(0, (a, b) => a + b);
  int readsFor(String key) => readsByKey[key] ?? 0;

  /// When set, a legacy read OF THIS KEY captures the current
  /// value and then waits on [readGate] — a platform-channel read
  /// that already fetched its value and is slow to return it.
  /// (Reads of other keys, e.g. the data-key entry, are not
  /// gated.)
  String? gateKey;
  Completer<void>? readGate;

  Future<String?> read(String key) async {
    readsByKey[key] = (readsByKey[key] ?? 0) + 1;
    final captured = legacy[key];
    final gate = readGate;
    if (gate != null && key == gateKey) await gate.future;
    return captured;
  }

  Future<void> write(String key, String value) async {
    legacy[key] = value;
  }

  Future<void> delete(String key) async {
    if (failLegacyDeletes) {
      throw const FileSystemException('legacy delete failed');
    }
    legacy.remove(key);
  }
}

Future<void> _until(bool Function() condition, String what) async {
  for (var i = 0; i < 300; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('timed out waiting for $what');
}

// --------------------------------------------------------------------
// Spawned-isolate entrypoints. These run in REAL separate isolates
// of the same process — the exact configuration the fcntl lock
// could not separate. The legacy seam inside an isolate is backed
// by plain files in the shared directory (platform channels do
// not exist there), which models secure storage faithfully enough
// for the key-settle protocol.
// --------------------------------------------------------------------

EncryptedFileCache _isoCache(String root) {
  Future<String?> legacyRead(String key) async {
    try {
      return await File('$root/legacy-$key').readAsString();
    } catch (_) {
      return null;
    }
  }

  return EncryptedFileCache.forTesting(
    legacyRead: legacyRead,
    legacyWrite: (key, value) =>
        File('$root/legacy-$key').writeAsString(value, flush: true),
    legacyDelete: (key) async {
      try {
        await File('$root/legacy-$key').delete();
      } catch (_) {}
    },
    directoryProvider: () async => Directory('$root/cache'),
  );
}

Future<void> _lockHolderEntry(Map<String, Object?> args) async {
  final port = args['port'] as SendPort;
  final path = args['path'] as String;
  final release = ReceivePort();
  port.send(release.sendPort);
  await runWithFileLock(File(path), () async {
    port.send('locked');
    await release.first;
    port.send('released-inside');
  });
  port.send('done');
}

Future<void> _fencedWriterEntry(Map<String, Object?> args) async {
  final port = args['port'] as SendPort;
  final root = args['root'] as String;
  final key = args['key'] as String;
  final count = args['count'] as int;
  final big = args['big'] as bool;
  final cache = _isoCache(root);
  final value = big ? 'B' * (600 * 1024) : 'v-${args['name']}';
  final gens = <int>[];
  var attempts = 0;
  while (gens.length < count && attempts < count * 100) {
    attempts++;
    final snap = await cache.readSnapshot(key);
    if (snap == null) continue;
    final committed = await cache.writeFenced(key, value, snap.fence);
    if (committed != null) gens.add(committed.generation);
  }
  port.send({'gens': gens, 'attempts': attempts});
}

void main() {
  late Directory dir;
  late _Rig rig;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('efc_v3_test');
    rig = _Rig();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  EncryptedFileCache engine({int? cap}) => EncryptedFileCache.forTesting(
        legacyRead: rig.read,
        legacyWrite: rig.write,
        legacyDelete: rig.delete,
        directoryProvider: () async => dir,
        maxValueBytesOverride: cap ?? EncryptedFileCache.maxValueBytes,
      );

  String stem(String key) =>
      crypto.sha256.convert(utf8.encode(key)).toString();
  File recordFile(String key) => File('${dir.path}/${stem(key)}.efc');
  File genFile(String key) => File('${dir.path}/${stem(key)}.gen');
  File migFile(String key) => File('${dir.path}/${stem(key)}.mig');

  group('(A) flock across genuine isolates', () {
    test('a second isolate cannot enter the critical section until '
        'the holder releases it', () async {
      final lockFile = File('${dir.path}/barrier.lock');
      final events = <String>[];
      SendPort? releasePort;
      final holder = ReceivePort();
      final sub = holder.listen((message) {
        if (message is SendPort) {
          releasePort = message;
        } else {
          events.add(message as String);
        }
      });
      final isolate = await Isolate.spawn(
          _lockHolderEntry, {'port': holder.sendPort, 'path': lockFile.path});
      await _until(() => events.contains('locked'), 'holder to lock');
      var mainEntered = false;
      final mainFuture = runWithFileLock(lockFile, () async {
        mainEntered = true;
        events.add('main-entered');
      });
      // Barrier: give the main isolate ample opportunity to enter
      // if the lock were process-owned fcntl (it would succeed
      // instantly). With flock it must still be outside.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(mainEntered, isFalse,
          reason: 'flock must exclude a second isolate in-process');
      releasePort!.send('go');
      await mainFuture;
      await _until(() => events.contains('done'), 'holder to finish');
      expect(mainEntered, isTrue);
      expect(events.indexOf('main-entered'),
          greaterThan(events.indexOf('released-inside')));
      await sub.cancel();
      isolate.kill();
      holder.close();
    });

    test('two isolates racing fenced commits produce each generation '
        'exactly once, on one settled key', () async {
      Future<List<int>> runWriter(String name) async {
        final receive = ReceivePort();
        final isolate = await Isolate.spawn(_fencedWriterEntry, {
          'port': receive.sendPort,
          'root': dir.path,
          'key': 'counter',
          'count': 10,
          'big': false,
          'name': name,
        });
        final result = await receive.first as Map<String, Object?>;
        isolate.kill();
        return (result['gens'] as List).cast<int>();
      }

      final results = await Future.wait([runWriter('a'), runWriter('b')]);
      final all = [...results[0], ...results[1]]..sort();
      // Every commit advanced the generation under the lock: no
      // duplicates (two commits reading the same base generation)
      // and no gaps.
      expect(all, [for (var i = 1; i <= 20; i++) i]);
      // One settled key: a fresh instance reads the final value.
      final checker = _isoCache(dir.path);
      expect(await checker.read('counter'), isNotNull);
      final keyText =
          await File('${dir.path}/legacy-${EncryptedFileCache.keyStorageKey}')
              .readAsString();
      expect(base64Decode(keyText).length, 32);
    });

    test('a large worker-isolate write races small fenced writes '
        'without a torn generation sequence', () async {
      final receive = ReceivePort();
      final isolate = await Isolate.spawn(_fencedWriterEntry, {
        'port': receive.sendPort,
        'root': dir.path,
        'key': 'big',
        'count': 1,
        'big': true,
        'name': 'big-writer',
      });
      // The main isolate writes the same key with small values,
      // through the same fenced retry discipline.
      final mine = _isoCache(dir.path);
      final myGens = <int>[];
      var attempts = 0;
      while (myGens.length < 5 && attempts < 500) {
        attempts++;
        final snap = await mine.readSnapshot('big');
        if (snap == null) continue;
        final committed =
            await mine.writeFenced('big', 'small-$attempts', snap.fence);
        if (committed != null) myGens.add(committed.generation);
      }
      final result = await receive.first as Map<String, Object?>;
      isolate.kill();
      final theirs = (result['gens'] as List).cast<int>();
      expect(theirs.length, 1);
      final all = [...myGens, ...theirs]..sort();
      expect(all, [for (var i = 1; i <= 6; i++) i]);
      final checker = _isoCache(dir.path);
      expect(await checker.read('big'), isNotNull);
    });
  });

  group('(A) lock failure fails the operation, never runs unlocked', () {
    setUp(() async {
      // A directory where the lock file belongs: fopen fails, so
      // no critical section can ever be entered.
      await Directory('${dir.path}/.efc-lock').create();
    });

    test('writes and deletes do not execute; no record appears',
        () async {
      rig.legacy['k'] = 'legacy-v';
      final a = engine();
      expect(await a.writeFenced('k', 'v', const CacheFence.absent()),
          isNull);
      await a.write('k', 'v');
      expect(await recordFile('k').exists(), isFalse);
      expect(await a.deleteChecked('k'), isFalse);
      // Key creation is a critical op too: it never landed.
      expect(rig.legacy.containsKey(EncryptedFileCache.keyStorageKey),
          isFalse);
    });
  });

  group('(B) paused legacy read interleavings', () {
    test('a newer commit landing during the legacy read wins; the '
        'stale legacy value is never served or committed', () async {
      rig.legacy['k'] = 'stale-legacy';
      rig.gateKey = 'k';
      rig.readGate = Completer<void>();
      final a = engine();
      final b = engine();
      final pending = a.read('k');
      await _until(() => rig.readsFor('k') == 1, 'legacy read to start');
      // While A's read is paused (value already captured), B
      // commits fresh data for the same key.
      await b.write('k', 'fresh-value');
      rig.readGate!.complete();
      // A's migration is fenced against the pre-read fence and
      // refuses; A returns the current truth.
      expect(await pending, 'fresh-value');
      expect(await a.read('k'), 'fresh-value');
    });

    test('a logout landing during the legacy read wins; nothing is '
        'resurrected even though the legacy delete fails', () async {
      rig.legacy['k'] = 'stale-legacy';
      rig.failLegacyDeletes = true;
      rig.gateKey = 'k';
      rig.readGate = Completer<void>();
      final a = engine();
      final b = engine();
      final pending = a.read('k');
      await _until(() => rig.readsFor('k') == 1, 'legacy read to start');
      expect(await b.deleteChecked('k'), isTrue);
      rig.readGate!.complete();
      expect(await pending, isNull);
      // The stale copy is still in secure storage (its delete
      // failed) and still cannot be served.
      expect(rig.legacy['k'], 'stale-legacy');
      expect(await a.read('k'), isNull);
      expect(await recordFile('k').exists(), isFalse);
    });
  });

  group('(B) delete: no legacy read, verified tombstone', () {
    test('delete performs zero legacy reads', () async {
      final a = engine();
      await a.write('k', 'v');
      final before = rig.legacyReads;
      expect(await a.deleteChecked('k'), isTrue);
      expect(rig.legacyReads, before);
    });

    test('a tombstone persists even for an initially absent record',
        () async {
      rig.legacy['ghost'] = 'old-legacy';
      rig.failLegacyDeletes = true;
      final a = engine();
      expect(await recordFile('ghost').exists(), isFalse);
      expect(await a.deleteChecked('ghost'), isTrue);
      expect(await genFile('ghost').exists(), isTrue);
      expect(await migFile('ghost').exists(), isTrue);
      // The undeletable legacy copy can never be served again.
      expect(rig.legacy['ghost'], 'old-legacy');
      expect(await a.read('ghost'), isNull);
    });

    test('when the tombstone cannot persist, the delete fails and '
        'the record stays authoritative', () async {
      final a = engine();
      await a.write('k', 'v1');
      // The marker path is blocked by a directory: its atomic
      // write can never land.
      await migFile('k').delete();
      await Directory(migFile('k').path).create();
      expect(await a.deleteChecked('k'), isFalse);
      expect(await recordFile('k').exists(), isTrue);
      expect(await a.read('k'), 'v1');
      // Unblock: the delete now succeeds.
      await Directory(migFile('k').path).delete();
      expect(await a.deleteChecked('k'), isTrue);
      expect(await a.read('k'), isNull);
    });

    test('a commit whose marker cannot persist reports failure and '
        'keeps the legacy fallback intact', () async {
      rig.legacy['m'] = 'legacy-m';
      rig.failLegacyDeletes = true;
      await Directory(migFile('m').path).create();
      final a = engine();
      // The migration's record lands (it is the current truth and
      // reads back), but the commit reports failure internally:
      // the legacy copy is NOT deleted behind a missing marker.
      expect(await a.read('m'), 'legacy-m');
      expect(rig.legacy['m'], 'legacy-m');
      expect(await recordFile('m').exists(), isTrue);
    });
  });

  group('(B) snapshots', () {
    test('payload and fence come from one scan and move together',
        () async {
      final a = engine();
      final b = engine();
      await a.write('k', 'v1');
      final snap1 = await a.readSnapshot('k');
      expect(snap1, isNotNull);
      expect(snap1!.value, 'v1');
      expect(snap1.fence.generation, 1);
      expect(snap1.fence.sha256,
          crypto.sha256.convert(utf8.encode('v1')).toString());
      await b.write('k', 'v2');
      // The old snapshot's fence is spent; the new one commits.
      expect(await a.writeFenced('k', 'stale', snap1.fence), isNull);
      final snap2 = await a.readSnapshot('k');
      expect(snap2!.value, 'v2');
      expect(snap2.fence.generation, 2);
      final f3 = await a.writeFenced('k', 'v3', snap2.fence);
      expect(f3!.generation, 3);
    });

    test('a snapshot of a corrupt record carries its header fence '
        'with a null value', () async {
      final a = engine();
      await a.write('k', 'payload');
      final bytes = await recordFile('k').readAsBytes();
      final mutated = List<int>.of(bytes);
      mutated[mutated.length - 1] ^= 0xFF; // break the seal
      await recordFile('k').writeAsBytes(mutated);
      final snap = await a.readSnapshot('k');
      expect(snap, isNotNull);
      expect(snap!.value, isNull);
      expect(snap.fence.generation, 1);
      expect(snap.fence.sha256,
          crypto.sha256.convert(utf8.encode('payload')).toString());
      // The corrupt record can be overwritten only through its
      // own fence (self-heal), and then reads clean.
      final healed = await a.writeFenced('k', 'repaired', snap.fence);
      expect(healed, isNotNull);
      expect(await a.read('k'), 'repaired');
    });

    test('an indeterminate floor yields NO snapshot, never an '
        'absent fence', () async {
      await genFile('k').writeAsString('not-a-generation');
      final a = engine();
      expect(await a.readSnapshot('k'), isNull);
    });

    test('a snapshot after deletion carries the floor fence', () async {
      final a = engine();
      await a.write('k', 'v1');
      expect(await a.deleteChecked('k'), isTrue);
      final snap = await a.readSnapshot('k');
      expect(snap, isNotNull);
      expect(snap!.value, isNull);
      expect(snap.fence.generation, 2);
      expect(snap.fence.sha256, isNull);
      // A writer holding the post-delete fence may write fresh.
      final f = await a.writeFenced('k', 'reborn', snap.fence);
      expect(f!.generation, 3);
      expect(await a.read('k'), 'reborn');
    });
  });

  group('history store: stale fence vs account switch (snapshot path)',
      () {
    HealthHistoryStore wiredStore(EncryptedFileCache cache) {
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: cache.read,
        write: cache.write,
        delete: cache.delete,
        fenceFor: cache.fenceFor,
        writeFenced: cache.writeFenced,
        snapshotFor: cache.readSnapshot,
      );
      store.debugReset();
      return store;
    }

    test('a worker that adopted nothing across a switch cannot commit '
        'over the new owner\'s blob', () async {
      final cache = engine();
      const owner1 = 'one@example.com';
      const owner2 = 'two@example.com';
      const dayA = '2026-03-01';
      const dayB = '2026-03-02';
      const dayC = '2026-03-03';
      final worker = wiredStore(cache);
      final foreground = wiredStore(cache);
      await foreground.warmFromDisk(currentEmail: owner1);
      await foreground.mergeRefresh([
        const DailyBiometrics(date: dayA, restingHrBpm: 61),
      ]);
      await worker.warmFromDisk(currentEmail: owner1);
      // Logout + account switch, driven by the foreground.
      await foreground.clear();
      await foreground.warmFromDisk(currentEmail: owner2);
      await foreground.mergeRefresh([
        const DailyBiometrics(date: dayC, restingHrBpm: 63),
      ]);
      // The worker (still holding owner1 state) tries to adopt:
      // the blob is foreign, adoption rejects — and its fence
      // must NOT have been refreshed by the foreign blob, so its
      // persist is refused too.
      await worker.refreshFromDiskIfChanged();
      await worker.mergeRefresh([
        const DailyBiometrics(date: dayB, restingHrBpm: 62),
      ]);
      final checker = wiredStore(cache);
      await checker.warmFromDisk(currentEmail: owner2);
      expect((await checker.readDay(dayC))?.restingHrBpm, 63);
      expect(await checker.readDay(dayA), isNull);
      expect(await checker.readDay(dayB), isNull);
    });
  });

  group('heart + home caches: fenced persist (real backend)', () {
    void wireHeart(EncryptedFileCache cache) {
      HeartDataCache.instance.debugSetStore(
        read: cache.read,
        write: cache.write,
        delete: cache.delete,
        snapshotFor: cache.readSnapshot,
        writeFenced: cache.writeFenced,
      );
      HeartDataCache.instance.debugReset();
    }

    void wireHome(EncryptedFileCache cache) {
      HomeDataCache.instance.debugSetStore(
        read: cache.read,
        write: cache.write,
        delete: cache.delete,
        snapshotFor: cache.readSnapshot,
        writeFenced: cache.writeFenced,
      );
      HomeDataCache.instance.debugReset();
    }

    tearDown(() {
      HeartDataCache.instance.debugSetStore(
        read: (k) => EncryptedFileCache.instance.read(k),
        write: (k, v) => EncryptedFileCache.instance.write(k, v),
        delete: (k) => EncryptedFileCache.instance.delete(k),
        snapshotFor: (k) => EncryptedFileCache.instance.readSnapshot(k),
        writeFenced: (k, v, f) =>
            EncryptedFileCache.instance.writeFenced(k, v, f),
      );
      HeartDataCache.instance.debugReset();
      HomeDataCache.instance.debugSetStore(
        read: (k) => EncryptedFileCache.instance.read(k),
        write: (k, v) => EncryptedFileCache.instance.write(k, v),
        delete: (k) => EncryptedFileCache.instance.delete(k),
        snapshotFor: (k) => EncryptedFileCache.instance.readSnapshot(k),
        writeFenced: (k, v, f) =>
            EncryptedFileCache.instance.writeFenced(k, v, f),
      );
      HomeDataCache.instance.debugReset();
    });

    test('heart: a persist after a foreign wipe is refused; after its '
        'own clear it lands again', () async {
      final cache = engine();
      wireHeart(cache);
      final heart = HeartDataCache.instance;
      final key = HeartDataCache.storageKeyFor('a@example.com');
      await heart.warmFromDisk(currentEmail: 'a@example.com');
      heart.apply('2026-03-01', [
        const HrSample(timeMs: 1000, bpm: 60),
        const HrSample(timeMs: 2000, bpm: 62),
      ], ownerEmail: 'a@example.com');
      await heart.persist();
      expect(await cache.read(key), isNotNull);
      // A wipe lands from another engine.
      expect(await cache.deleteChecked(key), isTrue);
      heart.apply('2026-03-02', [
        const HrSample(timeMs: 3000, bpm: 65),
      ], ownerEmail: 'a@example.com');
      await heart.persist();
      expect(await cache.read(key), isNull);
      // Its own clear re-snapshots the fence: persisting works.
      await heart.clear();
      heart.apply('2026-03-02', [
        const HrSample(timeMs: 3000, bpm: 65),
      ], ownerEmail: 'a@example.com');
      await heart.persist();
      expect(await cache.read(key), isNotNull);
    });

    test('home: a persist after a foreign wipe is refused; after its '
        'own clear it lands again', () async {
      final cache = engine();
      wireHome(cache);
      final home = HomeDataCache.instance;
      final key = HomeDataCache.storageKeyFor('a@example.com');
      await home.warmFromDisk(currentEmail: 'a@example.com');
      home.applyVitals(const TodayVitals(heartRate: 72),
          ownerEmail: 'a@example.com');
      await home.persist(publishWidget: false);
      expect(await cache.read(key), isNotNull);
      expect(await cache.deleteChecked(key), isTrue);
      home.applyVitals(const TodayVitals(heartRate: 75),
          ownerEmail: 'a@example.com');
      await home.persist(publishWidget: false);
      expect(await cache.read(key), isNull);
      await home.clear();
      home.applyVitals(const TodayVitals(heartRate: 75),
          ownerEmail: 'a@example.com');
      await home.persist(publishWidget: false);
      expect(await cache.read(key), isNotNull);
    });
  });

  group('migration bundle: fenced history import (production adapter)',
      () {
    test('the import lands through the adapter and reads back',
        () async {
      final service = MigrationBundleService();
      final bundle = jsonEncode({
        'bundle': MigrationBundleService.bundleId,
        'version': 1,
        'ownerEmail': 'a@example.com',
        'exportedAt': 0,
        'stores': {
          MigrationBundleService.healthHistoryKey: 'imported-blob',
        },
      });
      final result =
          await service.importBundleJson(bundle, currentEmail: 'a@example.com');
      expect(result.importedKeys,
          contains(MigrationBundleService.healthHistoryKey));
      final key = ownerScopedKey(
          MigrationBundleService.healthHistoryKey, 'a@example.com');
      expect(await EncryptedFileCache.instance.read(key), 'imported-blob');
      await EncryptedFileCache.instance.delete(key);
    });
  });
}
