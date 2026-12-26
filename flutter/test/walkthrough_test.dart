// First-run walkthrough (Dec 24, 2026) — the spotlight tour the
// founder picked ("A — Spotlight tour") over Home.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_overlay.dart';

/// A stand-in page carrying the spots the tour looks for. [absent]
/// names spots this page deliberately does NOT render, which is
/// how Home behaves when the check-in is answered (no feeling
/// strip) or on a layout with no dock.
Widget _page({
  Set<WalkthroughSpot> absent = const {},
  Set<WalkthroughSpot> hidden = const {},
}) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          for (final spot in WalkthroughSpot.values)
            if (!absent.contains(spot))
              WalkthroughAnchor(
                spot: spot,
                visible: !hidden.contains(spot),
                child: SizedBox(height: 60, width: 200, child: Text('$spot')),
              ),
        ],
      ),
    ),
  );
}

Future<void> _open(WidgetTester tester) async {
  final context = tester.element(find.byType(Scaffold));
  showFirstRunWalkthrough(context);
  await tester.pumpAndSettle();
}

void main() {
  setUp(WalkthroughAnchors.reset);

  testWidgets('anchors report the rect of the widget they wrap',
      (tester) async {
    await tester.pumpWidget(_page());
    final rect = WalkthroughAnchors.rectOf(WalkthroughSpot.rings);
    expect(rect, isNotNull);
    expect(rect!.height, 60);
    expect(rect.width, 200);
  });

  testWidgets('an unmounted spot has no rect', (tester) async {
    await tester.pumpWidget(_page(absent: {WalkthroughSpot.dock}));
    expect(WalkthroughAnchors.rectOf(WalkthroughSpot.dock), isNull);
    expect(WalkthroughAnchors.rectOf(WalkthroughSpot.logs), isNotNull);
  });

  testWidgets('the tour opens on the intro card, not a spotlight',
      (tester) async {
    await tester.pumpWidget(_page());
    await _open(tester);
    expect(find.text("You're all set up"), findsOneWidget);
    expect(find.byKey(const ValueKey('walkthrough_coach_card')), findsNothing);
  });

  testWidgets('every step is shown once, in order, then the closing card',
      (tester) async {
    await tester.pumpWidget(_page());
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    for (final step in kWalkthroughSteps) {
      expect(find.text(step.title), findsOneWidget,
          reason: 'expected the tour to stop at ${step.spot}');
      await tester.tap(find.byKey(const ValueKey('walkthrough_next')));
      await tester.pumpAndSettle();
    }
    expect(find.text("That's the tour"), findsOneWidget);
  });

  testWidgets('a spot that is not on screen is left out of the tour',
      (tester) async {
    await tester.pumpWidget(_page(absent: {WalkthroughSpot.feeling}));
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    expect(find.text('How are you feeling?'), findsNothing);
    expect(find.text('Your day at a glance'), findsOneWidget);
  });

  testWidgets('Skip ends the tour and takes the overlay away',
      (tester) async {
    await tester.pumpWidget(_page());
    var closed = false;
    final context = tester.element(find.byType(Scaffold));
    showFirstRunWalkthrough(context).then((_) => closed = true);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('walkthrough_skip')));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(find.byKey(const ValueKey('walkthrough_coach_card')), findsNothing);
  });

  testWidgets('"I\'ll poke around myself" ends it from the intro card',
      (tester) async {
    await tester.pumpWidget(_page());
    var closed = false;
    final context = tester.element(find.byType(Scaffold));
    showFirstRunWalkthrough(context).then((_) => closed = true);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('walkthrough_decline')));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  });

  testWidgets('the screen underneath cannot be tapped while the tour is up',
      (tester) async {
    var tapsUnderneath = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: WalkthroughAnchor(
          spot: WalkthroughSpot.logs,
          child: GestureDetector(
            onTap: () => tapsUnderneath++,
            child: const SizedBox(height: 60, width: 200),
          ),
        ),
      ),
    ));
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(100, 30));
    await tester.pumpAndSettle();
    expect(tapsUnderneath, 0);
  });

  testWidgets('a laid-out but hidden feeling anchor is skipped',
      (tester) async {
    await tester.pumpWidget(_page(hidden: {WalkthroughSpot.feeling}));
    expect(WalkthroughAnchors.rectOf(WalkthroughSpot.feeling), isNull);
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    expect(find.text('How are you feeling?'), findsNothing);
    expect(find.text('Your day at a glance'), findsOneWidget);
  });

  testWidgets('dev replay can be opened twice; Skip and system Back close it',
      (tester) async {
    await tester.pumpWidget(_page());
    Future<void> openReplay() async {
      final context = tester.element(find.byType(Scaffold));
      final navigator = Navigator.of(context);
      navigator.push(WalkthroughReplayRoute());
      await tester.pumpAndSettle();
      expect(find.text("You're all set up"), findsOneWidget);
    }

    await openReplay();
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    expect(find.text(kWalkthroughSteps.first.title), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('walkthrough_skip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('walkthrough_coach_card')), findsNothing);
    expect(find.byType(Scaffold), findsOneWidget);

    await openReplay();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text("You're all set up"), findsNothing);
    expect(find.byType(Scaffold), findsOneWidget);
  });
}
