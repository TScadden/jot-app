// A1 DST regression tests (package: A1 DST remainder + burn-2 port).
//
// One or more tests per A1 mechanism class, each pinned to a 2026
// America/Denver transition (spring-forward Sun Mar 8 02:00,
// fall-back Sun Nov 1 02:00). Every test here fails on the
// pre-fix elapsed-time arithmetic and passes on the calendar
// construction fix.
//
// These tests are only meaningful in a zone with US DST rules
// (the gate runs TZ=America/Denver). In a zone without those
// transitions (e.g. UTC) the dates carry no DST change and the
// tests are skipped with a reason rather than passing vacuously.

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';
import 'package:tabs_lab/src/features/home/good_day_logging.dart';
import 'package:tabs_lab/src/features/home/intake_logging.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';

/// True when the local zone observes the 2026 US transitions
/// (America/Denver-like): +24h from Mar 8 midnight lands at 01:00
/// and +24h from Nov 1 midnight lands at 23:00 the same date.
bool get _usDstZone {
  final spring = DateTime(2026, 3, 8).add(const Duration(days: 1));
  final fall = DateTime(2026, 11, 1).add(const Duration(days: 1));
  return spring.hour == 1 && fall.day == 1 && fall.hour == 23;
}

final Object _skip = _usDstZone
    ? false
    : 'local zone has no 2026 US DST transitions — run under '
          'TZ=America/Denver (the gate zone)';

QuickLogEntry _entry(String id, String categoryId, String chips, DateTime at) =>
    QuickLogEntry(
      id: id,
      categoryId: categoryId,
      body: 'x',
      chips: chips,
      manualText: '',
      timestamp: at.millisecondsSinceEpoch,
    );

