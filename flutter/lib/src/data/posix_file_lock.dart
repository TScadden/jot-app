import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Runs [action] while holding an exclusive lock on [file],
/// creating the file if needed. The lock file itself carries no
/// data and stays in place.
///
/// On POSIX (Android, iOS, macOS, Linux) this uses flock(2) via
/// [PosixFileLock]: Dart's File.lock uses process-owned fcntl
/// locks on those platforms, so several isolates inside one
/// process (the foreground engine and the background/worker
/// engines share a process on Android) can each believe they hold
/// an "exclusive" lock, and closing any one descriptor drops the
/// process's locks for everyone. flock locks the open file
/// description instead, so separate handles contend even inside
/// the same process — which is the whole point. On Windows,
/// File.lock (LockFileEx) is per-handle already, so it is used
/// directly.
///
/// There is deliberately NO fallback: if the lock cannot be
/// opened or acquired, this throws and [action] never runs. A
/// caller that cannot lock must fail its operation, never execute
/// it unlocked.
Future<T> runWithFileLock<T>(File file, Future<T> Function() action) async {
  if (Platform.isWindows) {
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.blockingExclusive, 0, 1);
      return await action();
    } finally {
      await handle.close();
    }
  }
  return PosixFileLock.run(file, action);
}

// Dart File.lock uses process-owned fcntl locks on Android/Linux.
// flock locks the open file description, so separate handles in
// separate Flutter engines contend even inside the same process.
// The lock file stays in place. (Extracted Dec 25, 2026 from
// PatternsCacheSession, where this was proven first, so the
// encrypted file cache can share the exact same mechanism.)
class PosixFileLock {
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
      throw FileSystemException('Opening lock file', file.path);
    }
    final resource = _PosixLockHandle(handle);
    try {
      const exclusiveNonblocking = 2 | 4; // LOCK_EX | LOCK_NB
      final fd = _fd(handle);
      if (fd < 0) {
        throw FileSystemException('Getting lock handle', file.path);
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
    PosixFileLock._finalizer.attach(this, _handle, detach: this);
  }

  final Pointer<Void> _handle;

  void close() {
    PosixFileLock._finalizer.detach(this);
    PosixFileLock._close(_handle); // Closing the description releases the lock.
  }
}
