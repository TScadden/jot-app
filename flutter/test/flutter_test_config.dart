import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Every authenticated session read runs under the Patterns cache locks
  // (Dec 14 cross-account fix). Unit tests have no path_provider plugin,
  // so serialize in-process by default. Suites that exercise the real
  // file lock set PatternsCacheSession.debugLockFile in their own setUp.
  PatternsCacheSession.debugInProcessLocks = true;
  setUp(() {
    PatternsCacheSession.debugResetInProcessLocks();
    // Captures can warm coverage as an unawaited side effect of a vitals load.
    // Give the singleton a local disk so widget tests don't wait on an
    // unregistered secure-storage channel in their fake clock.
    final disk = <String, String>{};
    HcCoverageStore.instance
      ..debugReset()
      ..debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async { disk[key] = value; },
        delete: (key) async { disk.remove(key); },
      );
  });
  await testMain();
}
