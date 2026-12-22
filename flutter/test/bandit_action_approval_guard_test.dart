import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

const fixtureOwner = 'fixture@example.test';
const session = 'fixture-chat';

class GuardBackend extends TabsBackend {
  int generation = 1;
  int approvals = 0;

  @override
  Future<({String owner, int generation})?> captureCoachActionSession() async =>
      (owner: fixtureOwner, generation: generation);

  @override
  Future<String?> readEmail() async => fixtureOwner;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => {'profile': <String, dynamic>{}};

  @override
  Future<bool> syncCoachSessions(List<Map<String, dynamic>> sessions) async => true;

  @override
  Future<bool> syncCoachMessages(List<Map<String, dynamic>> messages) async => true;

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    approvals++;
    return true;
  }

  @override
  Future<Map<String, dynamic>?> postAi(String path, Map<String, dynamic> body) async =>
      {'result': 'Thanks for the update.'};
}

CoachChatMessage draft(String content) =>
    CoachChatMessage(id: 'visible-card', sessionId: session, role: 'coach', content: content, timestamp: 1);

Future<void> showBandit(WidgetTester tester, GuardBackend backend, String content) async {
  FlutterSecureStorage.setMockInitialValues({});
  await tester.binding.setSurfaceSize(const Size(800, 1100));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(home: CoachChatScreen(
    accountEmail: fixtureOwner, backend: backend, sessionId: session, banditDesign: true,
    calendarConnected: true, calendarEmail: fixtureOwner, initialMessages: [draft(content)],
  )));
  await tester.pump();
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
}

void main() {
  const listDraft = 'Here is a draft. [PROPOSE_LIST:Evening checklist|Water|Read]';

  test('a draft is bound to its current session, ID, content and pending state', () {
    final shown = draft(listDraft);
    expect(stillPresentedBanditDraft(shown, 'list', session, [shown]), isTrue);
    expect(stillPresentedBanditDraft(shown, 'list', session, []), isFalse);
    expect(stillPresentedBanditDraft(shown, 'list', session, [shown, shown]), isFalse);
    expect(stillPresentedBanditDraft(shown, 'note', session, [shown]), isFalse);
    expect(stillPresentedBanditDraft(shown, 'list', 'other-chat', [shown]), isFalse);
    expect(stillPresentedBanditDraft(shown, 'list', session, [
      draft('Edited draft. [PROPOSE_LIST:Morning checklist|Walk]'),
    ]), isFalse);
  });

  test('Bandit requires an explicit valid local reminder time', () {
    expect(validBanditReminderTime('08:30'), isTrue);
    for (final value in [null, '', 'morning', '24:00', '10:60']) {
      expect(validBanditReminderTime(value), isFalse);
    }
  });

  for (final (kind, content) in [
    ('Calendar event', 'Draft [PROPOSE_CALENDAR_EVENT:Walk|2026-12-21|09:30 AM|]'),
    ('Calendar deletion', 'Draft [PROPOSE_DELETE_CALENDAR_EVENT:Walk|2026-12-21]'),
    ('file save', 'Draft [PROPOSE_FILE:Morning checklist.txt]'),
  ]) {
    testWidgets('Bandit keeps a $kind preview but cannot apply it', (tester) async {
      final backend = GuardBackend();
      await showBandit(tester, backend, content);
      expect(find.text(banditTakeActionInOriginalApp), findsOneWidget);
      final approve = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Approve'));
      expect(approve.onPressed, isNull);
      expect(backend.approvals, 0);
    });
  }

  testWidgets('ordinary yes is chat, not approval of the visible list', (tester) async {
    final backend = GuardBackend();
    await showBandit(tester, backend, listDraft);
    await tester.enterText(find.byType(TextField), 'yes');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('yes'), findsOneWidget);
    expect(backend.approvals, 0);
  });

  testWidgets('an explicit tap approves the exact saved list once', (tester) async {
    final backend = GuardBackend();
    await showBandit(tester, backend, listDraft);
    final approve = find.widgetWithText(ElevatedButton, 'Approve');
    await tester.ensureVisible(approve);
    expect(tester.widget<ElevatedButton>(approve).onPressed, isNotNull);
    await tester.tap(approve);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(backend.approvals, 1);
    expect(find.text('✓ List Created'), findsOneWidget);
  });

  testWidgets('an account generation change invalidates the rendered card', (tester) async {
    final backend = GuardBackend();
    await showBandit(tester, backend, listDraft);
    backend.generation++;
    final approve = find.widgetWithText(ElevatedButton, 'Approve');
    await tester.ensureVisible(approve);
    expect(tester.widget<ElevatedButton>(approve).onPressed, isNotNull);
    await tester.tap(approve);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('This draft is no longer active. Open the current chat and review it again.'), findsOneWidget);
    expect(backend.approvals, 0);
  });
}
