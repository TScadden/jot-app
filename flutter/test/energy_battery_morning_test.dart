import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;

BatteryCalibrationDay _day(
  String date,
  double euSpent, {
  bool hasData = true,
  double wakingCoverageMinutes = 480,
}) => BatteryCalibrationDay(
  date: date,
  hasData: hasData,
  wakingCoverageMinutes: wakingCoverageMinutes,
  euSpent: euSpent,
);

double _refine(
  double currentB0,
  List<BatteryCalibrationDay> days, {
  Duration elapsed = const Duration(days: 7),
  bool crashHold = false,
}) => refineBatteryB0(
  currentB0: currentB0,
  days: days,
  asOfDate: '2026-12-29',
  elapsed: elapsed,
  crashHold: crashHold,
);

void main() {
  test('m1 Daily Score tiers include both sides of every cutoff', () {
    for (final (score, tier) in [
      (100, 100),
      (80, 100),
      (79, 90),
      (65, 90),
      (64, 75),
      (50, 75),
      (49, 60),
      (35, 60),
      (34, 45),
      (1, 45),
    ]) {
      final morning = computeBatteryMorningStart(
        scoreValue: score,
        legsPresent: 3,
      );
      expect(morning.isPreStart, isFalse, reason: 'score $score');
      expect(morning.startPercent, tier, reason: 'score $score');
      expect(morning.hold, BatteryHold.none);
    }
  });

  test('m2 yesterday below zero caps a raise and records crash hold', () {
    final morning = computeBatteryMorningStart(
      scoreValue: 80,
      legsPresent: 3,
      previousStartPercent: 75,
      previousEndRemainingPercent: -0.01,
    );
    expect(morning.startPercent, 75);
    expect(morning.hold, BatteryHold.crash);

    final atZero = computeBatteryMorningStart(
      scoreValue: 80,
      legsPresent: 3,
      previousStartPercent: 75,
      previousEndRemainingPercent: 0,
    );
    expect(atZero.startPercent, 75);
    expect(atZero.hold, BatteryHold.crash);

    final aboveZero = computeBatteryMorningStart(
      scoreValue: 80,
      legsPresent: 3,
      previousStartPercent: 75,
      previousEndRemainingPercent: 0.01,
    );
    expect(aboveZero.startPercent, 100);
    expect(aboveZero.hold, BatteryHold.none);
  });

  test('m3 yesterday below zero still allows a cut', () {
    final morning = computeBatteryMorningStart(
      scoreValue: 49,
      legsPresent: 2,
      previousStartPercent: 90,
      previousEndRemainingPercent: -5,
    );
    expect(morning.startPercent, 60);
    expect(morning.hold, BatteryHold.none);
  });

  test('m4 Above-baseline overnight HR blocks a cut and records the hold', () {
    final morning = computeBatteryMorningStart(
      scoreValue: 64,
      legsPresent: 3,
      previousStartPercent: 90,
      previousEndRemainingPercent: 12,
      rhrAboveBaseline: true,
    );
    expect(morning.startPercent, 90);
    expect(morning.hold, BatteryHold.overnightHr);
  });

  test('m5 Above-baseline overnight HR still allows a raise', () {
    final morning = computeBatteryMorningStart(
      scoreValue: 79,
      legsPresent: 3,
      previousStartPercent: 75,
      previousEndRemainingPercent: 12,
      rhrAboveBaseline: true,
    );
    expect(morning.startPercent, 90);
    expect(morning.hold, BatteryHold.none);
  });

  test('m6 downward refinement floors B0 at 15 and the lowest tier at 45', () {
    final b0 = _refine(15.2, [_day('2026-12-27', 0)]);
    expect(b0, 15.0);
    final morning = computeBatteryMorningStart(
      scoreValue: 1,
      legsPresent: 3,
      previousStartPercent: 60,
      previousEndRemainingPercent: -5,
    );
    expect(morning.startPercent, 45);
    expect(
      batteryRemainingPercent(
        startPercent: morning.startPercent!,
        euSpent: 0,
        b0: b0,
      ),
      45.0,
    );
  });

  group('m7 trailing-window refinement', () {
    test('a wild candidate is limited to five percent per full week', () {
      final high = [_day('2026-12-28', 180)];
      final low = [_day('2026-12-28', 20)];
      expect(
        _refine(100, high, elapsed: const Duration(days: 6, hours: 23)),
        100.0,
      );
      expect(_refine(100, high), closeTo(105.0, 1e-9));
      expect(_refine(100, low), closeTo(95.0, 1e-9));
      expect(
        _refine(100, high, elapsed: const Duration(days: 14)),
        closeTo(110.0, 1e-9),
      );
    });

    test('uses the plain median of valid days in the trailing 28 days', () {
      final days = [
        _day('2026-12-28', 90),
        _day('2026-12-13', 81),
        _day('2026-12-01', 78),
        _day('2026-11-30', 110),
        _day('2026-12-30', 115),
        _day('2026-12-20', 112, hasData: false),
        _day('2026-12-21', 116, wakingCoverageMinutes: 479),
      ];
      expect(_refine(80, days), 81.0);
    });

    test('a crash hold blocks an increase and allows a decrease', () {
      expect(_refine(80, [_day('2026-12-28', 100)], crashHold: true), 80.0);
      expect(
        _refine(80, [_day('2026-12-28', 20)], crashHold: true),
        closeTo(76.0, 1e-9),
      );
    });
  });

  test('m8 zero or one leg or no score means pre-start with no percent', () {
    for (final (score, legs) in [(80, 0), (80, 1), (null, 2), (null, 3)]) {
      final morning = computeBatteryMorningStart(
        scoreValue: score,
        legsPresent: legs,
      );
      expect(morning.isPreStart, isTrue, reason: '$legs legs, score $score');
      expect(morning.startPercent, isNull);
    }
  });

  test('m8 two legs establish the start and a third recomputes it', () {
    final twoLegs = computeBatteryMorningStart(scoreValue: 64, legsPresent: 2);
    final threeLegs = computeBatteryMorningStart(
      scoreValue: 80,
      legsPresent: 3,
    );
    expect(twoLegs.isPreStart, isFalse);
    expect(twoLegs.startPercent, 75);
    expect(threeLegs.isPreStart, isFalse);
    expect(threeLegs.startPercent, 100);
  });

  test('m9 a start computed at 11 AM includes EU back to midnight', () {
    final midnight = DateTime(2026, 12, 1);
    final wakingStart = DateTime(2026, 12, 1, 7);
    final start = DateTime(2026, 12, 1, 11);
    final today = computeBatteryToday(
      samples: [
        HrSample(timeMs: midnight.millisecondsSinceEpoch, bpm: 80),
        HrSample(timeMs: wakingStart.millisecondsSinceEpoch, bpm: 92),
        HrSample(
          timeMs: start
              .subtract(const Duration(minutes: 2))
              .millisecondsSinceEpoch,
          bpm: 112,
        ),
        HrSample(timeMs: start.millisecondsSinceEpoch, bpm: 80),
      ],
      rhrBaseline: 62,
      b0: 50,
      scoreValue: 64,
      legsPresent: 2,
      startTimestampMs: start.millisecondsSinceEpoch,
      wakingStartMs: wakingStart.millisecondsSinceEpoch,
      wakingEndMs: DateTime(2026, 12, 1, 23).millisecondsSinceEpoch,
    );

    // Steady 1 + 2 minutes, High 5 minutes, Peak 5 minutes.
    expect(today.morning.startPercent, 75);
    expect(today.accrual.coverageMinutes, 13.0);
    expect(today.accrual.euSpent, 15.75);
    expect(today.remainingPercent, 43.5);
  });

  test(
    'g3-5 overnight-HR hold with downward override keeps held value and hold',
    () {
      final cutNominal = computeBatteryMorningStart(
        scoreValue: 64,
        legsPresent: 3,
        previousStartPercent: 90,
        previousEndRemainingPercent: 12,
        rhrAboveBaseline: true,
        tierSteps: -1,
      );
      expect(cutNominal.startPercent, 90);
      expect(cutNominal.hold, BatteryHold.overnightHr);

      final flatNominal = computeBatteryMorningStart(
        scoreValue: 79,
        legsPresent: 3,
        previousStartPercent: 90,
        previousEndRemainingPercent: 12,
        rhrAboveBaseline: true,
        tierSteps: -1,
      );
      expect(flatNominal.startPercent, 90);
      expect(flatNominal.hold, BatteryHold.overnightHr);
    },
  );

  test(
    'g3-6 crash hold with upward override does not exceed previous day start',
    () {
      final negativeClose = computeBatteryMorningStart(
        scoreValue: 64,
        legsPresent: 3,
        previousStartPercent: 75,
        previousEndRemainingPercent: -5,
        tierSteps: 1,
      );
      expect(negativeClose.startPercent, lessThanOrEqualTo(75));
      expect(negativeClose.hold, BatteryHold.crash);

      final zeroClose = computeBatteryMorningStart(
        scoreValue: 64,
        legsPresent: 3,
        previousStartPercent: 75,
        previousEndRemainingPercent: 0,
        tierSteps: 1,
      );
      expect(zeroClose.startPercent, lessThanOrEqualTo(75));
      expect(zeroClose.hold, BatteryHold.crash);
    },
  );
}
