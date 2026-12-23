import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'correlation_insight_store.dart';
import 'labs_offline_cache.dart';
import 'pattern_surface_store.dart';
import 'session_store.dart';
import 'settings_store.dart';
import 'spike_capture_timing_store.dart';

typedef PatternsCacheEpoch = ({int generation, String? owner});

/// Shared session and persistence authority across Flutter engines.
class PatternsCacheSession {
  static const _key = 'patterns_cache_session_v1';
  static const _storage = FlutterSecureStorage();

  /// Foreground account-bound surfaces must drop their painted records as
  /// soon as this engine tombstones credentials. All requests also check
  /// the persisted generation (including changes from other engines).
  static final authChanges = ValueNotifier<int>(0);
  static void _notifyAuthChange() => authChanges.value++;

  @visibleForTesting
  static File? debugLockFile;

  @visibleForTesting
  static File? debugCommitLockFile;

  /// Test-only: when no debug lock file is set, serialize through an
  /// in-process queue instead of a file lock. Unit tests have no
  /// path_provider plugin, and the file lock's contention poll leaves
  /// timers pending in a widget test's fake clock. Suites that exercise
  /// the real cross-engine lock set [debugLockFile] and
  /// [debugCommitLockFile], which always win.
  @visibleForTesting
  static bool debugInProcessLocks = false;

  static final _inProcessTails = <String, Future<void>>{};

  @visibleForTesting
  static void debugResetInProcessLocks() => _inProcessTails.clear();

