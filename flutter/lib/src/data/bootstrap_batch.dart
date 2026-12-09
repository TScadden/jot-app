import 'dart:async';

const bootstrapFirebaseStepTimeout = Duration(seconds: 2);

/// Warm local state and start the optional Firebase integrations in parallel.
Future<void> runBootstrapBatch({
  required Future<void> Function() initializeFirebase,
  required bool Function() firebaseAvailable,
  required Future<void> Function() activateAppCheck,
  required Future<void> Function() warm,
  required Iterable<Future<void> Function()> load,
}) async {
  Future<void> runOptionalStep(Future<void> Function() step) async {
    try {
      await step().timeout(bootstrapFirebaseStepTimeout);
    } catch (_) {
      // Continue as on a platform initialization failure.
    }
  }

  Future<void> startFirebase() async {
    await runOptionalStep(initializeFirebase);
    if (firebaseAvailable()) {
      await runOptionalStep(activateAppCheck);
    }
  }

  await Future.wait([
    startFirebase(),
    warm(),
    for (final step in load) step(),
  ]);
}
