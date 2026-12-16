import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/habit_color.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'test_helpers.dart';

/// Habits mosaic package (§4) — pure-helper pins: the 63-cell
/// mosaic (§2.2), the color resolution + payloads (§2.1), and the
/// habitStreak DST fix (§2.7).
///
/// The DST groups only discriminate under a DST-observing local
/// timezone: run with TZ=America/Denver (the package's gate does).
/// Under UTC the old Duration-stepping code produces the same
/// answers and the pins would pass vacuously.

TabsBackend _backendWith(MockClient client, {String? token}) {
  final store = FakeSessionStore()..token = token;
  return TabsBackend(client: client, sessionStore: store);
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('habitMosaicCells (§2.2)', () {
    // Wednesday 2026-06-17 (Denver). Current week: Mon Jun 15 –
    // Sun Jun 21. Window start (oldest Monday): Apr 20, 2026.
    final today = DateTime(2026, 6, 17, 15, 30);

    test('63 cells; today in the last column at its weekday row', () {
      final cells = habitMosaicCells(const [], today: today);
      expect(cells, hasLength(63));
      // Render order: column-major, oldest week first, Mon top.
      expect(cells[0].dateString, '2026-04-20');
      expect(cells[0].date.weekday, DateTime.monday);
      expect(cells[7].dateString, '2026-04-27'); // next column's Monday
      expect(cells[56].dateString, '2026-06-15'); // current week's Monday
      // Today: column 8, row 2 (Wednesday) → index 58.
      expect(cells[58].dateString, '2026-06-17');
      expect(cells[58].date.weekday, DateTime.wednesday);
      expect(cells[62].dateString, '2026-06-21'); // Sunday, last cell
      // Every date distinct, each column a clean Mon–Sun week.
      expect(cells.map((c) => c.dateString).toSet(), hasLength(63));
      for (var col = 0; col < 9; col++) {
        for (var row = 0; row < 7; row++) {
          expect(cells[col * 7 + row].date.weekday, row + 1,
              reason: 'col $col row $row');
        }
      }
    });

    test('completed / missed assignment from logs', () {
      final cells = habitMosaicCells(
        const ['2026-04-20', '2026-06-16', '2026-06-17'],
        today: today,
      );
      expect(cells[0].state, HabitMosaicCellState.completed);
      expect(cells[1].state, HabitMosaicCellState.missed); // Apr 21
      expect(cells[57].state, HabitMosaicCellState.completed); // Jun 16
      expect(cells[58].state, HabitMosaicCellState.completed); // today
      expect(cells[56].state, HabitMosaicCellState.missed); // Jun 15
    });

    test('future cells are absent, even when a log names them', () {
      final cells = habitMosaicCells(const ['2026-06-18'], today: today);
      for (var i = 59; i < 63; i++) {
        expect(cells[i].state, HabitMosaicCellState.absent,
            reason: 'cell $i (${cells[i].dateString})');
      }
    });

    test('pre-creation cells absent with createdAt; missed without', () {
      final created = DateTime(2026, 6, 10, 15, 30); // Wed Jun 10
      final withCreated =
          habitMosaicCells(const [], createdAt: created, today: today);
      // Jun 10 is index 51 (Apr 20 + 51 days).
      expect(withCreated[51].dateString, '2026-06-10');
      expect(withCreated[51].state, HabitMosaicCellState.missed);
      expect(withCreated[50].state, HabitMosaicCellState.absent);
      expect(withCreated[0].state, HabitMosaicCellState.absent);

      final without = habitMosaicCells(const [], today: today);
      expect(without[50].state, HabitMosaicCellState.missed);
      expect(without[0].state, HabitMosaicCellState.missed);
    });

    test('UTC created_at resolves to the LOCAL creation date (Dex C2)',
        () {
      // The creation instant is derived from the LOCAL wall clock
      // (Jun 17, 9:30 PM local) so the test pins the C2 behavior in
      // any host time zone: in Denver the instant is
      // 2026-06-18T03:30:00Z. The DTO must carry the local date,
      // so Jun 17 is the creation day: completed with a Jun 17
      // log, missed without one — never absent — and Jun 16 stays
      // pre-creation absent. (The original hardcoded '…T03:30:00Z'
      // literal failed the UTC CI baseline gate at the Habits
      // ship: in UTC the local date of that instant is Jun 18.)
      final dto = HabitDto.fromJson({
        'id': 'h1',
        'title': 'Water',
        'logs': <String>[],
        'created_at': DateTime(2026, 6, 17, 21, 30).toUtc().toIso8601String(),
      });
      expect(dto.createdAt, isNotNull);
      expect(dto.createdAt!.isUtc, isFalse);
      expect(dto.createdAt!.year, 2026);
      expect(dto.createdAt!.month, 6);
      expect(dto.createdAt!.day, 17);

      final withLog = habitMosaicCells(
        const ['2026-06-17'],
        createdAt: dto.createdAt,
        today: today,
      );
      expect(withLog[58].dateString, '2026-06-17');
      expect(withLog[58].state, HabitMosaicCellState.completed);

      final withoutLog =
          habitMosaicCells(const [], createdAt: dto.createdAt, today: today);
      expect(withoutLog[58].state, HabitMosaicCellState.missed);
      expect(withoutLog[57].state, HabitMosaicCellState.absent); // Jun 16
    });

    test('spring-forward window: Mar 8 2026 present exactly once', () {
      // Monday Mar 9, 2026 — the day after Denver's spring-forward.
      final cells = habitMosaicCells(const [], today: DateTime(2026, 3, 9));
      expect(cells, hasLength(63));
      expect(cells.map((c) => c.dateString).toSet(), hasLength(63));
      expect(cells[0].dateString, '2026-01-12');
      expect(cells[55].dateString, '2026-03-08'); // DST Sunday
      expect(cells[56].dateString, '2026-03-09'); // today, Monday row
      expect(cells[56].date.weekday, DateTime.monday);
    });

    test('fall-back window: Nov 1 2026 present exactly once', () {
      // Monday Nov 2, 2026 — the day after Denver's fall-back.
      final cells = habitMosaicCells(const [], today: DateTime(2026, 11, 2));
      expect(cells, hasLength(63));
      expect(cells.map((c) => c.dateString).toSet(), hasLength(63));
      expect(cells[0].dateString, '2026-09-07');
      expect(cells[55].dateString, '2026-11-01'); // DST Sunday
      expect(cells[56].dateString, '2026-11-02'); // today, Monday row
    });
  });

  group('habit color (§2.1)', () {
    test('palette is the 8 D2 hex strings, server-shaped', () {
      expect(kHabitPaletteHex, [
        '#FF6B6B',
        '#FFB347',
        '#6BCB77',
        '#4ECDC4',
        '#4D96FF',
        '#A566FF',
        '#FFD93D',
        '#EC4899',
      ]);
      expect(kHabitDefaultColorHex, '#A566FF');
    });

    test('DTO parses color + created_at; both tolerant when absent', () {
      final full = HabitDto.fromJson({
        'id': 'h1',
        'title': 'Water',
        'logs': <String>[],
        'color': '#4D96FF',
        'created_at': '2026-06-07T12:00:00.000Z',
      });
      expect(full.color, '#4D96FF');
      // Fix round (Dex C2): a `Z` timestamp parses to LOCAL time.
      expect(full.createdAt, DateTime.utc(2026, 6, 7, 12).toLocal());
      expect(full.createdAt!.isUtc, isFalse);

      final bare = HabitDto.fromJson({
        'id': 'h1',
        'title': 'Water',
        'logs': <String>[],
      });
      expect(bare.color, isNull);
      expect(bare.createdAt, isNull);

      final garbage = HabitDto.fromJson({
        'id': 'h1',
        'title': 'Water',
        'logs': <String>[],
        'created_at': 'not-a-date',
      });
      expect(garbage.createdAt, isNull);
    });

    test('stored palette color wins (exact membership only)', () {
      const habit = HabitDto(id: 'h1', title: 'x', logs: [], color: '#4D96FF');
      expect(habitColorHexFor(habit), '#4D96FF');
      expect(habitColorFor(habit), habitColorFromHex('#4D96FF'));
      // Fix round (Dex C11 ruling): no trim/case normalization — a
      // non-canonical stored string is not a palette color and
      // resolves through the id fallback ('h1' → '#FFB347').
      const lower = HabitDto(id: 'h1', title: 'x', logs: [], color: '#a566ff');
      expect(habitColorHexFor(lower), '#FFB347');
      const padded =
          HabitDto(id: 'h1', title: 'x', logs: [], color: ' #A566FF ');
      expect(habitColorHexFor(padded), '#FFB347');
    });

    test('fallback is deterministic by id and stable across calls', () {
      // hash('h1') = 104*31+49 = 3273; 3273 % 8 = 1 → '#FFB347'.
      const h1 = HabitDto(id: 'h1', title: 'x', logs: []);
      expect(habitColorHexFor(h1), '#FFB347');
      expect(habitColorHexFor(h1), habitColorHexFor(h1));
      // hash('h2') = 3274; % 8 = 2 → '#6BCB77'.
      const h2 = HabitDto(id: 'h2', title: 'x', logs: []);
      expect(habitColorHexFor(h2), '#6BCB77');
      expect(habitFallbackColorHex(''), '#FF6B6B'); // hash 0 → index 0
    });

    test('unknown stored color falls back to the id pick', () {
      const habit = HabitDto(id: 'h1', title: 'x', logs: [], color: '#000000');
      expect(habitColorHexFor(habit), '#FFB347');
      const junk = HabitDto(id: 'h1', title: 'x', logs: [], color: 'blue');
      expect(habitColorHexFor(junk), '#FFB347');
    });

    test('createHabit sends the picked color; omits it when unpicked',
        () async {
      http.Request? seen;
      final backend = _backendWith(
        MockClient((request) async {
          final row = {
            'id': 'h9',
            'title': 'Stretch',
            'logs': <String>[],
            'color': '#6BCB77',
          };
          if (request.method == 'GET') {
            return http.Response(jsonEncode({'habits': [row]}), 200);
          }
          seen = request;
          return http.Response(jsonEncode({'habit': row}), 200);
        }),
        token: 'tok',
      );
      final habit = await backend.createHabit('Stretch', color: '#6BCB77');
      expect(jsonDecode(seen!.body), {
        'title': 'Stretch',
        'target_time': 'Anytime',
        'color': '#6BCB77',
      });
      expect(habit?.color, '#6BCB77');

      final bare = _backendWith(
        MockClient((request) async {
          final row = {'id': 'h9', 'title': 'Stretch', 'logs': <String>[]};
          if (request.method == 'GET') {
            return http.Response(jsonEncode({'habits': [row]}), 200);
          }
          seen = request;
          return http.Response(jsonEncode({'habit': row}), 200);
        }),
        token: 'tok',
      );
      await bare.createHabit('Stretch');
      expect(jsonDecode(seen!.body),
          {'title': 'Stretch', 'target_time': 'Anytime'});
    });

    test('updateHabitColor: PATCH payload, encoding, failures, cache',
        () async {
      http.Request? seen;
      var gets = 0;
      var patchStatus = 200;
      final backend = _backendWith(
        MockClient((request) async {
          if (request.method == 'GET') {
            gets++;
            return http.Response(
              jsonEncode({
                'habits': [
                  {'id': 'h1', 'title': 'x', 'logs': <String>[]},
                ],
              }),
              200,
            );
          }
          seen = request;
          return http.Response('{}', patchStatus);
        }),
        token: 'tok',
      );
      await backend.fetchHabitsOrNull();
      await backend.fetchHabitsOrNull(); // cache hit
      expect(gets, 1);

      expect(
        await backend.updateHabitColor(habitId: 'h 42', color: '#EC4899'),
        isTrue,
      );
      expect(seen!.method, 'PATCH');
      expect(seen!.url.path, '/api/habits/h%2042');
      expect(jsonDecode(seen!.body), {'color': '#EC4899'});
      await backend.fetchHabitsOrNull();
      expect(gets, 2); // success invalidated the cache

      patchStatus = 400;
      expect(
        await backend.updateHabitColor(habitId: 'h1', color: '#EC4899'),
        isFalse,
      );
      await backend.fetchHabitsOrNull();
      expect(gets, 2); // failure leaves the cache alone

      var called = false;
      final noSession = _backendWith(
        MockClient((_) async {
          called = true;
          return http.Response('{}', 200);
        }),
      );
      expect(
        await noSession.updateHabitColor(habitId: 'h1', color: '#EC4899'),
        isFalse,
      );
      expect(called, isFalse);
    });
  });

  group('habitStreak DST boundaries (§2.7, TZ=America/Denver)', () {
    test('spring-forward: Mar 7–9 2026 is a 3-day streak on Mar 9', () {
      expect(
        habitStreakAsOf(
          const ['2026-03-07', '2026-03-08', '2026-03-09'],
          DateTime(2026, 3, 9, 12),
        ),
        3,
      );
    });

    test('spring-forward: streak stays alive via yesterday (Mar 8)', () {
      expect(
        habitStreakAsOf(
          const ['2026-03-07', '2026-03-08'],
          DateTime(2026, 3, 9, 12),
        ),
        2,
      );
    });

    test('fall-back: Oct 31–Nov 2 2026 is a 3-day streak on Nov 2', () {
      expect(
        habitStreakAsOf(
          const ['2026-10-31', '2026-11-01', '2026-11-02'],
          DateTime(2026, 11, 2, 12),
        ),
        3,
      );
    });

    test('fall-back: streak stays alive via yesterday (Nov 1)', () {
      expect(
        habitStreakAsOf(
          const ['2026-10-31', '2026-11-01'],
          DateTime(2026, 11, 2, 12),
        ),
        2,
      );
    });

    test('non-DST behavior unchanged: gap breaks, stale is 0', () {
      final now = DateTime(2026, 6, 17, 12);
      expect(
          habitStreakAsOf(const ['2026-06-15', '2026-06-17'], now), 1);
      expect(habitStreakAsOf(const ['2026-06-10'], now), 0);
      expect(
          habitStreakAsOf(
              const ['2026-06-15', '2026-06-16'], now),
          2); // alive via yesterday
    });
  });
}