  static Future<T> _inProcess<T>(
    String name,
    Future<T> Function() action,
  ) async {
    final previous = _inProcessTails[name];
    final done = Completer<void>();
    _inProcessTails[name] = done.future;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      done.complete();
      if (identical(_inProcessTails[name], done.future)) {
        _inProcessTails.remove(name);
      }
    }
  }

  static Future<File> _lockFile(String name) async =>
      File('${(await getApplicationSupportDirectory()).path}/$name');

  static Future<T> _locked<T>(Future<T> Function() action) async {
    final file = debugLockFile;
    if (file == null && debugInProcessLocks) {
      return _inProcess('patterns_cache.lock', action);
    }
    return _withFileLock(
      file ?? await _lockFile('patterns_cache.lock'),
      action,
    );
  }

  // Keep storage mutations mutually exclusive even when the primary lock
  // cannot be opened. Normal paths acquire the primary lock first. The
  // fallback takes only this lock, and waits for writes already submitted to
  // storage. The lock file carries no session data.
  static Future<T> _commitLocked<T>(Future<T> Function() action) async {
    final file = debugCommitLockFile;
    if (file == null && debugInProcessLocks) {
      return _inProcess('patterns_cache_commit.lock', action);
    }
    return _withFileLock(
      file ?? await _lockFile('patterns_cache_commit.lock'),
      action,
    );
  }

  static Future<T> _withFileLock<T>(
    File file,
    Future<T> Function() action,
  ) async {
    if (Platform.isWindows) {
      final handle = await file.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.blockingExclusive, 0, 1);
        return await action();
      } finally {
        await handle.close();
      }
    }
    return _PosixFileLock.run(file, action);
  }

  static String? _normalize(String? email) {
    final owner = email?.trim().toLowerCase();
    return owner == null || owner.isEmpty ? null : owner;
  }

  static Future<PatternsCacheEpoch?> _load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null) return null;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return (
      generation: decoded['generation'] as int,
      owner: decoded['owner'] as String?,
    );
  }

  static Future<void> _save(PatternsCacheEpoch epoch) => _storage.write(
    key: _key,
    value: jsonEncode({'generation': epoch.generation, 'owner': epoch.owner}),
  );

  static PatternsCacheEpoch? _patternsEpoch(PatternsCacheEpoch saved) {
    final owner = saved.owner;
    return owner == null || owner.isEmpty ? null : saved;
  }

  static Future<PatternsCacheEpoch?> _current() async {
    final session = SessionStore();
    final token = await session.readToken();
    if (token == null || token.trim().isEmpty) return null;
    final saved = await _load();
    if (saved != null) return _patternsEpoch(saved);

    // Adopt credentials from installations that predate the session marker.
    return _commitLocked(() async {
      final current = await _load();
      if (current != null) return _patternsEpoch(current);
      final owner = _normalize(await session.readEmail());
      if (owner == null) return null;
      final initial = (generation: 0, owner: owner);
      await _save(initial);
      return initial;
    });
  }

  static Future<PatternsCacheEpoch?> capture() => _locked(_current);

  static Future<T?> read<T>(Future<T> Function(PatternsCacheEpoch) action) =>
      _locked(() async {
        final epoch = await _current();
        if (epoch == null) return null;
        return _commitLocked(
          () async => await _load() == epoch ? action(epoch) : null,
        );
      });

  static Future<bool> runIfCurrent(
    PatternsCacheEpoch epoch,
    Future<void> Function() action, {
    Future<void> Function()? prepare,
  }) => _locked(() async {
    if (await _current() != epoch) return false;
    if (prepare != null) await prepare();
    return _commitLocked(() async {
      if (await _load() != epoch) return false;
      await action();
      return true;
    });
  });

  /// Serialize credential reads and rotation with interactive sign-in and
  /// invalidation. A missing marker is the initial legacy generation.
  static Future<T> withAuthGeneration<T>(Future<T> Function(int?) action) =>
      _locked(() async => action(await _authGeneration()));

  static Future<int?> _authGeneration() async {
    final saved = await _load();
    if (saved == null) return 0;
    return saved.owner == null ? null : saved.generation;
  }

  /// Called under the primary lock, after checking the presented credentials.
  static Future<bool> persistAuthIfCurrent(
    int generation,
    Future<void> Function() write,
  ) => _commitLocked(() async {
    if (await _authGeneration() != generation) return false;
    await write();
    return true;
  });

  /// The owner becomes active only after its credentials have been written.
  /// A tombstone survives a partial write, so a claim cannot adopt mixed keys.
  static Future<void> signIn(String email, Future<void> Function() saveAuth) =>
      _locked(
        () => _commitLocked(() async {
          final saved = await _load();
          final previous = saved == null
              ? _normalize(await SessionStore().readEmail())
              : saved.owner;
          // Some social sign-ins can omit email. Keep auth usable in that
          // generation while withholding Patterns authority.
          final owner = _normalize(email) ?? '';
          final departing = saved?.generation ?? 0;
          // Allocate the new generation only when its credentials are ready.
          await _save((generation: departing, owner: null));
          _notifyAuthChange();
          if (previous != owner) await _wipe();
          await saveAuth();
          await _save((generation: departing + 1, owner: owner));
        }),
      );

  /// Called by register, login, and restored-session owner claims.
  static Future<void> claim(String? email) async {
    try {
      await read((epoch) async {
        final owner = _normalize(email);
        if (owner == null || owner != epoch.owner) return;
        await PatternSurfaceStore.instance.clearIfOwnerMismatch(owner);
        await CorrelationInsightStore.instance.clearIfOwnerMismatch(owner);
      });
    } catch (error) {
      debugPrint('Patterns cache owner claim failed: ${error.runtimeType}');
    }
  }

  /// Capture the departing generation before waiting for the primary lock or
  /// the server. Legacy sessions start at generation zero.
  static Future<int> teardownGeneration() async =>
      (await _load())?.generation ?? 0;

  /// Conditional expiry can clear only the generation and refresh token
  /// whose rejection the server reported.
  static Future<bool> end(
    Iterable<Future<void> Function()> clearAuth, {
    int? expectedGeneration,
    Future<bool> Function()? isRejectedPair,
  }) async {
    try {
      final departing = expectedGeneration ?? await teardownGeneration();
      Future<bool> invalidateAndWipe() => _commitLocked(() async {
        final saved = await _load();
        if ((saved?.generation ?? 0) != departing) return false;
        if (isRejectedPair != null &&
            ((saved != null && saved.owner == null) ||
                !await isRejectedPair())) {
          return false;
        }

        // Tombstone this generation in place. A retry can finish its cleanup,
        // while the next activation always allocates a higher generation.
        final tombstone = (generation: departing, owner: null);
        if (saved != tombstone) {
          await _save(tombstone);
          _notifyAuthChange();
        }
        final deletes = [...clearAuth, ..._cacheDeletes.values];
        await Future.wait(deletes.map((delete) async {
          if (await _load() != tombstone) {
            throw StateError('Session tombstone changed before cleanup');
          }
          await delete();
        }));
        for (final key in _cacheDeletes.keys) {
          if (await _storage.containsKey(key: key)) {
            throw StateError('Account data remains after session cleanup');
          }
        }
        return true;
      });

      var started = false;
      try {
        return await _locked(() {
          started = true;
          return invalidateAndWipe();
        });
      } catch (_) {
        // Explicit teardown can use the commit lock alone after a primary
        // setup failure. Expiry still requires the primary lock and token check.
        if (started || isRejectedPair != null) rethrow;
        return await invalidateAndWipe();
      }
    } catch (error) {
      debugPrint('Patterns cache session wipe failed: ${error.runtimeType}');
      forget();
      return false;
    }
  }

  static void forget() {
    PatternSurfaceStore.instance.forgetSession();
    CorrelationInsightStore.instance.forgetSession();
  }

  static final _cacheDeletes = <String, Future<void> Function()>{
    PatternSurfaceStore.storageKey:
        PatternSurfaceStore.instance.deleteForSession,
    CorrelationInsightStore.storageKey:
        CorrelationInsightStore.instance.deleteForSession,
    LabsOfflineCache.storageKey:
        () => _storage.delete(key: LabsOfflineCache.storageKey),
    SettingsStore.intakeTargetsKey:
        () => _storage.delete(key: SettingsStore.intakeTargetsKey),
    SpikeCaptureTimingStore.storageKey:
        () => _storage.delete(key: SpikeCaptureTimingStore.storageKey),
  };

  static Future<void> _wipe() =>
      Future.wait(_cacheDeletes.values.map((delete) => delete()));
}

