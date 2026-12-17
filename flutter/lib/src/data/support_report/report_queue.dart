import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import 'report_vocab.dart';

/// Local-only consent state for a queued support report envelope.
/// Never transmitted on the wire.
enum QueuedReportConsent {
  none('none'),
  manual('manual'),
  auto('auto');

  const QueuedReportConsent(this.wire);
  final String wire;

  static QueuedReportConsent? tryParse(String? raw) {
    switch (raw) {
      case 'none':
        return QueuedReportConsent.none;
      case 'manual':
        return QueuedReportConsent.manual;
      case 'auto':
        return QueuedReportConsent.auto;
      default:
        return null;
    }
  }
}

/// One queued support report envelope persisted in `queue.json`.
/// Only [payload] is transmitted by the sender; [queuedAt], [consent],
/// [attempts], and [nextTryAt] are local envelope fields.
class QueuedReport {
  const QueuedReport({
    required this.ref,
    required this.payload,
    required this.queuedAt,
    required this.consent,
    this.attempts = 0,
    this.nextTryAt,
  });

  final ReportRef ref;
  final Map<String, Object?> payload;
  final DateTime queuedAt;
  final QueuedReportConsent consent;
  final int attempts;
  final DateTime? nextTryAt;

  String get formattedRef => ref.formatted;

  QueuedReport copyWith({
    QueuedReportConsent? consent,
    int? attempts,
    DateTime? nextTryAt,
    bool clearNextTryAt = false,
  }) {
    return QueuedReport(
      ref: ref,
      payload: payload,
      queuedAt: queuedAt,
      consent: consent ?? this.consent,
      attempts: attempts ?? this.attempts,
      nextTryAt: clearNextTryAt ? null : (nextTryAt ?? this.nextTryAt),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'payload': payload,
        'queued_at': queuedAt.toUtc().toIso8601String(),
        'consent': consent.wire,
        'attempts': attempts,
        'next_try_at': nextTryAt?.toUtc().toIso8601String(),
      };

  static QueuedReport? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final payloadRaw = raw['payload'];
    final queuedAtRaw = raw['queued_at'];
    final consentRaw = raw['consent'];
    final attemptsRaw = raw['attempts'];
    final nextTryAtRaw = raw['next_try_at'];

    if (payloadRaw is! Map<String, dynamic>) return null;
    final refRaw = payloadRaw['ref'];
    final ref = refRaw is String ? ReportRef.tryParse(refRaw) : null;
    if (ref == null) return null;

    if (queuedAtRaw is! String) return null;
    final queuedAt = DateTime.tryParse(queuedAtRaw)?.toUtc();
    if (queuedAt == null) return null;

    final consent =
        consentRaw is String ? QueuedReportConsent.tryParse(consentRaw) : null;
    if (consent == null) return null;

    if (attemptsRaw is! int || attemptsRaw < 0) return null;

    DateTime? nextTryAt;
    if (nextTryAtRaw != null) {
      if (nextTryAtRaw is! String) return null;
      nextTryAt = DateTime.tryParse(nextTryAtRaw)?.toUtc();
      if (nextTryAt == null) return null;
    }

    return QueuedReport(
      ref: ref,
      payload: Map<String, Object?>.from(payloadRaw),
      queuedAt: queuedAt,
      consent: consent,
      attempts: attemptsRaw,
      nextTryAt: nextTryAt,
    );
  }
}

/// On-device support report queue persisted in `<appSupport>/support_report/queue.json`
/// (SPEC-P3-DESIGN.md Chapter 2 retention & Chapter 3 section 1.7).
///
/// - Max 20 entries; evicts the oldest when full.
/// - Prunes entries older than 7 days at [init], on every [enqueue], and on [pruneExpired].
/// - Atomic writes (temp file + rename) behind a single async lock with a 2 s timeout.
/// - Corrupt `queue.json` is deleted and recreated empty.
/// - Whole queue file deleted on sign-out via [clearOnSignOut].
class ReportQueue {
  ReportQueue({
    Future<Directory> Function()? directoryProvider,
    DateTime Function()? now,
    Random? random,
  })  : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
        _now = now ?? _defaultNow,
        _random = random ?? Random.secure();

  static const String subDirName = 'support_report';
  static const String fileName = 'queue.json';
  static const int maxEntries = 20;
  static const Duration maxAge = Duration(days: 7);
  static const Duration lockTimeout = Duration(seconds: 2);

  static DateTime _defaultNow() => DateTime.now().toUtc();

  /// Returns true when a server response status means the report should be
  /// permanently deleted from the device queue (2xx accepted/idempotent,
  /// permanent schema/size rejection 400/413/422, or 401/403).
  static bool shouldDeleteForHttpStatus(int statusCode) {
    return (statusCode >= 200 && statusCode < 300) ||
        statusCode == 400 ||
        statusCode == 401 ||
        statusCode == 403 ||
        statusCode == 413 ||
        statusCode == 422;
  }

