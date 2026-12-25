import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Encrypted file cache for LARGE derived payloads (Dec 25, 2026 hotfix).
///
/// Why this exists: builds 100321 and 100325 OOM-crashed in the
/// foreground inside flutter_secure_storage's native write path
/// (`FlutterSecureStorage.writeUnsafe` -> `Base64.encodeToString`,
/// deobfuscated from the shipped AABs' own R8 mappings). The plugin
/// encrypts and Base64-encodes the ENTIRE value in one native string
/// on every write, so any store that persists a whole-history JSON
/// blob through it carries an allocation that grows with the user's
/// history until the write kills the app. The high-risk stores
/// (health history, heart cache, home cache, labs cache) now persist
/// through this cache instead. Credentials and small secrets stay in
/// flutter_secure_storage, whose values are tiny.
///
/// Design, against the founder's constraints:
/// - Authenticated encryption at rest. Payloads are AES-256-GCM
///   encrypted in bounded 256 KiB chunks. The data key is 32 random
///   bytes held ONLY in flutter_secure_storage (Keystore-backed; a
///   ~44-character Base64 write, nowhere near the OOM mechanism).
///   No plaintext ever touches disk. No Base64 anywhere: the on-disk
///   format is binary.
/// - Chunk binding. Every chunk's GCM additional authenticated data
///   binds the storage key, the chunk index, the chunk count, and
///   the total plaintext length, so chunks cannot be replayed across
///   keys, reordered, or truncated without detection. A SHA-256 of
///   the full plaintext rides in the (length-prefixed) header and is
///   verified after assembly.
/// - Atomic replace. A write goes to a unique temp file in the same
///   directory, is flushed and closed, then renamed over the record.
///   Readers only ever open the committed record, so a concurrent
///   reader (another engine, a racing refresh) sees the old complete
///   value or the new complete value, never a torn one. Per-key
///   operations are serialized in-process on a future chain;
///   cross-process, last-writer-wins, matching the SharedPreferences
///   semantics this replaces.
/// - Safe migration. Legacy secure-storage values migrate lazily:
///   a read that finds no record falls back to the legacy value,
///   writes it through this cache, re-reads and hash-verifies the
///   committed record, and only then deletes the legacy copy. Any
///   failure keeps the legacy copy and returns its value — the old
///   copy is retained until a verified commit exists, on both the
///   read-migration path and the plain write path.
/// - Nonfatal everything. Corrupt, tampered, oversize, missing, or
///   IO-failed records read as a cache miss (null) and never throw
///   into callers' load paths; failed writes leave the previous
///   committed record untouched. Owner/session fencing is unchanged:
///   it lives in the payloads and the owning stores, exactly as
///   before, and logout/account-deletion deletes route here through
///   the same per-key delete the stores already call.
/// - No backup/transfer. Records live in their own directory, which
///   the app's Android backup and data-extraction rules exclude
///   (same treatment as the secure-storage prefs themselves), and
///   the data key never leaves Keystore-backed storage.
///
/// A hard sanity cap ([maxValueBytes], 256 MiB) refuses pathological
/// writes without trimming anything: history is never capped,
/// dropped, or summarized by this layer; a refused write fails soft
/// and the previous record stays authoritative.
class EncryptedFileCache {
  static const String keyStorageKey = 'encrypted_file_cache_key_v1';
  static const String directoryName = 'encrypted-file-cache-v1';
  static const int chunkBytes = 256 * 1024;
  static const int maxValueBytes = 256 * 1024 * 1024;
  static const List<int> _magic = [0x54, 0x45, 0x46, 0x43]; // 'TEFC'
  static const int _formatVersion = 1;
  static const int _nonceBytes = 12;
  static const int _macBytes = 16;

  static final EncryptedFileCache instance = EncryptedFileCache._();

  EncryptedFileCache._()
      : _legacyRead = ((key) => const FlutterSecureStorage().read(key: key)),
        _legacyWrite = ((key, value) =>
            const FlutterSecureStorage().write(key: key, value: value)),
        _legacyDelete =
            ((key) => const FlutterSecureStorage().delete(key: key)),
        _directoryProvider = _defaultDirectory,
        maxValueBytesLimit = maxValueBytes;

  /// Test seam: in-memory legacy store + a temp directory.
  EncryptedFileCache.forTesting({
    required Future<String?> Function(String key) legacyRead,
    required Future<void> Function(String key, String value) legacyWrite,
    required Future<void> Function(String key) legacyDelete,
    required Future<Directory> Function() directoryProvider,
    int maxValueBytesOverride = maxValueBytes,
  })  : _legacyRead = legacyRead,
        _legacyWrite = legacyWrite,
        _legacyDelete = legacyDelete,
        _directoryProvider = directoryProvider,
        maxValueBytesLimit = maxValueBytesOverride;

