import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

/// Consistency package — pure-helper pins for [habitConsistency]:
/// the window shape, the percent, the per-day ratios, the
/// creation-date rule and the 30-day delta.

HabitDto _habit(
  String id,
  List<String> logs, {
  DateTime? createdAt,
}) =>
    HabitDto(id: id, title: id, logs: logs, createdAt: createdAt);

/// Every `yyyy-MM-dd` in the [days] calendar days ending at [end]
/// (inclusive), so a test can hand a habit a solid run of logs.
List<String> _run(DateTime end, int days) => List.generate(days, (i) {
      final d = DateTime(end.year, end.month, end.day - i);
      return '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
    });

void main() {
  // A Wednesday, so the grid's last column is a partial week.
  final today = DateTime(2026, 12, 23);

  group('habitConsistency window', () {
    test('is weeks * 7 days, Monday-first, ending with this week', () {
      final c = habitConsistency([_habit('a', const [])], today: today);
      expect(c.days, hasLength(112));
      expect(c.weeks, 16);
      expect(c.days.first.date.weekday, DateTime.monday);
      // Last column is the current week: its Monday is Dec 21.
      expect(c.days[15 * 7].date, DateTime(2026, 12, 21));
      // Today sits at its weekday row of the last column.
      expect(c.days[15 * 7 + (today.weekday - 1)].date, today);
    });

    test('days after today are absent', () {
      final c = habitConsistency([_habit('a', const [])], today: today);
      final thursday = c.days[15 * 7 + 3];
      expect(thursday.date, DateTime(2026, 12, 24));
      expect(thursday.absent, isTrue);
      expect(thursday.scheduled, 0);
    });

    test('honours a custom week count', () {
      final c =
          habitConsistency([_habit('a', const [])], today: today, weeks: 4);
      expect(c.days, hasLength(28));
      expect(c.weeks, 4);
    });
  });

  group('habitConsistency percent', () {
    test('is 0 with no habits and hasData is false', () {
      final c = habitConsistency(const [], today: today);
      expect(c.percent, 0);
      expect(c.hasData, isFalse);
      expect(c.deltaPoints, isNull);
    });

    test('is 100 when every scheduled day is logged', () {
      final created = DateTime(2026, 12, 1);
      final c = habitConsistency(
        [_habit('a', _run(today, 23), createdAt: created)],
        today: today,
      );
      expect(c.hasData, isTrue);
      expect(c.percent, 100);
    });

    test('counts a habit only from its creation date', () {
      // Created today, logged today: 1 of 1, not 1 of 112.
      final c = habitConsistency(
        [_habit('a', _run(today, 1), createdAt: today)],
        today: today,
      );
      expect(c.percent, 100);
      final beforeCreation = c.days[15 * 7]; // Monday Dec 21
      expect(beforeCreation.absent, isTrue);
    });

    test('a null creation date counts the whole window to today', () {
      final c = habitConsistency([_habit('a', const [])], today: today);
      // 15 full weeks + Mon/Tue/Wed = 108 scheduled days, none done.
      expect(c.percent, 0);
      expect(c.hasData, isTrue);
      expect(c.days.where((d) => !d.absent), hasLength(108));
    });

    test('pools every habit: half the roster logged is 50%', () {
      final created = DateTime(2026, 12, 20);
      final c = habitConsistency(
        [
          _habit('a', _run(today, 4), createdAt: created),
          _habit('b', const [], createdAt: created),
        ],
        today: today,
      );
      expect(c.percent, 50);
    });
  });

  group('habitConsistency day ratios', () {
    test('a partly finished day reads as a fraction', () {
      final created = DateTime(2026, 12, 1);
      final c = habitConsistency(
        [
          _habit('a', const ['2026-12-22'], createdAt: created),
          _habit('b', const ['2026-12-22'], createdAt: created),
          _habit('c', const [], createdAt: created),
          _habit('d', const [], createdAt: created),
        ],
        today: today,
      );
      final tuesday = c.days[15 * 7 + 1];
      expect(tuesday.date, DateTime(2026, 12, 22));
      expect(tuesday.scheduled, 4);
      expect(tuesday.completed, 2);
      expect(tuesday.ratio, 0.5);
    });

    test('a scheduled day with nothing done is not absent', () {
      final c = habitConsistency([_habit('a', const [])], today: today);
      final monday = c.days[15 * 7];
      expect(monday.absent, isFalse);
      expect(monday.ratio, 0);
    });
  });

  group('habitConsistency delta', () {
    test('is null until the earlier 30 days have a scheduled day', () {
      final c = habitConsistency(
        [_habit('a', const [], createdAt: DateTime(2026, 12, 1))],
        today: today,
      );
      expect(c.deltaPoints, isNull);
    });

    test('is the point gap between the last 30 days and the 30 before', () {
      // Logged every day of the last 30, none of the 30 before.
      final c = habitConsistency(
        [_habit('a', _run(today, 30), createdAt: DateTime(2026, 1, 1))],
        today: today,
      );
      expect(c.deltaPoints, 100);
    });

    test('is negative when the last 30 days are worse', () {
      final earlier = DateTime(today.year, today.month, today.day - 30);
      final c = habitConsistency(
        [_habit('a', _run(earlier, 30), createdAt: DateTime(2026, 1, 1))],
        today: today,
      );
      expect(c.deltaPoints, -100);
    });

    test('is 0 when both months match', () {
      final c = habitConsistency(
        [_habit('a', _run(today, 60), createdAt: DateTime(2026, 1, 1))],
        today: today,
      );
      expect(c.deltaPoints, 0);
    });
  });
}
