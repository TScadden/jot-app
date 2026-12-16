import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../uuid_v4.dart';

/// Rotating anonymous install id stored in `<appSupport>/support_report/install.json`
/// (SPEC-P3-DESIGN.md Chapter 2 field 5 & Chapter 3 section 1.6).
///
/// - Created lazily on first [getOrCreate] call.
/// - Rotated when `now - created_at >= 30 days` (id and created_at replaced together).
/// - Deleted on sign-out via [clearOnSignOut].
/// - Corrupt files are deleted and recreated with a fresh UUIDv4.
/// - Excluded from device backups (Android backup-rules XML + iOS
///   `NSURLIsExcludedFromBackupKey` on the `support_report/` directory).
class InstallIdStore {
  InstallIdStore({
    Future<Directory> Function()? directoryProvider,
    DateTime Function()? now,
    Future<void> Function(String path)? excludeFromBackup,
  })  : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
        _now = now ?? _defaultNow,
        _excludeFromBackup = excludeFromBackup ?? _defaultIosBackupExclude;

  static const String subDirName = 'support_report';
  static const String fileName = 'install.json';
  static const Duration rotationInterval = Duration(days: 30);
  static const Duration lockTimeout = Duration(seconds: 2);
  static const MethodChannel _backupChannel =
      MethodChannel('com.notel.tabs/support_report_backup');

  static DateTime _defaultNow() => DateTime.now().toUtc();

  static Future<void> _defaultIosBackupExclude(String dirPath) async {
    if (!Platform.isIOS) return;
    try {
      await _backupChannel.invokeMethod<void>(
        'excludeFromBackup',
        <String, Object>{'path': dirPath},
      );
    } on MissingPluginException {
      // Native iOS handler not registered (e.g. unit test environment).
    } on PlatformException {
      // Never block or throw across the reporter boundary.
    }
  }

  final Future<Directory> Function() _directoryProvider;
  final DateTime Function() _now;
  final Future<void> Function(String path) _excludeFromBackup;

  bool _lockBusy = false;
  final List<Completer<void>> _lockWaiters = <Completer<void>>[];
  String? _cachedId;
  DateTime? _cachedCreatedAt;

  /// `created_at` of the id last returned by [getOrCreate] (null after sign-out).
  DateTime? get cachedCreatedAt => _cachedCreatedAt;

  Future<T> _withLock<T>(Future<T> Function() action) async {
    while (_lockBusy) {
      final waiter = Completer<void>();
      _lockWaiters.add(waiter);
      Timer? waitTimer;
      try {
        waitTimer = Timer(lockTimeout, () {
          _lockWaiters.remove(waiter);
          if (!waiter.isCompleted) {
            waiter.completeError(
              TimeoutException('InstallIdStore lock wait timed out', lockTimeout),
            );
          }
        });
        await waiter.future;
      } finally {
        waitTimer?.cancel();
      }
    }
    _lockBusy = true;
    try {
      return await _withTimeout(action, lockTimeout);
    } finally {
      _lockBusy = false;
      while (_lockWaiters.isNotEmpty) {
        final next = _lockWaiters.removeAt(0);
        if (!next.isCompleted) {
          next.complete();
          break;
        }
      }
    }
  }

  static Future<T> _withTimeout<T>(
    Future<T> Function() action,
    Duration timeout,
  ) {
    final completer = Completer<T>();
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('InstallIdStore operation timed out', timeout),
        );
      }
    });
    Future<T>.sync(action).then(
      (value) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    return completer.future;
  }

  Future<Directory> _supportDir() async {
    final base = await _directoryProvider();
    return Directory('${base.path}${Platform.pathSeparator}$subDirName');
  }

  Future<File> _installFile(Directory dir) async {
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  /// Returns the current valid install id, lazily creating or rotating it
  /// if absent, corrupt, or at least 30 days old.
  Future<String> getOrCreate() {
    return _withLock<String>(() async {
      final currentNow = _now().toUtc();

      if (_cachedId != null &&
          _cachedCreatedAt != null &&
          currentNow.difference(_cachedCreatedAt!) < rotationInterval) {
        final dir = await _supportDir();
        final file = await _installFile(dir);
        if (await file.exists()) {
          final parsed = await _tryRead(file);
          if (parsed != null &&
              parsed.id == _cachedId &&
              currentNow.difference(parsed.createdAt) < rotationInterval) {
            return parsed.id;
          }
        }
      }

      final dir = await _supportDir();
      final file = await _installFile(dir);

      if (await file.exists()) {
        final parsed = await _tryRead(file);
        if (parsed != null &&
            currentNow.difference(parsed.createdAt) < rotationInterval) {
          _cachedId = parsed.id;
          _cachedCreatedAt = parsed.createdAt;
          return parsed.id;
        }
        // Expired or corrupt: delete before recreating.
        await _safeDelete(file);
      }

      return _mintAndPersist(dir, file, currentNow);
    });
  }

  /// Deletes `install.json` and clears the in-memory cache (sign-out / session expiry).
  Future<void> clearOnSignOut() {
    return _withLock<void>(() async {
      _cachedId = null;
      _cachedCreatedAt = null;
      final dir = await _supportDir();
      final file = await _installFile(dir);
      await _safeDelete(file);
    });
  }

  Future<_InstallRecord?> _tryRead(File file) async {
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final id = decoded['id'];
      final createdAtRaw = decoded['created_at'];
      if (id is! String || !isUuidV4(id)) return null;
      if (createdAtRaw is! String) return null;
      final createdAt = DateTime.tryParse(createdAtRaw)?.toUtc();
      if (createdAt == null) return null;
      return _InstallRecord(id: id, createdAt: createdAt);
    } catch (_) {
      return null;
    }
  }

  Future<String> _mintAndPersist(
    Directory dir,
    File target,
    DateTime nowUtc,
  ) async {
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    await _excludeFromBackup(dir.path);

    final freshId = generateUuidV4();
    final payload = jsonEncode(<String, String>{
      'id': freshId,
      'created_at': nowUtc.toIso8601String(),
    });

    final nonce = Random.secure().nextInt(0x7fffffff);
    final tmp = File('${target.path}.tmp.$nonce');
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(target.path);

    _cachedId = freshId;
    _cachedCreatedAt = nowUtc;
    return freshId;
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore deletion errors during cleanup/recovery.
    }
  }
}

class _InstallRecord {
  const _InstallRecord({required this.id, required this.createdAt});

  final String id;
  final DateTime createdAt;
}
