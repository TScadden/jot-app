// A1 DST — tabs_day.dart anchorFor legacy branch (HELD FOR VERA'S
// GATE 0 RULING). Pins the legacy-rule (pre-cutover / null
// cutover) key on the two 2026 America/Denver DST nights. The
// pre-fix elapsed −4h shift fails the "convicted window" tests;
// the "unchanged" tests pin that nothing moves outside them.
//
// Meaningful only in a zone with US DST rules (gate zone:
// TZ=America/Denver); skipped with a reason elsewhere.

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';

bool get _usDstZone {
  final spring = DateTime(2026, 3, 8).add(const Duration(days: 1));
  final fall = DateTime(2026, 11, 1).add(const Duration(days: 1));
  return spring.hour == 1 && fall.day == 1 && fall.hour == 23;
}

final Object _skip = _usDstZone
    ? false
    : 'local zone has no 2026 US DST transitions — run under '
          'TZ=America/Denver (the gate zone)';

/// Fall-back: the instant 3 h after Nov 1 00:00 MDT is 02:00 MST,
/// so +4 h / +4.5 h elapsed from midnight are 03:00 / 03:30 MST.
DateTime _fallBackAt(int minutesAfterMidnight) =>
    DateTime(2026, 11, 1).add(Duration(minutes: minutesAfterMidnight));

void main() {
  group('legacy anchor — convicted DST windows', () {
    test('Nov 1 03:30 MST keys to Oct 31 (its 04:00 start is ahead)', () {
      final now = _fallBackAt(270); // 03:30 MST (wall clock)
      expect(now.hour, 3);
      expect(now.minute, 30);
      // Pre-fix: elapsed −4h = Nov 1 00:30 MDT → '2026-11-01'.
      expect(keyFor(now, null), '2026-10-31');
      // The key agrees with dayStartFor: now is inside its own day.
      final start = dayStartFor(now, null);
      expect(start, DateTime(2026, 10, 31, 4));
      expect(now.isBefore(nextBoundaryFor(now, null)), isTrue);
      expect(nextBoundaryFor(now, null), DateTime(2026, 11, 1, 4));
    }, skip: _skip);

    test('Mar 8 04:30 MDT keys to Mar 8 (its 04:00 start has passed)', () {
      final now = DateTime(2026, 3, 8, 4, 30);
      // Pre-fix: elapsed −4h = Mar 7 23:30 MST → '2026-03-07'.
      expect(keyFor(now, null), '2026-03-08');
      expect(dayStartFor(now, null), DateTime(2026, 3, 8, 4));
      expect(keyForMs(now.millisecondsSinceEpoch, null), '2026-03-08');
    }, skip: _skip);

    test('a cutover AFTER the instant still derives legacy', () {
      final now = DateTime(2026, 3, 8, 4, 30);
      expect(keyFor(now, DateTime(2026, 11, 20)), '2026-03-08');
    }, skip: _skip);
  });

  group('legacy anchor — unchanged outside the windows', () {
    test('ordinary-day keys around the 04:00 boundary', () {
      expect(keyFor(DateTime(2026, 6, 10, 3, 59), null), '2026-06-09');
      expect(keyFor(DateTime(2026, 6, 10, 4), null), '2026-06-10');
      expect(
        anchorFor(DateTime(2026, 6, 10, 2), null),
        DateTime(2026, 6, 9, 22),
      );
    });

    test('DST nights outside the convicted hour keep their keys', () {
      // Fall-back night: 01:30 (both occurrences) and 04:00+.
      expect(keyFor(_fallBackAt(90), null), '2026-10-31'); // 01:30 MDT
      expect(keyFor(_fallBackAt(150), null), '2026-10-31'); // 01:30 MST
      expect(keyFor(_fallBackAt(300), null), '2026-11-01'); // 04:00 MST
      // Spring-forward night: 03:30 MDT and 05:00 MDT.
      expect(keyFor(DateTime(2026, 3, 8, 3, 30), null), '2026-03-07');
      expect(keyFor(DateTime(2026, 3, 8, 5), null), '2026-03-08');
    }, skip: _skip);

    test('calendar rule is untouched', () {
      final cutover = DateTime(2026, 1, 1);
      final now = DateTime(2026, 11, 1, 3, 30);
      expect(anchorFor(now, cutover), now);
      expect(keyFor(now, cutover), '2026-11-01');
    });
  });
}
