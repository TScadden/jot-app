import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';

/// Final guard-patch tests for PR #411 (founder's third review of
/// ee65e6f5). Two residuals:
///
/// (1) The generation floor is now STRICT in every mutation and
/// in every snapshot: a stale absent fence can no longer commit
/// over a damaged tombstone, and a durable deletion floor over a
/// surviving record (unlink failed / crash between tombstone and
/// unlink) makes the record logically deleted — its value is
/// never served and its fence is never granted. Marker/floor
/// inconsistency fails closed. The oversize-legacy serve is
/// re-validated after the in-flight read.
///
/// (2) Stores never acquire a fence for a payload after the fact:
/// HeartDataCache.persist refuses when no owner-validated
/// snapshot fence exists (it used to query the current fence
/// after building the payload — a switch landing in between
/// handed the stale payload the new owner's fence); the
/// post-delete re-snapshot helpers adopt a fence only for the
/// post-delete state; and the history store's adoption assigns
/// the snapshot fence only after the final stamp check, so a
/// session switch mid-adoption leaves the fence untouched.
class _Rig {
  final Map<String, String> legacy = {};
  final Map<String, int> readsByKey = {};
  bool failLegacyDeletes = false;
  String? gateKey;
  Completer<void>? readGate;

  int readsFor(String key) => readsByKey[key] ?? 0;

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

void main() {
  late Directory dir;
  late _Rig rig;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('efc_v4_test');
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
  String shaOf(String v) => crypto.sha256.convert(utf8.encode(v)).toString();

  group('(1) strict floor in mutations and snapshots', () {
    test('a durable deletion floor over a surviving record hides it '
        'and retires its fence', () async {
      final a = engine();
      final f1 = await a.writeFenced('k', 'v1', const CacheFence.absent());
      expect(f1!.generation, 1);
      // The crash state: the delete's tombstone (floor 2 + marker)
      // is durable, but the record unlink never landed.
      await genFile('k').writeAsString('2', flush: true);
      expect(await recordFile('k').exists(), isTrue);
      // The value is never served...
      expect(await a.read('k'), isNull);
      // ...its snapshot carries the FLOOR fence, never the dead
      // record's...
      final snap = await a.readSnapshot('k');
      expect(snap, isNotNull);
      expect(snap!.value, isNull);
      expect(snap.fence, const CacheFence(2, null));
      // ...a writer holding the dead record's fence is refused...
      expect(await a.writeFenced('k', 'zombie', f1), isNull);
      expect(await recordFile('k').exists(), isTrue);
      // ...and the floor fence commits the next generation.
      final f3 = await a.writeFenced('k', 'reborn', snap.fence);
      expect(f3!.generation, 3);
      expect(await a.read('k'), 'reborn');
    });

    test('a corrupted floor refuses every mutation and fails reads '
        'closed, destroying nothing', () async {
      final a = engine();
      await a.write('k', 'v1');
      await genFile('k').writeAsString('junk', flush: true);
      expect(await a.readSnapshot('k'), isNull);
      expect(await a.read('k'), isNull);
      expect(
          await a.writeFenced('k', 'v2', CacheFence(1, shaOf('v1'))),
          isNull);
      expect(await a.writeFenced('k', 'v2', const CacheFence.absent()),
          isNull);
      expect(await a.deleteChecked('k'), isFalse);
      // Nothing was destroyed: the record is still on disk, and
      // repairing the floor restores service exactly.
      expect(await recordFile('k').exists(), isTrue);
      await genFile('k').writeAsString('1', flush: true);
      expect(await a.read('k'), 'v1');
      // A negative floor is malformed too, not small.
      await genFile('k').writeAsString('-3', flush: true);
      expect(await a.readSnapshot('k'), isNull);
      expect(await a.deleteChecked('k'), isFalse);
    });

    test('a marker with no floor is inconsistent metadata: no '
        'snapshot, and the legacy copy is never served', () async {
      rig.legacy['k'] = 'old-legacy';
      await migFile('k').writeAsString('1', flush: true);
      final a = engine();
      expect(await a.readSnapshot('k'), isNull);
      expect(await a.read('k'), isNull);
      expect(rig.legacy['k'], 'old-legacy');
    });

    test('a paused oversize legacy read loses to a logout landing '
        'mid-read', () async {
      final big = 'x' * 5000;
      rig.legacy['big'] = big;
      rig.failLegacyDeletes = true;
      rig.gateKey = 'big';
      rig.readGate = Completer<void>();
      final a = engine(cap: 4096);
      final b = engine(cap: 4096);
      final pending = a.read('big');
      await _until(() => rig.readsFor('big') == 1, 'legacy read to start');
      // The legacy read is in flight (value already captured by
      // the rig). The logout lands: tombstone first, legacy
      // delete failing behind it.
      expect(await b.deleteChecked('big'), isTrue);
      rig.readGate!.complete();
      // The stale oversize value is never served.
      expect(await pending, isNull);
      expect(rig.legacy['big'], big);
      expect(await a.read('big'), isNull);
    });
  });

  group('(2) stores never acquire a fence after the fact', () {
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
    });

    test('heart: a never-warmed persist cannot borrow the next '
        'owner\'s fence', () async {
      final cache = engine();
      wireHeart(cache);
      final heart = HeartDataCache.instance;
      // Owner A's session loads data and gets ready to persist —
      // but this instance never warmed, so it holds NO
      // owner-validated fence.
      heart.apply('2026-03-01', [
        const HrSample(timeMs: 1000, bpm: 60),
      ], ownerEmail: 'a@example.com');
      // The switch lands first: owner B's engine commits B's blob.
      final blobB = jsonEncode({
        'ownerEmail': 'b@example.com',
        'dateStr': '2026-03-02',
        'fetchedAt': null,
        'samples': [
          {'t': 5000, 'bpm': 70},
        ],
      });
      await cache.write(HeartDataCache.storageKey, blobB);
      // A's persist must be refused — the old code queried the
      // current fence at this point and committed A's payload
      // over B's blob with B's own fence.
      await heart.persist();
      expect(await cache.read(HeartDataCache.storageKey), blobB);
      // Recovery is the ordinary path: its own clear re-establishes
      // a validated post-delete fence, and persisting works again.
      await heart.clear();
      heart.apply('2026-03-01', [
        const HrSample(timeMs: 1000, bpm: 60),
      ], ownerEmail: 'a@example.com');
      await heart.persist();
      final landed =
          await cache.read(HeartDataCache.storageKeyFor('a@example.com'));
      expect(landed, isNotNull);
      expect(landed, isNot(blobB));
      expect(await cache.read(HeartDataCache.storageKey), blobB,
          reason: 'A signing out and saving again leaves B\'s blob alone');
    });

    test('history: an adoption rejected by a mid-flight account '
        'switch leaves the fence untouched', () async {
      final cache = engine();
      const owner1 = 'one@example.com';
      const owner2 = 'two@example.com';
      const dayA = '2026-03-01';
      const dayB = '2026-03-02';
      const dayC = '2026-03-03';

      HealthHistoryStore wired({
        Future<({String? value, CacheFence fence})?> Function(String)?
            snapshotFor,
      }) {
        final store = HealthHistoryStore.testInstance();
        store.debugSetStore(
          read: cache.read,
          write: cache.write,
          delete: cache.delete,
          fenceFor: cache.fenceFor,
          writeFenced: cache.writeFenced,
          snapshotFor: snapshotFor ?? cache.readSnapshot,
        );
        return store;
      }

      final foreground = wired();
      foreground.debugReset();
      await foreground.warmFromDisk(currentEmail: owner1);
      await foreground.mergeRefresh([
        const DailyBiometrics(date: dayA, restingHrBpm: 61),
      ]);
      final worker = wired();
      worker.debugReset();
      await worker.warmFromDisk(currentEmail: owner1);
      // Foreground commits generation 2.
      await foreground.mergeRefresh([
        const DailyBiometrics(date: dayB, restingHrBpm: 62),
      ]);
      // The worker starts adopting generation 2 — and the account
      // switch lands while its snapshot is in flight. Re-wire the
      // worker's snapshot seam to the gated one without resetting
      // its state.
      worker.debugSetStore(
        read: cache.read,
        write: cache.write,
        delete: cache.delete,
        fenceFor: cache.fenceFor,
        writeFenced: cache.writeFenced,
        snapshotFor: (key) async {
          final snap = await cache.readSnapshot(key);
          worker.bindToAccount(owner2);
          return snap;
        },
      );
      await worker.refreshFromDiskIfChanged();
      // Restore the plain seam for the persist attempt.
      worker.debugSetStore(
        read: cache.read,
        write: cache.write,
        delete: cache.delete,
        fenceFor: cache.fenceFor,
        writeFenced: cache.writeFenced,
        snapshotFor: cache.readSnapshot,
      );
      // The store now serves owner2's session, but its fence must
      // still be generation 1's — the rejected adoption may not
      // have armed it with generation 2's fence. Its persist of
      // the switched session's data is therefore refused, and
      // owner1's blob stands untouched.
      await worker.mergeRefresh([
        const DailyBiometrics(date: dayC, restingHrBpm: 63),
      ]);
      final checker = wired();
      checker.debugReset();
      await checker.warmFromDisk(currentEmail: owner1);
      expect((await checker.readDay(dayA))?.restingHrBpm, 61);
      expect((await checker.readDay(dayB))?.restingHrBpm, 62);
      expect(await checker.readDay(dayC), isNull);
    });
  });
}
