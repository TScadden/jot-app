import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/encrypted_file_cache.dart';

/// Recording in-memory stand-in for flutter_secure_storage: holds the
/// cache's data key and any legacy (pre-hotfix) values, and remembers
/// the largest value ever written through it — the OOM regression
/// assertion is that a large payload NEVER crosses this seam.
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

void main() {
  late Directory dir;
  late _Legacy legacy;
  late EncryptedFileCache cache;

  EncryptedFileCache buildCache() => EncryptedFileCache.forTesting(
        legacyRead: legacy.read,
        legacyWrite: legacy.write,
        legacyDelete: legacy.delete,
        directoryProvider: () async => dir,
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('efc_test');
    legacy = _Legacy();
    cache = buildCache();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  String recordName(String key) =>
      '${crypto.sha256.convert(utf8.encode(key))}.efc';

  Future<File> recordFile(String key) async =>
      File('${dir.path}/${recordName(key)}');

  /// Deterministic synthetic payload of an exact byte size.
  String payload(int bytes) {
    final unit = '{"d":"2026-01-01","hr":60,"spikes":[1,2,3]},';
    final sb = StringBuffer('[');
    while (sb.length < bytes - 1) {
      sb.write(unit);
    }
    final out = sb.toString();
    return out.substring(0, bytes - 1) + ']';
  }

  group('round trips', () {
    test('small value round-trips and is not plaintext on disk', () async {
      const value = '{"owner":"a@example.com","secret-history":"present"}';
      await cache.write('k1', value);
      expect(await cache.read('k1'), value);
      final bytes = await (await recordFile('k1')).readAsBytes();
      final asText = String.fromCharCodes(bytes);
      expect(asText.contains('secret-history'), isFalse);
      expect(asText.contains('a@example.com'), isFalse);
    });

    test('empty value round-trips', () async {
      await cache.write('k1', '');
      expect(await cache.read('k1'), '');
    });

    test('chunk-boundary sizes round-trip', () async {
      for (final size in [
        EncryptedFileCache.chunkBytes - 1,
        EncryptedFileCache.chunkBytes,
        EncryptedFileCache.chunkBytes + 1,
        EncryptedFileCache.chunkBytes * 2 + 123,
      ]) {
        final value = payload(size);
        await cache.write('k$size', value);
        expect(await cache.read('k$size'), value, reason: 'size $size');
      }
    });

    test('missing key reads as null, never throws', () async {
      expect(await cache.read('nope'), isNull);
    });

    test('cold restart: a fresh instance reads the committed record',
        () async {
      final value = payload(700000);
      await cache.write('k1', value);
      final cold = buildCache();
      expect(await cold.read('k1'), value);
    });
  });

  group('the OOM regression', () {
    test('an 8 MiB payload never crosses the legacy secure-storage seam',
        () async {
      final value = payload(8 * 1024 * 1024);
      await cache.write('big', value);
      expect(await cache.read('big'), value);
      // The data key is the only legacy write: ~44 Base64 chars.
      expect(legacy.maxWriteLength, lessThan(1024));
      final file = await recordFile('big');
      final size = await file.length();
      // Binary format: payload + per-chunk nonce/tag overhead only,
      // no Base64 inflation (which would be ~1.33x before the native
      // string copies that OOMed).
      expect(size, greaterThan(value.length));
      expect(size, lessThan((value.length * 1.05).round()));
    });
  });

  group('corruption and tamper fail closed and nonfatally', () {
    test('a flipped ciphertext byte reads as a miss', () async {
      await cache.write('k1', payload(1000));
      final file = await recordFile('k1');
      final bytes = await file.readAsBytes();
      bytes[bytes.length - 5] ^= 0xFF;
      await file.writeAsBytes(bytes, flush: true);
      expect(await cache.read('k1'), isNull);
    });

    test('a truncated record reads as a miss', () async {
      await cache.write('k1', payload(1000));
      final file = await recordFile('k1');
      final bytes = await file.readAsBytes();
      await file.writeAsBytes(bytes.sublist(0, bytes.length - 40),
          flush: true);
      expect(await cache.read('k1'), isNull);
    });

    test('a garbage file reads as a miss', () async {
      final file = await recordFile('k1');
      await file.writeAsString('not a cache record at all', flush: true);
      expect(await cache.read('k1'), isNull);
    });

    test('a record replayed under another key reads as a miss', () async {
      await cache.write('keyA', payload(5000));
      final a = await recordFile('keyA');
      final b = await recordFile('keyB');
      await a.copy(b.path);
      expect(await cache.read('keyB'), isNull);
      expect(await cache.read('keyA'), payload(5000));
    });

    test('losing the data key reads as a miss, never wrong data', () async {
      await cache.write('k1', payload(5000));
      legacy.values.remove(EncryptedFileCache.keyStorageKey);
      final cold = buildCache();
      expect(await cold.read('k1'), isNull);
    });
  });

  group('migration from the legacy secure store', () {
    test('a legacy value migrates on read and the legacy copy is '
        'deleted only after the verified commit', () async {
      final value = payload(600000);
      legacy.values['hist'] = value;
      expect(await cache.read('hist'), value);
      // Migrated: record exists, legacy copy gone.
      expect(await (await recordFile('hist')).exists(), isTrue);
      expect(legacy.values.containsKey('hist'), isFalse);
      // And the record serves the next read on its own.
      expect(await cache.read('hist'), value);
    });

    test('a failed migration keeps the legacy copy and still serves it',
        () async {
      final value = payload(5000);
      legacy.values['hist'] = value;
      // Sabotage the commit: a directory sits where the record file
      // must land, so the atomic rename can never succeed.
      await Directory('${dir.path}/${recordName('hist')}').create();
      expect(await cache.read('hist'), value);
      expect(legacy.values['hist'], value);
    });

    test('a plain write supersedes and then removes the legacy copy',
        () async {
      legacy.values['hist'] = payload(4000);
      final fresh = payload(9000);
      await cache.write('hist', fresh);
      expect(await cache.read('hist'), fresh);
      expect(legacy.values.containsKey('hist'), isFalse);
    });
  });

  group('write safety', () {
    test('an oversize write fails soft and the prior record survives',
        () async {
      final capped = EncryptedFileCache.forTesting(
        legacyRead: legacy.read,
        legacyWrite: legacy.write,
        legacyDelete: legacy.delete,
        directoryProvider: () async => dir,
        maxValueBytesOverride: 1024 * 1024,
      );
      final good = payload(2000);
      await capped.write('k1', good);
      await capped.write('k1', payload(2 * 1024 * 1024)); // refused
      expect(await capped.read('k1'), good);
    });

    test('concurrent writes to one key never tear the record', () async {
      final values = [for (var i = 0; i < 12; i++) payload(300000 + i)];
      await Future.wait([for (final v in values) cache.write('k1', v)]);
      final winner = await cache.read('k1');
      expect(values.contains(winner), isTrue);
    });

    test('reads racing writes return a whole value or a miss', () async {
      final v1 = payload(300000);
      final v2 = payload(400000);
      await cache.write('k1', v1);
      final reads = <Future<String?>>[];
      final writes = <Future<void>>[];
      for (var i = 0; i < 10; i++) {
        writes.add(cache.write('k1', i.isEven ? v1 : v2));
        reads.add(cache.read('k1'));
      }
      final results = await Future.wait(reads);
      await Future.wait(writes);
      for (final r in results) {
        expect(r == null || r == v1 || r == v2, isTrue);
      }
      final settled = await cache.read('k1');
      expect(settled == v1 || settled == v2, isTrue);
    });

    test('delete removes the record and any legacy copy', () async {
      await cache.write('k1', payload(3000));
      legacy.values['k1'] = 'stale legacy';
      await cache.delete('k1');
      expect(await (await recordFile('k1')).exists(), isFalse);
      expect(legacy.values.containsKey('k1'), isFalse);
      expect(await cache.read('k1'), isNull);
    });
  });
}
