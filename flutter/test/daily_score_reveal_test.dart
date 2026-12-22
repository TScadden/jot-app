import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';

/// Daily Score reveal (Dec 22, 2026 motion pass).
///
/// The face used to paint straight into its final state. It now
/// plays a 900ms rise — liquid, arc and number driven by ONE curve
/// so they land on the same frame — followed by a glow pulse and a
/// small overshoot.
///
/// What these tests pin, and why:
/// - The number counts rather than appearing, and it is the SAME
///   progress that drives the paint, so checking the number mid
///   flight is a proxy for the arc and the liquid too (they read
///   `progress` from the one animation value).
/// - The reveal lands on the real score and stays there.
/// - Reduced motion renders the final state with no animation, as
///   everywhere else in the app.
/// - `onScoreArrives` does NOT play for a face that was built with
///   a score already in hand, which is what keeps the Home header
///   from replaying the reveal every time you navigate back.
Widget _wrap(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

/// The number currently painted in the face.
int? _shownNumber(WidgetTester tester) {
  final text = tester.widget<Text>(find.byType(Text).first).data;
  return text == '--' ? null : int.parse(text!);
}

void main() {
  testWidgets('onAppear counts up to the score instead of appearing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const DailyScoreFace(score: 78, size: 84, reveal: ScoreReveal.onAppear),
      ),
    );

    // First frame: the rise has not started, so the face is empty
    // rather than already showing the answer.
    expect(_shownNumber(tester), 0);

    // Mid flight (450ms of the 900ms rise): on the way up, and not
    // yet at the score. easeOutCubic is front-loaded, so by half
    // time the number is already past halfway — the assertion is
    // deliberately only "between", not an exact value, so the
    // curve can be retuned without rewriting the test.
    await tester.pump(const Duration(milliseconds: 450));
    final mid = _shownNumber(tester)!;
    expect(mid, greaterThan(0));
    expect(mid, lessThan(78));

    // The rise lands on the real score, and the tail (glow pulse +
    // overshoot) leaves it there.
    await tester.pump(const Duration(milliseconds: 450));
    expect(_shownNumber(tester), 78);
    await tester.pumpAndSettle();
    expect(_shownNumber(tester), 78);
  });

  testWidgets('reduced motion renders the final state, no animation', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const DailyScoreFace(score: 78, size: 84, reveal: ScoreReveal.onAppear),
        disableAnimations: true,
      ),
    );

    expect(_shownNumber(tester), 78);
    // Nothing is ticking: a pumpAndSettle with no scheduled frames
    // returns immediately and the number has not moved.
    await tester.pumpAndSettle();
    expect(_shownNumber(tester), 78);
  });

  testWidgets('onScoreArrives plays when the score lands, not on build', (
    tester,
  ) async {
    // Built with a score already in hand (re-entering Home): no
    // reveal, the face is simply correct.
    await tester.pumpWidget(
      _wrap(
        const DailyScoreFace(
          score: 64,
          size: 38,
          reveal: ScoreReveal.onScoreArrives,
        ),
      ),
    );
    expect(_shownNumber(tester), 64);

    // Built with no score (today not scored yet), then the score
    // arrives: that is the earned moment, so it reveals.
    await tester.pumpWidget(
      _wrap(
        const DailyScoreFace(
          score: null,
          size: 38,
          reveal: ScoreReveal.onScoreArrives,
        ),
      ),
    );
    expect(_shownNumber(tester), null);

    await tester.pumpWidget(
      _wrap(
        const DailyScoreFace(
          score: 64,
          size: 38,
          reveal: ScoreReveal.onScoreArrives,
        ),
      ),
    );
    expect(_shownNumber(tester), 0);
    await tester.pumpAndSettle();
    expect(_shownNumber(tester), 64);
  });

  testWidgets('a plain face (reveal none) still paints its final state', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(const DailyScoreFace(score: 91, size: 34)));
    expect(_shownNumber(tester), 91);
  });
}
