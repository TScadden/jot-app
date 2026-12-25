import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// A point-in-time identity of a cache record: its generation and
/// the SHA-256 of its plaintext. A fenced write
/// ([EncryptedFileCache.writeFenced]) commits only when the record
/// on disk still carries exactly this fence, which is what stops a
/// stale worker (an engine holding pre-delete or pre-refresh state)
/// from overwriting newer data or resurrecting a wiped record.
/// The absent fence (generation 0, no digest) describes "no record
/// and no deletion floor"; a deleted record leaves a fence with a
/// generation and a null digest, so fences captured before a delete
/// can never match again.
class CacheFence {
  final int generation;
  final String? sha256;

  const CacheFence(this.generation, this.sha256);
  const CacheFence.absent()
      : generation = 0,
        sha256 = null;

  bool get isAbsent => generation == 0 && sha256 == null;

  @override
  bool operator ==(Object other) =>
      other is CacheFence &&
      other.generation == generation &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(generation, sha256);

  @override
  String toString() => 'CacheFence(gen $generation, sha ${sha256 ?? 'none'})';
}

/// Encrypted file cache for LARGE derived payloads (Dec 25, 2026
/// hotfix; format v2 hardened the same day after founder review).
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
/// Design:
/// - Authenticated encryption at rest. Payloads are AES-256-GCM
///   encrypted in bounded 256 KiB chunks. The data key is 32 random
///   bytes held ONLY in flutter_secure_storage (Keystore-backed; a
///   ~44-character Base64 write, nowhere near the OOM mechanism).
///   No plaintext ever touches disk. No Base64 anywhere in the
///   record format: it is binary.
/// - Cross-engine safety. Two app engines (foreground + worker) can
///   hold cache instances at once, so per-instance state is never
///   trusted for coordination: key creation, writes, deletes, and
///   migrations serialize across engines on an OS file lock
///   (RandomAccessFile.lock on a lock file in the cache directory).
///   Key creation additionally settles by re-reading secure storage
///   under that lock and adopting whatever key actually landed, and
///   every record header carries the key's id, so a record sealed
///   under a key that lost a first-run race is detected (and the
///   settled key re-fetched once) instead of silently garbling.
///   A failed key load is never cached: the next operation retries,
///   so a transient secure-storage failure recovers.
/// - Generation fencing. Every record carries a monotonically
///   increasing generation; the generation floor survives deletion
///   in a tiny sidecar file. [fenceFor] snapshots a record's fence
///   and [writeFenced] commits only if the fence still matches —
///   a stale worker's write after a refresh or a logout wipe is
///   refused instead of landing. Plain [write] keeps the old
///   last-writer-wins semantics for the simple UI caches.
/// - Authenticated format (v2). The header (key id, generation,
///   chunk count/size, plaintext length, plaintext SHA-256) is
///   bound into every chunk's GCM AAD together with the storage
///   key and chunk index, and a final seal block — a GCM encryption
///   of the empty string whose AAD is the header itself —
///   authenticates the header and the totals, including for a
///   zero-length payload (which has no chunks to authenticate it).
///   Readers require the file to end exactly at the seal: trailing
///   bytes, truncation, chunk substitution across generations, and
///   header edits all fail closed as cache misses.
/// - Streaming, bounded memory. Writes measure the value in one
///   chunked pass (UTF-8 length + SHA-256 over ~128 Ki code-unit
///   pieces, never a full byte copy) and encrypt in a second
///   chunked pass; commit verification re-reads the temp record
///   hash-only, without assembling the plaintext. Reads decrypt,
///   hash, and UTF-8-decode in one streaming pass — the only full
///   copy is the String the caller asked for. Payloads past
///   512 KiB run their file work in a separate isolate
///   (Isolate.run) so Home sync does not pay the crypto cost on the
///   UI isolate; the OS lock keeps that safe. The size cap
///   (32 MiB — two orders of magnitude above a dense decade of
///   history, and a plausible bound for a phone heap) is checked
///   on the string length before any encoding (UTF-8 bytes are
///   never fewer than UTF-16 code units) and again mid-stream on
///   exact bytes; a refused write fails soft, reports failure
///   through the fenced API, and deletes nothing.
/// - Atomic replace. A write goes to a unique temp file in the
///   same directory, is flushed (fsync), hash-verified, then
///   renamed over the record. Readers only ever open the committed
///   record, so a concurrent reader sees the old complete value or
///   the new complete value, never a torn one.
/// - Safe migration. Legacy secure-storage values migrate lazily:
///   a read that finds no record falls back to the legacy value,
///   commits it through this cache, and only then is the legacy
///   copy deleted. A per-key "migrated" marker is created at every
///   verified commit, BEFORE the legacy delete is attempted: if
///   that delete ever fails, the marker stops a later read (after
///   the record itself is wiped at logout, say) from resurrecting
///   the stale legacy copy. An oversize legacy value (past the
///   cap) is served in place and never migrated or deleted — this
///   layer never destroys history it cannot re-commit. Migration
///   failure keeps and serves the legacy value.
/// - Honest deletion. [deleteChecked] removes the record under
///   the lock, verifies the file is actually gone (one retry),
///   bumps the generation floor, sweeps the key's abandoned temp
///   files, and reports whether the record is gone. While the
///   lock is held, any temp file for the key is by definition
///   abandoned, so the sweep is unconditional there.
/// - Nonfatal reads/writes. Corrupt, tampered, oversize, missing,
///   or IO-failed records read as a cache miss (null) and never
///   throw into callers' load paths; failed writes leave the
///   previous committed record untouched. Owner/session fencing
///   lives in the payloads and the owning stores, exactly as
///   before; logout/account-deletion deletes route here through
///   the same per-key delete the stores already call.
/// - No backup/transfer. Records live in their own directory
///   under getApplicationSupportDirectory() — on Android that is
///   Context.getFilesDir() (verified in path_provider_android
///   2.3.1 source), which is exactly the root of the "file" domain
///   the app's backup_rules.xml and data_extraction_rules.xml
///   exclude `encrypted-file-cache-v1/` from. The data key never
///   leaves Keystore-backed storage.
///
/// Format v1 of this cache existed only inside the original hotfix
/// branch and never shipped; v2 readers reject v1 records as
/// misses, and the stores rebuild from their sources.
class EncryptedFileCache {
  static const String keyStorageKey = 'encrypted_file_cache_key_v1';
  static const String directoryName = 'encrypted-file-cache-v1';
  static const int chunkBytes = 256 * 1024;

