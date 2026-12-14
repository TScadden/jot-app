import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'correlation_insight_store.dart';
import 'pattern_surface_store.dart';
import 'session_store.dart';

typedef PatternsCacheEpoch = ({int generation, String? owner});

/// Shared write authority for both derived Patterns caches. Every epoch read,
/// write check, and wipe uses the same lock in both Flutter engines.
class PatternsCacheSession {
  static const _key = 'patterns_cache_session_v1';
  static const _storage = FlutterSecureStorage();

  @visibleForTesting
  static File? debugLockFile;

  static Future<T> _locked<T>(Future<T> Function() action) async {
    final file = debugLockFile ?? File(
      '${(await getApplicationSupportDirectory()).path}/patterns_cache.lock',
    );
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

  static Future<String?> _authenticatedOwner() async {
    final session = SessionStore();
    final token = await session.readToken();
    if (token == null || token.trim().isEmpty) return null;
    return _normalize(await session.readEmail());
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

  static Future<PatternsCacheEpoch?> _current() async {
    final owner = await _authenticatedOwner();
    if (owner == null) return null;
    final saved = await _load();
    if (saved != null) return saved.owner == owner ? saved : null;

    // Adopt installations that already have an authenticated session.
    final initial = (generation: 0, owner: owner);
    await _save(initial);
    return initial;
  }

  static Future<PatternsCacheEpoch?> capture() => _locked(_current);

  static Future<T?> read<T>(Future<T> Function(PatternsCacheEpoch) action) =>
      _locked(() async {
        final epoch = await _current();
        return epoch == null ? null : action(epoch);
      });

  static Future<bool> runIfCurrent(
    PatternsCacheEpoch epoch,
    Future<void> Function() action,
  ) => _locked(() async {
    if (await _current() != epoch) return false;
    await action();
    return true;
  });

  /// Close the old write authority before an interactive sign-in can start
  /// replacing the auth keys. Token refreshes do not enter this path.
  static Future<void> prepareSignIn(String email) async {
    try {
      await _locked(() async {
        final saved = await _load();
        final previous = saved == null
            ? _normalize(await SessionStore().readEmail())
            : saved.owner;
        if (previous == null || previous == _normalize(email)) return;
        await _save((generation: (saved?.generation ?? 0) + 1, owner: null));
        await _wipe();
      });
    } catch (error) {
      debugPrint('Patterns cache account switch failed: ${error.runtimeType}');
    }
  }

  /// Called by register, login, and restored-session owner claims.
  static Future<void> claim(String? email) async {
    try {
      await _locked(() async {
        final owner = _normalize(email);
        if (owner == null || owner != await _authenticatedOwner()) return;
        final saved = await _load();
        var generation = saved?.generation ?? 0;
        if (saved != null && saved.owner != owner) {
          if (saved.owner != null) {
            await _save((generation: ++generation, owner: null));
          }
          // A tombstone also lets the next sign-in retry an interrupted wipe.
          await _wipe();
        }
        await PatternSurfaceStore.instance.clearIfOwnerMismatch(owner);
        await CorrelationInsightStore.instance.clearIfOwnerMismatch(owner);
        await _save((generation: generation, owner: owner));
      });
    } catch (error) {
      debugPrint('Patterns cache owner claim failed: ${error.runtimeType}');
    }
  }

  /// Start deleting auth keys immediately, even if an in-progress commit
  /// holds the lock. Keep the lock until auth clears so a queued claim cannot
  /// reopen the session between the tombstone and the auth deletion.
  static Future<void> end(Future<void> Function() clearAuth) async {
    final clearingAuth = clearAuth();
    try {
      await _locked(() async {
        try {
          final generation = (await _load())?.generation ?? 0;
          await _save((generation: generation + 1, owner: null));
          await _wipe();
        } finally {
          await clearingAuth;
        }
      });
    } catch (error) {
      debugPrint('Patterns cache session wipe failed: ${error.runtimeType}');
      forget();
      await clearingAuth;
    }
  }

  static void forget() {
    PatternSurfaceStore.instance.forgetSession();
    CorrelationInsightStore.instance.forgetSession();
  }

  static Future<void> _wipe() => Future.wait([
    PatternSurfaceStore.instance.deleteForSession(),
    CorrelationInsightStore.instance.deleteForSession(),
  ]);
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
