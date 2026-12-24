// Push-Up View — PushUpRepCounter traces (ACCEPTANCE D1).
//
// The counter consumes face scale (bounding-box width ÷ frame
// width) samples with timestamps. Resting scale 0.30 calibrates
// to DOWN 0.405 (×1.35) and UP 0.336 (×1.12). A rep is a full
// round trip: cross DOWN, come back past UP; the count lands on
// the way up.
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/push_up_counter.dart';

PushUpRepCounter calibratedCounter() {
  final c = PushUpRepCounter();
  c.observeResting(0.28);
  c.observeResting(0.30);
  c.observeResting(0.32);
  expect(c.calibrate(), isTrue);
  return c;
}

/// Feeds [scales] at 100 ms intervals starting at [startMs];
/// returns the events in order.
List<PushUpEvent> feed(
  PushUpRepCounter c,
  List<double?> scales, {
  int startMs = 1000,
}) {
  final events = <PushUpEvent>[];
  var t = startMs;
  for (final s in scales) {
    events.add(c.addSample(s, t));
    t += 100;
  }
  return events;
}

void main() {
  group('calibration', () {
    test('needs at least 3 resting samples', () {
      final c = PushUpRepCounter();
      c.observeResting(0.30);
      c.observeResting(0.31);
      expect(c.calibrate(), isFalse);
      expect(c.isCalibrated, isFalse);
    });

    test('resting scale is the median; thresholds are ordered', () {
      final c = calibratedCounter();
      expect(c.restingScale, closeTo(0.30, 1e-9));
      expect(c.upThreshold, closeTo(0.336, 1e-9));
      expect(c.downThreshold, closeTo(0.405, 1e-9));
      expect(c.upThreshold, lessThan(c.downThreshold!));
    });

    test('an uncalibrated counter counts nothing', () {
      final c = PushUpRepCounter();
      final events = feed(c, [0.30, 0.45, 0.50, 0.33, 0.30]);
      expect(events.where((e) => e == PushUpEvent.repCounted), isEmpty);
      expect(c.totalReps, 0);
    });
  });

  group('counting', () {
    test('clean reps count once each, on the way up', () {
      final c = calibratedCounter();
      final events = feed(c, [
        0.30, 0.35, 0.42, 0.45, 0.38, 0.33, // rep 1 lands at 0.33
        0.30, 0.36, 0.43, 0.44, 0.37, 0.32, // rep 2
      ]);
      expect(events.where((e) => e == PushUpEvent.repCounted).length, 2);
      expect(c.currentSetReps, 2);
      expect(c.totalReps, 2);
    });

    test('hover jitter at the DOWN line counts nothing extra', () {
      final c = calibratedCounter();
      // Cross DOWN once, rattle around it, never come back up.
      final events = feed(c, [0.30, 0.40, 0.41, 0.40, 0.41, 0.40, 0.42]);
      expect(events.where((e) => e == PushUpEvent.repCounted), isEmpty);
      expect(c.totalReps, 0);
      // One real return completes exactly one rep.
      final events2 = feed(c, [0.38, 0.33], startMs: 2000);
      expect(events2.where((e) => e == PushUpEvent.repCounted).length, 1);
      expect(c.totalReps, 1);
    });

    test('hover jitter at the UP line cannot double-count', () {
      final c = calibratedCounter();
      final events = feed(c, [
        0.30, 0.42, 0.45, // descend
        0.34, 0.33, 0.34, 0.33, 0.34, // rattle around UP
      ]);
      expect(events.where((e) => e == PushUpEvent.repCounted).length, 1);
      expect(c.totalReps, 1);
    });

    test('a partial rep (down, halfway back, down again) counts once', () {
      final c = calibratedCounter();
      final events = feed(c, [
        0.30, 0.42, 0.45, // down
        0.36, // back up only between the thresholds
        0.44, // down again
        0.33, // all the way back: the one rep
      ]);
      expect(events.where((e) => e == PushUpEvent.repCounted).length, 1);
    });

    test('going down and staying down counts nothing', () {
      final c = calibratedCounter();
      feed(c, [0.30, 0.42, 0.46, 0.46, 0.45]);
      expect(c.totalReps, 0);
    });

    test('the first rep peak refines the DOWN threshold downward', () {
      final c = calibratedCounter();
      // First rep peaks at 0.42 (just past the 0.405 line):
      // refined DOWN = max(0.42 × 0.93, 0.30 × 1.20) = 0.3906.
      feed(c, [0.30, 0.41, 0.42, 0.38, 0.33]);
      expect(c.totalReps, 1);
      expect(c.downThreshold, closeTo(0.3906, 1e-9));
      // A second rep that peaks at 0.395 — below the ORIGINAL
      // 0.405 line, above the refined one — now counts.
      final events = feed(c, [0.30, 0.395, 0.36, 0.33], startMs: 5000);
      expect(events.where((e) => e == PushUpEvent.repCounted).length, 1);
      expect(c.totalReps, 2);
    });
  });

  group('face lost', () {
    test('face lost mid-rep discards the rep; resume is clean', () {
      final c = calibratedCounter();
      feed(c, [0.30, 0.42, 0.45]); // at the bottom, t ends 1200
      // No face for 1.6 s.
      final lostEvents = feed(
        c,
        List<double?>.filled(16, null),
        startMs: 1300,
      );
      expect(lostEvents, contains(PushUpEvent.faceLost));
      expect(c.faceLost, isTrue);
      expect(c.totalReps, 0);
      // Face returns at the bottom position: the resume sample
      // itself counts nothing and the discarded rep stays dead.
      final resume = c.addSample(0.45, 3000);
      expect(resume, PushUpEvent.faceResumed);
      final after = feed(c, [0.40, 0.33], startMs: 3100);
      expect(after.where((e) => e == PushUpEvent.repCounted), isEmpty);
      expect(c.totalReps, 0);
      // A fresh full round trip counts.
      final fresh = feed(c, [0.43, 0.45, 0.36, 0.33], startMs: 4000);
      expect(fresh.where((e) => e == PushUpEvent.repCounted).length, 1);
      expect(c.totalReps, 1);
    });

    test('face lost between reps pauses and resumes cleanly', () {
      final c = calibratedCounter();
      feed(c, [0.30, 0.42, 0.45, 0.38, 0.33]); // rep 1
      expect(c.totalReps, 1);
      feed(c, List<double?>.filled(16, null), startMs: 2000);
      expect(c.faceLost, isTrue);
      expect(c.addSample(0.30, 4000), PushUpEvent.faceResumed);
      final events = feed(c, [0.42, 0.44, 0.36, 0.32], startMs: 4100);
      expect(events.where((e) => e == PushUpEvent.repCounted).length, 1);
      expect(c.totalReps, 2);
    });

    test('a brief face loss (< 1.5 s) mid-rep does not discard it', () {
      final c = calibratedCounter();
      feed(c, [0.30, 0.42, 0.45]); // bottom at t=1200
      feed(c, List<double?>.filled(5, null), startMs: 1300); // 0.5 s
      expect(c.faceLost, isFalse);
      final events = feed(c, [0.44, 0.38, 0.33], startMs: 1900);
      expect(events.where((e) => e == PushUpEvent.repCounted).length, 1);
      expect(c.totalReps, 1);
    });
  });

  group('sets', () {
    test('endSet accumulates; a trailing empty set is not recorded', () {
      final c = calibratedCounter();
      feed(c, [0.30, 0.42, 0.45, 0.38, 0.33]); // set 1: 1 rep
      c.endSet();
      expect(c.setNumber, 2);
      feed(c, [0.30, 0.42, 0.45, 0.38, 0.33, 0.42, 0.45, 0.38, 0.33],
          startMs: 3000); // set 2: 2 reps
      expect(c.sessionSets, [1, 2]);
      expect(c.totalReps, 3);
      c.endSet(); // closes set 2
      expect(c.sessionSets, [1, 2]);
      expect(c.setNumber, 3);
    });

    test('pause discards a half-finished rep', () {
      final c = calibratedCounter();
      feed(c, [0.30, 0.42, 0.45]);
      c.pause();
      final events = feed(c, [0.38, 0.33], startMs: 2000);
      expect(events.where((e) => e == PushUpEvent.repCounted), isEmpty);
      expect(c.totalReps, 0);
    });
  });
  test('recovery at bottom cannot count a discarded half rep', () {
    final c = calibratedCounter();
    feed(c, [0.30, 0.42, 0.45]);
    c.requireReleaseBeforeRep();
    feed(c, [0.45, 0.44, 0.33], startMs: 2000);
    expect(c.totalReps, 0);
    feed(c, [0.42, 0.45, 0.33], startMs: 3000);
    expect(c.totalReps, 1);
  });

}