  /// Sanity cap on one cached value. A dense decade of daily
  /// history JSON is single-digit MiB; 32 MiB is generous headroom
  /// that still fits a phone heap alongside the caller's String.
  /// Nothing is ever trimmed to fit: a value past the cap fails
  /// soft and the previous record stays authoritative.
  static const int maxValueBytes = 32 * 1024 * 1024;

  /// Payloads at or past this size run their record file work in a
  /// worker isolate instead of the caller's isolate.
  static const int isolateThresholdBytes = 512 * 1024;

  static const List<int> _magic = [0x54, 0x45, 0x46, 0x43]; // 'TEFC'
  static const int _formatVersion = 2;
  static const int _nonceBytes = 12;
  static const int _macBytes = 16;
  static const int _maxHeaderBytes = 65536;

  static final EncryptedFileCache instance = EncryptedFileCache._();

  EncryptedFileCache._()
      : this._deps(
          (key) => const FlutterSecureStorage().read(key: key),
          (key, value) =>
              const FlutterSecureStorage().write(key: key, value: value),
          (key) => const FlutterSecureStorage().delete(key: key),
          _defaultDirectory,
          maxValueBytes,
        );

  /// Test seam: in-memory legacy store + a temp directory. Two
  /// forTesting instances that share one legacy backing map and one
  /// directory behave as two engines over one disk and one secure
  /// store, which is how the cross-engine interleavings are tested.
  EncryptedFileCache.forTesting({
    required Future<String?> Function(String key) legacyRead,
    required Future<void> Function(String key, String value) legacyWrite,
    required Future<void> Function(String key) legacyDelete,
    required Future<Directory> Function() directoryProvider,
    int maxValueBytesOverride = maxValueBytes,
  }) : this._deps(legacyRead, legacyWrite, legacyDelete, directoryProvider,
            maxValueBytesOverride);

  EncryptedFileCache._deps(
    this._legacyRead,
    this._legacyWrite,
    this._legacyDelete,
    this._directoryProvider,
    this.maxValueBytesLimit,
  );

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

  final Random _random = Random.secure();
  Future<SecretKey>? _keyFuture;
  Future<Directory>? _dirFuture;
  final Map<String, Future<void>> _chains = {};

  /// Test mode, enabled only by test/flutter_test_config.dart (the
  /// HcCoverageStore precedent): the singleton's records live in an
  /// in-memory disk instead of encrypted files. Unit and widget
  /// tests have no path_provider plugin and run fake-async clocks
  /// that real file IO cannot advance, so the shared-disk semantics
  /// the flutter_secure_storage mock used to give these stores are
  /// provided by this disk — shared by every store instance in the
  /// process (the patterns suites' foreground / worker pair still
  /// share one "disk"), with generations and fences tracked exactly
  /// like the file backend, and the legacy seam left on the
  /// (mocked) secure storage so migration is still exercised. Only
  /// the singleton honors the override; forTesting instances always
  /// use real files. Production never sets this.
  _MemDisk? _inMemoryDisk;

  @visibleForTesting
  static void debugUseInMemoryRecords() => instance._inMemoryDisk = _MemDisk();

  @visibleForTesting
  static void debugClearInMemoryRecords() => instance._inMemoryDisk = null;

  // ------------------------------------------------------------------
  // Public seam — same signatures the stores already inject, plus
  // the fence API the history store's save path uses.
  // ------------------------------------------------------------------

