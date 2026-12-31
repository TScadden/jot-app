import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Why the last runs of this app ended, as Android itself recorded it.
///
/// Dec 31, 2026. [CrashBreadcrumbStore] can tell that a run died without
/// saying goodbye, but not what killed it: a process the system stops
/// throws nothing for any handler to catch, so the breadcrumb's
/// `uncleanExitAtMs` is set and `lastFatal` is empty whether the app was
/// killed for memory, died in native code, was declared not responding,
/// or was swiped away by the user. Those four need completely different
/// fixes, and sessions have had to guess between them twice now.
///
/// Android keeps the answer in `ActivityManager`'s historical exit
/// reasons, which survive the process that died and reach back several
/// runs, so one build carrying this reports the kills that already
/// happened as well as the next one.
///
/// PRIVACY. Only the platform's integer codes, the memory counters and
/// the timestamp are read. The system's `description` is free text and
/// is never requested — same rule as the breadcrumb's exception
/// messages.
class ProcessExitReasons {
  ProcessExitReasons._();

  static final ProcessExitReasons instance = ProcessExitReasons._();

  static const MethodChannel _channel =
      MethodChannel('com.notel.notel/app_info');

  /// Entries kept. The platform side asks for the same number; this is
  /// the belt to its braces, so a surprising answer cannot inflate the
  /// diagnostics payload.
  static const int maxEntries = 5;

  /// Never let a diagnostics field hold up the snapshot it rides on.
  static const Duration readTimeout = Duration(seconds: 2);

  /// Test seam: force the platform gate on or off. Null (production)
  /// asks the running platform.
  @visibleForTesting
  static bool? debugSupportedOverride;

  static bool get _supported =>
      debugSupportedOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// The recent exits, newest first, or an empty list when the platform
  /// keeps no history (iOS, web, Android below 11) or anything at all
  /// goes wrong. Never throws.
  Future<List<Map<String, Object?>>> read() async {
    if (!_supported) return const [];
    try {
      final raw = await _channel
          .invokeMethod<List<Object?>>('getExitReasons')
          .timeout(readTimeout);
      if (raw == null) return const [];
      final out = <Map<String, Object?>>[];
      for (final entry in raw) {
        if (out.length >= maxEntries) break;
        if (entry is! Map) continue;
        final row = <String, Object?>{};
        for (final key in const [
          'reason',
          'status',
          'importance',
          'pssKb',
          'rssKb',
          'atMs',
        ]) {
          final value = entry[key];
          // Integers only, by construction: anything else is dropped
          // rather than forwarded to the server unexamined.
          if (value is int) row[key] = value;
        }
        if (row.isNotEmpty) out.add(row);
      }
      return out;
    } catch (_) {
      // Diagnostics are best effort. A missing handler (an older build's
      // engine, the Lab, a background isolate) is the ordinary case.
      return const [];
    }
  }

  /// The plain-language name of an [ApplicationExitInfo] reason code, for
  /// anyone reading a snapshot without the platform docs open. Unknown
  /// codes keep their number.
  static String reasonName(int reason) => switch (reason) {
        0 => 'unknown',
        1 => 'exit-self',
        2 => 'signaled',
        3 => 'low-memory',
        4 => 'crash-dart-or-java',
        5 => 'crash-native',
        6 => 'anr',
        7 => 'initialization-failure',
        8 => 'permission-change',
        9 => 'excessive-resource-usage',
        10 => 'user-requested',
        11 => 'user-stopped',
        12 => 'dependency-died',
        13 => 'other',
        14 => 'freezer',
        15 => 'package-state-change',
        16 => 'package-updated',
        _ => 'code-$reason',
      };
}
