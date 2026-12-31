import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/features/home/streak_celebration_screen.dart';

/// Dec 31, 2026 (founder): "Make it so you can't swipe away from
/// the streak screen and you have to click on the button".
///
/// The celebration is a takeover the user must acknowledge: the
/// Android back button and the predictive-back / edge-swipe
/// gesture (both of which arrive as a pop route request) must NOT
/// dismiss it, and neither must the tap-anywhere skip. Only the
/// button pops — "LET'S GO!" on normal days, "Continue" on
/// milestone days.
///
/// These tests never pumpAndSettle while the celebration is on
/// stage: the lit flame's flicker runs forever, so settling only
/// terminates once the screen is gone.
void main() {
  StreakCelebrationData data({bool milestone = false, int count = 21}) {
    return StreakCelebrationData(
      count: count,
      previousCount: count - 1,
      isMilestoneDay: milestone,
      week: [
        for (var i = 0; i < 7; i++)
          (
            label: ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'][i],
            counted: i <= 2,
            isToday: i == 2,
            restored: false,
          ),
      ],
    );
  }

  /// Pushes the celebration the way the presenter does.
  Future<void> pushCelebration(
    WidgetTester tester,
    StreakCelebrationData d,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () =>
                    StreakCelebrationScreen.show(context, data: d),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(StreakCelebrationScreen), findsOneWidget);
  }

  testWidgets('a back / swipe-away pop request does not dismiss it', (
    tester,
  ) async {
    await pushCelebration(tester, data());

    // The system pop request behind the back button and the
    // Android back gesture.
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(
      find.byType(StreakCelebrationScreen),
      findsOneWidget,
      reason: 'the celebration stays until the button is tapped',
    );

    // The tap-anywhere skip finishes the sequence; it must not
    // dismiss the screen either.
    await tester.tap(find.byType(StreakCelebrationScreen));
    await tester.pump();
    expect(find.byType(StreakCelebrationScreen), findsOneWidget);

    // Still immune once the sequence is over and the buttons live.
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(StreakCelebrationScreen), findsOneWidget);

    // The button is the one way out.
    await tester.tap(find.byKey(const Key('celebrationYay')));
    await tester.pumpAndSettle();
    expect(find.byType(StreakCelebrationScreen), findsNothing);
  });

  testWidgets('milestone day: back is ignored, Continue dismisses', (
    tester,
  ) async {
    await pushCelebration(tester, data(milestone: true, count: 30));
    await tester.tap(find.byType(StreakCelebrationScreen));
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(StreakCelebrationScreen), findsOneWidget);

    await tester.tap(find.byKey(const Key('celebrationContinue')));
    await tester.pumpAndSettle();
    expect(find.byType(StreakCelebrationScreen), findsNothing);
  });
}
