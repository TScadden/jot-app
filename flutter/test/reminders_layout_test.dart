// Dec 2026 Reminders redesign (option B, Tyson's pick): a "Next up"
// hero, the day split into Morning / Afternoon / Evening, and every
// OFF reminder in its own group at the bottom. Grouping is display
// only — the write path still addresses the untouched blob rows.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';

import 'test_helpers.dart';

TabsBackend _backendWith(MockClient client) {
  final store = FakeSessionStore()..token = 'tok';
  return TabsBackend(client: client, sessionStore: store);
}

Map<String, dynamic> _fixed(String title, int hour, int minute,
        {bool enabled = true, int id = 1}) =>
    {
      'id': id,
      'title': title,
      'type': 'FIXED',
      'fixedHour': hour,
      'fixedMinute': minute,
      'isEnabled': enabled,
    };

MockClient _client(List<Map<String, dynamic>> rows) => MockClient((_) async =>
    http.Response(
        jsonEncode({
          'profile': {'reminders': jsonEncode(rows)}
        }),
        200));

Future<void> _pump(WidgetTester tester, Widget screen) async {
  await tester.pumpWidget(MaterialApp(home: screen));
  await tester.pumpAndSettle();
}

ReminderModel _model(Map<String, dynamic> row) => ReminderModel.fromJson(row);

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('label helpers', () {
    test('lead and detail for a plain daily reminder', () {
      final r = _model(_fixed('Meds', 8, 0));
      expect(reminderLeadLabel(r), '8:00 AM');
      expect(reminderDetailLabel(r), 'Every day');
    });

    test('lead and detail for an interval reminder', () {
      final r = _model({
        'title': 'Water',
        'type': 'INTERVAL',
        'intervalHours': 2,
        'startHour': 8,
        'endHour': 21,
        'isEnabled': true,
      });
      expect(reminderLeadLabel(r), 'Every 2h');
      expect(reminderDetailLabel(r), '8:00 AM – 9:00 PM');
    });

    test('custom days list the days, and say so when times differ', () {
      final same = _model({
        'title': 'Stretch',
        'type': 'FIXED',
        'isEnabled': true,
        'daysOfWeekConfig': jsonEncode([
          {'dayOfWeek': 2, 'dayName': 'Mon', 'isEnabled': true, 'hour': 15},
          {'dayOfWeek': 6, 'dayName': 'Fri', 'isEnabled': true, 'hour': 15},
        ]),
      });
      expect(reminderLeadLabel(same), '3:00 PM');
      expect(reminderDetailLabel(same), 'Mon · Fri');

      final varies = _model({
        'title': 'Stretch',
        'type': 'FIXED',
        'isEnabled': true,
        'daysOfWeekConfig': jsonEncode([
          {'dayOfWeek': 2, 'dayName': 'Mon', 'isEnabled': true, 'hour': 15},
          {'dayOfWeek': 6, 'dayName': 'Fri', 'isEnabled': true, 'hour': 9},
        ]),
      });
      // The lead can only show one time; the pill must not imply both.
      expect(reminderLeadLabel(varies), '9:00 AM');
      expect(reminderDetailLabel(varies), 'Mon · Fri · varies');
    });

    test('next alert today skips what already fired and what is off', () {
      final morning = _model(_fixed('Meds', 8, 0));
      final evening = _model(_fixed('BP', 21, 0));
      final offRow = _model(_fixed('Stretch', 15, 0, enabled: false));
      // 10:00 on a Wednesday.
      expect(nextReminderMinuteToday(morning, 600, 4), isNull);
      expect(nextReminderMinuteToday(evening, 600, 4), 21 * 60);
      expect(nextReminderMinuteToday(offRow, 600, 4), isNull);
    });

    test('interval next alert lands on a slot inside the window', () {
      final water = _model({
        'title': 'Water',
        'type': 'INTERVAL',
        'intervalHours': 2,
        'startHour': 8,
        'endHour': 21,
        'isEnabled': true,
      });
      expect(nextReminderMinuteToday(water, 9 * 60 + 41, 4), 10 * 60);
      expect(nextReminderMinuteToday(water, 22 * 60, 4), isNull);
    });

    test('header line counts what is on and never invents a next alert', () {
      final now = DateTime(2026, 12, 23, 9, 41);
      expect(
        remindersHeaderLine([_model(_fixed('Meds', 8, 0))], now),
        '1 reminder on · nothing left today',
      );
      expect(
        remindersHeaderLine(
            [_model(_fixed('Meds', 8, 0)), _model(_fixed('BP', 21, 0))], now),
        '2 reminders on · next at 9:00 PM',
      );
      expect(
        remindersHeaderLine(
            [_model(_fixed('Meds', 8, 0, enabled: false))], now),
        'All reminders off',
      );
    });
  });

  group('screen layout', () {
    testWidgets('hero names the next alert and the day is grouped',
        (tester) async {
      await _pump(
        tester,
        RemindersScreen(
          backend: _backendWith(_client([
            _fixed('Morning meds', 8, 0, id: 1),
            _fixed('Log dinner', 18, 30, id: 2),
            _fixed('Stretch break', 15, 0, enabled: false, id: 3),
          ])),
          notificationService: FakeReminderNotificationService(),
          now: () => DateTime(2026, 12, 23, 9, 41),
        ),
      );

      expect(find.text('NEXT UP'), findsOneWidget);
      expect(find.text('6:30 PM'), findsOneWidget);
      expect(find.textContaining('Log dinner'), findsWidgets);
      // The hero headline already names the time; the line under it
      // counts instead of repeating it.
      expect(find.text('2 reminders on'), findsOneWidget);
      // Morning is still a group even though its reminder has fired.
      expect(find.text('MORNING'), findsOneWidget);
      expect(find.text('EVENING'), findsOneWidget);
      expect(find.text('AFTERNOON'), findsNothing);
      // The disabled reminder sits under Off, not in the afternoon.
      expect(find.text('OFF'), findsOneWidget);
    });

    testWidgets('with everything off the hero says so, inventing nothing',
        (tester) async {
      await _pump(
        tester,
        RemindersScreen(
          backend: _backendWith(
              _client([_fixed('Morning meds', 8, 0, enabled: false)])),
          notificationService: FakeReminderNotificationService(),
          now: () => DateTime(2026, 12, 23, 9, 41),
        ),
      );
      expect(find.text('All off'), findsOneWidget);
      expect(find.text('All reminders off'), findsOneWidget);
      expect(find.text('OFF'), findsOneWidget);
    });

    testWidgets('a toggle still pushes the right row after grouping reorders',
        (tester) async {
      final pushes = <String>[];
      final client = MockClient((request) async {
        if (request.url.path.contains('/api/sync/profile')) {
          pushes.add(request.body);
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        return http.Response(
            jsonEncode({
              'profile': {
                'reminders': jsonEncode([
                  // Stored evening-first: the UI shows morning first.
                  _fixed('Log dinner', 18, 30, id: 2),
                  _fixed('Morning meds', 8, 0, id: 1),
                ])
              }
            }),
            200);
      });
      await _pump(
        tester,
        RemindersScreen(
          backend: _backendWith(client),
          notificationService: FakeReminderNotificationService(),
          now: () => DateTime(2026, 12, 23, 9, 41),
        ),
      );
      // First switch on screen = the morning reminder (sorted), which
      // is the SECOND raw row.
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(pushes, hasLength(1));
      final rows = (jsonDecode(jsonDecode(pushes.single)['reminders'])
          as List)
          .cast<Map<String, dynamic>>();
      expect(rows[0]['title'], 'Log dinner');
      expect(rows[0]['isEnabled'], true);
      expect(rows[1]['title'], 'Morning meds');
      expect(rows[1]['isEnabled'], false);
    });
  });
}
