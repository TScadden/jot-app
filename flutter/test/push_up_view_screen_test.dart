// Push-Up View — widget tests (ACCEPTANCE D2/D4/D6): the
// screen runs over an injectable fake signal source; no camera
// or ML Kit is touched. Frames are scripted with explicit
// timestamps, so the face-lost beat is deterministic.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/push_up_view_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/features/tools/push_up_signal_source.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_screen.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

class FakeSignalSource implements PushUpSignalSource {
  final _controller = StreamController<PushUpFrame>.broadcast();
  PushUpSignalFailure? failure;
  bool started = false;
  bool disposed = false;
  Completer<void>? startGate;

  @override
  Stream<PushUpFrame> get frames => _controller.stream;

  @override
  Future<void> start() async {
    final f = failure;
    if (f != null) throw f;
    if (startGate != null) await startGate!.future;
    started = true;
  }

  @override
  Widget buildPreview(BuildContext context) =>
      const SizedBox(key: Key('fake-preview'));

  @override
  Future<void> dispose() async {
    disposed = true;
    // No awaited controller close: a broadcast controller's close
    // future does not complete in the fake-async zone once its only
    // subscription is cancelled, which would hang the screen's End
    // flow here while the real source's dispose completes normally.
    unawaited(_controller.close());
  }

  void emit(double? scale, int timestampMs) {
    if (!_controller.isClosed) {
      _controller.add(PushUpFrame(scale, timestampMs));
    }
  }
}

class FakeGateway implements PushUpSessionGateway {
  final List<QuickLogEntry> staged = [];
  bool stageResult = true;
  bool ownerCurrent = true;
  Completer<bool>? stageGate;
  int allocations = 0;
  int attempts = 0;
  @override
  Future<bool> bindOwner() async => ownerCurrent;
  @override
  Future<bool> isCurrent() async => ownerCurrent;

  @override
  Future<String> allocateEntryId() async {
    allocations++;
    return 'fake-entry-id';
  }

  @override
  Future<String?> resolveCategoryId() async => 'cat-exercise';

  @override
  Future<bool> stageEntry(QuickLogEntry entry) async {
    attempts++;
    final ok = stageGate == null ? stageResult : await stageGate!.future;
    if (ok && ownerCurrent) staged.add(entry);
    return ok && ownerCurrent;
  }
}

PushUpViewStore storeSeen(bool seen) {
  final values = <String, String>{
    if (seen) PushUpViewStore.rationaleSeenKey: 'true',
  };
  return PushUpViewStore.withStorage(
    read: (key) async => values[key],
    write: (key, value) async => values[key] = value,
  );
}

Future<void> openTool(
  WidgetTester tester, {
  required PushUpViewScreen screen,
}) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => screen),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

PushUpViewScreen buildScreen({
  required FakeSignalSource source,
  required FakeGateway gateway,
  bool rationaleSeen = true,
}) {
  return PushUpViewScreen(
    store: storeSeen(rationaleSeen),
    gateway: gateway,
    signalSourceFactory: () => source,
    keepAwake: (_) async => true,
  );
}

/// Emits [scales] at 100 ms intervals from [startMs], pumping
/// after each so the screen consumes them.
Future<void> emitFrames(
  WidgetTester tester,
  FakeSignalSource source,
  List<double?> scales, {
  int startMs = 1000,
}) async {
  var t = startMs;
  for ( final s in scales) {
    source.emit(s, t);
    t += 100;
    await tester.pump();
  }
  // One settling pump: a rep counted by the last frame marks the
  // tree dirty during that frame's own pump, so the rebuild lands
  // here — the same continuous rebuilding the live feed drives.
  await tester.pump();
}

