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

TabsBackend _backend({bool free = false}) {
  final store = FakeSessionStore()..token = 'tok';
  return TabsBackend(
    client: MockClient((request) async => http.Response(
      free ? '{"isUnlimited":false}' : '{}', 200,
      headers: {'content-type': 'application/json'},
    )),
    sessionStore: store,
  );
}

Future<void> _pumpChat(
  WidgetTester tester, {
  Future<bool> Function(Uri uri)? urlLauncher,
  bool bandit = false,
  List<CoachChatMessage> initialMessages = const [],
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(builder: (context) => MediaQuery(
        // Reduced motion: the mascot renders static, keeping the test
        // clock clean (same wrap as coach_mascot_bandit_test).
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: CoachChatScreen(
          backend: _backend(),
          notificationService: FakeReminderNotificationService(),
          accountEmail: 'user@example.com',
          urlLauncher: urlLauncher,
          banditDesign: bandit,
          initialMessages: initialMessages,
        ),
      )),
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

  testWidgets('Bandit keeps support one tap away without a permanent card',
      (tester) async {
    final launched = <Uri>[];
    await _pumpChat(tester, bandit: true, urlLauncher: (uri) async {
      launched.add(uri);
      return true;
    });
    expect(find.text('Support, any time'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.byTooltip('Get support'));
    await tester.pumpAndSettle();
    expect(find.text('Support, any time'), findsOneWidget);
    await tester.tap(find.text('Find a local helpline'));
    await tester.pumpAndSettle();
    expect(launched, [Uri.https('findahelpline.com')]);
  });

  testWidgets('recognized server reply shows regional support in the thread',
      (tester) async {
    final seed = CoachChatMessage(
      id: 'reply',
      sessionId: 'chat',
      role: 'coach',
      content: '''I hear you, and I am glad you told me.

You do not have to go through this alone. People who know how to help are there right now:

988 Suicide and Crisis Lifeline: call or text 988 (US)
Crisis Text Line: text HOME to 741741
If you might act on this or anyone is in danger right now: call 911

I am still here, and we can keep talking.

An additional reply.''',
      timestamp: 1,
    );
    await _pumpChat(tester, bandit: true, initialMessages: [seed]);
    // Let the asynchronous metadata read or its bounded fallback settle.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Find support in your country'), findsOneWidget);
    expect(find.textContaining('An additional reply.'), findsOneWidget);
    expect(find.textContaining('call 911'), findsNothing);
  });

  testWidgets('short Android viewport keeps the draft and send above the keyboard',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await _pumpChat(tester, bandit: true);
    final field = find.byType(TextField);
    await tester.enterText(field, 'Compare my sleep and logs this week.');
    tester.view.viewInsets = const FakeViewPadding(bottom: 340);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(field).dy, lessThanOrEqualTo(300));
    expect(tester.getBottomLeft(find.byIcon(Icons.send)).dy, lessThanOrEqualTo(300));
    expect(find.text('Compare my sleep and logs this week.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('verified free accounts can open support without entering chat',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: HealthCoachScreen(
      backend: _backend(free: true),
      openInChat: true,
    )));
    await tester.pumpAndSettle();
    expect(find.text('View Premium plans'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byTooltip('Get support'));
    await tester.pumpAndSettle();
    expect(find.text('Find support in your country'), findsOneWidget);
  });
}