  /// All operations are fail-soft, matching the contract the
  /// owning stores already assume: a failed read is a cache miss,
  /// a failed write leaves the previous committed record (or the
  /// legacy copy) authoritative, and nothing here ever throws into
  /// a load, persist, or logout path.
  Future<String?> read(String key) async {
    try {
      return await _serialize(key, () => _readInternal(key));
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String key, String value) async {
    try {
      await _serialize(key, () => _writeInternal(key, value));
    } catch (_) {}
  }

  Future<void> delete(String key) async {
    try {
      await _serialize(key, () => _deleteInternal(key));
    } catch (_) {}
  }

  /// The record's current fence, or [CacheFence.absent] when no
  /// record (and no deletion floor) exists. Fail-soft: any error
  /// reads as absent — the authoritative fence check happens again
  /// under the lock inside [writeFenced], so a wrong snapshot here
  /// can only cause a refused write, never a wrong one.
  Future<CacheFence> fenceFor(String key) async {
    try {
      final mem = _inMemoryDisk;
      if (mem != null) return mem.fences[key] ?? const CacheFence.absent();
      final dir = await _directory();
      return await _currentFence(dir, key);
    } catch (_) {
      return const CacheFence.absent();
    }
  }

  /// Commits [value] only if the record on disk still carries
  /// [fence] (snapshot it with [fenceFor] when the value was read).
  /// Returns the committed record's new fence, or null when the
  /// write was refused (fence mismatch) or failed. A null return
  /// guarantees nothing was overwritten and nothing was deleted.
  Future<CacheFence?> writeFenced(
      String key, String value, CacheFence fence) async {
    try {
      return await _serialize(key, () => _writeInternal(key, value, fence: fence));
    } catch (_) {
      return null;
    }
  }

  /// Like [delete], but reports whether the record file is
  /// actually gone afterwards.
  Future<bool> deleteChecked(String key) async {
    try {
      return await _serialize(key, () => _deleteInternal(key));
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------
  // Serialization: per-key in-process chain, plus an OS file lock
  // that serializes key creation, writes, deletes, and migrations
  // across engines (isolates/processes sharing the directory).
  // ------------------------------------------------------------------

  Future<T> _serialize<T>(String key, Future<T> Function() op) {
    final tail = _chains[key] ?? Future<void>.value();
    final result = tail.then((_) => op());
    _chains[key] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<T> _withLock<T>(Directory dir, Future<T> Function() op) async {
    RandomAccessFile? raf;
    var locked = false;
    try {
      raf = await File('${dir.path}/.efc-lock').open(mode: FileMode.append);
      try {
        await raf.lock(FileLock.exclusive);
        locked = true;
      } catch (_) {
        // Filesystem without lock support: proceed under the
        // in-process chain only. The key protocol below still
        // converges (settle-by-reread), and record commits stay
        // atomic via rename; only cross-engine mutual exclusion
        // degrades.
        locked = false;
      }
      return await op();
    } finally {
      try {
        if (locked) await raf?.unlock();
      } catch (_) {}
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------------
  // Key + directory management.
  // ------------------------------------------------------------------

  /// The data key, loading or creating it on first use. A failed
  /// load is NOT cached — the next call retries — so a transient
  /// secure-storage failure (Keystore busy, channel hiccup)
  /// recovers instead of bricking the cache for the process.
  Future<SecretKey> _dataKey() {
    final existing = _keyFuture;
    if (existing != null) return existing;
    final future = _loadOrCreateKey();
    _keyFuture = future;
    future.then((_) {}, onError: (_) {
      if (identical(_keyFuture, future)) _keyFuture = null;
    });
    return future;
  }

  Future<Uint8List> _keyBytes() async =>
      Uint8List.fromList(await (await _dataKey()).extractBytes());

  Future<SecretKey> _loadOrCreateKey() async {
    // Fast path, no lock: an existing key needs no coordination.
    final stored = await _readStoredKeyBytes();
    if (stored != null) return SecretKey(stored);
    final dir = await _directory();
    return _withLock(dir, () async {
      final again = await _readStoredKeyBytes();
      if (again != null) return SecretKey(again);
      final candidate = List<int>.generate(32, (_) => _random.nextInt(256));
      await _legacyWrite(keyStorageKey, base64Encode(candidate));
      // Settle: adopt whatever the secure store actually holds
      // now — ours, or a racing engine's key that landed after
      // ours. Every engine converges on the settled key; records
      // carry its id (see _keyId) so a straggler record sealed
      // under a losing candidate is detected, never garbled.
      final settled = await _readStoredKeyBytes();
      if (settled == null) {
        throw const FileSystemException(
            'encrypted cache key write did not settle');
      }
      return SecretKey(settled);
    });
  }

  /// Drops the cached key and re-reads secure storage. Used when a
  /// record's key id does not match ours: another engine may have
  /// settled a different key after we cached ours.
  Future<Uint8List?> _refreshKeyBytes() async {
    _keyFuture = null;
    try {
      return await _keyBytes();
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _readStoredKeyBytes() async {
    try {
      final stored = await _legacyRead(keyStorageKey);
      if (stored == null) return null;
      final bytes = base64Decode(stored);
      return bytes.length == 32 ? Uint8List.fromList(bytes) : null;
    } catch (_) {
      return null;
    }
  }

  static String _keyId(Uint8List keyBytes) =>
      base64Encode(crypto.sha256.convert(keyBytes).bytes.sublist(0, 8));

  Future<Directory> _directory() {
    final existing = _dirFuture;
    if (existing != null) return existing;
    final future = _directoryProvider().then((dir) async {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    });
    _dirFuture = future;
    future.then((_) {}, onError: (_) {
      if (identical(_dirFuture, future)) _dirFuture = null;
    });
    return future;
  }

  static String _stemFor(String key) =>
      crypto.sha256.convert(utf8.encode(key)).toString();

  static File _recordFileIn(Directory dir, String key) =>
      File('${dir.path}/${_stemFor(key)}.efc');

  static File _genFileIn(Directory dir, String key) =>
      File('${dir.path}/${_stemFor(key)}.gen');

  static File _migFileIn(Directory dir, String key) =>
      File('${dir.path}/${_stemFor(key)}.mig');

  // ------------------------------------------------------------------
  // Record format v2 (all statics are pure file/key operations, so
  // the exact same code runs inline or inside a worker isolate).
  //
  //   magic 'TEFC' (4) | version u8 | reserved u8 | headerLen u16be
  //   header JSON: {v, kid, gen, cb, n, len, sha}
  //   n chunk frames:  nonce(12) | ctLen u32be | ciphertext+tag
  //   seal frame:      nonce(12) | ctLen u32be (=16) | tag
  //
  // Chunk i AAD = 'tabs-efc-v2' | u32(key len) | key | header bytes
  //               | u32(i)
  // Seal AAD    = 'tabs-efc-v2-seal' | u32(key len) | key | header
  // The seal encrypts the empty string, so the header and totals —
  // including a zero-length payload's — are authenticated, and a
  // reader that requires EOF exactly after the seal rejects
  // trailing bytes and cross-generation chunk substitution.
  // ------------------------------------------------------------------

  static Uint8List _u32(int v) => Uint8List(4)
    ..[0] = (v >> 24) & 0xFF
    ..[1] = (v >> 16) & 0xFF
    ..[2] = (v >> 8) & 0xFF
    ..[3] = v & 0xFF;

  static List<int> _chunkAad(String key, Uint8List headerBytes, int index) {
    final kb = utf8.encode(key);
    final out = BytesBuilder(copy: false);
    out.add(utf8.encode('tabs-efc-v2'));
    out.add(_u32(kb.length));
    out.add(kb);
    out.add(headerBytes);
    out.add(_u32(index));
    return out.takeBytes();
  }

  static List<int> _sealAad(String key, Uint8List headerBytes) {
    final kb = utf8.encode(key);
    final out = BytesBuilder(copy: false);
    out.add(utf8.encode('tabs-efc-v2-seal'));
    out.add(_u32(kb.length));
    out.add(kb);
    out.add(headerBytes);
    return out.takeBytes();
  }

  /// Code-point-safe pieces of [s] (~128 Ki code units each), so
  /// UTF-8 encoding a piece never splits a surrogate pair and the
  /// concatenation of the encoded pieces is the encoding of the
  /// whole string.
  static Iterable<String> _pieces(String s) sync* {
    const target = 128 * 1024;
    var i = 0;
    while (i < s.length) {
      var end = i + target;
      if (end > s.length) end = s.length;
      if (end < s.length) {
        final cu = s.codeUnitAt(end - 1);
        if (cu >= 0xD800 && cu <= 0xDBFF) end--;
      }
      yield s.substring(i, end);
      i = end;
    }
  }

  /// Pass 1 of a write: exact UTF-8 byte count and SHA-256 of the
  /// value, computed over bounded pieces — never a full byte copy
  /// of a large value.
  static ({int bytes, String sha}) _measure(String value) {
    final sink = _DigestSink();
    final conv = crypto.sha256.startChunkedConversion(sink);
    var total = 0;
    for (final piece in _pieces(value)) {
      final b = utf8.encode(piece);
      total += b.length;
      conv.add(b);
    }
    conv.close();
    return (bytes: total, sha: sink.digest!.toString());
  }

  static Future<Uint8List> _readExact(RandomAccessFile raf, int n) async {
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

  /// Parses and validates the fixed prefix + header at the start of
  /// an open record file. Returns null on any inconsistency. Does
  /// NOT authenticate (that is the seal's job, in _scanRecord).
  static Future<_Header?> _readHeader(RandomAccessFile raf, int cap) async {
    try {
      await raf.setPosition(0);
      final head = await _readExact(raf, 8);
      if (head.length < 8) return null;
      for (var i = 0; i < 4; i++) {
        if (head[i] != _magic[i]) return null;
      }
      if (head[4] != _formatVersion) return null;
      final headerLen = (head[6] << 8) | head[7];
      if (headerLen <= 0 || headerLen > _maxHeaderBytes) return null;
      final headerBytes = await _readExact(raf, headerLen);
      if (headerBytes.length != headerLen) return null;
      final decoded = jsonDecode(utf8.decode(headerBytes));
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['v'] != _formatVersion) return null;
      final kid = decoded['kid'];
      final gen = decoded['gen'];
      final cb = decoded['cb'];
      final n = decoded['n'];
      final len = decoded['len'];
      final sha = decoded['sha'];
      if (kid is! String || gen is! int || cb is! int || n is! int ||
          len is! int || sha is! String) {
        return null;
      }
      if (gen < 1 || cb != chunkBytes) return null;
      if (len < 0 || len > cap) return null;
      if (n != (len == 0 ? 0 : (len + chunkBytes - 1) ~/ chunkBytes)) {
        return null;
      }
      return _Header(
        kid: kid,
        generation: gen,
        chunkCount: n,
        plainBytes: len,
        sha256: sha,
        rawBytes: headerBytes,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<_Header?> _readHeaderOf(File file, int cap) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      return await _readHeader(raf, cap);
    } catch (_) {
      return null;
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  /// Walks a whole record: authenticates every chunk and the seal,
  /// verifies the plaintext hash and totals, and requires the file
  /// to end exactly at the seal. With [collect] false the plaintext
  /// is hashed and discarded (commit verification); with true it is
  /// also UTF-8-decoded incrementally into the returned string —
  /// either way memory stays bounded by one chunk plus the result
  /// string the caller asked for.
  static Future<({bool ok, _Header? header, String? value})> _scanRecord({
    required File file,
    required String key,
    required Uint8List keyBytes,
    required int cap,
    required bool collect,
  }) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final fileLength = await raf.length();
      final header = await _readHeader(raf, cap);
      if (header == null) return (ok: false, header: null, value: null);
      if (header.kid != _keyId(keyBytes)) {
        return (ok: false, header: header, value: null);
      }
      final algorithm = AesGcm.with256bits();
      final secretKey = SecretKey(keyBytes);
      final shaSink = _DigestSink();
      final shaConv = crypto.sha256.startChunkedConversion(shaSink);
      StringBuffer? buffer;
      ByteConversionSink? utfSink;
      if (collect) {
        buffer = StringBuffer();
        utfSink = utf8.decoder.startChunkedConversion(_StringSink(buffer));
      }
      var plainSeen = 0;
      for (var i = 0; i < header.chunkCount; i++) {
        final nonce = await _readExact(raf, _nonceBytes);
        if (nonce.length != _nonceBytes) {
          return (ok: false, header: header, value: null);
        }
        final lenBytes = await _readExact(raf, 4);
        if (lenBytes.length != 4) {
          return (ok: false, header: header, value: null);
        }
        final ctLen = (lenBytes[0] << 24) |
            (lenBytes[1] << 16) |
            (lenBytes[2] << 8) |
            lenBytes[3];
        if (ctLen < _macBytes || ctLen > chunkBytes + _macBytes) {
          return (ok: false, header: header, value: null);
        }
        final ctAndMac = await _readExact(raf, ctLen);
        if (ctAndMac.length != ctLen) {
          return (ok: false, header: header, value: null);
        }
        final clear = await algorithm.decrypt(
          SecretBox(
            ctAndMac.sublist(0, ctLen - _macBytes),
            nonce: nonce,
            mac: Mac(ctAndMac.sublist(ctLen - _macBytes)),
          ),
          secretKey: secretKey,
          aad: _chunkAad(key, header.rawBytes, i),
        );
        plainSeen += clear.length;
        if (plainSeen > header.plainBytes) {
          return (ok: false, header: header, value: null);
        }
        shaConv.add(clear);
        utfSink?.add(clear);
      }
      // Seal frame: a GCM tag over the empty string, AAD-bound to
      // the exact header bytes. This is what authenticates the
      // header, the totals, and zero-length payloads.
      final sealNonce = await _readExact(raf, _nonceBytes);
      if (sealNonce.length != _nonceBytes) {
        return (ok: false, header: header, value: null);
      }
      final sealLenBytes = await _readExact(raf, 4);
      if (sealLenBytes.length != 4) {
        return (ok: false, header: header, value: null);
      }
      final sealLen = (sealLenBytes[0] << 24) |
          (sealLenBytes[1] << 16) |
          (sealLenBytes[2] << 8) |
          sealLenBytes[3];
      if (sealLen != _macBytes) {
        return (ok: false, header: header, value: null);
      }
      final sealMac = await _readExact(raf, _macBytes);
      if (sealMac.length != _macBytes) {
        return (ok: false, header: header, value: null);
      }
      await algorithm.decrypt(
        SecretBox(const <int>[], nonce: sealNonce, mac: Mac(sealMac)),
        secretKey: secretKey,
        aad: _sealAad(key, header.rawBytes),
      );
      // Exact EOF: anything after the seal — appended garbage, a
      // second record, a swapped tail — rejects the record.
      if (await raf.position() != fileLength) {
        return (ok: false, header: header, value: null);
      }
      shaConv.close();
      if (plainSeen != header.plainBytes) {
        return (ok: false, header: header, value: null);
      }
      if (shaSink.digest!.toString() != header.sha256) {
        return (ok: false, header: header, value: null);
      }
      String? value;
      if (collect) {
        utfSink?.close();
        value = buffer!.toString();
      }
      return (ok: true, header: header, value: value);
    } catch (_) {
      // Tamper, truncation, wrong key, IO failure: a cache miss,
      // never an exception in a load path.
      return (ok: false, header: null, value: null);
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  static Future<int> _readGenFloor(Directory dir, String key) async {
    try {
      final text = await _genFileIn(dir, key).readAsString();
      return int.tryParse(text.trim()) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> _writeGenFloor(Directory dir, String key, int gen) async {
    try {
      await _genFileIn(dir, key).writeAsString('$gen', flush: true);
    } catch (_) {}
  }

  /// The fence the record on disk currently carries: the header's
  /// (generation, digest) when a record exists, else the deletion
  /// floor as (generation, null), else absent.
  static Future<CacheFence> _currentFence(Directory dir, String key) async {
    final file = _recordFileIn(dir, key);
    if (await file.exists()) {
      final header = await _readHeaderOf(file, maxValueBytes);
      if (header != null) {
        return CacheFence(header.generation, header.sha256);
      }
    }
    final floor = await _readGenFloor(dir, key);
    return floor > 0 ? CacheFence(floor, null) : const CacheFence.absent();
  }

  /// Deletes every temp file for [stem] in [dir]. Callers hold the
  /// cross-engine lock, so any temp present is abandoned by
  /// definition (a live writer creates its temp only under the
  /// same lock).
  static Future<void> _sweepTemps(Directory dir, String stem) async {
    try {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.contains('$stem.tmp-')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// The locked commit: fence check, generation assignment,
  /// streaming encrypt to a temp file, hash-only verification,
  /// atomic rename, generation floor + migration marker update.
  /// The caller holds the cross-engine lock (inline path) or takes
  /// it inside the worker job. Returns the new fence, or null when
  /// the write is refused (fence mismatch / oversize) or fails —
  /// in which case the previous record is untouched.
  static Future<CacheFence?> _commitRecordLocked({
    required Directory dir,
    required String key,
    required Uint8List keyBytes,
    required String value,
    required CacheFence? fence,
    required int cap,
  }) async {
    final totals = _measure(value);
    if (totals.bytes > cap) return null;
    final stem = _stemFor(key);
    final recordFile = _recordFileIn(dir, key);
    var currentGen = await _readGenFloor(dir, key);
    if (await recordFile.exists()) {
      final header = await _readHeaderOf(recordFile, cap);
      if (header != null && header.generation > currentGen) {
        currentGen = header.generation;
      }
      if (fence != null) {
        final current = header != null
            ? CacheFence(header.generation, header.sha256)
            : CacheFence(currentGen, null);
        if (fence != current) return null;
      }
    } else if (fence != null) {
      final current =
          currentGen > 0 ? CacheFence(currentGen, null) : const CacheFence.absent();
      if (fence != current) return null;
    }
    final newGen = currentGen + 1;
    final chunkCount = totals.bytes == 0
        ? 0
        : (totals.bytes + chunkBytes - 1) ~/ chunkBytes;
    final headerBytes = utf8.encode(jsonEncode({
      'v': _formatVersion,
      'kid': _keyId(keyBytes),
      'gen': newGen,
      'cb': chunkBytes,
      'n': chunkCount,
      'len': totals.bytes,
      'sha': totals.sha,
    }));
    final tmp = File(
        '${dir.path}/$stem.tmp-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}');
    final algorithm = AesGcm.with256bits();
    final secretKey = SecretKey(keyBytes);
    final random = Random.secure();
    RandomAccessFile? raf;
    try {
      raf = await tmp.open(mode: FileMode.write);
      await raf.writeFrom(_magic);
      await raf.writeFrom([_formatVersion, 0]);
      await raf.writeFrom(
          [(headerBytes.length >> 8) & 0xFF, headerBytes.length & 0xFF]);
      await raf.writeFrom(headerBytes);
      // Pass 2: stream the value again, encrypting exact-size
      // chunks out of a bounded carry buffer.
      final carry = BytesBuilder(copy: false);
      var chunkIndex = 0;
      Future<void> emitChunk(Uint8List chunk) async {
        final nonce =
            List<int>.generate(_nonceBytes, (_) => random.nextInt(256));
        final box = await algorithm.encrypt(
          chunk,
          secretKey: secretKey,
          nonce: nonce,
          aad: _chunkAad(key, headerBytes, chunkIndex),
        );
        chunkIndex++;
        final ctLen = box.cipherText.length + box.mac.bytes.length;
        await raf!.writeFrom(nonce);
        await raf!.writeFrom(_u32(ctLen));
        await raf!.writeFrom(box.cipherText);
        await raf!.writeFrom(box.mac.bytes);
      }

      for (final piece in _pieces(value)) {
        carry.add(utf8.encode(piece));
        while (carry.length >= chunkBytes) {
          final all = carry.takeBytes();
          await emitChunk(Uint8List.sublistView(all, 0, chunkBytes));
          if (all.length > chunkBytes) {
            carry.add(Uint8List.sublistView(all, chunkBytes));
          }
        }
      }
      if (carry.length > 0) {
        await emitChunk(carry.takeBytes());
      }
      if (chunkIndex != chunkCount) {
        throw const FileSystemException('encrypted cache chunk count drift');
      }
      // Seal: GCM over the empty string, AAD-bound to the header.
      final sealNonce =
          List<int>.generate(_nonceBytes, (_) => random.nextInt(256));
      final seal = await algorithm.encrypt(
        const <int>[],
        secretKey: secretKey,
        nonce: sealNonce,
        aad: _sealAad(key, headerBytes),
      );
      await raf.writeFrom(sealNonce);
      await raf.writeFrom(_u32(seal.mac.bytes.length));
      await raf.writeFrom(seal.mac.bytes);
      // flush() is an fsync: durable before verify + rename.
      await raf.flush();
      await raf.close();
      raf = null;
      // Verify before commit: hash-only streaming re-read — the
      // plaintext is never reassembled for verification.
      final check = await _scanRecord(
        file: tmp,
        key: key,
        keyBytes: keyBytes,
        cap: cap,
        collect: false,
      );
      if (!check.ok || check.header?.generation != newGen) {
        throw const FileSystemException('encrypted cache verify failed');
      }
      await tmp.rename(recordFile.path);
    } catch (_) {
      try {
        await raf?.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return null;
    }
    await _writeGenFloor(dir, key, newGen);
    // The migration marker lands at every verified commit, before
    // the caller attempts the legacy delete: even if that delete
    // fails, no future read may fall back to the stale legacy copy.
    try {
      await _migFileIn(dir, key).create();
    } catch (_) {}
    await _sweepTemps(dir, stem);
    return CacheFence(newGen, totals.sha);
  }

  // ------------------------------------------------------------------
  // Worker-isolate jobs. Plain sendable arguments in, plain result
  // out; the jobs take the OS lock themselves and run the same
  // static engine as the inline path. Secure storage is never
  // touched inside a job (no platform channels there): the caller
  // passes key bytes in and performs legacy cleanup afterwards.
  // ------------------------------------------------------------------

  static Future<Map<String, Object?>?> _writeJob(
      Map<String, Object?> args) async {
    final dir = Directory(args['dir'] as String);
    final cache = _JobLock(dir);
    return cache.run(() async {
      final fenceRaw = args['fence'] as List<Object?>?;
      final committed = await _commitRecordLocked(
        dir: dir,
        key: args['key'] as String,
        keyBytes: args['keyBytes'] as Uint8List,
        value: args['value'] as String,
        fence: fenceRaw == null
            ? null
            : CacheFence(fenceRaw[0] as int, fenceRaw[1] as String?),
        cap: args['cap'] as int,
      );
      if (committed == null) return null;
      return {'gen': committed.generation, 'sha': committed.sha256};
    });
  }

  static Future<String?> _readJob(Map<String, Object?> args) async {
    final scan = await _scanRecord(
      file: File(args['path'] as String),
      key: args['key'] as String,
      keyBytes: args['keyBytes'] as Uint8List,
      cap: args['cap'] as int,
      collect: true,
    );
    return scan.ok ? scan.value : null;
  }

  // ------------------------------------------------------------------
  // Instance read / write / delete.
  // ------------------------------------------------------------------

  Future<CacheFence?> _writeInternal(String key, String value,
      {CacheFence? fence}) async {
    // UTF-8 byte length is never less than the UTF-16 code-unit
    // count, so this refuses definite oversize before any encoding.
    if (value.length > maxValueBytesLimit) return null;
    final mem = _inMemoryDisk;
    if (mem != null) return _memWrite(mem, key, value, fence);
    final keyBytes = await _keyBytes();
    final dir = await _directory();
    if (value.length >= isolateThresholdBytes) {
      try {
        final result = await Isolate.run(() => _writeJob({
              'dir': dir.path,
              'key': key,
              'keyBytes': keyBytes,
              'value': value,
              'fence': fence == null
                  ? null
                  : <Object?>[fence.generation, fence.sha256],
              'cap': maxValueBytesLimit,
            }));
        if (result == null) return null;
        await _afterCommit(key);
        return CacheFence(
            result['gen'] as int, result['sha'] as String?);
      } catch (_) {
        // Isolate unavailable (some test hosts, restricted
        // runtimes): fall through to the inline path.
      }
    }
    final committed = await _withLock(
      dir,
      () => _commitRecordLocked(
        dir: dir,
        key: key,
        keyBytes: keyBytes,
        value: value,
        fence: fence,
        cap: maxValueBytesLimit,
      ),
    );
    if (committed != null) await _afterCommit(key);
    return committed;
  }

  /// Post-commit legacy cleanup. The commit already created the
  /// migration marker, so even if this delete fails, the stale
  /// legacy copy can never be served again.
  Future<void> _afterCommit(String key) async {
    try {
      await _legacyDelete(key);
    } catch (_) {}
  }

  Future<String?> _readInternal(String key) async {
    final mem = _inMemoryDisk;
    if (mem != null) {
      final hit = mem.records[key];
      if (hit != null) return hit;
      if (mem.legacyConsumed.contains(key)) return null;
      String? legacy;
      try {
        legacy = await _legacyRead(key);
      } catch (_) {
        legacy = null;
      }
      if (legacy == null) return null;
      if (legacy.length <= maxValueBytesLimit) {
        await _memWrite(mem, key, legacy, null);
      }
      return legacy;
    }
    final dir = await _directory();
    final file = _recordFileIn(dir, key);
    if (await file.exists()) {
      final value = await _readRecordWithKeyHeal(file, key);
      if (value != null) return value;
    }
    // No usable record. The legacy copy may be served (and
    // migrated) only when no migration marker exists: once any
    // commit has landed for this key, the legacy copy is by
    // definition the stale pre-migration one — whether the record
    // is corrupt or was deleted in a logout wipe, it must never
    // be resurrected.
    if (await _migFileIn(dir, key).exists()) return null;
    String? legacy;
    try {
      legacy = await _legacyRead(key);
    } catch (_) {
      legacy = null;
    }
    if (legacy == null) return null;
    // Oversize legacy: serve it in place. Migrating would require
    // re-committing past the cap, and deleting it without a
    // verified commit would destroy history — neither happens.
    if (legacy.length > maxValueBytesLimit) return legacy;
    // Migrate lazily. The commit verifies itself before renaming
    // and cleans the legacy copy up on success; on any failure the
    // legacy copy stays and still serves this read.
    await _writeInternal(key, legacy);
    return legacy;
  }

  Future<String?> _readRecordWithKeyHeal(File file, String key) async {
    var keyBytes = await _keyBytes();
    final size = await file.length();
    if (size >= isolateThresholdBytes) {
      try {
        final viaIsolate = await Isolate.run(() => _readJob({
              'path': file.path,
              'key': key,
              'keyBytes': keyBytes,
              'cap': maxValueBytesLimit,
            }));
        if (viaIsolate != null) return viaIsolate;
      } catch (_) {
        // Fall through to the inline scan.
      }
    }
    var scan = await _scanRecord(
      file: file,
      key: key,
      keyBytes: keyBytes,
      cap: maxValueBytesLimit,
      collect: true,
    );
    if (scan.ok) return scan.value;
    // Key-id mismatch self-heal: if the record was sealed under a
    // different key than the one we cached, another engine settled
    // a different key after we loaded ours. Re-read secure storage
    // once and retry with the settled key.
    final header = scan.header ??
        await _readHeaderOf(file, maxValueBytesLimit);
    if (header != null && header.kid != _keyId(keyBytes)) {
      final refreshed = await _refreshKeyBytes();
      if (refreshed != null && header.kid == _keyId(refreshed)) {
        scan = await _scanRecord(
          file: file,
          key: key,
          keyBytes: refreshed,
          cap: maxValueBytesLimit,
          collect: true,
        );
        if (scan.ok) return scan.value;
      }
    }
    return null;
  }

  Future<bool> _deleteInternal(String key) async {
    final mem = _inMemoryDisk;
    if (mem != null) {
      mem.records.remove(key);
      final gen = (mem.fences[key]?.generation ?? 0) + 1;
      mem.fences[key] = CacheFence(gen, null);
      mem.legacyConsumed.add(key);
      try {
        await _legacyDelete(key);
      } catch (_) {}
      return true;
    }
    final dir = await _directory();
    // Check for a legacy copy BEFORE taking the lock (platform
    // channel calls stay out of the locked section); if one is
    // present, the migration marker is created inside the lock
    // before the record is removed, so the stale copy can never
    // be resurrected by a later read.
    var legacyPresent = false;
    try {
      legacyPresent = (await _legacyRead(key)) != null;
    } catch (_) {}
    return _withLock(dir, () async {
      final file = _recordFileIn(dir, key);
      final existed = await file.exists();
      var floor = await _readGenFloor(dir, key);
      if (existed) {
        final header = await _readHeaderOf(file, maxValueBytesLimit);
        if (header != null && header.generation > floor) {
          floor = header.generation;
        }
      }
      if (legacyPresent) {
        try {
          await _migFileIn(dir, key).create();
        } catch (_) {}
      }
      var gone = true;
      if (existed) {
        try {
          await file.delete();
        } catch (_) {}
        if (await file.exists()) {
          try {
            await file.delete();
          } catch (_) {}
        }
        gone = !await file.exists();
      }
      if (existed || floor > 0) {
        await _writeGenFloor(dir, key, floor + 1);
      }
      await _sweepTemps(dir, _stemFor(key));
      try {
        await _legacyDelete(key);
      } catch (_) {}
      return gone;
    });
  }

  // ------------------------------------------------------------------
  // In-memory test disk (see _inMemoryDisk). Mirrors the file
  // backend's observable semantics: generations, fences, deletion
  // floors, and the legacy-consumed rule.
  // ------------------------------------------------------------------

  Future<CacheFence?> _memWrite(
      _MemDisk mem, String key, String value, CacheFence? fence) async {
    final current = mem.fences[key] ?? const CacheFence.absent();
    if (fence != null && fence != current) return null;
    final sha = crypto.sha256.convert(utf8.encode(value)).toString();
    final next = CacheFence(current.generation + 1, sha);
    mem.records[key] = value;
    mem.fences[key] = next;
    mem.legacyConsumed.add(key);
    try {
      await _legacyDelete(key);
    } catch (_) {}
    return next;
  }
}

/// Minimal lock runner for worker isolates (no instance state).
class _JobLock {
  _JobLock(this.dir);

  final Directory dir;

  Future<T?> run<T>(Future<T?> Function() op) async {
    RandomAccessFile? raf;
    var locked = false;
    try {
      raf = await File('${dir.path}/.efc-lock').open(mode: FileMode.append);
      try {
        await raf.lock(FileLock.exclusive);
        locked = true;
      } catch (_) {
        locked = false;
      }
      return await op();
    } catch (_) {
      return null;
    } finally {
      try {
        if (locked) await raf?.unlock();
      } catch (_) {}
      try {
        await raf?.close();
      } catch (_) {}
    }
  }
}

class _MemDisk {
  final Map<String, String> records = {};
  final Map<String, CacheFence> fences = {};
  final Set<String> legacyConsumed = {};
}

class _Header {
  const _Header({
    required this.kid,
    required this.generation,
    required this.chunkCount,
    required this.plainBytes,
    required this.sha256,
    required this.rawBytes,
  });

  final String kid;
  final int generation;
  final int chunkCount;
  final int plainBytes;
  final String sha256;
  final Uint8List rawBytes;
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? digest;

  @override
  void add(crypto.Digest data) => digest = data;

  @override
  void close() {}
}

class _StringSink implements Sink<String> {
  _StringSink(this.buffer);

  final StringBuffer buffer;

  @override
  void add(String data) => buffer.write(data);

  @override
  void close() {}
}