  final Future<String?> Function(String key) _legacyRead;
  final Future<void> Function(String key, String value) _legacyWrite;
  final Future<void> Function(String key) _legacyDelete;
  final Future<Directory> Function() _directoryProvider;

  /// The active sanity cap (see [maxValueBytes]); overridable only
  /// in tests so the fence can be exercised with small payloads.
  final int maxValueBytesLimit;

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/$directoryName');
  }

  final AesGcm _algorithm = AesGcm.with256bits();
  final Random _random = Random.secure();
  Future<SecretKey>? _keyFuture;
  Future<Directory>? _dirFuture;
  final Map<String, Future<void>> _chains = {};

  /// Test mode, enabled only by test/flutter_test_config.dart (the
  /// HcCoverageStore precedent): the singleton's records live in an
  /// in-memory map instead of encrypted files. Unit and widget tests
  /// have no path_provider plugin and run fake-async clocks that
  /// real file IO cannot advance, so the shared-disk semantics the
  /// flutter_secure_storage mock used to give these stores are
  /// provided by this map — shared by every store instance in the
  /// process (the patterns suites' foreground / worker pair still
  /// share one "disk"), with the legacy seam left on the (mocked)
  /// secure storage so migration is still exercised. Only the
  /// singleton honors the override; forTesting instances always use
  /// real files. Production never sets this.
  Map<String, String>? _inMemoryRecordsOverride;

  @visibleForTesting
  static void debugUseInMemoryRecords() =>
      instance._inMemoryRecordsOverride = <String, String>{};

  @visibleForTesting
  static void debugClearInMemoryRecords() =>
      instance._inMemoryRecordsOverride = null;

  // ------------------------------------------------------------------
  // Public seam — same signatures the stores already inject.
  // ------------------------------------------------------------------

  /// All three operations are fail-soft, matching the contract the
  /// owning stores already assume: a failed read is a cache miss, a
  /// failed write leaves the previous committed record (or the
  /// legacy copy) authoritative, and nothing here ever throws into
  /// a load, persist, or logout path.
  Future<String?> read(String key) async {
    try {
      return await _serialize(key, () => _read(key));
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String key, String value) async {
    try {
      await _serialize(key, () => _writeVerified(key, value));
    } catch (_) {}
  }

  Future<void> delete(String key) async {
    try {
      await _serialize(key, () => _delete(key));
    } catch (_) {}
  }

  // ------------------------------------------------------------------
  // Serialization per key (in-process). Cross-process atomicity comes
  // from rename-replace; see the class doc.
  // ------------------------------------------------------------------

  Future<T> _serialize<T>(String key, Future<T> Function() op) {
    final tail = _chains[key] ?? Future<void>.value();
    final result = tail.then((_) => op());
    _chains[key] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  // ------------------------------------------------------------------
  // Key + directory management.
  // ------------------------------------------------------------------

  Future<SecretKey> _dataKey() {
    return _keyFuture ??= _loadOrCreateKey();
  }

  Future<SecretKey> _loadOrCreateKey() async {
    final stored = await _legacyRead(keyStorageKey);
    if (stored != null) {
      try {
        final bytes = base64Decode(stored);
        if (bytes.length == 32) {
          return SecretKey(bytes);
        }
      } catch (_) {
        // Malformed key material: fall through and replace it. Any
        // records sealed under the lost key read as misses (their
        // GCM tags fail closed), the same end state as a Keystore
        // reset under the old store — never wrong data.
      }
    }
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    await _legacyWrite(keyStorageKey, base64Encode(bytes));
    return SecretKey(bytes);
  }

  Future<Directory> _directory() {
    return _dirFuture ??= _directoryProvider().then((dir) async {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    });
  }

  Future<File> _recordFile(String key) async {
    final dir = await _directory();
    final name = crypto.sha256.convert(utf8.encode(key)).toString();
    return File('${dir.path}/$name.efc');
  }

  // ------------------------------------------------------------------
  // Read path, with lazy verified migration from the legacy store.
  // ------------------------------------------------------------------

  Future<String?> _read(String key) async {
    final mem = _inMemoryRecordsOverride;
    if (mem != null) {
      final hit = mem[key];
      if (hit != null) return hit;
      String? legacy;
      try {
        legacy = await _legacyRead(key);
      } catch (_) {
        legacy = null;
      }
      if (legacy == null) return null;
      try {
        await _writeVerified(key, legacy);
      } catch (_) {}
      return legacy;
    }
    final file = await _recordFile(key);
    if (await file.exists()) {
      final value = await _readRecord(key, file);
      if (value != null) return value;
      // Corrupt/tampered record: fall through to any legacy copy
      // before declaring a miss.
    }
    String? legacy;
    try {
      legacy = await _legacyRead(key);
    } catch (_) {
      legacy = null;
    }
    if (legacy == null) return null;
    // Migrate lazily. _writeVerified re-reads and hash-verifies the
    // committed record before the legacy copy is deleted; on any
    // failure the legacy copy stays and still serves this read.
    try {
      await _writeVerified(key, legacy);
    } catch (_) {
      // Migration is best-effort per read; the legacy value below is
      // authoritative until a verified commit lands.
    }
    return legacy;
  }

  /// RandomAccessFile.read may return short counts; loop to fill.
  Future<Uint8List> _readExact(RandomAccessFile raf, int n) async {
    final out = Uint8List(n);
    var offset = 0;
    while (offset < n) {
      final chunk = await raf.read(n - offset);
      if (chunk.isEmpty) break;
      out.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return offset == n ? out : Uint8List.sublistView(out, 0, offset);
  }

  Future<String?> _readRecord(String key, File file) async {
    try {
      final secretKey = await _dataKey();
      final raf = await file.open();
      try {
        final length = await raf.length();
        if (length < 8) return null;
        final head = await _readExact(raf, 8);
        if (!_magicOk(head)) return null;
        final headerLen = (head[6] << 8) | head[7];
        if (headerLen <= 0 || headerLen > 65536) return null;
        final headerBytes = await _readExact(raf, headerLen);
        final header = jsonDecode(utf8.decode(headerBytes));
        if (header is! Map<String, dynamic>) return null;
        if (header['v'] != _formatVersion) return null;
        final plainBytes = header['plainBytes'];
        final chunkCount = header['chunks'];
        final expectedSha = header['plainSha256'];
        if (plainBytes is! int || chunkCount is! int || expectedSha is! String) {
          return null;
        }
        if (plainBytes < 0 || plainBytes > maxValueBytesLimit) return null;
        if (chunkCount !=
            (plainBytes == 0 ? 0 : (plainBytes + chunkBytes - 1) ~/ chunkBytes)) {
          return null;
        }
        final builder = BytesBuilder(copy: false);
        for (var i = 0; i < chunkCount; i++) {
          final nonce = await _readExact(raf, _nonceBytes);
          if (nonce.length != _nonceBytes) return null;
          final lenBytes = await _readExact(raf, 4);
          if (lenBytes.length != 4) return null;
          final ctLen = (lenBytes[0] << 24) |
              (lenBytes[1] << 16) |
              (lenBytes[2] << 8) |
              lenBytes[3];
          if (ctLen < _macBytes || ctLen > chunkBytes + _macBytes) {
            return null;
          }
          final ctAndMac = await _readExact(raf, ctLen);
          if (ctAndMac.length != ctLen) return null;
          final cipherText = ctAndMac.sublist(0, ctLen - _macBytes);
          final mac = Mac(ctAndMac.sublist(ctLen - _macBytes));
          final clear = await _algorithm.decrypt(
            SecretBox(cipherText, nonce: nonce, mac: mac),
            secretKey: secretKey,
            aad: _aad(key, i, chunkCount, plainBytes),
          );
          builder.add(clear);
        }
        final bytes = builder.takeBytes();
        if (bytes.length != plainBytes) return null;
        if (crypto.sha256.convert(bytes).toString() != expectedSha) {
          return null;
        }
        return utf8.decode(bytes);
      } finally {
        await raf.close();
      }
    } catch (_) {
      // Tamper, truncation, IO failure, key loss: a cache miss,
      // never an exception in a load path.
      return null;
    }
  }

  // ------------------------------------------------------------------
  // Write path: chunked encrypt -> temp file -> verify -> rename ->
  // legacy cleanup. The previous committed record is untouched until
  // the rename; the legacy copy is deleted only after the new record
  // re-reads and hash-verifies.
  // ------------------------------------------------------------------

  Future<void> _writeVerified(String key, String value) async {
    final plain = utf8.encode(value);
    if (plain.length > maxValueBytesLimit) {
      // Sanity fence only — nothing is trimmed or summarized; the
      // write fails soft and the previous record stays authoritative.
      throw const FileSystemException('encrypted cache value too large');
    }
    final mem = _inMemoryRecordsOverride;
    if (mem != null) {
      mem[key] = value;
      if (mem[key] != value) {
        throw const FileSystemException('encrypted cache verify failed');
      }
      try {
        await _legacyDelete(key);
      } catch (_) {}
      return;
    }
    final secretKey = await _dataKey();
    final file = await _recordFile(key);
    final dir = await _directory();
    final stem = file.path.substring(0, file.path.length - 4);
    final tmp = File(
        '$stem.tmp-${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(1 << 30)}');
    final chunkCount =
        plain.isEmpty ? 0 : (plain.length + chunkBytes - 1) ~/ chunkBytes;
    final header = jsonEncode({
      'v': _formatVersion,
      'plainBytes': plain.length,
      'plainSha256': crypto.sha256.convert(plain).toString(),
      'chunks': chunkCount,
      'chunkBytes': chunkBytes,
    });
    final headerBytes = utf8.encode(header);
    RandomAccessFile? raf;
    try {
      raf = await tmp.open(mode: FileMode.write);
      await raf.writeFrom(_magic);
      await raf.writeFrom([_formatVersion, 0]);
      await raf
          .writeFrom([(headerBytes.length >> 8) & 0xFF, headerBytes.length & 0xFF]);
      await raf.writeFrom(headerBytes);
      for (var i = 0; i < chunkCount; i++) {
        final start = i * chunkBytes;
        final end =
            start + chunkBytes > plain.length ? plain.length : start + chunkBytes;
        final chunk = Uint8List.sublistView(plain, start, end);
        final nonce = List<int>.generate(_nonceBytes, (_) => _random.nextInt(256));
        final box = await _algorithm.encrypt(
          chunk,
          secretKey: secretKey,
          nonce: nonce,
          aad: _aad(key, i, chunkCount, plain.length),
        );
        final ct = box.cipherText;
        final macBytes = box.mac.bytes;
        final ctLen = ct.length + macBytes.length;
        await raf.writeFrom(nonce);
        await raf.writeFrom([
          (ctLen >> 24) & 0xFF,
          (ctLen >> 16) & 0xFF,
          (ctLen >> 8) & 0xFF,
          ctLen & 0xFF,
        ]);
        await raf.writeFrom(ct);
        await raf.writeFrom(macBytes);
      }
      // flush() is an fsync: the record is durable before it is
      // verified and renamed over the previous one.
      await raf.flush();
      await raf.close();
      raf = null;
      // Verify before commit: re-read the temp record end to end and
      // require an exact round-trip of the value being written.
      final check = await _readRecord(key, tmp);
      if (check != value) {
        throw const FileSystemException('encrypted cache verify failed');
      }
      await tmp.rename(file.path);
    } catch (_) {
      try {
        await raf?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
    // The new record is committed and verified; any legacy copy of
    // this key is now stale and is removed (best-effort — a leftover
    // legacy copy is shadowed by the record on every future read).
    try {
      await _legacyDelete(key);
    } catch (_) {}
    // Opportunistic sweep of temp files abandoned by crashed
    // writers — only ones at least an hour old, so a live writer in
    // another engine is never swept mid-write.
    try {
      final cutoff = DateTime.now().subtract(const Duration(hours: 1));
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.startsWith('$stem.tmp-')) {
          try {
            final stat = await entity.stat();
            if (stat.modified.isBefore(cutoff)) await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> _delete(String key) async {
    final mem = _inMemoryRecordsOverride;
    if (mem != null) {
      mem.remove(key);
      try {
        await _legacyDelete(key);
      } catch (_) {}
      return;
    }
    final file = await _recordFile(key);
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
    try {
      await _legacyDelete(key);
    } catch (_) {}
  }

  // ------------------------------------------------------------------

  bool _magicOk(Uint8List head) {
    if (head.length < 8) return false;
    for (var i = 0; i < 4; i++) {
      if (head[i] != _magic[i]) return false;
    }
    return head[4] == _formatVersion;
  }

  List<int> _aad(String key, int index, int chunkCount, int totalBytes) {
    final keyBytes = utf8.encode(key);
    final out = BytesBuilder(copy: false);
    out.add(utf8.encode('tabs-efc-v1'));
    out.addByte(0);
    out.add(keyBytes);
    out.addByte(0);
    out.add([
      (index >> 24) & 0xFF,
      (index >> 16) & 0xFF,
      (index >> 8) & 0xFF,
      index & 0xFF,
      (chunkCount >> 24) & 0xFF,
      (chunkCount >> 16) & 0xFF,
      (chunkCount >> 8) & 0xFF,
      chunkCount & 0xFF,
    ]);
    final t = ByteData(8)..setUint64(0, totalBytes);
    out.add(t.buffer.asUint8List());
    return out.takeBytes();
  }
}
