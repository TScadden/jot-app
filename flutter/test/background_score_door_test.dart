import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// MORNING SCORE LATENCY (Jan 1, 2027).
///
/// Founder: "Why are we waiting for sleep and HRV when Google
/// health already has it and it should have passed to health
/// connect". Google Health publishes a night's sleep and HRV to
/// Health Connect well after its own screens show them — about an
/// hour on his device that morning. So the wake that matters is
/// the one that reads those three values, and the morning is
/// exactly when the full pass is at its worst: calories time out,
/// the spike walk grinds tens of thousands of samples, the pass
/// takes 5 to 6 minutes, and Android killed the app for low
/// memory five times in one morning. A wake that costs six
/// minutes and is killed reads nothing at all.
///
/// The rule pinned here: while today has no score, a background
/// wake takes the SCORE DOOR — the three score reads and the
/// writing down — and the full pass resumes once the score lands.
void main() {
  test('a background wake takes the score door while today is unscored', () {
    expect(
        HealthHistorySync.backgroundShouldTakeScoreDoor(todayHasScore: false),
        isTrue);
  });

  test('a background wake takes the full pass once today is scored', () {
    expect(
        HealthHistorySync.backgroundShouldTakeScoreDoor(todayHasScore: true),
        isFalse,
        reason: 'calories, the spike walk and the battery catch-up are '
            'best-effort work the day still owes once the score is in');
  });
}
