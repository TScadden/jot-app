import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'test_helpers.dart';

/// Coach crisis resources card (JUNO-COPY §3): a static card in
/// CoachChatScreen, directly under the disclaimer banner and above
/// the message list, always visible before any message is sent,
/// with no dismiss or close affordance, carrying Juno's exact copy
/// and dialing / texting exactly the numbers its labels show.

TabsBackend _backend() {
  final store = FakeSessionStore()..token = 'tok';
  return TabsBackend(
    client: MockClient((request) async => http.Response('{}', 200)),
    sessionStore: store,
  );
}

Future<void> _pumpChat(
  WidgetTester tester, {
  Future<bool> Function(Uri uri)? urlLauncher,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        // Reduced motion: the mascot renders static, keeping the test
        // clock clean (same wrap as coach_mascot_bandit_test).
        data: const MediaQueryData(disableAnimations: true),
        child: CoachChatScreen(
          backend: _backend(),
          notificationService: FakeReminderNotificationService(),
          accountEmail: 'user@example.com',
          urlLauncher: urlLauncher,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('crisis resource URI construction', () {
    test('call actions dial the number shown', () {
      expect(coachCrisisCallUri('988').toString(), 'tel:988');
      expect(coachCrisisCallUri('911').toString(), 'tel:911');
    });

    test('text actions open messaging to the number shown', () {
      expect(coachCrisisTextUri('988').toString(), 'sms:988');
      expect(
        coachCrisisTextUri('741741', body: 'HOME').toString(),
        'sms:741741?body=HOME',
      );
    });
  });

  testWidgets('card renders with exact JUNO-COPY §3 copy before any message '
      'is sent', (tester) async {
    await _pumpChat(tester);

    // Nothing has been typed or sent.
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );

    expect(find.text('Support, any time'), findsOneWidget);
    expect(
      find.text(
        'If things ever feel like too much, real people are '
        'there to listen and help, day or night. You do not need '
        'to be in crisis to use these lines.',
      ),
      findsOneWidget,
    );

    expect(find.text('988 Suicide and Crisis Lifeline'), findsOneWidget);
    expect(
      find.text('Free support across the US, day or night'),
      findsOneWidget,
    );
    expect(find.text('Call 988'), findsOneWidget);
    expect(find.text('Text 988'), findsOneWidget);

    expect(find.text('Crisis Text Line'), findsOneWidget);
    expect(find.text('Support by text, day or night'), findsOneWidget);
    expect(find.text('Text HOME to 741741'), findsOneWidget);

    expect(find.text('Emergency services'), findsOneWidget);
    expect(find.text('If anyone is in danger right now'), findsOneWidget);
    expect(find.text('Call 911'), findsOneWidget);

    // Placement: the card sits above the message list.
    final cardTop = tester.getTopLeft(find.text('Support, any time')).dy;
    final listTop = tester.getTopLeft(find.byType(ListView)).dy;
    expect(
      cardTop,
      lessThan(listTop),
      reason: 'resources card must sit above the message list',
    );
  });

  testWidgets('card has no dismiss or close affordance', (tester) async {
    await _pumpChat(tester);

    expect(find.byIcon(Icons.close), findsNothing);
    expect(find.byIcon(Icons.clear), findsNothing);
    expect(find.byType(Dismissible), findsNothing);
    expect(find.byTooltip('Close'), findsNothing);
    expect(find.byTooltip('Dismiss'), findsNothing);
  });

  testWidgets('actions launch the exact numbers shown', (tester) async {
    final launched = <String>[];
    await _pumpChat(
      tester,
      urlLauncher: (uri) async {
        launched.add(uri.toString());
        return true;
      },
    );

    await tester.tap(find.text('Call 988'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text 988'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text HOME to 741741'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Call 911'));
    await tester.pumpAndSettle();

    expect(launched, ['tel:988', 'sms:988', 'sms:741741?body=HOME', 'tel:911']);
  });

  testWidgets('a failed launch surfaces a visible error, never silence', (
    tester,
  ) async {
    await _pumpChat(tester, urlLauncher: (uri) async => false);

    await tester.tap(find.text('Call 911'));
    await tester.pumpAndSettle();

    expect(
      find.text('Could not open that app. Please use the number shown.'),
      findsOneWidget,
    );
  });
}
