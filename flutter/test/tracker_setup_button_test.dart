import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/connections/tracker_setup_button.dart';

void main() {
  Widget app({
    bool isIOS = false,
    bool unavailable = false,
    bool connected = false,
    Future<void> Function()? request,
    VoidCallback? skip,
    HealthPickerVerifier? verifier,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: UniversalHealthPicker(
          isIOS: isIOS,
          canRequest: !unavailable && !connected,
          unavailable: unavailable,
          isConnected: connected,
          onContinue: request ?? () async {},
          onSkip: skip ?? () {},
          verifySource: verifier,
        ),
      ),
    );
  }

  Finder source(HealthPickerSource item) {
    return find.byKey(ValueKey('health_source_${item.name}'));
  }

  testWidgets('iPhone and Android have the same provider options and order',
      (tester) async {
    for (final ios in [false, true]) {
      await tester.pumpWidget(app(isIOS: ios));
      await tester.pumpAndSettle();
      final found = tester.widgetList<ListTile>(
        find.byType(ListTile, skipOffstage: false),
      );
      expect(
        found.map((tile) => tile.key).toList(),
        HealthPickerSource.values
            .map((s) => ValueKey('health_source_${s.name}'))
            .toList(),
      );
      expect(find.text('Skip for now'), findsOneWidget);
    }
  });

  testWidgets('tracker guides do not request permission without confirmation',
      (tester) async {
    var requests = 0;
    await tester.pumpWidget(app(request: () async { requests++; }));
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.textContaining('No data from this source has been verified'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(requests, 0);
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue to Health Connect'));
    await tester.pumpAndSettle();
    expect(requests, 1);
  });

  testWidgets('iPhone explains both Fitbit support and Pixel Watch limitation',
      (tester) async {
    await tester.pumpWidget(app(isIOS: true));
    await tester.tap(source(HealthPickerSource.googleHealth));
    await tester.pumpAndSettle();
    expect(find.textContaining('Fitbit: in the Google Health app'), findsOneWidget);
    expect(find.textContaining('Pixel Watch does not pair with iPhone'), findsOneWidget);
    expect(find.text('Continue to Apple Health'), findsOneWidget);
  });

  testWidgets('iPhone Galaxy Watch does not request an unsupported connection',
      (tester) async {
    var skipped = false;
    await tester.pumpWidget(app(isIOS: true, skip: () { skipped = true; }));
    await tester.ensureVisible(source(HealthPickerSource.galaxy));
    await tester.tap(source(HealthPickerSource.galaxy));
    await tester.pumpAndSettle();
    expect(find.text('Not supported on this phone.'), findsOneWidget);
    expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip for now'));
    expect(skipped, isTrue);
  });

  testWidgets('hub ready does not mark a vendor as detected', (tester) async {
    HealthPickerSource? checked;
    await tester.pumpWidget(app(connected: true, verifier: (source) async {
      checked = source;
      return HealthPickerEvidence.noData;
    }));
    await tester.tap(source(HealthPickerSource.oura));
    await tester.pumpAndSettle();
    expect(find.textContaining('hasn’t been verified'), findsOneWidget);
    expect(find.textContaining('source detected'), findsNothing);
    await tester.tap(find.text('Check for data'));
    await tester.pumpAndSettle();
    expect(checked, HealthPickerSource.oura);
    expect(find.text('No recent data detected from this source.'), findsOneWidget);
  });

  testWidgets('Withings guide is explicit about export and source evidence',
      (tester) async {
    HealthPickerSource? checked;
    await tester.pumpWidget(app(connected: true, verifier: (source) async {
      checked = source;
      return HealthPickerEvidence.noData;
    }));
    await tester.scrollUntilVisible(source(HealthPickerSource.withings), 200);
    await tester.tap(source(HealthPickerSource.withings));
    await tester.pumpAndSettle();
    expect(find.textContaining('Export health data to Health Connect'), findsOneWidget);
    expect(find.textContaining('Withings+'), findsOneWidget);
    expect(find.textContaining('This does not link your vendor account'), findsOneWidget);
    await tester.tap(find.text('Check for data'));
    await tester.pumpAndSettle();
    expect(checked, HealthPickerSource.withings);
    expect(find.text('No recent data detected from this source.'), findsOneWidget);
  });

  testWidgets('an unavailable phone hub never starts a permission prompt',
      (tester) async {
    await tester.pumpWidget(app(isIOS: true, unavailable: true));
    await tester.tap(source(HealthPickerSource.phone));
    await tester.pumpAndSettle();
    expect(find.text('Apple Health is unavailable on this phone.'), findsOneWidget);
    expect(find.byKey(const ValueKey('health_picker_permission')), findsNothing);
  });
}
