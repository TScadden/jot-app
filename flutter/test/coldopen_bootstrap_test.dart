import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/bootstrap_batch.dart';

void main() {
  testWidgets('independent startup steps run while Firebase is pending',
      (tester) async {
    final firebase = Completer<void>();
    final check = Completer<void>();
    final warm = Completer<void>();
    final events = <String>[];
    final boot = runBootstrapBatch(
      initializeFirebase: () {
        events.add('firebase');
        return firebase.future;
      },
      firebaseAvailable: () => true,
      activateAppCheck: () {
        events.add('app check');
        return check.future;
      },
      warm: () {
        events.add('warm');
        return warm.future;
      },
      load: [
        () async => events.add('settings'),
        () async => events.add('analytics'),
      ],
    );
    await tester.pump();
    final beforeFirebase = List<String>.of(events);
    firebase.complete();
    await tester.pump();
    check.complete();
    warm.complete();
    await boot;

    expect(beforeFirebase, ['firebase', 'warm', 'settings', 'analytics']);
    expect(events.last, 'app check');
  });

  for (final stallFirebase in [true, false]) {
    testWidgets(
        '${stallFirebase ? 'Firebase' : 'App Check'} cannot wedge startup',
        (tester) async {
      final stalled = Completer<void>();
      var appCheckStarted = false;
      var finished = false;
      final boot = runBootstrapBatch(
        initializeFirebase: () async {
          if (stallFirebase) await stalled.future;
        },
        firebaseAvailable: () => !stallFirebase,
        activateAppCheck: () {
          appCheckStarted = true;
          return stalled.future;
        },
        warm: () async {},
        load: const [],
      ).then((_) => finished = true);
      await tester.pump();
      expect(finished, isFalse);
      await tester.pump(bootstrapFirebaseStepTimeout);
      expect(finished, isTrue);
      expect(appCheckStarted, !stallFirebase);
      stalled.complete();
      await boot;
    });
  }

  testWidgets('Firebase timeout still checks for an already available app',
      (tester) async {
    final stalled = Completer<void>();
    var appCheckStarted = false;
    final boot = runBootstrapBatch(
      initializeFirebase: () => stalled.future,
      firebaseAvailable: () => true,
      activateAppCheck: () async {
        appCheckStarted = true;
      },
      warm: () async {},
      load: const [],
    );
    await tester.pump(bootstrapFirebaseStepTimeout);
    await boot;

    expect(appCheckStarted, isTrue);
  });
}