void main() {
  tearDown(() => TabsDayBoundary.instance.debugCutoverAt = null);

  group('M1 — calendar stepping back across spring-forward', () {
    test('gemSettledStreakBefore counts Mar 8 in a run ending Mar 9', () {
      final state = StreakState(
        seeded: true,
        seededCurrent: 0,
        seededBest: 0,
        countedDays: const {'2026-03-08', '2026-03-09'},
        accrualMonth: '2026-03',
        lastEvaluatedDay: '2026-03-09',
      );
      // Pre-fix: Mar 9 00:00 − 24h = Mar 7 23:00 → Mar 8 skipped → 1.
      expect(gemSettledStreakBefore(state, '2026-03-10'), 2);
    }, skip: _skip);

    test('sleepWeekAverage window ending Mar 10 includes Mar 8', () {
      final history = <String, int>{
        for (final d in [4, 5, 6, 7, 9, 10]) '2026-03-${_two(d)}': 420,
        '2026-03-08': 560,
        // Mar 3 is OUTSIDE the 7-night window; the pre-fix walk
        // reaches it (and skips Mar 8).
        '2026-03-03': 140,
      };
      // Correct window Mar 4..10: (6×420 + 560) / 7 = 440.
      expect(sleepWeekAverage(history, '2026-03-10'), 440);
    }, skip: _skip);
  });

  group('M2 — calendar stepping forward across fall-back', () {
    test('summarizeIntake over Oct 31..Nov 3 yields each date once', () {
      // Calendar rule (midnight day starts) — the post-cutover rule.
      TabsDayBoundary.instance.debugCutoverAt = DateTime(2026, 1, 1);
      final entries = [
        for (final (i, d) in [
          (1, DateTime(2026, 10, 31, 12)),
          (2, DateTime(2026, 11, 1, 12)),
          (3, DateTime(2026, 11, 2, 12)),
          (4, DateTime(2026, 11, 3, 12)),
        ])
          buildIntakeEntry(
            id: '$i',
            categoryId: '7',
            draft: IntakeDraft(kind: 'Water', fluidMl: 500, time: d),
          ),
      ];
      final summary = summarizeIntake(
        entries: entries,
        startDay: DateTime(2026, 10, 31, 12),
        endDay: DateTime(2026, 11, 3, 12),
        targets: [
          IntakeTargetVersion(
            fluidTargetMl: 400,
            effectiveFromDayMs: DateTime(2026, 1, 1).millisecondsSinceEpoch,
          ),
        ],
      );
      // Pre-fix: Nov 1 00:00 + 24h = Nov 1 23:00 → Nov 1 twice,
      // Nov 3 never summarized.
      expect(
        [for (final d in summary.perDay) d.day],
        ['2026-10-31', '2026-11-01', '2026-11-02', '2026-11-03'],
      );
    }, skip: _skip);
  });

  group('M3 — day counts on UTC-built dates', () {
    test('ComputedMetrics.rangeDays: Mar 2..15 is 14 days', () {
      final m = ComputedMetrics.tryParse({
        'range': {'start': '2026-03-02', 'end': '2026-03-15'},
      })!;
      // Pre-fix: local midnights differ by 13d − 1h → 12 + 1 = 13.
      expect(m.rangeDays, 14);
    }, skip: _skip);

    test('calendarDaysInclusive: a 7-day range over Mar 8 is 7', () {
      expect(
        calendarDaysInclusive(DateTime(2026, 3, 5), DateTime(2026, 3, 11)),
        7,
      );
      expect(
        calendarDaysInclusive(DateTime(2026, 10, 29), DateTime(2026, 11, 4)),
        7,
      );
    }, skip: _skip);
  });

  group('M4 — day-window end is the next calendar day', () {
    test('Nov 1 23:15 good-day record is inside Nov 1', () {
      TabsDayBoundary.instance.debugCutoverAt = DateTime(2026, 1, 1);
      final rec = _entry(
        'g',
        '6',
        '["$goodDayTag"]',
        DateTime(2026, 11, 1, 23, 15),
      );
      // Pre-fix: Nov 1 00:00 + 24h = Nov 1 23:00 → record dropped.
      expect(
        findGoodRecord(
          [rec],
          moodCategoryId: '6',
          now: DateTime(2026, 11, 1, 23, 30),
        )?.id,
        'g',
      );
    }, skip: _skip);

    test('Mar 9 00:30 intake is NOT counted in Mar 8', () {
      final e = buildIntakeEntry(
        id: '1',
        categoryId: '7',
        draft: IntakeDraft(
          kind: 'Water',
          fluidMl: 500,
          time: DateTime(2026, 3, 9, 0, 30),
        ),
      );
      // Pre-fix: Mar 8 00:00 + 24h = Mar 9 01:00 → double-counted.
      expect(
        intakeTotalsForDayStart([e], dayStart: DateTime(2026, 3, 8)).fluidMl,
        0,
      );
    }, skip: _skip);

    test('feelingDayEnd keeps the legacy 04:00 start hour', () {
      expect(feelingDayEnd(DateTime(2026, 3, 7, 4)), DateTime(2026, 3, 8, 4));
      expect(
        feelingDayEnd(DateTime(2026, 10, 31, 4)),
        DateTime(2026, 11, 1, 4),
      );
    }, skip: _skip);
  });

  group('N — wall-clock next instance from a non-midnight now', () {
    test('nextDailyInstance across fall-back stays at 21:00', () {
      // Pre-fix: Oct 31 21:00 MDT + 24h = Nov 1 20:00 MST.
      expect(
        nextDailyInstance(DateTime(2026, 10, 31, 22), 21, 0),
        DateTime(2026, 11, 1, 21),
      );
    }, skip: _skip);

    test('nextDailyInstance across spring-forward stays at 21:00', () {
      // Pre-fix: Mar 7 21:00 MST + 24h = Mar 8 22:00 MDT.
      expect(
        nextDailyInstance(DateTime(2026, 3, 7, 22), 21, 0),
        DateTime(2026, 3, 8, 21),
      );
    }, skip: _skip);
  });
}

String _two(int d) => d.toString().padLeft(2, '0');
