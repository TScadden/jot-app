import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'crash_breadcrumb_store.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'hc_coverage_store.dart';
import 'health_history_store.dart';
import 'health_history_sync.dart';
import 'process_exit_reasons.dart';
import 'tabs_backend.dart';

/// Device diagnostics upload (Dec 19, 2026).
///
/// Tyson asked for diagnostics Claude can read without screenshots. After
/// each capture run, each biometrics send and each app open, this posts a
/// small snapshot to `POST /api/device-diagnostics`; the account owner
/// reads them back through the `get_device_diagnostics` MCP tool.
///
/// The snapshot carries what the Heart read diagnostics card shows, plus
/// the running capture's step: codes, counts and times only. It never
/// carries a health value, a sample, an email or a token.
///
/// Off unless [enabled] (main() and the background dispatcher turn it
/// on), so tests never make the request. Throttled to one upload per
/// [minInterval] per isolate, except capture outcomes, which always go
/// (a capture that died is the thing being diagnosed). Never throws.
class DeviceDiagnosticsUpload {
  DeviceDiagnosticsUpload._();
  static final DeviceDiagnosticsUpload instance = DeviceDiagnosticsUpload._();

  bool enabled = false;
  static const Duration minInterval = Duration(minutes: 2);

  TabsBackend? _backend;
  DateTime? _lastSentAt;
  String? _build;
  Future<void> _tail = Future.value();

  Future<void> send(String trigger) {
    if (!enabled) return Future.value();
    final now = DateTime.now();
    final last = _lastSentAt;
    final always = trigger.startsWith('capture-');
    if (!always && last != null && now.difference(last) < minInterval) {
      return Future.value();
    }
    _lastSentAt = now;
    // One upload at a time, in order.
    return _tail = _tail.then((_) => _send(trigger)).catchError((_) {});
  }

  Future<void> _send(String trigger) async {
    try {
      final snapshot = await buildSnapshot(trigger);
      await (_backend ??= TabsBackend()).postDeviceDiagnostics(snapshot);
    } catch (_) {
      // Diagnostics must never fail the work they describe.
    }
  }

  Future<String?> _readBuild() async {
    if (_build != null) return _build;
    try {
      final info = await PackageInfo.fromPlatform();
      return _build = '${info.version}+${info.buildNumber}';
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  Future<Map<String, dynamic>> buildSnapshot(
    String trigger, {
    HealthHistoryStore? history,
    HcCoverageStore? coverage,
  }) async {
    final store = history ?? HealthHistoryStore.instance;
    final cov = coverage ?? HcCoverageStore.instance;
    try {
      await store.adoptWearPushOutcomeFromDisk();
    } catch (_) {}
    final now = DateTime.now();
    final startedAt = HealthHistorySync.captureStartedAtMs;
    final exits = await ProcessExitReasons.instance.read();
    return {
      'v': 1,
      'trigger': trigger,
      'atMs': now.millisecondsSinceEpoch,
      'tzOffsetMin': now.timeZoneOffset.inMinutes,
      'build': await _readBuild(),
      'platform': kIsWeb ? 'web' : Platform.operatingSystem,
      'capture': {
        'stage': HealthHistorySync.captureStage,
        'startedAtMs': startedAt,
        'runningForMs': startedAt == null
            ? null
            : now.millisecondsSinceEpoch - startedAt,
        'inFlight': HealthHistorySync.instance.captureInFlight,
        'lastCompletedAtMs': store.lastCaptureMs,
      },
      'diagnostics': {
        for (final e in store.lastCaptureDiagnostics.entries)
          e.key: e.value.toJson(),
      },
      'lastPass': cov.lastPass?.toJson(),
      // What the last run died of (Dec 24, 2026). `lastFatal` is the
      // type and our own frames of the last uncaught Dart error, never
      // its message. `uncleanExitAtMs` is when a previous run started
      // that never recorded a clean exit — the only trace a process
      // the system kills for memory leaves behind, because it throws
      // nothing for any handler to catch.
      'lastFatal': CrashBreadcrumbStore.instance.lastFatal,
      'uncleanExitAtMs': CrashBreadcrumbStore.instance.uncleanExitAtMs,
      // And what Android says killed it (Dec 31, 2026). `uncleanExitAtMs`
      // alone cannot tell a low-memory kill from a native crash, an ANR
      // or the user swiping the app away, and those need different
      // fixes. Codes and counters only; never the system's free-text
      // description. Empty off Android or when the read fails.
      'exits': [
        for (final exit in exits)
          {
            ...exit,
            if (exit['reason'] is int)
              'reasonName':
                  ProcessExitReasons.reasonName(exit['reason'] as int),
          },
      ],
    };
  }
}
