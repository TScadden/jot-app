import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';

/// Marker-only tombstone tests for PR #411 (founder's fourth
/// review of 9de42e25). The guard patch made _diskState fail
/// closed on a marker with no floor — but _commitRecordLocked
/// never checked the marker, so the split state a failed delete
/// leaves behind (marker written first, floor write failed or
/// interrupted) was still committable: a writer holding a
/// pre-delete ABSENT fence passed the fence check (floor reads
/// as 0, no record) and resurrected the stale value over the
/// marker-only tombstone. The commit path now enforces the same
/// marker/floor consistency rule, under the same flock, on both
/// the inline and worker-isolate paths (they share
/// _commitRecordLocked).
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
    dir = await Directory.systemTemp.createTemp('efc_v5_test');
    rig = _Rig();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  EncryptedFileCache engine() => EncryptedFileCache.forTesting(
        legacyRead: rig.read,
        legacyWrite: rig.write,
        legacyDelete: rig.delete,
        directoryProvider: () async => dir,
      );

  String stem(String key) =>
      crypto.sha256.convert(utf8.encode(key)).toString();
  File recordFile(String key) => File('${dir.path}/${stem(key)}.efc');
  File genFile(String key) => File('${dir.path}/${stem(key)}.gen');
  File migFile(String key) => File('${dir.path}/${stem(key)}.mig');

  test('a stale absent fenced commit over a marker-only tombstone '
      'is refused; a delete repairs the pair', () async {
    // The split state, hand-crafted exactly as a failed delete
    // leaves it: marker durable, floor file absent.
    await migFile('k').writeAsString('1', flush: true);
    final a = engine();
    expect(
        await a.writeFenced('k', 'stale-legacy', const CacheFence.absent()),
        isNull);
    expect(await recordFile('k').exists(), isFalse);
    expect(await a.read('k'), isNull);
    // The delete completes the tombstone (marker + floor), after
    // which the floor fence — not the absent fence — commits.
    expect(await a.deleteChecked('k'), isTrue);
    expect(await genFile('k').readAsString(), '1');
    expect(
        await a.writeFenced('k', 'stale-legacy', const CacheFence.absent()),
        isNull);
    final f = await a.writeFenced('k', 'fresh', const CacheFence(1, null));
    expect(f!.generation, 2);
    expect(await a.read('k'), 'fresh');
  });

  test('a paused ordinary legacy migration loses to a marker-only '
      'tombstone (floor write blocked)', () async {
    rig.legacy['k'] = 'old-legacy';
    rig.failLegacyDeletes = true;
    rig.gateKey = 'k';
    rig.readGate = Completer<void>();
    final a = engine();
    final b = engine();
    final pending = a.read('k');
    await _until(() => rig.readsFor('k') == 1, 'legacy read to start');
    // While A's migration read is in flight (absent fence already
    // captured), B's logout delete runs with the floor path
    // blocked by a directory: the marker lands, the floor write
    // fails, the delete reports failure — the exact split state.
    await Directory(genFile('k').path).create();
    expect(await b.deleteChecked('k'), isFalse);
    expect(await migFile('k').exists(), isTrue);
    rig.readGate!.complete();
    // A's migration commit is refused over the marker-only
    // tombstone; the stale legacy value is never served.
    expect(await pending, isNull);
    expect(await recordFile('k').exists(), isFalse);
    expect(rig.legacy['k'], 'old-legacy');
    expect(await a.read('k'), isNull);
    // Unblock the floor path: the retried delete completes the
    // tombstone and the key stays dead to the legacy copy.
    await Directory(genFile('k').path).delete();
    expect(await b.deleteChecked('k'), isTrue);
    expect(await a.read('k'), isNull);
  });

  test('a failed delete preserves the old record', () async {
    final a = engine();
    await a.write('k', 'v1');
    expect(await a.read('k'), 'v1');
    // Block the floor path with a directory: the delete's
    // tombstone cannot complete (its floor write masquerades as
    // missing behind the directory), so the delete fails — and
    // the record must survive untouched.
    await genFile('k').delete();
    await Directory(genFile('k').path).create();
    expect(await a.deleteChecked('k'), isFalse);
    expect(await recordFile('k').exists(), isTrue);
    // Restore the floor: the record reads exactly as before, and
    // a retried delete now succeeds.
    await Directory(genFile('k').path).delete();
    await genFile('k').writeAsString('1', flush: true);
    expect(await a.read('k'), 'v1');
    expect(await a.deleteChecked('k'), isTrue);
    expect(await a.read('k'), isNull);
  });
}
