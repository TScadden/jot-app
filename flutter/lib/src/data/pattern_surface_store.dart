import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'pattern_surface.dart';
import 'patterns_cache_session.dart';

/// On-device cache for the Patterns surface snapshot
/// (patterns-surface package). The house pattern of
/// CorrelationInsightStore, verbatim in contract: one versioned JSON
/// blob in FlutterSecureStorage, lazy warm, account binding by
/// normalized owner email (a blob owned by a different account is
/// dropped, never served), never-throws [read] for the refresh path
/// and a failure-distinguishing [readOrThrow] for the surface
/// (load-failed is not loaded-empty, H1-08). The store never
/// computes anything.
class PatternSurfaceStore {
  static const String storageKey = 'pattern_surface_v1';
  static const int blobVersion = 1;

  static final PatternSurfaceStore instance =
      PatternSurfaceStore._internal(foreground: true);
  PatternSurfaceStore._internal({this._foreground = false});

  /// Refresh-local memory. The refresher holds the session fence for disk access.
  factory PatternSurfaceStore.forRefresh() => PatternSurfaceStore._internal();

  /// Fresh non-singleton instance for tests.
  factory PatternSurfaceStore.testInstance() => PatternSurfaceStore._internal();

  Future<String?> Function(String key) _read = (key) =>
      const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write = (key, value) =>
      const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete = (key) =>
      const FlutterSecureStorage().delete(key: key);

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
  }

  PatternSurfaceSnapshot? _snapshot;
  bool _warmed = false;
  bool _loadFailed = false;
  String? _ownerEmail;
  final bool _foreground;
  PatternsCacheEpoch? _epoch;

  bool get loadFailed => _loadFailed;
  String? get ownerEmail => _ownerEmail;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  void _resetMemory() {
    _snapshot = null;
    _ownerEmail = null;
    _warmed = false;
    _loadFailed = false;
  }

  @visibleForTesting
  void debugReset() => forgetSession();

  void forgetSession() {
    _epoch = null;
    _resetMemory();
  }

  /// Called with the shared session lock held. Let a failed delete surface
  /// so the session tombstone stays in place until the wipe can be retried.
  Future<void> deleteForSession() async {
    forgetSession();
    await _delete(storageKey);
  }

  /// Wipes memory + disk. Never throws.
  Future<void> clear() async {
    _resetMemory();
    _warmed = true;
    try {
      await _delete(storageKey);
    } catch (_) {}
  }

  /// Same contract as CorrelationInsightStore.clearIfOwnerMismatch.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null) return false;
    if (!_warmed) await warmFromDisk();
    if (_ownerEmail == expected) return false;
    if (_ownerEmail == null && _snapshot == null) {
      _ownerEmail = expected;
      return false;
    }
    await clear();
    _ownerEmail = expected;
    return true;
  }

  /// Cold-start warm. Never throws; a missing/empty blob is the
  /// legitimate empty store, an unreadable one sets [loadFailed].
  Future<void> warmFromDisk({String? currentEmail}) async {
    final expected = _normalizeEmail(currentEmail);
    if (_warmed) {
      if (expected != null) await clearIfOwnerMismatch(expected);
      return;
    }
    Map<String, dynamic> map;
    try {
      final raw = await _read(storageKey);
      if (raw == null || raw.isEmpty) {
        if (expected != null) _ownerEmail = expected;
        _warmed = true;
        return;
      }
      map = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      _loadFailed = true;
      if (expected != null) _ownerEmail = expected;
      _warmed = true;
      return;
    }
    final blobOwner = _normalizeEmail(map['ownerEmail']?.toString());
    final hasData = map['snapshot'] != null;
    if (expected != null &&
        blobOwner != expected &&
        (blobOwner != null || hasData)) {
      _resetMemory();
      _warmed = true;
      _ownerEmail = expected;
      try {
        await _delete(storageKey);
      } catch (_) {}
      return;
    }
    if (hasData) {
      final parsed = PatternSurfaceSnapshot.fromJson(map['snapshot']);
      // A present snapshot of another schema is dropped, not served;
      // a present-but-malformed one is a load failure.
      if (parsed == null && map['snapshot'] is! Map) _loadFailed = true;
      _snapshot = parsed;
    }
    _ownerEmail = expected ?? blobOwner;
    _warmed = true;
  }

  /// The stored snapshot, or null. Never throws.
  Future<PatternSurfaceSnapshot?> read() async {
    try {
      return await readOrThrow();
    } catch (_) {
      return null;
    }
  }

  /// Like [read], but throws when the disk warm hit a genuine
  /// read/decode failure.
  Future<PatternSurfaceSnapshot?> readOrThrow({bool reload = false}) async {
    if (_foreground) {
      return PatternsCacheSession.read<PatternSurfaceSnapshot?>((epoch) async {
        // The background refresher writes through another instance.
        if (reload || _epoch != epoch) forgetSession();
        _epoch = epoch;
        if (!_warmed) await warmFromDisk(currentEmail: epoch.owner);
        return _readSnapshot();
      });
    }
    if (!_warmed) await warmFromDisk();
    return _readSnapshot();
  }

  PatternSurfaceSnapshot? _readSnapshot() {
    if (_loadFailed) {
      throw StateError('PatternSurfaceStore: snapshot could not be read.');
    }
    return _snapshot;
  }

  /// Replaces the stored snapshot and persists. Never throws.
  Future<void> write(PatternSurfaceSnapshot snapshot) async {
    if (!_warmed) await warmFromDisk();
    _snapshot = snapshot;
    _loadFailed = false;
    try {
      await _write(
        storageKey,
        jsonEncode({
          'version': blobVersion,
          'ownerEmail': _ownerEmail,
          'snapshot': snapshot.toJson(),
        }),
      );
    } catch (_) {
      // Memory keeps the snapshot; disk misses this refresh only.
    }
  }
}
