import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'test_helpers.dart';

/// Dec 19, 2026 (Tyson's report): the Habits screen said "No habits
/// yet" while Today Summary listed his two habits. The screen's full
/// load used fetchHabits(), which turns a failed GET into [], while
/// Today Summary falls back to the offline snapshot. A failed load
/// now uses the same fallback, and with nothing to fall back on it
/// shows the error state, never the empty state.
void main() {
  setUp(TabsBackend.debugResetSharedCaches);
  tearDown(() {
    OfflineSyncSnapshot.instance.debugReset();
    TabsBackend.debugResetSharedCaches();
  });

  TabsBackend failingBackend() {
    final store = FakeSessionStore()
      ..token = 'tok'
      ..email = 'me@example.com';
    return TabsBackend(
      client: MockClient((request) async {
        if (request.url.path == '/api/habits') {
          return http.Response('{"error":"x"}', 500);
        }
        return http.Response('{}', 404);
      }),
      sessionStore: store,
    );
  }

  testWidgets('failed load with no fallback shows the error, not empty',
      (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: HabitsScreen(backend: failingBackend())));
    await tester.pumpAndSettle();
    expect(find.text('No habits yet'), findsNothing);
    expect(find.text('Couldn\'t load habits'), findsOneWidget);
  });

  testWidgets('failed load falls back to the offline snapshot',
      (tester) async {
    final blobs = <String, String>{};
    OfflineSyncSnapshot.instance.debugSetStore(
      read: (k) async => blobs[k],
      write: (k, v) async => blobs[k] = v,
    );
    await tester.runAsync(() => OfflineSyncSnapshot.instance.saveHabits(
          jsonDecode(jsonEncode([
            {'id': 'h1', 'title': 'Physical therapy exercises', 'logs': []},
            {'id': 'h2', 'title': 'Massage gun on legs', 'logs': []},
          ])) as List<dynamic>,
          owner: 'me@example.com',
        ));
    await tester.pumpWidget(
        MaterialApp(home: HabitsScreen(backend: failingBackend())));
    await tester.pumpAndSettle();
    expect(find.text('No habits yet'), findsNothing);
    expect(find.text('Physical therapy exercises'), findsOneWidget);
    expect(find.text('Massage gun on legs'), findsOneWidget);
  });
}
