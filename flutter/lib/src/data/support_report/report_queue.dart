import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// The support_report/ directory's files (queue.json, install.json).
/// A seam so tests can inject an in-memory or throwing store.
abstract class ReportFiles {
  Future<String?> read(String name);

  /// Atomic: temp file + rename.
  Future<void> write(String name, String content);
  Future<void> delete(String name);
}

/// `<appSupport>/support_report/`. The app-support dir dies with an
/// uninstall (the reinstall rotation); never the Keychain. Android
/// excludes `file/support_report/` from backup and device transfer in
/// the manifest's backup rules; iOS sets NSURLIsExcludedFromBackupKey
/// on the directory through [_backupChannel] when it is created.
class DiskReportFiles implements ReportFiles {
  static const _backupChannel = MethodChannel('tabs/support_report_backup');
  Future<Directory>? _dir;

  Future<Directory> _directory() => _dir ??= () async {
        final base = await getApplicationSupportDirectory();
        final dir = Directory('${base.path}/support_report');
        await dir.create(recursive: true);
        if (Platform.isIOS) {
          await _backupChannel.invokeMethod<void>(
              'excludeFromBackup', dir.path);
        }
        return dir;
      }();

  @override
  Future<String?> read(String name) async {
    final f = File('${(await _directory()).path}/$name');
    return await f.exists() ? f.readAsString() : null;
  }

  @override
  Future<void> write(String name, String content) async {
    final path = '${(await _directory()).path}/$name';
    final tmp = File('$path.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(path);
  }

  @override
  Future<void> delete(String name) async {
    final f = File('${(await _directory()).path}/$name');
    if (await f.exists()) await f.delete();
  }
}

/// One async lock for every support_report file operation, each
/// section bounded at 2 s (design §2.5). A timed-out section keeps
/// the chain until it really ends, so sections never interleave.
class ReportLock {
  static const timeout = Duration(seconds: 2);
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() section) {
    final result = _tail.then((_) => section());
    _tail = result.then((_) {}, onError: (_) {});
    return result.timeout(timeout);
  }
}

enum Consent { none, manual, auto }

/// One queued report. [consent], [attempts], [nextTryAt] and
/// [queuedAt] are the local envelope: only [payload] is ever sent.
class QueuedReport {
  final Map<String, Object?> payload;
  final DateTime queuedAt;
  final Consent consent;
  final int attempts;
  final DateTime? nextTryAt;

  const QueuedReport({
    required this.payload,
    required this.queuedAt,
    this.consent = Consent.none,
    this.attempts = 0,
    this.nextTryAt,
  });

  String get ref => payload['ref'] as String;

  QueuedReport copyWith(
          {Consent? consent, int? attempts, DateTime? Function()? nextTryAt}) =>
      QueuedReport(
        payload: payload,
        queuedAt: queuedAt,
        consent: consent ?? this.consent,
        attempts: attempts ?? this.attempts,
        nextTryAt: nextTryAt == null ? this.nextTryAt : nextTryAt(),
      );

  Map<String, Object?> toJson() => {
        'payload': payload,
        'queued_at': queuedAt.toUtc().toIso8601String(),
        'consent': consent.name,
        'attempts': attempts,
        'next_try_at': nextTryAt?.toUtc().toIso8601String(),
      };

  static QueuedReport fromJson(Map<String, Object?> j) => QueuedReport(
        payload: (j['payload'] as Map).cast<String, Object?>(),
        queuedAt: DateTime.parse(j['queued_at'] as String),
        consent: Consent.values.byName(j['consent'] as String),
        attempts: j['attempts'] as int,
        nextTryAt: j['next_try_at'] == null
            ? null
            : DateTime.parse(j['next_try_at'] as String),
      );
}

/// The on-device queue (design §1.7): `queue.json`, at most 20
/// reports (oldest evicted), none older than 7 days, atomic writes
/// behind [ReportLock]. A corrupt file is deleted and the report in
/// flight at that moment is dropped.
class ReportQueue {
  static const fileName = 'queue.json';
  static const maxReports = 20;
  static const maxAge = Duration(days: 7);

  final ReportFiles _files;
  final ReportLock _lock;
  final DateTime Function() _now;
  List<QueuedReport>? _items;

  ReportQueue(this._files, this._lock, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  Future<List<QueuedReport>> _load() async {
    final cached = _items;
    if (cached != null) return cached;
    final raw = await _files.read(fileName);
    if (raw == null) return _items = [];
    try {
      return _items = [
        for (final j in jsonDecode(raw) as List)
          QueuedReport.fromJson((j as Map).cast<String, Object?>()),
      ];
    } catch (_) {
      _items = [];
      await _files.delete(fileName);
      rethrow;
    }
  }

  /// Runs [change] on a copy under the lock, prunes and caps, then
  /// writes atomically; memory changes only after the write lands.
  Future<T> _mutate<T>(T Function(List<QueuedReport> items) change) =>
      _lock.run(() async {
        final items = List.of(await _load());
        final result = change(items);
        final cutoff = _now().subtract(maxAge);
        items.removeWhere((r) => r.queuedAt.isBefore(cutoff));
        while (items.length > maxReports) {
          items.removeAt(0);
        }
        await _files.write(
            fileName, jsonEncode([for (final r in items) r.toJson()]));
        _items = items;
        return result;
      });

  /// The last loaded state, without IO (the backoff timer's read).
  List<QueuedReport> get cachedItems => _items ?? const [];

  Future<void> enqueue(QueuedReport report) =>
      _mutate((items) => items.add(report));

  /// The pruned queue, oldest first.
  Future<List<QueuedReport>> snapshot() => _mutate((items) => List.of(items));

  Future<void> remove(String ref) =>
      _mutate((items) => items.removeWhere((r) => r.ref == ref));

  Future<void> update(String ref, QueuedReport Function(QueuedReport) change) =>
      _mutate((items) {
        for (var i = 0; i < items.length; i++) {
          if (items[i].ref == ref) items[i] = change(items[i]);
        }
      });

  Future<void> updateAll(QueuedReport Function(QueuedReport) change) =>
      _mutate((items) {
        for (var i = 0; i < items.length; i++) {
          items[i] = change(items[i]);
        }
      });

  /// Sign-out: the whole queue goes; there is no retain path.
  Future<void> clear() {
    _items = [];
    return _lock.run(() async {
      _items = [];
      await _files.delete(fileName);
    });
  }
}
