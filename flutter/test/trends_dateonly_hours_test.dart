import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/trends_screen.dart';

import 'test_helpers.dart';

/// Dec 22, 2026 (Tyson): Trends showed 73 logs at 12 AM, far above
/// every neighbouring hour. A stored timestamp that carries a DATE
/// but no clock time (`2026-08-14`) parses to LOCAL midnight in
/// Dart, so every such row lands on the 12 AM bar and invents a time
/// the user never logged. Those rows are now left out of the hour
/// chart (and of an hour's entry list), counted everywhere else, and
/// a line under the chart says how many were left out.

Map<String, dynamic> entry(int id, String body, dynamic timestamp) => {
      'id': '$id',
      'body': body,
      'categoryId': '1',
      'timestamp': timestamp,
      'chips': '[]',
    };

Future<void> pumpTrends(WidgetTester tester, List<Map<String, dynamic>> e,
    {bool allTime = true}) async {
  final backend = TabsBackend(
    client: MockClient((_) async => http.Response(
          jsonEncode({
            'entries': e,
            'categories': [
              {'id': '1', 'name': 'Symptoms', 'colorHex': '#7C6EFF'},
            ],
            'profile': <String, dynamic>{},
          }),
          200,
        )),
    sessionStore: FakeSessionStore()..token = 't',
  );
  await tester.pumpWidget(MaterialApp(home: TrendsScreen(backend: backend)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  if (allTime) {
    await tester.tap(find.textContaining('Total Entries'));
    await tester.pump();
  }
}

int barCount(WidgetTester tester, int hour) {
  final sem = tester.widget<Semantics>(find
      .ancestor(
          of: find.byKey(ValueKey('trends_hour_$hour')),
          matching: find.byType(Semantics))
      .first);
  final label = sem.properties.label ?? '';
  return int.parse(RegExp(r', (\d+) logs').firstMatch(label)!.group(1)!);
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('timestampHasClockTime', () {
    test('epoch millis always carry a real instant', () {
      expect(timestampHasClockTime(1791747393624), isTrue);
      expect(timestampHasClockTime('1791747393624'), isTrue);
    });

    test('a full ISO timestamp carries a clock time', () {
      expect(timestampHasClockTime('2026-08-14T09:30:00.000Z'), isTrue);
      expect(timestampHasClockTime('2026-08-14T00:00:00.000Z'), isTrue);
      expect(timestampHasClockTime('2026-08-14 09:30:00'), isTrue);
    });

    test('a bare date does not', () {
      expect(timestampHasClockTime('2026-08-14'), isFalse);
      expect(timestampHasClockTime('2026-08-14T'), isFalse);
      expect(timestampHasClockTime('2026-08-14 '), isFalse);
    });

    test('junk and non-strings are left alone', () {
      expect(timestampHasClockTime('junk'), isTrue);
      expect(timestampHasClockTime(null), isTrue);
      expect(timestampHasClockTime(''), isTrue);
    });
  });

  group('hour chart excludes date-only rows', () {
    testWidgets('date-only rows do not pile onto the 12 AM bar',
        (tester) async {
      final now = DateTime.now();
      final nine = DateTime(now.year, now.month, now.day, 9, 15);
      await pumpTrends(tester, [
        entry(1, 'real nine', nine.toIso8601String()),
        entry(2, 'imported a', '2026-08-14'),
        entry(3, 'imported b', '2026-08-15'),
        entry(4, 'imported c', '2026-08-16'),
      ]);

      expect(barCount(tester, 0), 0);
      expect(barCount(tester, 9), 1);
      // They are still entries: the total counts all four.
      expect(find.text('4 Total Entries'), findsOneWidget);
      expect(
        find.text('3 entries saved without a time are not shown here'),
        findsOneWidget,
      );
    });

    testWidgets('a genuine midnight log still counts', (tester) async {
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day, 0, 12);
      await pumpTrends(tester, [
        entry(1, 'late dose', midnight.toIso8601String()),
      ]);

      expect(barCount(tester, 0), 1);
      expect(find.textContaining('saved without a time'), findsNothing);
    });

    testWidgets('tapping an hour never lists a date-only row',
        (tester) async {
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day, 0, 30);
      await pumpTrends(tester, [
        entry(1, 'real midnight log', midnight.toIso8601String()),
        entry(2, 'imported row', '2026-08-14'),
      ]);

      await tester.tap(find.byKey(const ValueKey('trends_hour_0')));
      await tester.pump();
      expect(find.text('real midnight log'), findsOneWidget);
      expect(find.text('imported row'), findsNothing);
    });
  });
}
