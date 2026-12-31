import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'test_helpers.dart';

void main() {
  const internal = bool.fromEnvironment('TABS_COACH_MCP_INTERNAL');
  for (final premium in [true, false]) {
    final scenario = premium
        ? 'Premium membership enables evidence'
        : internal
        ? 'internal flag enables evidence without Premium'
        : 'free chat omits evidence';
    testWidgets(scenario, (tester) async {
      TabsBackend.debugResetSharedCaches();
      FlutterSecureStorage.setMockInitialValues({});
      final calls = <String>[];
      final requests = <Map<String, dynamic>>[];
      final backend = TabsBackend(
        sessionStore: FakeSessionStore()
          ..token = 'token'
          ..email = 'member@example.test',
        client: MockClient((request) async {
          final path = request.url.path;
          if (path == '/api/membership/status') {
            return http.Response(jsonEncode({'isUnlimited': premium}), 200);
          }
          if (path == '/api/ai-consent') {
            calls.add(path);
            return http.Response(
              '{"accepted":true,"copy_version":"ai-consent-v1"}',
              200,
            );
          }
          if (path == '/api/ai/coach') {
            calls.add(path);
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            // The server can return an ordinary answer without evidence.
            return http.Response('{"result":"Ordinary answer."}', 200);
          }
          if (path.startsWith('/api/sync/coach_')) {
            final batch = jsonDecode(request.body) as Map<String, dynamic>;
            final count = (batch.values.single as List).length;
            return http.Response(jsonEncode({'synced': count}), 200);
          }
          return http.Response('{}', 200);
        }),
      );
      final notifications = FakeReminderNotificationService();
      await tester.pumpWidget(
        MaterialApp(
          // Free users normally stop at the membership screen. Exercise the
          // chat directly to check its default request and the developer flag.
          home: premium
              ? HealthCoachScreen(
                  backend: backend,
                  openInChat: true,
                  notificationService: notifications,
                )
              : CoachChatScreen(
                  backend: backend,
                  banditDesign: true,
                  notificationService: notifications,
                ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'How was my week?');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(calls, [
        if (premium || internal) '/api/ai-consent',
        '/api/ai/coach',
      ]);
      final body = requests.single;
      if (premium || internal) {
        expect(body['coachEvidence'], isTrue);
        expect(body['appointmentBackfillVersion'], 1);
        expect(body['calendarConnected'], isFalse);
      } else {
        for (final key in ['coachEvidence', 'calendarConnected', 'timeZone', 'appointmentBackfillVersion']) {
          expect(body.containsKey(key), isFalse);
        }
      }
      expect(find.text('Ordinary answer.'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      // The detailed path can reply before the health probe times out.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });
  }
}
