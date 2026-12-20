import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_condition_catalog.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_flow.dart';
import 'package:tabs_lab/src/features/onboarding/profile_setup_screen.dart';

import 'test_helpers.dart';

OnboardingStore _store() {
  final values = <String, String>{};
  return OnboardingStore.withStorage(
    read: (key) async => values[key],
    write: (key, value) async { values[key] = value; },
    delete: (key) async { values.remove(key); },
  );
}

class _Outbox extends Fake implements OnboardingSyncOutbox {
  Map<String, dynamic>? profile;

  @override
  Future<bool> stageProfile(TabsBackend backend, Map<String, dynamic> fields) async {
    profile = fields;
    return true;
  }

  @override
  Future<bool> flush(TabsBackend backend) async => true;
}

void main() {
  test('offline catalog supports aliases, caps results, and keeps custom entry',
      () {
    expect(OnboardingConditionCatalog.size, greaterThan(450));
    expect(
      OnboardingConditionCatalog.search('IBS')
          .any((label) => label.toLowerCase().contains('irritable bowel')),
      isTrue,
    );
    expect(OnboardingConditionCatalog.search('irritable bowel', limit: 2).length,
      lessThanOrEqualTo(2));
    expect(OnboardingConditionCatalog.search('').length, 20);
    expect(OnboardingConditionCatalog.search('Demo custom item'), isEmpty);
    expect(OnboardingConditionCatalog.isExact('Demo custom item'), isFalse);
  });
  testWidgets('tracking profile accepts fewer than 50 words without subscribing to AI',
      (tester) async {
    final store = _store();
    var next = false;
    await tester.pumpWidget(MaterialApp(
      home: ProfileSetupScreen(
        onBack: () {},
        onNavigateNext: () => next = true,
        onboardingStore: store,
        deferServerSync: true,
        flexibleTrackingProfile: true,
      ),
    ));
    final input = find.byType(TextField);
    await tester.ensureVisible(input);
    await tester.enterText(input, 'Track my sleep');
    await tester.pumpAndSettle();
    final continueButton = find.widgetWithText(FilledButton, 'Continue');
    await tester.ensureVisible(continueButton);
    await tester.tap(continueButton);
    await tester.pumpAndSettle();
    expect(next, true);
    expect(await store.getUserContext(), 'Track my sleep');
  });

  testWidgets('goals are selected separately and preserved on Back', (tester) async {
    final store = _store();
    await tester.pumpWidget(MaterialApp(
      home: OnboardingFlow(
        initialStep: OnboardingStep.trackingGoals,
        onboardingStore: store,
        onDeclineConsent: () {},
        onComplete: () {},
      ),
    ));
    await tester.pumpAndSettle();
    for (final goal in ['Sleep', 'Symptoms', 'Heart rate', 'Habits', 'Something else']) {
      expect(find.text(goal), findsOneWidget);
    }
    await tester.tap(find.text('Sleep'));
    await tester.tap(find.text('Habits'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Add conditions'), findsOneWidget);
    expect(await store.getTrackingGoals(), ['Sleep', 'Habits']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(
      find.byKey(const ValueKey('tracking_goal_Sleep'))).value, true);
  });

  testWidgets('conditions can be skipped without altering an existing profile list',
      (tester) async {
    final store = _store();
    await store.setConditions(['Existing synthetic item']);
    await tester.pumpWidget(MaterialApp(
      home: OnboardingFlow(
        initialStep: OnboardingStep.trackingConditions,
        onboardingStore: store,
        onDeclineConsent: () {},
        onComplete: () {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Existing synthetic item'), findsOneWidget);
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();
    expect(find.text('Tell Bandit about you'), findsOneWidget);
    expect(await store.getConditions(), ['Existing synthetic item']);
    expect(await store.getOnboardingConditionsSelection(), isNull);
  });

  testWidgets('custom conditions save to the shared profile and stage at the end',
      (tester) async {
    final store = _store();
    final outbox = _Outbox();
    await tester.pumpWidget(MaterialApp(
      home: OnboardingFlow(
        initialStep: OnboardingStep.trackingConditions,
        onboardingStore: store,
        onboardingSyncOutbox: outbox,
        onDeclineConsent: () {},
        onComplete: () {},
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search conditions...'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Demo custom item');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add "Demo custom item"'));
    await tester.pumpAndSettle();
    expect(find.text('Demo custom item'), findsOneWidget);
    expect(await store.getConditions(), isEmpty);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(await store.getConditions(), ['Demo custom item']);
    expect(await store.getOnboardingConditionsSelection(), '["Demo custom item"]');
    expect(outbox.profile, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(MaterialApp(
      home: OnboardingFlow(
        initialStep: OnboardingStep.notifications,
        onboardingStore: store,
        onboardingSyncOutbox: outbox,
        onDeclineConsent: () {},
        onComplete: () {},
      ),
    ));
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();
    expect(outbox.profile?['conditions'], '["Demo custom item"]');
  });

  for (final allow in [false, true]) {
    testWidgets('notification choice completes once without creating a reminder (allow=$allow)',
        (tester) async {
      final store = _store();
      final outbox = _Outbox();
      final notifications = FakeReminderNotificationService();
      await store.setUserContext('Track my sleep');
      var homes = 0;
      await tester.pumpWidget(MaterialApp(
        home: OnboardingFlow(
          initialStep: OnboardingStep.notifications,
          onboardingStore: store,
          onboardingSyncOutbox: outbox,
          notificationService: notifications,
          onDeclineConsent: () {},
          onComplete: () => homes++,
        ),
      ));
      expect(find.text('Home'), findsNothing);
      await tester.tap(find.text(allow ? 'Allow notifications' : 'Skip for now'));
      await tester.pumpAndSettle();
      expect(homes, 1);
      expect(notifications.requestCount, allow ? 1 : 0);
      expect(notifications.daily, isEmpty);
      expect(outbox.profile, {
        'userContext': 'Track my sleep',
        'onboardingComplete': true,
      });
      expect(await store.getFlow3NotifPromptShown(), true);
      expect(await store.getStepMarker(), isNull);
    });
  }
}
