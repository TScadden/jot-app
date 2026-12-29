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

import 'posix_file_lock.dart';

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
///   migrations serialize across engines on a flock(2) file lock
///   (posix_file_lock.dart — the helper PatternsCacheSession proved
///   first). Dart's own File.lock is process-owned fcntl on
///   Android/Linux: isolates inside one process (the engines share
///   a process) can each hold an "exclusive" lock at once, and one
///   descriptor closing drops everyone's locks. flock locks the
///   open file description, so separate handles genuinely contend
///   even within one process. There is NO unlocked fallback: if
///   the lock cannot be opened or acquired, the operation fails
///   and nothing executes. Key creation additionally settles by
///   re-reading secure storage under that lock and adopting
///   whatever key actually landed, and every record header carries
///   the key's id, so a record sealed under a key that lost a
///   first-run race is detected (and the settled key re-fetched
///   once) instead of silently garbling. A failed key load is
///   never cached: the next operation retries, so a transient
///   secure-storage failure recovers.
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
/// - Safe migration. Legacy secure-storage values migrate lazily,
///   and the migration commit is FENCED: the reader captures the
///   record's fence before it reads the legacy value, and commits
///   through [writeFenced] with that fence, so a commit or a
///   logout wipe that lands while the (slow, platform-channel)
///   legacy read is in flight makes the migration refuse — the
///   reader then returns the current truth (the newer record, or
///   a miss), never the stale legacy value it was holding. A
///   per-key "migrated" marker is written (atomically, verified)
///   at every verified commit, BEFORE the legacy delete is
///   attempted: if that delete ever fails, the marker stops a
///   later read (after the record itself is wiped at logout, say)
///   from resurrecting the stale legacy copy. An oversize legacy
///   value (past the cap) is served in place and never migrated
///   or deleted — this layer never destroys history it cannot
///   re-commit. A migration that fails while the disk state is
///   provably unchanged (same fence) still serves the legacy
///   value for that read.
/// - Consistent snapshots. [readSnapshot] returns a record's
///   value and its fence from ONE scan — the fence is derived
///   from the same header the value was authenticated against,
///   never from a second racing query. A state that cannot be
///   determined (unreadable floor/marker, unparseable header
///   with an unreadable floor) yields a null snapshot, never a
///   fabricated absent fence; callers treat that like a read
///   failure and stay unwarmed rather than persisting blind.
/// - Honest deletion. [deleteChecked] never reads the legacy
///   value at all (a logout must not pay — or risk — a full
///   legacy decode). Under the lock it FIRST persists the
///   tombstone — generation floor and migration marker, each
///   written atomically (temp + rename) and read back — even
///   when no record exists; if the tombstone cannot be
///   persisted, the delete fails and the record stays. Only
///   then is the record removed and verified gone (one retry),
///   the key's abandoned temp files swept, and the legacy copy
///   deleted (its failure is harmless behind the tombstone).
///   While the lock is held, any temp file for the key is by
///   definition abandoned, so the sweep is unconditional there.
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
      return await _serialize(key, () => _deleteInternal(key)) != null;
    } catch (_) {
      return false;
    }
  }

  /// Deletes the record only if it still carries [fence], checked
  /// under the same lock as the delete, so a commit that landed
  /// since is never destroyed. Returns the deleted record's fence
  /// (see [CacheFence]), or null when the delete was refused or
  /// failed.
  Future<CacheFence?> deleteFenced(String key, CacheFence fence) async {
    try {
      return await _serialize(key, () => _deleteInternal(key, fence: fence));
    } catch (_) {
      return null;
    }
  }

  /// One consistent snapshot of a record: its value AND the fence
  /// of the exact record the value was authenticated from,
  /// derived from a single scan — never a read followed by a
  /// separate fence query that a racing commit could split.
  /// Returns null when the on-disk state cannot be determined
  /// (IO failure, an unreadable floor or marker, an unparseable
  /// header over an unreadable floor): an indeterminate state is
  /// reported as NO snapshot, never as an absent fence, and
  /// callers treat it like a read failure. A legacy value served
  /// by the snapshot was migrated through a fenced commit (see
  /// the class doc): the fence returned is the one that value's
  /// migration committed under, or the pre-read fence when the
  /// value is served in place (oversize) or uncommitted (the
  /// commit failed against a provably unchanged disk).
  Future<({String? value, CacheFence fence})?> readSnapshot(
      String key) async {
    try {
      return await _serialize(key, () => _snapshotInternal(key));
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------
  // Serialization: per-key in-process chain, plus a flock(2) file
  // lock that serializes key creation, writes, deletes, and
  // migrations across engines — including isolates inside one
  // process, which Dart's process-owned fcntl File.lock cannot
  // separate (see posix_file_lock.dart). There is NO fallback:
  // when the lock cannot be opened or acquired, the operation
  // throws here and fails; it never executes unlocked.
  // ------------------------------------------------------------------

  Future<T> _serialize<T>(String key, Future<T> Function() op) {
    final tail = _chains[key] ?? Future<void>.value();
    final result = tail.then((_) => op());
    _chains[key] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  static File _lockFileIn(Directory dir) => File('${dir.path}/.efc-lock');

  Future<T> _withLock<T>(Directory dir, Future<T> Function() op) =>
      runWithFileLock(_lockFileIn(dir), op);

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
    // The parsed header survives a failed scan: snapshot callers
    // derive the record's fence from it (an unauthenticated but
    // generation-bearing identity — exactly what the commit
    // path's fence check computes from the same bytes), so a
    // corrupt record still reports WHICH generation it claims.
    _Header? parsedHeader;
    try {
      raf = await file.open();
      final fileLength = await raf.length();
      final header = await _readHeader(raf, cap);
      if (header == null) return (ok: false, header: null, value: null);
      parsedHeader = header;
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
      // never an exception in a load path. The parsed header (if
      // the failure came after it) still rides along.
      return (ok: false, header: parsedHeader, value: null);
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

  /// Strict floor read for snapshot and MUTATION paths: a missing
  /// file is a determinate 0, but an unreadable, unparseable, or
  /// negative floor is INDETERMINATE (null) — never silently
  /// treated as absent. Every mutation (commit, delete) goes
  /// through this reader: computing a generation from a permissive
  /// zero could let a stale absent fence commit over a damaged
  /// tombstone.
  static Future<int?> _readGenFloorStrict(Directory dir, String key) async {
    final file = _genFileIn(dir, key);
    try {
      if (!await file.exists()) return 0;
      final parsed = int.tryParse((await file.readAsString()).trim());
      return (parsed == null || parsed < 0) ? null : parsed;
    } catch (_) {
      return null;
    }
  }

  /// Atomic, verified sidecar write: temp file in the same
  /// directory, flush, rename over the target, then read back and
  /// compare. Returns whether the exact content is durably in
  /// place. Sidecars (generation floor, migration marker) are the
  /// resurrection guards, so their persistence is never assumed.
  static Future<bool> _writeSidecarChecked(File target, String content) async {
    final tmp = File(
        '${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}');
    try {
      await tmp.writeAsString(content, flush: true);
      try {
        await tmp.rename(target.path);
      } catch (_) {
        // Platforms whose rename cannot replace an existing file:
        // remove and rename again. The read-back below is what
        // makes the result trustworthy either way.
        try {
          await target.delete();
        } catch (_) {}
        await tmp.rename(target.path);
      }
      return await target.readAsString() == content;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  static Future<bool> _writeGenFloorChecked(
          Directory dir, String key, int gen) =>
      _writeSidecarChecked(_genFileIn(dir, key), '$gen');

  /// The migration marker carries the generation it was written
  /// for; existence is what readers test, the content is what
  /// this checked write verifies.
  static Future<bool> _ensureMarkerChecked(
          Directory dir, String key, int gen) =>
      _writeSidecarChecked(_migFileIn(dir, key), '$gen');

  static Future<bool?> _markerExists(Directory dir, String key) async {
    try {
      return await _migFileIn(dir, key).exists();
    } catch (_) {
      return null;
    }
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
    // STRICT floor: an indeterminate floor refuses the commit
    // outright — never a permissive zero (see _readGenFloorStrict).
    final floor = await _readGenFloorStrict(dir, key);
    if (floor == null) return null;
    // Marker/floor consistency, fail-closed — the same rule
    // _diskState applies to snapshots, enforced here for
    // mutations: a marker with no durable floor beneath it is a
    // SPLIT tombstone (a delete wrote its marker first and its
    // floor write failed or was interrupted; a directory or an
    // IO error at the floor path masquerades as "missing" the
    // same way). Without this check, a writer holding a
    // pre-delete ABSENT fence — the first-ever legacy migration
    // that captured its fence before the logout — would pass
    // the fence check below (floor reads as 0, no record) and
    // commit the stale value over the marker-only tombstone.
    final marker = await _markerExists(dir, key);
    if (marker == null) return null;
    if (marker) {
      var floorDurable = false;
      try {
        floorDurable = await _genFileIn(dir, key).exists() && floor >= 1;
      } catch (_) {
        floorDurable = false;
      }
      if (!floorDurable) return null;
    }
    var currentGen = floor;
    if (await recordFile.exists()) {
      final header = await _readHeaderOf(recordFile, cap);
      if (header != null && header.generation > currentGen) {
        currentGen = header.generation;
      }
      if (fence != null) {
        // The fence this commit is checked against: the record's
        // own, unless the deletion floor has moved past the
        // header — then the record is logically deleted and the
        // floor fence is the only current truth, so a writer
        // holding the dead record's fence is refused.
        final current = (header != null && header.generation >= floor)
            ? CacheFence(header.generation, header.sha256)
            : floor > 0
                ? CacheFence(floor, null)
                : const CacheFence.absent();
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
    // The generation floor and the migration marker land at every
    // verified commit, before the caller attempts the legacy
    // delete: even if that delete fails, no future read may fall
    // back to the stale legacy copy. Both are written atomically
    // and read back. If either cannot be persisted, the commit
    // REPORTS failure (the record itself stays — it is valid and
    // authenticated, and the delete path persists its own
    // tombstone before removing any record, so no resurrection
    // vector opens) — but the caller does not treat the write as
    // committed and does not delete the legacy copy, so the
    // pre-commit fallback state remains fully intact.
    if (!await _writeGenFloorChecked(dir, key, newGen) ||
        !await _ensureMarkerChecked(dir, key, newGen)) {
      return null;
    }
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

  /// Returns the value AND the header identity it was
  /// authenticated against, so a snapshot's fence always describes
  /// the exact record the value came from.
  static Future<Map<String, Object?>?> _readJob(
      Map<String, Object?> args) async {
    final scan = await _scanRecord(
      file: File(args['path'] as String),
      key: args['key'] as String,
      keyBytes: args['keyBytes'] as Uint8List,
      cap: args['cap'] as int,
      collect: true,
    );
    if (!scan.ok || scan.header == null) return null;
    return {
      'value': scan.value,
      'gen': scan.header!.generation,
      'sha': scan.header!.sha256,
    };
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

  Future<String?> _readInternal(String key) async =>
      (await _snapshotInternal(key))?.value;

  // ------------------------------------------------------------------
  // Snapshots. A snapshot is ONE consistent pass: the value and
  // the fence that describes the exact record the value came
  // from. The legacy migration inside a snapshot is fenced (the
  // fence is captured before the legacy read and the commit is a
  // writeFenced against it), so a racing commit or logout wipe
  // can never be overwritten by — or resurrected through — the
  // stale legacy value the reader was holding.
  // ------------------------------------------------------------------

  Future<({String? value, CacheFence fence})?> _snapshotInternal(
      String key) async {
    final mem = _inMemoryDisk;
    if (mem != null) return _memSnapshot(mem, key);
    final dir = await _directory();
    final keyBytes = await _keyBytes();
    final state = await _diskState(dir, key, keyBytes);
    if (state == null) return null;
    if (state.headerPresent && state.value != null) {
      return (value: state.value, fence: state.fence);
    }
    // No usable record. The legacy copy may be served (and
    // migrated) only when no migration marker exists: once any
    // commit has landed for this key, the legacy copy is by
    // definition the stale pre-migration one — whether the record
    // is corrupt or was deleted in a logout wipe, it must never
    // be resurrected.
    if (state.markerPresent) return (value: null, fence: state.fence);
    // The fence is captured BEFORE the legacy read. (With a
    // corrupt record and no marker, this is the corrupt header's
    // fence, and the migration below commits over that record
    // only if it is still exactly that record.)
    final fenceBefore = state.fence;
    String? legacy;
    try {
      legacy = await _legacyRead(key);
    } catch (_) {
      return (value: null, fence: fenceBefore);
    }
    if (legacy == null) return (value: null, fence: fenceBefore);
    // Oversize legacy: serve it in place. Migrating would require
    // re-committing past the cap, and deleting it without a
    // verified commit would destroy history — neither happens.
    // But serving is re-validated first: the legacy value was in
    // flight unbounded, and a commit or a logout may have landed
    // while it was being read — if the fence moved or a marker
    // appeared, the current truth wins and the stale oversize
    // value is never served.
    if (legacy.length > maxValueBytesLimit) {
      final now = await _diskState(dir, key, keyBytes);
      if (now == null) return null;
      if (now.fence != fenceBefore || now.markerPresent) {
        return (value: now.value, fence: now.fence);
      }
      return (value: legacy, fence: fenceBefore);
    }
    final committed = await _writeInternal(key, legacy, fence: fenceBefore);
    if (committed != null) return (value: legacy, fence: committed);
    // Refused or failed. If the disk state is PROVABLY unchanged
    // (no value, the identical fence), the commit simply failed
    // and the legacy value is still this read's truth — serve it,
    // uncommitted. Anything else — a newer record landed, a wipe
    // moved the floor — is the current truth, and the stale
    // legacy value is never served.
    final now = await _diskState(dir, key, keyBytes);
    if (now == null) return null;
    if (now.value == null &&
        now.fence == fenceBefore &&
        !now.markerPresent) {
      return (value: legacy, fence: fenceBefore);
    }
    return (value: now.value, fence: now.fence);
  }

  /// One pass over the on-disk state for [key]: the authenticated
  /// record value when one reads, the header identity when a
  /// record file is present, the deletion floor, and the marker.
  /// Returns null when the state is INDETERMINATE (an IO error or
  /// an unparseable floor) — no fence is ever fabricated for it.
  /// The returned fence is exactly what [_commitRecordLocked]'s
  /// under-lock check computes from the same bytes.
  Future<
      ({
        String? value,
        CacheFence fence,
        bool headerPresent,
        bool markerPresent
      })?> _diskState(Directory dir, String key, Uint8List keyBytes) async {
    final file = _recordFileIn(dir, key);
    final bool exists;
    try {
      exists = await file.exists();
    } catch (_) {
      return null;
    }
    final marker = await _markerExists(dir, key);
    if (marker == null) return null;
    // The floor is ALWAYS read, strictly — even when a record is
    // present: it decides whether a surviving record is still
    // live or was logically deleted by a tombstone whose unlink
    // never landed. An indeterminate floor makes the whole state
    // indeterminate (fail closed, never a fabricated fence).
    final floor = await _readGenFloorStrict(dir, key);
    if (floor == null) return null;
    if (exists) {
      final scan = await _scanWithHeal(file, key, keyBytes);
      if (scan.generation != null) {
        if (floor > scan.generation!) {
          // A durable deletion floor sits over a surviving record
          // (the delete's unlink failed, or the process died
          // between the tombstone and the unlink). The record is
          // logically deleted: its value is never served and its
          // fence is never granted — the floor fence is the
          // current truth, and the legacy gate stays closed
          // whether or not the marker write survived.
          return (
            value: null,
            fence: CacheFence(floor, null),
            headerPresent: false,
            markerPresent: true,
          );
        }
        return (
          value: scan.value,
          fence: CacheFence(scan.generation!, scan.sha256),
          headerPresent: true,
          markerPresent: marker,
        );
      }
      // A record file exists but even its header is unreadable:
      // the commit path computes the current fence from the
      // floor alone for exactly this case, so the snapshot does
      // the same.
      return (
        value: null,
        fence: floor > 0
            ? CacheFence(floor, null)
            : const CacheFence.absent(),
        headerPresent: false,
        markerPresent: marker,
      );
    }
    // No record. A marker with no floor is inconsistent metadata
    // — every commit and every delete writes the floor BEFORE
    // the marker, so the pair is never legitimately split this
    // way. Fail closed rather than fabricate an absent fence
    // over a key that demonstrably had a commit or a delete.
    if (marker && floor == 0) return null;
    return (
      value: null,
      fence: floor > 0 ? CacheFence(floor, null) : const CacheFence.absent(),
      headerPresent: false,
      markerPresent: marker,
    );
  }

  /// Scans the record at [file], healing once against a
  /// re-settled key when the header's key id does not match ours
  /// (another engine settled a different key after we cached
  /// ours). Returns the value (null on any failure) together with
  /// the header identity the scan established — null generation
  /// when no header could be parsed at all.
  Future<({String? value, int? generation, String? sha256})> _scanWithHeal(
      File file, String key, Uint8List keyBytes) async {
    int size;
    try {
      size = await file.length();
    } catch (_) {
      size = 0;
    }
    if (size >= isolateThresholdBytes) {
      try {
        final viaIsolate = await Isolate.run(() => _readJob({
              'path': file.path,
              'key': key,
              'keyBytes': keyBytes,
              'cap': maxValueBytesLimit,
            }));
        if (viaIsolate != null) {
          return (
            value: viaIsolate['value'] as String?,
            generation: viaIsolate['gen'] as int,
            sha256: viaIsolate['sha'] as String,
          );
        }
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
    if (scan.ok) {
      return (
        value: scan.value,
        generation: scan.header!.generation,
        sha256: scan.header!.sha256,
      );
    }
    final header =
        scan.header ?? await _readHeaderOf(file, maxValueBytesLimit);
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
        if (scan.ok) {
          return (
            value: scan.value,
            generation: scan.header!.generation,
            sha256: scan.header!.sha256,
          );
        }
        final healed = scan.header ?? header;
        return (
          value: null,
          generation: healed.generation,
          sha256: healed.sha256,
        );
      }
    }
    if (header == null) {
      return (value: null, generation: null, sha256: null);
    }
    return (
      value: null,
      generation: header.generation,
      sha256: header.sha256,
    );
  }

  /// Returns the fence the delete left behind, or null when it was
  /// refused ([fence] no longer matches) or failed.
  Future<CacheFence?> _deleteInternal(String key, {CacheFence? fence}) async {
    final mem = _inMemoryDisk;
    if (mem != null) {
      final current = mem.fences[key] ?? const CacheFence.absent();
      if (fence != null && fence != current) return null;
      mem.records.remove(key);
      final deleted = CacheFence(current.generation + 1, null);
      mem.fences[key] = deleted;
      mem.legacyConsumed.add(key);
      try {
        await _legacyDelete(key);
      } catch (_) {}
      return deleted;
    }
    final dir = await _directory();
    // The legacy value is never READ here: a logout must not pay
    // (or risk) a full legacy decode to delete a record.
    return _withLock(dir, () async {
      final file = _recordFileIn(dir, key);
      final existed = await file.exists();
      // STRICT floor: a tombstone is never built on a permissive
      // zero. An indeterminate floor fails the delete with the
      // record intact.
      final floorStrict = await _readGenFloorStrict(dir, key);
      if (floorStrict == null) return null;
      var floor = floorStrict;
      final header =
          existed ? await _readHeaderOf(file, maxValueBytesLimit) : null;
      if (fence != null) {
        // The same current truth _commitRecordLocked checks.
        final current = (header != null && header.generation >= floorStrict)
            ? CacheFence(header.generation, header.sha256)
            : floorStrict > 0
                ? CacheFence(floorStrict, null)
                : const CacheFence.absent();
        if (fence != current) return null;
      }
      if (header != null && header.generation > floor) {
        floor = header.generation;
      }
      // The tombstone lands FIRST — migration marker, then
      // generation floor, each atomic and read back — and it
      // lands even when no record exists, so an initially absent
      // record still fences off the legacy copy forever. The
      // marker goes first on purpose: if the marker cannot
      // persist, nothing has changed and the record stays fully
      // authoritative; if the floor cannot persist after the
      // marker landed, the marker still guards the legacy copy
      // and the state fails closed. If either cannot be
      // persisted, the delete FAILS and the record stays: a
      // record is never removed without a durable tombstone
      // ahead of it.
      final tombstone = floor + 1;
      if (!await _ensureMarkerChecked(dir, key, tombstone) ||
          !await _writeGenFloorChecked(dir, key, tombstone)) {
        return null;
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
      await _sweepTemps(dir, _stemFor(key));
      // The legacy copy is deleted last; its failure is harmless
      // because the tombstone's marker already forbids serving it.
      try {
        await _legacyDelete(key);
      } catch (_) {}
      return gone ? CacheFence(tombstone, null) : null;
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

  /// The in-memory disk's snapshot, mirroring the file backend's
  /// observable semantics (record + fence from one state, the
  /// legacy-consumed rule, migration through the fenced write).
  /// The mem disk has no IO indeterminacy, so it never returns
  /// null.
  Future<({String? value, CacheFence fence})?> _memSnapshot(
      _MemDisk mem, String key) async {
    final fence = mem.fences[key] ?? const CacheFence.absent();
    final hit = mem.records[key];
    if (hit != null) return (value: hit, fence: fence);
    if (mem.legacyConsumed.contains(key)) {
      return (value: null, fence: fence);
    }
    String? legacy;
    try {
      legacy = await _legacyRead(key);
    } catch (_) {
      return (value: null, fence: fence);
    }
    if (legacy == null) return (value: null, fence: fence);
    if (legacy.length <= maxValueBytesLimit) {
      final committed = await _memWrite(mem, key, legacy, fence);
      if (committed != null) return (value: legacy, fence: committed);
    }
    return (value: legacy, fence: fence);
  }
}

/// Minimal lock runner for worker isolates (no instance state).
/// Same flock discipline as the inline path: when the lock cannot
/// be acquired the job reports failure (null) and [op] never runs.
class _JobLock {
  _JobLock(this.dir);

  final Directory dir;

  Future<T?> run<T>(Future<T?> Function() op) async {
    try {
      return await runWithFileLock(
          EncryptedFileCache._lockFileIn(dir), op);
    } catch (_) {
      return null;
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
