import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/settings/settings_footer.dart';

void main() {
  testWidgets('Settings footer wraps at narrow width and scaled text',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final tapped = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2.5)),
              child: Center(
                child: SizedBox(
                  width: 180,
                  child: SettingsFooter(
                    onTerms: () => tapped.add('terms'),
                    onPrivacy: () => tapped.add('privacy'),
                    onLicenses: () => tapped.add('licenses'),
                    onInstagram: () => tapped.add('instagram'),
                    onReddit: () => tapped.add('reddit'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getCenter(find.text('Terms')).dy,
          lessThan(tester.getCenter(find.text('Licenses')).dy));
      expect(find.bySemanticsLabel('Terms of Use'), findsOneWidget);
      expect(find.bySemanticsLabel('Privacy Policy'), findsOneWidget);
      expect(find.bySemanticsLabel('Open Source Licenses'), findsOneWidget);
      for (final text in ['Terms', 'Privacy', 'Licenses']) {
        final button = find.ancestor(
          of: find.text(text),
          matching: find.byType(TextButton),
        );
        expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        await tester.tap(button);
      }
      for (final label in ['Instagram', 'Reddit']) {
        final button = find.ancestor(
          of: find.byTooltip(label),
          matching: find.byType(IconButton),
        );
        expect(tester.getSize(button).width, greaterThanOrEqualTo(44));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
        await tester.tap(button);
      }
      expect(tapped, ['terms', 'privacy', 'licenses', 'instagram', 'reddit']);
    } finally {
      semantics.dispose();
    }
  });
}
