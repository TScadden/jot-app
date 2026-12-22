import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'test_helpers.dart';

Future<void> _openHistory(
  WidgetTester tester, {
  required bool premium,
  required List<String> deletes,
  bool openInChat = false,
}) async {
  final backend = TabsBackend(
    sessionStore: FakeSessionStore()..token = 'tok',
    client: MockClient((request) async {
      if (request.method == 'DELETE') {
        deletes.add(request.url.path);
        return http.Response('{}', 200);
      }
      return http.Response(
        jsonEncode({
          'isUnlimited': premium,
          'coachSessions': [
            {
              'id': 'existing-chat',
              'title': 'Weekly comparison',
              'createdAt': 1,
              'updatedAt': 1,
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
  await tester.pumpWidget(MaterialApp(home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: HealthCoachScreen(
        backend: backend,
        openInChat: openInChat,
        notificationService: FakeReminderNotificationService(),
      ),
    ),
  )));
  await tester.pumpAndSettle();
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  testWidgets('Chats keeps existing conversations and confirms menu deletion',
      (tester) async {
    final deletes = <String>[];
    await _openHistory(tester, premium: true, deletes: deletes);
    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('New chat'), findsOneWidget);
    expect(find.byTooltip('Bandit settings'), findsOneWidget);
    expect(find.byTooltip('Get support'), findsOneWidget);
    expect(find.text('Weekly comparison'), findsOneWidget);

    final menu = find.byTooltip('Chat options for Weekly comparison');
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    expect(deletes, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Weekly comparison'), findsOneWidget);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete', findRichText: true));
    await tester.pumpAndSettle();
    expect(deletes, ['/api/sync/coach_sessions/existing-chat']);
    expect(find.text('Weekly comparison'), findsNothing);
    expect(find.text('No chats yet.'), findsOneWidget);
  });

  testWidgets('free users can access support but not chats or settings',
      (tester) async {
    await _openHistory(tester, premium: false, deletes: []);
    expect(find.text('View Premium plans'), findsOneWidget);
    expect(find.byTooltip('Get support'), findsOneWidget);
    expect(find.text('Weekly comparison'), findsNothing);
    expect(find.text('New chat'), findsNothing);
    expect(find.byTooltip('Bandit settings'), findsNothing);
  });

  testWidgets('returning from Chats keeps the current draft intact', (tester) async {
    await _openHistory(tester, premium: true, deletes: [], openInChat: true);
    await tester.enterText(find.byType(TextField), 'A draft I am still writing');
    await tester.tap(find.byTooltip('Chat history'));
    await tester.pumpAndSettle();
    expect(find.text('Chats'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back).first);
    await tester.pumpAndSettle();
    expect(find.text('A draft I am still writing'), findsOneWidget);
  });
}
