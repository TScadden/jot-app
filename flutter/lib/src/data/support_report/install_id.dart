import 'dart:async';
import 'dart:convert';

import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';

/// Rotating anonymous install id (design §1.6, J-field 5, J-C 10): a
/// random UUIDv4 in `support_report/install.json` with `created_at`.
/// Rotates at 30 days (checked at every [current]), on sign-out
/// ([reset] deletes the file) and on reinstall (the app-support dir
/// dies with the app). Never derived from any hardware, advertising
/// or account identifier; never in the Keychain or a backup.
class InstallId {
  static const fileName = 'install.json';
  static const lifetime = Duration(days: 30);

  final ReportFiles _files;
  final ReportLock _lock;
  final DateTime Function() _now;
  String? _id;
  DateTime? _createdAt;

  InstallId(this._files, this._lock, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  /// Adopts the stored id unless [current] already minted one. A
  /// corrupt file is deleted (the next [current] mints fresh).
  Future<void> load() => _lock.run(() async {
        final raw = await _files.read(fileName);
        if (raw == null || _id != null) return;
        try {
          final j = (jsonDecode(raw) as Map).cast<String, Object?>();
          final id = j['id'] as String;
          final created = DateTime.parse(j['created_at'] as String);
          if (_id == null) {
            _id = id;
            _createdAt = created;
          }
        } catch (_) {
          await _files.delete(fileName);
        }
      });

  /// Synchronous: the in-memory id, minted (and persisted in the
  /// background) when absent or 30 days old.
  String current() {
    final now = _now();
    final created = _createdAt;
    if (_id == null || created == null || now.difference(created) >= lifetime) {
      _id = generateUuidV4();
      _createdAt = now;
      final body = jsonEncode(
          {'id': _id, 'created_at': now.toUtc().toIso8601String()});
      unawaited(_lock
          .run(() => _files.write(fileName, body))
          .catchError((Object _) {}));
    }
    return _id!;
  }

  /// Sign-out: forget the id and delete the file.
  Future<void> reset() {
    _id = null;
    _createdAt = null;
    return _lock.run(() => _files.delete(fileName));
  }
}
