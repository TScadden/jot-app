import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/bandit_preference_store.dart';
import 'package:tabs_lab/src/features/tools/bandit_preference_prompt.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'bandit_action_approval_guard_test.dart' show GuardBackend, fixtureOwner;
import 'test_helpers.dart';

Future<bool> _verified() async => true;

void main() {
  test('only explicit supported preference requests create drafts', () {
    expect(banditPreferenceDraft('Keep my weekly recaps short.'),
        'Keep weekly recaps short');
    expect(banditPreferenceDraft('Are my weekly recaps short?'), isNull);
    expect(banditPreferenceDraft('Use hours and minutes for sleep'),
        'Use hours and minutes for sleep');
    expect(banditPreferenceDraft('yes'), isNull);
    expect(buildBanditPreferenceContext([]), isEmpty);
  });

  for (final (label, save, switchAccount) in [
    ('save on tap', true, false),
    ('deny without saving', false, false),
    ('reject after session changes', true, true),
  ]) {
    testWidgets(label, (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final backend = GuardBackend();
      String? data;
      final store = BanditPreferenceStore.withStorage(
        read: (_) async => data,
        write: (_, value) async { data = value; },
        delete: (_) async { data = null; },
      );
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: CoachChatScreen(
          backend: backend,
          accountEmail: fixtureOwner,
          notificationService: FakeReminderNotificationService(),
          banditDesign: true,
            preferenceStore: store,
          ),
        )),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Keep my weekly recaps short.');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(find.text('Save a preference?'), findsOneWidget);
      expect(await store.read(fixtureOwner, verifyOwner: _verified), isEmpty);

      if (switchAccount) backend.generation++;
      final action = find.text(save ? 'Save preference' : 'Not now');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      final saved = await store.read(fixtureOwner, verifyOwner: _verified);
      if (save && !switchAccount) {
        expect(saved.single.text, 'Keep weekly recaps short');
        expect(find.text('Preference saved'), findsOneWidget);
      } else {
        expect(saved, isEmpty);
      }
      await tester.pump(const Duration(seconds: 5));
    });
  }
}
