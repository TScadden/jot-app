import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'test_helpers.dart';

/// Consistency package — screen pins for the card under the habit
/// grid: it appears once a habit exists, hides when the roster is
/// empty, shows the pooled percent, and explains itself behind the
/// info button.

String _day(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// `yyyy-MM-dd` for each of the [days] days ending today.
List<String> _recent(int days) {
  final n = DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  return List.generate(
      days, (i) => _day(DateTime(today.year, today.month, today.day - i)));
}

MockClient _client(List<Map<String, dynamic>> habits) =>
    MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/api/habits') {
        return http.Response(jsonEncode({'habits': habits}), 200);
      }
      return http.Response(jsonEncode(const {'entries': []}), 200);
    });

/// The streak flame animates forever, so pumpAndSettle can never
/// return here: pump a bounded window instead (the mosaic suite's
/// rule).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(
    WidgetTester tester, List<Map<String, dynamic>> habits) async {
  final backend = TabsBackend(
      client: _client(habits), sessionStore: FakeSessionStore()..token = 'tok');
  await tester.pumpWidget(MaterialApp(home: HabitsScreen(backend: backend)));
  await _settle(tester);
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  final card = find.byKey(const ValueKey('habits_consistency_card'));

  testWidgets('no card when there are no habits', (tester) async {
    await _pump(tester, const []);
    expect(card, findsNothing);
  });

  testWidgets('the card shows the pooled percent and the window',
      (tester) async {
    // One habit created 60 days ago, logged every one of them.
    final n = DateTime.now();
    final created = DateTime(n.year, n.month, n.day - 59);
    await _pump(tester, [
      {
        'id': '1',
        'title': 'Morning walk',
        'logs': _recent(60),
        'created_at': '${_day(created)}T12:00:00Z',
      },
    ]);
    expect(card, findsOneWidget);
    expect(find.text('Consistency'), findsOneWidget);
    expect(find.text('Last 16 weeks'), findsOneWidget);
    expect(find.text('100%', findRichText: true), findsOneWidget);
    expect(find.text('Less'), findsOneWidget);
    expect(find.text('More'), findsOneWidget);
  });

  testWidgets('a habit younger than two months shows no change pill',
      (tester) async {
    final n = DateTime.now();
    final created = DateTime(n.year, n.month, n.day - 5);
    await _pump(tester, [
      {
        'id': '1',
        'title': 'Stretch',
        'logs': _recent(3),
        'created_at': '${_day(created)}T12:00:00Z',
      },
    ]);
    expect(card, findsOneWidget);
    expect(
        find.byKey(const ValueKey('habits_consistency_delta')), findsNothing);
  });

  testWidgets('the change pill reads against last month', (tester) async {
    final n = DateTime.now();
    final created = DateTime(n.year, n.month, n.day - 120);
    await _pump(tester, [
      {
        'id': '1',
        'title': 'Morning walk',
        // Only the last 30 days logged: +100 points on the 30 before.
        'logs': _recent(30),
        'created_at': '${_day(created)}T12:00:00Z',
      },
    ]);
    expect(
        find.byKey(const ValueKey('habits_consistency_delta')), findsOneWidget);
    expect(find.text('100% vs last month'), findsOneWidget);
  });

  testWidgets('the info button explains the number', (tester) async {
    final n = DateTime.now();
    final created = DateTime(n.year, n.month, n.day - 10);
    await _pump(tester, [
      {
        'id': '1',
        'title': 'Stretch',
        'logs': _recent(4),
        'created_at': '${_day(created)}T12:00:00Z',
      },
    ]);
    await tester.tap(find.byKey(const ValueKey('habits_consistency_info')));
    await _settle(tester);
    expect(find.textContaining('share of your habit-days'), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await _settle(tester);
    expect(find.textContaining('share of your habit-days'), findsNothing);
  });
}
