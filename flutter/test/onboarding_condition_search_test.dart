import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/common_conditions.dart';
import 'package:tabs_lab/src/data/onboarding_condition_catalog.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/features/onboarding/conditions_screen.dart';

void main() {
  test('classic and expanded search prioritize names starting with S', () {
    // Scoliosis is already canonical in both sources; keep one result.
    expect(commonConditions, contains('Scoliosis'));
    expect(OnboardingConditionCatalog.searchCommon(''), commonConditions);
    for (final search in [
      OnboardingConditionCatalog.searchCommon,
      (String query) => OnboardingConditionCatalog.search(query),
    ]) {
      final matches = search('s');
      expect(matches, isNotEmpty);
      expect(matches.first.toLowerCase(), startsWith('s'));
      final namePrefixes =
          matches.takeWhile((name) => name.toLowerCase().startsWith('s'));
      expect(namePrefixes, contains('Scoliosis'));
      expect(
        matches.skip(namePrefixes.length)
            .any((name) => name.toLowerCase().startsWith('s')),
        isFalse,
      );
      expect(matches, search('S'));
      final exact = search('  ScOlIoSiS  ');
      expect(exact.first, 'Scoliosis');
      expect(exact.where((name) => name == 'Scoliosis'), hasLength(1));
    }
  });

  test('name substring and expanded aliases remain searchable', () {
    expect(
      OnboardingConditionCatalog.searchCommon('tachycardia'),
      contains('POTS (Postural Orthostatic Tachycardia Syndrome)'),
    );
    expect(
      OnboardingConditionCatalog.search('IBS')
          .any((name) => name.toLowerCase().contains('irritable bowel')),
      isTrue,
    );
    expect(OnboardingConditionCatalog.isExact('scoliosis'), isTrue);
    expect(OnboardingConditionCatalog.search('fictional custom condition'), isEmpty);
    expect(OnboardingConditionCatalog.isExact('fictional custom condition'), isFalse);
  });

  for (final optional in [false, true]) {
    testWidgets('conditions overlay finds and saves Scoliosis (optional=$optional)',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final values = <String, String>{};
      final store = OnboardingStore.withStorage(
        read: (key) async => values[key],
        write: (key, value) async { values[key] = value; },
        delete: (key) async { values.remove(key); },
      );
      var completed = 0;
      await tester.pumpWidget(MaterialApp(
        home: OnboardingConditionsScreen(
          onBack: () {},
          onNavigateNext: () => completed++,
          onSkip: () {},
          onboardingStore: store,
          deferServerSync: true,
          optionalProfileSetup: optional,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Search conditions...'));
      await tester.pumpAndSettle();

      final results = find.byType(ListView);
      final input = find.byType(TextField);
      // Scroll the default browse list, then type. A new query must be
      // positioned at the top, regardless of the previous list offset.
      await tester.drag(results, const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.enterText(input, 's');
      await tester.pumpAndSettle();
      expect(tester.widget<ListView>(results).controller!.offset, 0);
      final rows = find.descendant(of: results, matching: find.byType(Text));
      expect(tester.widget<Text>(rows.first).data!.toLowerCase(), startsWith('s'));

      await tester.enterText(input, 'ScOlIoSiS');
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(rows.first).data, 'Scoliosis');
      expect(find.text('Scoliosis'), findsOneWidget);
      expect(find.text('Add "ScOlIoSiS"'), findsNothing);
      await tester.tap(find.text('Scoliosis'));
      await tester.pumpAndSettle();
      expect(find.text('Your conditions'), findsOneWidget);
      expect(find.text('Scoliosis'), findsOneWidget);
      // Legacy persists on selection; optional onboarding persists on Next.
      expect(await store.getConditions(), optional ? [] : ['Scoliosis']);
      await tester.tap(find.text(optional ? 'Continue' : 'Next'));
      await tester.pumpAndSettle();
      expect(await store.getConditions(), ['Scoliosis']);
      expect(completed, 1);
      if (optional) {
        expect(await store.getOnboardingConditionsSelection(), '["Scoliosis"]');
      }
      expect(tester.takeException(), isNull);
    });
  }
}