  final Future<Directory> Function() _directoryProvider;
  final DateTime Function() _now;
  final Random _random;

  bool _lockBusy = false;
  final List<Completer<void>> _lockWaiters = <Completer<void>>[];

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
              TimeoutException('ReportQueue lock wait timed out', lockTimeout),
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
          TimeoutException('ReportQueue operation timed out', timeout),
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

  Future<File> _queueFile(Directory dir) async {
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  /// Loads `queue.json`, recovers from corruption by deleting and recreating
  /// empty, and prunes any entries older than 7 days.
  Future<void> init() {
    return _withLock<void>(() async {
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      final readResult = await _readOrRecover(dir, file);
      final pruned = _pruneList(readResult.entries, _now().toUtc());
      if (readResult.recovered || pruned.length != readResult.entries.length) {
        await _writeAtomic(dir, file, pruned);
      }
    });
  }

  /// Enqueues [payload], assigning a fresh unique Crockford base32 [ReportRef]
  /// (unless a valid unique one is already present in `payload['ref']`) and
  /// `queued_at`, pruning entries > 7 days old, and evicting the oldest entry
  /// when at the 20-entry cap.
  ///
  /// Returns the persisted [QueuedReport], or `null` if the lock times out or
  /// persistence fails.
  Future<QueuedReport?> enqueue(
    Map<String, Object?> payload, {
    QueuedReportConsent consent = QueuedReportConsent.none,
  }) async {
    try {
      return await _withLock<QueuedReport>(() async {
        final dir = await _supportDir();
        final file = await _queueFile(dir);
        final currentNow = _now().toUtc();

        final readResult = await _readOrRecover(dir, file);
        final entries = _pruneList(readResult.entries, currentNow);

        final existingRefs = entries.map((e) => e.ref.wire).toSet();
        final payloadCopy = Map<String, Object?>.from(payload);

        final providedRef = payloadCopy['ref'] is String
            ? ReportRef.tryParse(payloadCopy['ref'] as String)
            : null;
        ReportRef ref;
        if (providedRef != null && !existingRefs.contains(providedRef.wire)) {
          ref = providedRef;
        } else {
          ref = _mintUniqueRef(existingRefs);
        }
        payloadCopy['ref'] = ref.wire;

        final item = QueuedReport(
          ref: ref,
          payload: payloadCopy,
          queuedAt: currentNow,
          consent: consent,
        );

        entries.add(item);
        entries.sort((a, b) => a.queuedAt.compareTo(b.queuedAt));
        while (entries.length > maxEntries) {
          entries.removeAt(0);
        }

        await _writeAtomic(dir, file, entries);
        return item;
      });
    } catch (_) {
      return null;
    }
  }

  /// Returns all non-expired entries ordered oldest-to-newest.
  Future<List<QueuedReport>> listEntries() {
    return _withLock<List<QueuedReport>>(() async {
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      final readResult = await _readOrRecover(dir, file);
      final pruned = _pruneList(readResult.entries, _now().toUtc());
      if (readResult.recovered || pruned.length != readResult.entries.length) {
        await _writeAtomic(dir, file, pruned);
      }
      return List<QueuedReport>.unmodifiable(pruned);
    });
  }

  /// Prunes entries older than 7 days (called before send passes).
  Future<void> pruneExpired() {
    return _withLock<void>(() async {
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      if (!await file.exists()) return;
      final readResult = await _readOrRecover(dir, file);
      final pruned = _pruneList(readResult.entries, _now().toUtc());
      if (readResult.recovered || pruned.length != readResult.entries.length) {
        await _writeAtomic(dir, file, pruned);
      }
    });
  }

  /// Removes the entry matching [ref] (wire or formatted `XXXX-XXXX`).
  Future<bool> removeByRef(String ref) {
    return _withLock<bool>(() async {
      final parsedRef = ReportRef.tryParse(ref);
      if (parsedRef == null) return false;
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      if (!await file.exists()) return false;
      final readResult = await _readOrRecover(dir, file);
      final before = readResult.entries.length;
      final updated = readResult.entries
          .where((e) => e.ref.wire != parsedRef.wire)
          .toList();
      if (readResult.recovered || updated.length != before) {
        await _writeAtomic(dir, file, updated);
      }
      return updated.length != before;
    });
  }

  /// Records the outcome of a send attempt: deletes on 2xx/400/413/422,
  /// otherwise increments `attempts` and sets `nextTryAt`.
  Future<void> recordSendResult(
    String ref, {
    required int? statusCode,
    DateTime? nextTryAt,
  }) {
    return _withLock<void>(() async {
      final parsedRef = ReportRef.tryParse(ref);
      if (parsedRef == null) return;
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      if (!await file.exists()) return;
      final readResult = await _readOrRecover(dir, file);
      final entries = List<QueuedReport>.from(readResult.entries);
      final idx = entries.indexWhere((e) => e.ref.wire == parsedRef.wire);
      if (idx == -1) return;

      if (statusCode != null && shouldDeleteForHttpStatus(statusCode)) {
        entries.removeAt(idx);
      } else {
        final current = entries[idx];
        entries[idx] = current.copyWith(
          attempts: current.attempts + 1,
          nextTryAt: nextTryAt,
        );
      }
      await _writeAtomic(dir, file, entries);
    });
  }

  /// Updates consent for a single queued report.
  Future<void> markConsent(String ref, QueuedReportConsent consent) {
    return _withLock<void>(() async {
      final parsedRef = ReportRef.tryParse(ref);
      if (parsedRef == null) return;
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      if (!await file.exists()) return;
      final readResult = await _readOrRecover(dir, file);
      var changed = readResult.recovered;
      final updated = readResult.entries.map((e) {
        if (e.ref.wire == parsedRef.wire && e.consent != consent) {
          changed = true;
          return e.copyWith(consent: consent, clearNextTryAt: true);
        }
        return e;
      }).toList();
      if (changed) {
        await _writeAtomic(dir, file, updated);
      }
    });
  }

  /// Marks every queued report as `manual` (used by Settings > Send support report).
  Future<void> markAllManual() {
    return _withLock<void>(() async {
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      if (!await file.exists()) return;
      final readResult = await _readOrRecover(dir, file);
      final pruned = _pruneList(readResult.entries, _now().toUtc());
      final updated = pruned
          .map((e) => e.copyWith(
                consent: QueuedReportConsent.manual,
                clearNextTryAt: true,
              ))
          .toList();
      await _writeAtomic(dir, file, updated);
    });
  }

  /// Downgrades any `auto`-consented queued reports to `none` when the user
  /// turns automatic sending OFF (J-C 9).
  Future<void> downgradeAutoToNone() {
    return _withLock<void>(() async {
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      if (!await file.exists()) return;
      final readResult = await _readOrRecover(dir, file);
      var changed = readResult.recovered;
      final updated = readResult.entries.map((e) {
        if (e.consent == QueuedReportConsent.auto) {
          changed = true;
          return e.copyWith(consent: QueuedReportConsent.none);
        }
        return e;
      }).toList();
      if (changed) {
        await _writeAtomic(dir, file, updated);
      }
    });
  }

  /// Deletes the entire `queue.json` file on sign-out / session expiry.
  Future<void> clearOnSignOut() {
    return _withLock<void>(() async {
      final dir = await _supportDir();
      final file = await _queueFile(dir);
      await _safeDelete(file);
    });
  }

  ReportRef _mintUniqueRef(Set<String> existing) {
    for (var i = 0; i < 16; i++) {
      final candidate = ReportRef.generate(random: _random);
      if (!existing.contains(candidate.wire)) return candidate;
    }
    return ReportRef.generate(random: _random);
  }

  List<QueuedReport> _pruneList(List<QueuedReport> entries, DateTime nowUtc) {
    final kept = entries
        .where((e) => nowUtc.difference(e.queuedAt) < maxAge)
        .toList();
    kept.sort((a, b) => a.queuedAt.compareTo(b.queuedAt));
    while (kept.length > maxEntries) {
      kept.removeAt(0);
    }
    return kept;
  }

  Future<_QueueReadResult> _readOrRecover(Directory dir, File file) async {
    if (!await file.exists()) {
      return const _QueueReadResult(entries: <QueuedReport>[], recovered: false);
    }
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        await _safeDelete(file);
        return const _QueueReadResult(entries: <QueuedReport>[], recovered: true);
      }
      final parsed = <QueuedReport>[];
      for (final item in decoded) {
        final entry = QueuedReport.tryFromJson(item);
        if (entry == null) {
          await _safeDelete(file);
          return const _QueueReadResult(entries: <QueuedReport>[], recovered: true);
        }
        parsed.add(entry);
      }
      return _QueueReadResult(entries: parsed, recovered: false);
    } catch (_) {
      await _safeDelete(file);
      return const _QueueReadResult(entries: <QueuedReport>[], recovered: true);
    }
  }

  Future<void> _writeAtomic(
    Directory dir,
    File target,
    List<QueuedReport> entries,
  ) async {
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final encoded = jsonEncode(entries.map((e) => e.toJson()).toList());
    final nonce = _random.nextInt(0x7fffffff);
    final tmp = File('${target.path}.tmp.$nonce');
    await tmp.writeAsString(encoded, flush: true);
    await tmp.rename(target.path);
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}

class _QueueReadResult {
  const _QueueReadResult({required this.entries, required this.recovered});

  final List<QueuedReport> entries;
  final bool recovered;
}
