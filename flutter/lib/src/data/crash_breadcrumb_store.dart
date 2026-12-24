import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// What the last run died of, for the device diagnostics upload.
///
/// Dec 24, 2026. Tabs reports crashes to Sentry and Crashlytics, and a
/// Claude session can read neither, so a session asked to find out why
/// the app keeps closing has nothing to go on and has to ask the person
/// what they were doing. This store is
/// the smallest thing that fixes that: it records, on disk, the kind of
/// the last fatal error and the frames of it that are OUR code, plus
/// whether the previous run ended without saying goodbye.
///
/// That second part matters most. A process the system kills for memory
/// produces no Dart error at all — nothing is thrown, nothing is
/// reported, the app is simply gone. The only trace it leaves is a run
/// that started and never recorded a clean exit, which is what
/// [markRunning] and [markCleanExit] between them detect.
///
/// PRIVACY. An exception's message can carry health values (the same
/// reason CrashReporting scrubs exception values before any transport
/// sees them), so the message is NEVER stored. What is stored is the
/// error's runtime type, which is a class name, and stack frames that
/// name our own files and line numbers. Frames from outside
/// `package:tabs_lab/` are dropped rather than trusted.
class CrashBreadcrumbStore {
  CrashBreadcrumbStore._();

  static final CrashBreadcrumbStore instance = CrashBreadcrumbStore._();

  /// Frames kept from a stack trace. Enough to name the failing call
  /// path, short enough that the diagnostics payload stays small.
  static const int maxFrames = 8;

  @visibleForTesting
  static Directory? debugDirectoryOverride;

  Map<String, Object?>? _lastFatal;
  int? _uncleanExitAtMs;
  bool _warmed = false;

  /// The last fatal error recorded, or null. Shape:
  /// `{atMs, type, frames: [...], build}`.
  Map<String, Object?>? get lastFatal =>
      _lastFatal == null ? null : Map<String, Object?>.unmodifiable(_lastFatal!);

  /// When a previous run started that never recorded a clean exit, or
  /// null. A value here with no [lastFatal] at the same time is the
  /// signature of a process the system killed.
  int? get uncleanExitAtMs => _uncleanExitAtMs;

  @visibleForTesting
  void debugReset() {
    _lastFatal = null;
    _uncleanExitAtMs = null;
    _warmed = false;
  }

  Future<File?> _file() async {
    try {
      final dir = debugDirectoryOverride ??
          await getApplicationDocumentsDirectory();
      return File('${dir.path}/crash_breadcrumb.json');
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, Object?>> _read() async {
    final f = await _file();
    if (f == null) return {};
    try {
      if (!await f.exists()) return {};
      final raw = jsonDecode(await f.readAsString());
      return raw is Map<String, Object?> ? raw : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _write(Map<String, Object?> data) async {
    final f = await _file();
    if (f == null) return;
    try {
      await f.writeAsString(jsonEncode(data), flush: true);
    } catch (_) {
      // A breadcrumb must never break the run it describes.
    }
  }

  /// Called once at launch. Reads what the previous run left, decides
  /// whether it ended cleanly, and marks this run as in progress.
  Future<void> markRunning({required String? build, DateTime? now}) async {
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final prior = await _read();
    _warmed = true;

    final priorFatal = prior['lastFatal'];
    if (priorFatal is Map<String, Object?>) _lastFatal = priorFatal;

    // The previous run left `running` set, so it never reached
    // markCleanExit: it was killed, or it died in a way no handler saw.
    final priorRunning = prior['running'];
    if (priorRunning is int) _uncleanExitAtMs = priorRunning;

    await _write({
      'running': at,
      'build': build,
      if (_lastFatal != null) 'lastFatal': _lastFatal,
      if (_uncleanExitAtMs != null) 'uncleanExitAtMs': _uncleanExitAtMs,
    });
  }

  /// Called when the app leaves the foreground for good. Clears the
  /// in-progress mark, so the next launch does not read this run as
  /// having been killed.
  Future<void> markCleanExit() async {
    if (!_warmed) return;
    final prior = await _read();
    prior.remove('running');
    await _write(prior);
  }

  /// Records a fatal error for the NEXT launch to report. Stores the
  /// error's type and our own frames only — never its message.
  Future<void> recordFatal(
    Object error,
    StackTrace stackTrace, {
    String? build,
    DateTime? now,
  }) async {
    final entry = <String, Object?>{
      'atMs': (now ?? DateTime.now()).millisecondsSinceEpoch,
      'type': error.runtimeType.toString(),
      'frames': ownFrames(stackTrace),
      'build': ?build,
    };
    _lastFatal = entry;
    final prior = await _read();
    prior['lastFatal'] = entry;
    await _write(prior);
  }

  /// The frames of [stackTrace] that name our own code, as
  /// `file.dart:line`, newest first, at most [maxFrames].
  ///
  /// Only `package:tabs_lab/` frames are kept: a frame from a plugin or
  /// the framework can carry a closure name built from data, and our
  /// own files cannot.
  @visibleForTesting
  static List<String> ownFrames(StackTrace stackTrace) {
    final out = <String>[];
    for (final line in stackTrace.toString().split('\n')) {
      final m = RegExp(r'package:tabs_lab/([A-Za-z0-9_/.]+\.dart):(\d+)')
          .firstMatch(line);
      if (m == null) continue;
      out.add('${m.group(1)}:${m.group(2)}');
      if (out.length >= maxFrames) break;
    }
    return out;
  }
}
