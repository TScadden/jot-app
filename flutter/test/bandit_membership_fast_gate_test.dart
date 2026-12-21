import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'test_helpers.dart';

void main() {
  late FakeSessionStore session;
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    session = FakeSessionStore()
      ..token = 'member-token'
      ..email = 'bandit-member@example.test';
  });
  TabsBackend backend(MockClient client) =>
      TabsBackend(client: client, sessionStore: session);
  Widget screen(TabsBackend b, {bool direct = false}) =>
      MaterialApp(home: HealthCoachScreen(backend: b, openInChat: direct));
  http.Response json(Map<String,dynamic> data, [int status = 200]) =>
      http.Response(jsonEncode(data), status);

  testWidgets('authoritative premium opens chat before a held sync pull',
      (tester) async {
    final held = Completer<http.Response>();
    var pulls = 0;
    var checks = 0;
    final b = backend(MockClient((r) async {
      if (r.url.path == '/api/membership/status') {
        checks++;
        return json({'isUnlimited': true, 'isAdmin': false});
      }
      if (r.url.path == '/api/sync/pull') {
        pulls++;
        return held.future;
      }
      return json({}, 404);
    }));
    await tester.pumpWidget(screen(b, direct: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CoachChatScreen), findsOneWidget);
    expect(held.isCompleted, isFalse);
    expect(pulls, 1);
    expect(checks, 1);
    held.complete(json({}, 503));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CoachChatScreen), findsOneWidget);
    expect(find.text('Could not check membership'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('older server 404 falls back to a single confirmed sync pull',
      (tester) async {
    var checks = 0;
    var pulls = 0;
    final b = backend(MockClient((r) async {
      if (r.url.path == '/api/membership/status') {
        checks++;
        return json({}, 404);
      }
      if (r.url.path == '/api/sync/pull') {
        pulls++;
        return json({
          'isUnlimited': false, 'isAdmin': true,
          'coachSessions': [
            {'id': 'id', 'title': 'Existing chat', 'updatedAt': 1000}
          ], 'coachMessages': []
        });
      }
      return json({}, 404);
    }));
    await tester.pumpWidget(screen(b));
    await tester.pumpAndSettle();
    expect(find.text('Existing chat'), findsOneWidget);
    expect(find.text('View Premium plans'), findsNothing);
    expect(checks, 1);
    expect(pulls, 1);
  });

  testWidgets('confirmed free cannot be overruled by a stale pull',
      (tester) async {
    final b = backend(MockClient((r) async {
      if (r.url.path == '/api/membership/status') {
        return json({'isUnlimited': false, 'isAdmin': false});
      }
      return json({'isUnlimited': true, 'isAdmin': true});
    }));
    await tester.pumpWidget(screen(b, direct: true));
    await tester.pumpAndSettle();
    expect(find.text('View Premium plans'), findsOneWidget);
    expect(find.byType(CoachChatScreen), findsNothing);
  });

  testWidgets('membership outage does not claim Wi-Fi or free status',
      (tester) async {
    final b = backend(MockClient((r) async => json({}, 503)));
    await tester.pumpWidget(screen(b));
    await tester.pumpAndSettle();
    expect(find.text('Could not check membership'), findsOneWidget);
    expect(find.text('Tabs could not verify membership right now. Try again.'),
        findsOneWidget);
    expect(find.text('View Premium plans'), findsNothing);
  });

  testWidgets('membership 403 cannot be bypassed by successful old pull',
      (tester) async {
    final b = backend(MockClient((r) async {
      if (r.url.path == '/api/membership/status') return json({}, 403);
      return json({'isUnlimited': true});
    }));
    await tester.pumpWidget(screen(b, direct: true));
    await tester.pumpAndSettle();
    expect(find.byType(CoachChatScreen), findsNothing);
    expect(find.text('Could not check membership'), findsOneWidget);
    expect(find.text('View Premium plans'), findsNothing);
  });

  testWidgets('known premium with history error never claims no chats',
      (tester) async {
    final b = backend(MockClient((r) async {
      if (r.url.path == '/api/membership/status') return json({'isUnlimited': true});
      return json({}, 503);
    }));
    await tester.pumpWidget(screen(b));
    await tester.pumpAndSettle();
    expect(find.text('New chat'), findsOneWidget);
    expect(find.text('Could not load your chat history.'), findsOneWidget);
    expect(find.text('No chats yet.'), findsNothing);
  });

  testWidgets('late membership from departing owner never opens chat',
      (tester) async {
    final gate = Completer<http.Response>();
    final b = backend(MockClient((r) async {
      if (r.url.path == '/api/membership/status') return gate.future;
      return json({'isUnlimited': true});
    }));
    await tester.pumpWidget(screen(b, direct: true));
    await tester.pump();
    await session.saveSession(token: 'another-token', refreshToken: 'refresh',
        email: 'different@example.test');
    gate.complete(json({'isUnlimited': true}));
    await tester.pumpAndSettle();
    expect(find.byType(CoachChatScreen), findsNothing);
    expect(find.text('Could not check membership'), findsOneWidget);
  });
}