/// Pumps in 50 ms steps until [finder] matches (or [maxPumps]
/// steps pass). The screen's flow transitions (End, Discard,
/// Save) chain several awaits — subscription cancel, source
/// dispose, keep-awake, gateway staging — and each await can
/// consume a full fake-async cycle, so a fixed pair of pumps
/// does not reliably land them. The caller's expect still
/// judges the outcome.
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int maxPumps = 40,
}) async {
  for (var i = 0; i < maxPumps && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The mirror of [pumpUntilFound] for route pops: the pop
/// starts only after the flow's await chain lands, and the
/// route stays in the tree until its transition completes.
Future<void> pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  int maxPumps = 40,
}) async {
  for (var i = 0; i < maxPumps && finder.evaluate().isNotEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Drives a fresh screen (rationale already seen) into the
/// counting phase with a calibrated counter.
Future<void> driveToCounting(
  WidgetTester tester,
  FakeSignalSource source,
) async {
  await emitFrames(tester, source, [0.28, 0.30, 0.32, 0.30]);
  expect(find.text(PushUpViewStrings.faceFoundLabel), findsOneWidget);
  await tester.pump(const Duration(milliseconds: 600)); // ticker
  await tester.tap(find.text(PushUpViewStrings.startLabel));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  expect(find.byKey(const ValueKey('push_up_set')), findsOneWidget);
}

void main() {
  test('the search shortcut is tester-enabled and founder-named', () {
    expect(defaultToolTiles.any((t) => t.id == 'push_up_view'), isFalse);
    expect(pushUpViewEnabled, isTrue);
    final tile = pushUpToolTile;
    expect(tile.title, 'Push-Up View');
    expect(tile.description, PushUpViewStrings.tileDescription);
  });

  testWidgets('first use opens on the rationale; Continue reaches setup',
      (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    await openTool(
      tester,
      screen: buildScreen(
        source: source,
        gateway: gateway,
        rationaleSeen: false,
      ),
    );
    // Juno §2: title, body, and the inseparable safety line.
    expect(find.text(PushUpViewStrings.rationaleTitle), findsOneWidget);
    expect(find.text(PushUpViewStrings.rationaleBody), findsOneWidget);
    expect(
      find.text(PushUpViewStrings.rationaleSafetyLine),
      findsOneWidget,
    );
    expect(source.started, isFalse); // camera cannot start yet

    await tester.tap(find.text(PushUpViewStrings.continueLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(source.started, isTrue);
    expect(find.text(PushUpViewStrings.setupGuidanceLine), findsOneWidget);
    expect(
      find.text(PushUpViewStrings.faceSearchingLabel),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'camera session: reps count, face-lost shows on the counter, '
      'Done reviews and Save stages the ruled entry', (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    await openTool(
      tester,
      screen: buildScreen(source: source, gateway: gateway),
    );
    await driveToCounting(tester, source);

    // One clean rep: down past 0.405, back past 0.336.
    await emitFrames(tester, source, [0.42, 0.45, 0.38, 0.33],
        startMs: 2000);
    expect(find.text('1'), findsWidgets);
    expect(find.descendant(of: find.byKey(const ValueKey('push_up_total')), matching: find.text('1')), findsOneWidget);

    // Face lost for over 1.5 s: the §7 line lands on the counter.
    await emitFrames(
      tester,
      source,
      List<double?>.filled(17, null),
      startMs: 2400,
    );
    expect(find.text(PushUpViewStrings.faceLostLine), findsOneWidget);
    // The face returns: the line clears.
    await emitFrames(tester, source, [0.30], startMs: 4200);
    expect(find.text(PushUpViewStrings.faceLostLine), findsNothing);
    expect(find.text('Face found. Resume from the top position.'), findsOneWidget);
    await tester.ensureVisible(find.text(PushUpViewStrings.resumeLabel));
    await tester.tap(find.text(PushUpViewStrings.resumeLabel));
    await tester.pump();

    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.doneTitle));
    expect(find.text(PushUpViewStrings.doneTitle), findsOneWidget);
    expect(
      find.text('Set 1'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('push_up_done_total')),
      findsOneWidget,
    );

    await tester.ensureVisible(find.text(PushUpViewStrings.saveLabel));
    await tester.tap(find.text(PushUpViewStrings.saveLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(gateway.staged, hasLength(1));
    final entry = gateway.staged.single;
    final payload = PushUpSessionPayload.tryParse(entry.manualText);
    expect(payload, isNotNull);
    expect(payload!.reps, 1);
    expect(payload.sets, [1]);
    expect(payload.mode, PushUpSessionMode.camera);
    expect(entry.body, startsWith('1 push-up · 1 set · '));
    await pumpUntilGone(tester, find.byType(PushUpViewScreen));
    expect(find.byType(PushUpViewScreen), findsNothing);
    expect(
      find.text(PushUpViewStrings.savedSnackbarLine),
      findsOneWidget,
    );
  });

  testWidgets('permission denial forks to tap mode, honestly labelled',
      (tester) async {
    final source = FakeSignalSource()
      ..failure = const PushUpSignalFailure(
        PushUpSignalFailureKind.permissionDenied,
        'CameraAccessDenied',
      );
    final gateway = FakeGateway();
    await openTool(
      tester,
      screen: buildScreen(source: source, gateway: gateway),
    );
    expect(
      find.text(PushUpViewStrings.permissionDeniedLine),
      findsOneWidget,
    );
    expect(find.text(PushUpViewStrings.tapModeOfferLine), findsOneWidget);

    await tester.tap(find.text(PushUpViewStrings.useTapModeLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(PushUpViewStrings.tapModeLabel), findsOneWidget);
    expect(find.text(PushUpViewStrings.tapHintLine), findsOneWidget);

    // Three taps on the screen body count three reps.
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('push_up_add_rep')));
      await tester.pump();
    }
    expect(find.descendant(of: find.byKey(const ValueKey('push_up_total')), matching: find.text('3')), findsOneWidget);

    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // The Done screen of a tap session carries the label too.
    expect(find.text(PushUpViewStrings.tapModeLabel), findsOneWidget);
    await tester.ensureVisible(find.text(PushUpViewStrings.saveLabel));
    await tester.tap(find.text(PushUpViewStrings.saveLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(gateway.staged, hasLength(1));
    final payload = PushUpSessionPayload.tryParse(
      gateway.staged.single.manualText,
    );
    expect(payload!.mode, PushUpSessionMode.tap);
    expect(payload.reps, 3);
    expect(
      gateway.staged.single.body,
      endsWith('· Tap mode'),
    );
  });

  testWidgets('zero-rep Done offers no Save; Discard leaves at once',
      (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    await openTool(
      tester,
      screen: buildScreen(source: source, gateway: gateway),
    );
    await driveToCounting(tester, source);
    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(
      tester,
      find.text(PushUpViewStrings.zeroRepsDoneLine),
    );
    expect(find.text(PushUpViewStrings.zeroRepsDoneLine), findsOneWidget);
    expect(find.text(PushUpViewStrings.saveLabel), findsNothing);
    await tester.ensureVisible(find.text(PushUpViewStrings.discardLabel));
    await tester.tap(find.text(PushUpViewStrings.discardLabel));
    await pumpUntilGone(tester, find.byType(PushUpViewScreen));
    expect(find.byType(PushUpViewScreen), findsNothing);
    expect(gateway.staged, isEmpty);
  });

  testWidgets('a failed save holds the session and Try again re-stages it',
      (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway()..stageResult = false;
    await openTool(
      tester,
      screen: buildScreen(source: source, gateway: gateway),
    );
    await driveToCounting(tester, source);
    await emitFrames(tester, source, [0.42, 0.45, 0.38, 0.33],
        startMs: 2000);
    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.doneTitle));
    await tester.ensureVisible(find.text(PushUpViewStrings.saveLabel));
    await tester.tap(find.text(PushUpViewStrings.saveLabel));
    await pumpUntilFound(
      tester,
      find.text(PushUpViewStrings.saveFailedLine),
    );
    expect(find.text(PushUpViewStrings.saveFailedLine), findsOneWidget);
    expect(find.text(PushUpViewStrings.saveRetryLabel), findsOneWidget);
    expect(find.byType(PushUpViewScreen), findsOneWidget);

    expect(gateway.allocations, 1);
    gateway.stageResult = true;
    await tester.tap(find.text(PushUpViewStrings.saveRetryLabel));
    await pumpUntilGone(tester, find.byType(PushUpViewScreen));
    expect(gateway.staged, hasLength(1));
    expect(gateway.allocations, 1);
    expect(find.byType(PushUpViewScreen), findsNothing);
  });

  testWidgets('Discard of a counted session asks first (Juno §15a)',
      (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    await openTool(
      tester,
      screen: buildScreen(source: source, gateway: gateway),
    );
    await driveToCounting(tester, source);
    await emitFrames(tester, source, [0.42, 0.45, 0.38, 0.33],
        startMs: 2000);
    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.doneTitle));
    await tester.ensureVisible(find.text(PushUpViewStrings.discardLabel));
    await tester.tap(find.text(PushUpViewStrings.discardLabel));
    await pumpUntilFound(
      tester,
      find.text(PushUpViewStrings.discardConfirmTitle),
    );
    expect(
      find.text(PushUpViewStrings.discardConfirmTitle),
      findsOneWidget,
    );
    expect(
      find.text(PushUpViewStrings.discardConfirmBody),
      findsOneWidget,
    );
    await tester.tap(find.text(PushUpViewStrings.discardCancelLabel));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(PushUpViewStrings.doneTitle), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('owner change discards pending session and never stages a log', (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    await openTool(tester, screen: buildScreen(source: source, gateway: gateway));
    await driveToCounting(tester, source);
    await emitFrames(tester, source, [0.42, 0.45, 0.33], startMs: 2000);
    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.doneTitle));
    gateway.ownerCurrent = false;
    await tester.ensureVisible(find.text(PushUpViewStrings.saveLabel));
    await tester.tap(find.text(PushUpViewStrings.saveLabel));
    await pumpUntilFound(tester, find.text('Your account changed. This session was not saved.'));
    expect(gateway.attempts, 0);
    expect(gateway.staged, isEmpty);
    expect(source.disposed, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('manual tap target, Pause and Next set cannot add accidental reps', (tester) async {
    final source = FakeSignalSource()..failure = const PushUpSignalFailure(
      PushUpSignalFailureKind.permissionDenied, 'CameraAccessDenied',
    );
    final gateway = FakeGateway();
    await openTool(tester, screen: buildScreen(source: source, gateway: gateway));
    await tester.tap(find.text(PushUpViewStrings.useTapModeLabel));
    await tester.pump(); await tester.pump(const Duration(milliseconds: 250));
    final counter = find.byKey(const ValueKey('push_up_add_rep'));
    await tester.tap(counter);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.ensureVisible(find.text(PushUpViewStrings.pauseLabel));
    await tester.tap(find.text(PushUpViewStrings.pauseLabel));
    await tester.pump();
    await tester.ensureVisible(find.text(PushUpViewStrings.nextSetLabel));
    await tester.tap(find.text(PushUpViewStrings.nextSetLabel));
    await tester.pump();
    await tester.ensureVisible(find.text(PushUpViewStrings.resumeLabel));
    await tester.tap(find.text(PushUpViewStrings.resumeLabel));
    await tester.pump();
    await tester.ensureVisible(counter);
    await tester.tap(counter);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.doneTitle));
    expect(gateway.staged, isEmpty);
    await tester.ensureVisible(find.text(PushUpViewStrings.saveLabel));
    await tester.tap(find.text(PushUpViewStrings.saveLabel));
    await pumpUntilGone(tester, find.byType(PushUpViewScreen));
    final payload = PushUpSessionPayload.tryParse(gateway.staged.single.manualText)!;
    expect(payload.reps, 2);
    expect(payload.sets, [1, 1]);
  });

  testWidgets('background releases camera; explicit Resume reconnects without resetting reps', (tester) async {
    final first = FakeSignalSource();
    final second = FakeSignalSource();
    final gateway = FakeGateway();
    var factories = 0;
    await openTool(tester, screen: PushUpViewScreen(
      store: storeSeen(true), gateway: gateway,
      signalSourceFactory: () => factories++ == 0 ? first : second,
      keepAwake: (_) async => true,
    ));
    await driveToCounting(tester, first);
    await emitFrames(tester, first, [0.42, 0.45, 0.33], startMs: 2000);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(first.disposed, isTrue);
    expect(find.text('Camera off · On-device'), findsOneWidget);
    expect(second.started, isFalse);
    await tester.ensureVisible(find.text(PushUpViewStrings.resumeLabel));
    await tester.tap(find.text(PushUpViewStrings.resumeLabel));
    await tester.pump(); await tester.pump(const Duration(milliseconds: 100));
    expect(second.started, isTrue);
    await emitFrames(tester, second, [0.30], startMs: 4000);
    await tester.ensureVisible(find.text(PushUpViewStrings.resumeLabel));
    await tester.tap(find.text(PushUpViewStrings.resumeLabel));
    await tester.pump();
    await emitFrames(tester, second, [0.30, 0.42, 0.45, 0.33], startMs: 5000);
    expect(find.descendant(of: find.byKey(const ValueKey('push_up_total')), matching: find.text('2')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(second.disposed, isTrue);
  });

  testWidgets('background during camera startup disposes the stale source', (tester) async {
    final source = FakeSignalSource()..startGate = Completer<void>();
    final gateway = FakeGateway();
    await openTool(tester, screen: buildScreen(source: source, gateway: gateway));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    source.startGate!.complete();
    await tester.pump(); await tester.pump(const Duration(milliseconds: 100));
    expect(source.disposed, isTrue);
    expect(find.text('Restart camera'), findsOneWidget);
    expect(find.byKey(const ValueKey('push_up_rep_ring')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rapid Save taps stage exactly one durable ID', (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway()..stageGate = Completer<bool>();
    await openTool(tester, screen: buildScreen(source: source, gateway: gateway));
    await driveToCounting(tester, source);
    await emitFrames(tester, source, [0.42, 0.45, 0.33], startMs: 2000);
    await tester.ensureVisible(find.text(PushUpViewStrings.endLabel));
    await tester.tap(find.text(PushUpViewStrings.endLabel));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.doneTitle));
    final save = find.text(PushUpViewStrings.saveLabel);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.tap(save, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(gateway.allocations, 1);
    expect(gateway.attempts, 1);
    gateway.stageGate!.complete(true);
    await pumpUntilGone(tester, find.byType(PushUpViewScreen));
    expect(gateway.staged, hasLength(1));
  });

  testWidgets('silent frame stream releases camera and offers reconnect', (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    var now = 1000;
    await openTool(tester, screen: PushUpViewScreen(
      store: storeSeen(true), gateway: gateway,
      signalSourceFactory: () => source,
      keepAwake: (_) async => true,
      clockMs: () => now,
    ));
    await driveToCounting(tester, source);
    await emitFrames(tester, source, [0.42, 0.45, 0.33], startMs: 2000);
    now += 1600;
    await tester.pump(const Duration(milliseconds: 600));
    expect(source.disposed, isTrue);
    expect(find.text('Camera off · On-device'), findsOneWidget);
    expect(find.text(PushUpViewStrings.resumeLabel), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('push_up_total')), matching: find.text('1')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('discard confirmation pauses counting behind the dialog', (tester) async {
    final source = FakeSignalSource();
    final gateway = FakeGateway();
    await openTool(tester, screen: buildScreen(source: source, gateway: gateway));
    await driveToCounting(tester, source);
    await emitFrames(tester, source, [0.42, 0.45, 0.33], startMs: 2000);
    await tester.tap(find.byType(BackButton));
    await pumpUntilFound(tester, find.text(PushUpViewStrings.discardConfirmTitle));
    await emitFrames(tester, source, [0.42, 0.45, 0.33], startMs: 3000);
    await tester.tap(find.text(PushUpViewStrings.discardCancelLabel));
    await tester.pump(); await tester.pump(const Duration(milliseconds: 200));
    expect(find.descendant(of: find.byKey(const ValueKey('push_up_total')), matching: find.text('1')), findsOneWidget);
    expect(find.text(PushUpViewStrings.resumeLabel), findsOneWidget);
    expect(gateway.staged, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

}