// Dart File.lock uses process-owned fcntl locks on Android/Linux. flock
// locks the open file description, so separate handles in separate Flutter
// engines contend even inside the same process. The lock file stays in place.
class _PosixFileLock {
  static final _lib = Platform.isAndroid
      ? DynamicLibrary.open('libc.so')
      : DynamicLibrary.process();
  static final _open = _lib.lookupFunction<
    Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>),
    Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)
  >('fopen');
  static final _fd = _lib.lookupFunction<
    Int Function(Pointer<Void>), int Function(Pointer<Void>)
  >('fileno');
  static final _lock = _lib.lookupFunction<
    Int Function(Int, Int), int Function(int, int)
  >('flock');
  static final _close = _lib.lookupFunction<
    Int Function(Pointer<Void>), int Function(Pointer<Void>)
  >('fclose');
  // The finalizer passes the FILE* to fclose and ignores its int result.
  static final _finalizer = NativeFinalizer(
    _lib.lookup<NativeFinalizerFunction>('fclose'),
  );

  static Future<T> run<T>(File file, Future<T> Function() action) async {
    final handle = using((arena) => _open(
      file.path.toNativeUtf8(allocator: arena),
      'a'.toNativeUtf8(allocator: arena),
    ));
    if (handle == nullptr) {
      throw FileSystemException('Opening Patterns lock', file.path);
    }
    final resource = _PosixLockHandle(handle);
    try {
      const exclusiveNonblocking = 2 | 4; // LOCK_EX | LOCK_NB
      final fd = _fd(handle);
      if (fd < 0) {
        throw FileSystemException('Getting Patterns lock handle', file.path);
      }
      while (_lock(fd, exclusiveNonblocking) != 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      return await action();
    } finally {
      resource.close();
    }
  }
}

class _PosixLockHandle implements Finalizable {
  _PosixLockHandle(this._handle) {
    _PosixFileLock._finalizer.attach(this, _handle, detach: this);
  }

  final Pointer<Void> _handle;

  void close() {
    _PosixFileLock._finalizer.detach(this);
    _PosixFileLock._close(_handle); // Closing the description releases the lock.
  }
}
