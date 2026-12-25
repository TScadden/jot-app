import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

/// Format-v2 hardening tests for the Dec 25, 2026 OOM hotfix,
/// written against the founder's review of the first version:
/// cross-engine key creation and serialization, generation
/// fencing against stale workers, streaming/bounded memory,
/// an authenticated header + seal with exact-EOF reads, honest
/// deletion, and no resurrection of stale legacy data. Two
/// forTesting instances over one shared legacy map and one shared
/// directory stand in for two engines (foreground + worker) over
/// one disk and one secure store. All data is synthetic.
class _Rig {
  final Map<String, String> legacy = {};
  int failNextLegacyReads = 0;
  bool failLegacyDeletes = false;
  int legacyDeleteAttempts = 0;

  Future<String?> read(String key) async {
    if (failNextLegacyReads > 0) {
      failNextLegacyReads--;
      throw const FileSystemException('transient secure storage failure');
    }
    return legacy[key];
  }

  Future<void> write(String key, String value) async {
    legacy[key] = value;
  }

  Future<void> delete(String key) async {
    legacyDeleteAttempts++;
    if (failLegacyDeletes) {
      throw const FileSystemException('legacy delete failed');
    }
    legacy.remove(key);
  }
}

void main() {
  late Directory dir;
  late _Rig rig;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('efc_v2_test');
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

  File recordFile(String key) => File(
      '${dir.path}/${crypto.sha256.convert(utf8.encode(key))}.efc');

  group('cross-engine key creation', () {
    test('two engines racing first use converge on one key', () async {
      final a = engine();
      final b = engine();
      await Future.wait([
        a.write('alpha', 'value-from-a'),
        b.write('beta', 'value-from-b'),
      ]);
      // Both records read back from BOTH engines: whichever key
      // won the creation race, every engine settled on it.
      expect(await a.read('alpha'), 'value-from-a');
      expect(await a.read('beta'), 'value-from-b');
      expect(await b.read('alpha'), 'value-from-a');
      expect(await b.read('beta'), 'value-from-b');
      final settled = rig.legacy[EncryptedFileCache.keyStorageKey];
      expect(settled, isNotNull);
      expect(base64Decode(settled!).length, 32);
    });

    test('transient key failure recovers instead of bricking the cache',
        () async {
      final a = engine();
      rig.failNextLegacyReads = 3;
      // The first operations fail soft while secure storage throws.
      expect(await a.read('k'), isNull);
      await a.write('k', 'v1');
      // Once the failure clears, the cache works — the failed key
      // future was not cached for the life of the process.
      rig.failNextLegacyReads = 0;
      await a.write('k', 'v1');
      expect(await a.read('k'), 'v1');
    });

    test('a record sealed under a superseded key heals to the settled key',
        () async {
      final a = engine();
      await a.write('k', 'sealed-under-first-key');
      final firstKey = rig.legacy[EncryptedFileCache.keyStorageKey]!;
      // Another engine settles a different key afterwards (the
      // first-run race resolved the other way on a fresh process).
      final otherKey =
          base64Encode(List<int>.generate(32, (i) => (i * 7 + 3) % 256));
      rig.legacy[EncryptedFileCache.keyStorageKey] = otherKey;
      final b = engine();
      // B loads the settled (other) key, sees the record's key id
      // mismatch, and — while the store still holds the other key —
      // reads a miss, never garbage.
      expect(await b.read('k'), isNull);
      // The store settles back to the record's key: B's heal path
      // re-reads secure storage and the record opens.
      rig.legacy[EncryptedFileCache.keyStorageKey] = firstKey;
      expect(await b.read('k'), 'sealed-under-first-key');
    });
  });

  group('migration interleavings', () {
    test('migration then a racing write: the write wins, legacy is gone',
        () async {
      rig.legacy['hist'] = 'legacy-value';
      final a = engine();
      final b = engine();
      expect(await a.read('hist'), 'legacy-value'); // migrates
      await b.write('hist', 'fresh-value');
      expect(await a.read('hist'), 'fresh-value');
      expect(rig.legacy.containsKey('hist'), isFalse);
    });

    test('a racing write first: the legacy value is never served after',
        () async {
      rig.legacy['hist'] = 'legacy-value';
      final a = engine();
      final b = engine();
      await b.write('hist', 'fresh-value'); // commit deletes legacy
      expect(await a.read('hist'), 'fresh-value');
      expect(rig.legacy.containsKey('hist'), isFalse);
    });

    test('a failed legacy delete cannot resurrect stale data after a wipe',
        () async {
      rig.legacy['hist'] = 'stale-legacy';
      rig.failLegacyDeletes = true;
      final a = engine();
      // Migration commits; the legacy delete fails, so the stale
      // copy survives in secure storage — but the commit's
      // migration marker forbids ever serving it again.
      expect(await a.read('hist'), 'stale-legacy');
      expect(rig.legacy['hist'], 'stale-legacy');
      // Logout wipe: the record is deleted (legacy delete still
      // failing, which must not matter).
      expect(await a.deleteChecked('hist'), isTrue);
      // The stale legacy copy is still sitting in secure storage,
      // and the read must NOT resurrect it.
      expect(rig.legacy['hist'], 'stale-legacy');
      expect(await a.read('hist'), isNull);
    });

    test('oversize legacy is served in place, never migrated or deleted',
        () async {
      final a = engine(cap: 4096);
      final big = 'x' * 5000;
      rig.legacy['big'] = big;
      expect(await a.read('big'), big);
      expect(rig.legacy['big'], big);
      expect(await recordFile('big').exists(), isFalse);
    });
  });

  group('generation fencing', () {
    test('stale fences are refused; fresh fences commit', () async {
      final a = engine();
      final b = engine();
      const absent = CacheFence.absent();
      expect(await a.fenceFor('k'), absent);
      final f1 = await a.writeFenced('k', 'v1', absent);
      expect(f1, isNotNull);
      expect(f1!.generation, 1);
      // A second writer holding the same stale absent fence loses.
      expect(await b.writeFenced('k', 'intruder', absent), isNull);
      expect(await a.read('k'), 'v1');
      // The current fence commits and advances the generation.
      final f2 = await b.writeFenced('k', 'v2', f1);
      expect(f2!.generation, 2);
      expect(await a.read('k'), 'v2');
      // Delete bumps the floor: fences from before the delete can
      // never match again (no resurrection by a stale worker).
      expect(await a.deleteChecked('k'), isTrue);
      final floorFence = await a.fenceFor('k');
      expect(floorFence.generation, 3);
      expect(floorFence.sha256, isNull);
      expect(await b.writeFenced('k', 'zombie', f2), isNull);
      expect(await a.read('k'), isNull);
      // A writer holding the post-delete fence may write fresh.
      final f4 = await b.writeFenced('k', 'reborn', floorFence);
      expect(f4!.generation, 4);
      expect(await a.read('k'), 'reborn');
    });

    test('deletion races a stale fenced write across engines', () async {
      final worker = engine();
      final foreground = engine();
      await foreground.write('hist', 'current');
      final workerFence = await worker.fenceFor('hist');
      // Logout lands while the worker still holds its fence.
      expect(await foreground.deleteChecked('hist'), isTrue);
      // The worker's late save is refused and recreates nothing.
      expect(await worker.writeFenced('hist', 'stale-snapshot', workerFence),
          isNull);
      expect(await foreground.read('hist'), isNull);
      expect(await recordFile('hist').exists(), isFalse);
    });
  });

  group('adversarial fixtures', () {
    Future<Uint8List> writeAndReadBytes(
        EncryptedFileCache cache, String key, String value) async {
      await cache.write(key, value);
      return await recordFile(key).readAsBytes();
    }

    test('header generation tamper is rejected', () async {
      final a = engine();
      final bytes = await writeAndReadBytes(a, 'k', 'payload');
      final text = utf8.decode(bytes, allowMalformed: true);
      final at = text.indexOf('"gen":1');
      expect(at, greaterThan(0));
      final mutated = Uint8List.fromList(bytes);
      mutated[at + 6] = '2'.codeUnitAt(0);
      await recordFile('k').writeAsBytes(mutated);
      expect(await a.read('k'), isNull);
    });

    test('trailing bytes are rejected', () async {
      final a = engine();
      final bytes = await writeAndReadBytes(a, 'k', 'payload');
      await recordFile('k')
          .writeAsBytes([...bytes, 0xDE, 0xAD, 0xBE, 0xEF]);
      expect(await a.read('k'), isNull);
    });

    test('truncation is rejected', () async {
      final a = engine();
      final bytes = await writeAndReadBytes(a, 'k', 'payload');
      await recordFile('k')
          .writeAsBytes(bytes.sublist(0, bytes.length - 5));
      expect(await a.read('k'), isNull);
    });

    test('chunk swap inside one record is rejected', () async {
      final a = engine();
      // Two chunks with different content.
      final value = '${'a' * 200000}${'b' * 200000}';
      final bytes = await writeAndReadBytes(a, 'k', value);
      final headerLen = (bytes[6] << 8) | bytes[7];
      var pos = 8 + headerLen;
      List<int> frameAt(int p) {
        final len = (bytes[p + 12] << 24) |
            (bytes[p + 13] << 16) |
            (bytes[p + 14] << 8) |
            bytes[p + 15];
        return bytes.sublist(p, p + 16 + len);
      }

      final frame1 = frameAt(pos);
      final frame2 = frameAt(pos + frame1.length);
      final seal = bytes.sublist(pos + frame1.length + frame2.length);
      final swapped = BytesBuilder()
        ..add(bytes.sublist(0, pos))
        ..add(frame2)
        ..add(frame1)
        ..add(seal);
      await recordFile('k').writeAsBytes(swapped.takeBytes());
      expect(await a.read('k'), isNull);
    });

    test('chunk substitution from an older generation is rejected',
        () async {
      final a = engine();
      final v1 = 'A' * 1000;
      final v2 = 'B' * 1000;
      final gen1 = await writeAndReadBytes(a, 'k', v1);
      final gen2 = await writeAndReadBytes(a, 'k', v2);
      int firstFrameEnd(Uint8List bytes) {
        final headerLen = (bytes[6] << 8) | bytes[7];
        final p = 8 + headerLen;
        final len = (bytes[p + 12] << 24) |
            (bytes[p + 13] << 16) |
            (bytes[p + 14] << 8) |
            bytes[p + 15];
        return p + 16 + len;
      }

      final spliced = BytesBuilder()
        ..add(gen2.sublist(0, 8 + ((gen2[6] << 8) | gen2[7])))
        ..add(gen1.sublist(
            8 + ((gen1[6] << 8) | gen1[7]), firstFrameEnd(gen1)))
        ..add(gen2.sublist(firstFrameEnd(gen2)));
      await recordFile('k').writeAsBytes(spliced.takeBytes());
      expect(await a.read('k'), isNull);
    });

    test('empty payload is authenticated, not a miss', () async {
      final a = engine();
      await a.write('empty', '');
      final got = await a.read('empty');
      expect(got, isNotNull);
      expect(got, '');
      // Tamper with the seal of the empty record: now it must read
      // as a miss — the empty payload had real authentication.
      final bytes = await recordFile('empty').readAsBytes();
      final mutated = Uint8List.fromList(bytes);
      mutated[mutated.length - 1] ^= 0xFF;
      await recordFile('empty').writeAsBytes(mutated);
      expect(await a.read('empty'), isNull);
    });

    test('garbage and zero-length records are misses, never throws',
        () async {
      final a = engine();
      await recordFile('junk').writeAsBytes(
          [0x54, 0x45, 0x46, 0x43, 2, 0, 0, 5, 1, 2, 3, 4, 5]);
      expect(await a.read('junk'), isNull);
      await recordFile('zero').writeAsBytes(const <int>[]);
      expect(await a.read('zero'), isNull);
    });
  });

  group('deletion hygiene', () {
    test('delete removes the record, its legacy copy, and its temps',
        () async {
      final a = engine();
      await a.write('k', 'v');
      final stem = crypto.sha256.convert(utf8.encode('k')).toString();
      final stray = File('${dir.path}/$stem.tmp-999');
      await stray.writeAsString('abandoned ciphertext');
      expect(await a.deleteChecked('k'), isTrue);
      expect(await recordFile('k').exists(), isFalse);
      expect(await stray.exists(), isFalse);
      expect(rig.legacy.containsKey('k'), isFalse);
    });

    test('a committed write sweeps temps abandoned for its key', () async {
      final a = engine();
      await a.write('k', 'v1');
      final stem = crypto.sha256.convert(utf8.encode('k')).toString();
      final stray = File('${dir.path}/$stem.tmp-4242');
      await stray.writeAsString('abandoned ciphertext');
      await a.write('k', 'v2');
      expect(await stray.exists(), isFalse);
      expect(await a.read('k'), 'v2');
    });
  });

  group('history store stale-worker fencing (real backend)', () {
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

    test(
        'a worker holding pre-commit state cannot overwrite the newer blob; '
        'it adopts disk truth and its next persist lands', () async {
      final cache = engine();
      const email = 'owner@example.com';
      const dayA = '2026-03-01';
      const dayB = '2026-03-02';
      final worker = wiredStore(cache);
      final foreground = wiredStore(cache);

      // The worker warms on the empty disk (fence: absent).
      await worker.warmFromDisk(currentEmail: email);
      // The foreground warms, captures day A, and persists (gen 1).
      await foreground.warmFromDisk(currentEmail: email);
      await foreground.mergeRefresh([
        const DailyBiometrics(date: dayA, restingHrBpm: 61),
      ]);
      // The worker now persists its own snapshot (day B only) with
      // its stale absent fence: refused. The disk keeps day A only.
      await worker.mergeRefresh([
        const DailyBiometrics(date: dayB, restingHrBpm: 62),
      ]);
      final checker1 = wiredStore(cache);
      await checker1.warmFromDisk(currentEmail: email);
      expect((await checker1.readDay(dayA))?.restingHrBpm, 61);
      expect(await checker1.readDay(dayB), isNull);
      // The refusal made the worker adopt the disk truth; its next
      // persist carries the refreshed fence and lands everything
      // it now holds — day A (adopted), day B (its own), day C.
      const dayC = '2026-03-03';
      await worker.mergeRefresh([
        const DailyBiometrics(date: dayC, restingHrBpm: 63),
      ]);
      final checker2 = wiredStore(cache);
      await checker2.warmFromDisk(currentEmail: email);
      expect((await checker2.readDay(dayA))?.restingHrBpm, 61);
      expect((await checker2.readDay(dayB))?.restingHrBpm, 62);
      expect((await checker2.readDay(dayC))?.restingHrBpm, 63);
    });

    test('logout wipe cannot be resurrected by a stale worker persist',
        () async {
      final cache = engine();
      const email = 'owner@example.com';
      const dayA = '2026-03-01';
      final worker = wiredStore(cache);
      final foreground = wiredStore(cache);
      await foreground.warmFromDisk(currentEmail: email);
      await foreground.mergeRefresh([
        const DailyBiometrics(date: dayA, restingHrBpm: 61),
      ]);
      await worker.warmFromDisk(currentEmail: email);
      // Logout wipes the disk blob.
      await foreground.clear();
      // The worker merges and persists from its stale state: the
      // fence refuses, and the wipe stands.
      await worker.mergeRefresh([
        const DailyBiometrics(date: dayA, restingHrBpm: 61),
      ]);
      final checker = wiredStore(cache);
      await checker.warmFromDisk(currentEmail: email);
      expect(await checker.readDay(dayA), isNull);
    });
  });
}
