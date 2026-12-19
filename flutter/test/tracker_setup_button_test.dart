import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/connections/tracker_setup_button.dart';

void main() {
  Future<void> mount(WidgetTester tester, {required bool ios,
      required bool canRequest, required Future<void> Function() callback}) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TrackerSetupButton(
        isIOS: ios, canRequest: canRequest, onContinue: callback))));
    await tester.tap(find.text('Set up a wearable'));
    await tester.pumpAndSettle();
  }

  testWidgets('Android Oura forwards to existing permission flow only after Continue',
      (tester) async {
    var calls = 0;
    await mount(tester, ios: false, canRequest: true, callback: () async { calls++; });
    expect(find.text('Fitbit or Pixel Watch'), findsOneWidget);
    expect(find.text('Galaxy Watch or Samsung Health'), findsOneWidget);
    expect(find.text('Apple Watch'), findsNothing);
    await tester.tap(find.text('Oura Ring'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Data Sharing → Health Connect'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('Continue with Health Connect'));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });

  testWidgets('iPhone uses Apple Health and Not now never requests access',
      (tester) async {
    var calls = 0;
    await mount(tester, ios: true, canRequest: true, callback: () async { calls++; });
    expect(find.text('Apple Watch'), findsOneWidget);
    expect(find.text('Fitbit or Pixel Watch'), findsNothing);
    await tester.tap(find.text('Oura Ring'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Data Sharing → Apple Health'), findsOneWidget);
    expect(find.text('Continue with Apple Health'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });

  testWidgets('existing phone grants leave Oura help available without a second prompt',
      (tester) async {
    var calls = 0;
    await mount(tester, ios: false, canRequest: false, callback: () async { calls++; });
    await tester.tap(find.text('Garmin'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Android 14'), findsOneWidget);
    expect(find.text('Continue with Health Connect'), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });
}
