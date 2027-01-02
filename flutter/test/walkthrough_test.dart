// First-run walkthrough (Dec 24, 2026) — the spotlight tour the
// founder picked ("A — Spotlight tour") over Home.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_overlay.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_glass_light.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// A stand-in page carrying the spots the tour looks for. [absent]
/// names spots this page deliberately does NOT render, which is
/// how Home behaves when the check-in is answered (no feeling
/// strip) or on a layout with no dock.
Widget _page({Set<WalkthroughSpot> absent = const {}}) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          for (final spot in WalkthroughSpot.values)
            if (!absent.contains(spot))
              WalkthroughAnchor(
                spot: spot,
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
    expect(find.byType(BanditOnboardingAccent), findsOneWidget);
    final button = tester.widget<FilledButton>(find.byKey(const ValueKey('walkthrough_start')));
    expect(button.style!.foregroundColor!.resolve({}), NotelColors.onPrimary);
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
  test('Today Summary explains medication/habit plan and score breakdown', () {
    final step = kWalkthroughSteps.singleWhere((s) => s.spot == WalkthroughSpot.dailyScore);
    expect(step.title, 'Today Summary');
    expect(step.body, contains('medications and habits'));
    expect(step.body, contains('Daily Score'));
    expect(step.body, contains('when available'));
  });

  for (final style in ['solid', 'glass', 'light']) {
    testWidgets('dock spotlight follows actual $style pill at narrow large text',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pillKey = WalkthroughAnchors.keyFor(WalkthroughSpot.dock);
      final Widget dock = switch (style) {
        'solid' => NavDockSolid(selected: DockTab.home, onSelect: (_) {},
            pillKey: pillKey, showLabels: true),
        'glass' => NavDock(selected: DockTab.home, onSelect: (_) {}, pillKey: pillKey),
        _ => NavDockLightGlass(selected: DockTab.home, onSelect: (_) {}, pillKey: pillKey),
      };
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.7),
            viewPadding: const EdgeInsets.only(top: 24, bottom: 24),
            padding: const EdgeInsets.only(top: 24, bottom: 24),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Stack(children: [
            Positioned(left: 0, right: 0, bottom: 0, child: dock),
          ]),
        ),
      ));
      final pill = tester.getRect(find.byKey(pillKey));
      expect(pill.width, 288);
      expect(pill.height, style == 'solid' ? 58 : 62);
      expect(WalkthroughAnchors.rectOf(WalkthroughSpot.dock), pill);
      await _open(tester);
      final start = find.byKey(const ValueKey('walkthrough_start'));
      await tester.ensureVisible(start);
      await tester.pumpAndSettle();
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(find.text('Getting around'), findsOneWidget);
      final spotlight = tester.widget<AnimatedSpotlight>(find.byType(AnimatedSpotlight));
      expect(spotlight.pill, isTrue);
      expect(spotlight.hole.left, greaterThan(0));
      expect(spotlight.hole.right, lessThan(320));
      expect(spotlight.hole.bottom, lessThanOrEqualTo(674));
      expect(spotlight.hole.contains(pill.center), isTrue);
      expect(spotlight.hole.width, lessThanOrEqualTo(pill.width + 6));
      final tip = tester.getRect(find.byKey(const ValueKey('walkthrough_tip_surface')));
      expect(tip.overlaps(spotlight.hole), isFalse);
      for (final glyph in [Icons.home, Icons.assignment, Icons.edit, Icons.favorite]) {
        final finder = find.byIcon(glyph);
        expect(finder, findsOneWidget);
        expect(spotlight.hole.contains(tester.getCenter(finder)), isTrue);
      }
      if (style == 'solid') {
        for (final label in ['Home', 'Tools', 'Quick log', 'Heart']) {
          expect(spotlight.hole.contains(tester.getCenter(find.text(label))), isTrue);
        }
      }
      expect(tester.takeException(), isNull);
      final skip = find.byKey(const ValueKey('walkthrough_skip'));
      await tester.ensureVisible(skip);
      await tester.pumpAndSettle();
      await tester.tap(skip);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('an asynchronously answered check-in never leaves spotlight on replacement AI',
      (tester) async {
    late StateSetter update;
    var pending = true;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          update = setState;
          return Column(children: [
            if (pending)
              const WalkthroughAnchor(spot: WalkthroughSpot.feeling,
                child: SizedBox(height: 60, width: 200, child: Text('1   2   3   4   5')))
            else
              const SizedBox(height: 60, width: 200, child: Text('Talk with Bandit')),
            const WalkthroughAnchor(spot: WalkthroughSpot.rings,
              child: SizedBox(height: 60, width: 200)),
          ]);
        }),
      ),
    ));
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
    expect(find.text('How are you feeling?'), findsOneWidget);
    update(() => pending = false);
    await tester.pumpAndSettle();
    expect(find.text('How are you feeling?'), findsNothing);
    expect(find.text('Your day at a glance'), findsOneWidget);
    expect(WalkthroughAnchors.rectOf(WalkthroughSpot.feeling), isNull);
  });

}
