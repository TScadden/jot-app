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
import 'settings_store.dart';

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
    final session = SessionStore();
    final token = await session.readToken();
    if (token == null || token.trim().isEmpty) return null;
    final saved = await _load();
    if (saved != null) {
      final owner = saved.owner;
      return owner == null || owner.isEmpty ? null : saved;
    }

    // Adopt credentials from installations that predate the session marker.
    final owner = _normalize(await session.readEmail());
    if (owner == null) return null;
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

  /// Serialize credential reads and rotation with interactive sign-in and
  /// invalidation. A missing marker is the initial legacy generation.
  static Future<T> withAuthGeneration<T>(Future<T> Function(int?) action) =>
      _locked(() async {
        final saved = await _load();
        if (saved == null) return action(0);
        return action(saved.owner == null ? null : saved.generation);
      });

  /// The owner becomes active only after its credentials have been written.
  /// A tombstone survives a partial write, so a claim cannot adopt mixed keys.
  static Future<void> signIn(String email, Future<void> Function() saveAuth) =>
      _locked(() async {
        final saved = await _load();
        final previous = saved == null
            ? _normalize(await SessionStore().readEmail())
            : saved.owner;
        // Some social sign-ins can omit email. Keep auth usable in that
        // generation while withholding Patterns authority.
        final owner = _normalize(email) ?? '';
        final generation = (saved?.generation ?? 0) + 1;
        await _save((generation: generation, owner: null));
        if (previous != owner) await _wipe();
        await saveAuth();
        await _save((generation: generation, owner: owner));
      });

  /// Called by register, login, and restored-session owner claims.
  static Future<void> claim(String? email) async {
    try {
      await _locked(() async {
        final owner = _normalize(email);
        if (owner == null || owner != (await _current())?.owner) return;
        await PatternSurfaceStore.instance.clearIfOwnerMismatch(owner);
        await CorrelationInsightStore.instance.clearIfOwnerMismatch(owner);
      });
    } catch (error) {
      debugPrint('Patterns cache owner claim failed: ${error.runtimeType}');
    }
  }

  /// Conditional expiry can clear only the generation and refresh token
  /// whose rejection the server reported.
  static Future<bool> end(
    Future<void> Function() clearAuth, {
    int? expectedGeneration,
    Future<bool> Function()? isRejectedPair,
  }) async {
    Future<bool> invalidateAndWipe() async {
      var shouldClear = isRejectedPair == null;
      try {
        final saved = await _load();
        final generation = saved?.generation ?? 0;
        if (isRejectedPair != null &&
            (generation != expectedGeneration ||
                (saved != null && saved.owner == null) ||
                !await isRejectedPair())) {
          return false;
        }
        shouldClear = true;
        await _save((generation: generation + 1, owner: null));
      } catch (error) {
        _reportWipeFailure(error);
      }
      if (!shouldClear) return false;
      try {
        await Future.wait([_wipe(), clearAuth()]);
      } catch (error) {
        _reportWipeFailure(error);
      }
      return true;
    }

    var started = false;
    try {
      return await _locked(() {
        started = true;
        return invalidateAndWipe();
      });
    } catch (error) {
      _reportWipeFailure(error);
      // Explicit teardown must invalidate and clear storage even when the
      // lock cannot be opened. Conditional expiry needs the lock to identify
      // the rejected pair and must never fall back to an unlocked clear.
      if (!started && isRejectedPair == null) return invalidateAndWipe();
      return false;
    }
  }

  static void _reportWipeFailure(Object error) {
    debugPrint('Patterns cache session wipe failed: ${error.runtimeType}');
    forget();
  }

  static void forget() {
    PatternSurfaceStore.instance.forgetSession();
    CorrelationInsightStore.instance.forgetSession();
  }

  static Future<void> _wipe() => Future.wait([
    PatternSurfaceStore.instance.deleteForSession(),
    CorrelationInsightStore.instance.deleteForSession(),
    // Clear the departing session's intake target history too.
    _storage.delete(key: SettingsStore.intakeTargetsKey),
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
