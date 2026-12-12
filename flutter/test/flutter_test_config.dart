import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() {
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
