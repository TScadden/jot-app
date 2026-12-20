import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';

import 'test_helpers.dart';

/// Customize page grouping (Customize Organize package, Dec 6, 2026):
/// the three look-and-feel controls sit under the APPEARANCE header and
/// the Opening haptic toggle sits under its own HAPTICS header (Juno-ruled
/// strings). Each control must still write its real stored preference.
/// Harness modeled on settings_opening_sound_test.dart.
void main() {
  setUp(mockHealthConnectUnavailable);

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
          return switch (call.method) {
            'read' => null,
            'readAll' => <String, String>{},
            _ => null,
          };
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
  });

  SettingsStore storeOver(Map<String, String> map) => SettingsStore.withStorage(
    read: (k) async => map[k],
    write: (k, v) async => map[k] = v,
    delete: (k) async => map.remove(k),
  );

  Future<void> drainRealWork(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> openCustomize(
    WidgetTester tester,
    Map<String, String> map,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: MainShell(settingsStore: storeOver(map))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byKey(const ValueKey('home_settings_gear')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(SettingsScreen), findsOneWidget);
    await tester.ensureVisible(find.text('Customize'));
    await tester.pump();
    await tester.tap(find.text('Customize'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    // Settings is one shared ListView: its scroll offset carries over
    // from the main menu into Customize (now taller than the test
    // viewport), so start each test from the top of the page.
    await tester.drag(find.byType(ListView).first, const Offset(0, 2000));
    await tester.pump();
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> reveal(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pump();
  }

  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

  Finder switchIn(String k) =>
      find.descendant(of: key(k), matching: find.byType(Switch));

  testWidgets('APPEARANCE header sits above nav labels, nav style, theme', (
    tester,
  ) async {
    await openCustomize(tester, <String, String>{});
    final header = find.text('APPEARANCE');
    expect(header, findsOneWidget);
    final headerTop = top(tester, header);
    for (final k in ['nav_labels_toggle', 'nav_style_solid', 'theme_LIGHT']) {
      expect(key(k), findsOneWidget);
      expect(headerTop, lessThan(top(tester, key(k))), reason: k);
    }
    await drainRealWork(tester);
  });

  testWidgets('HAPTICS header sits above Opening haptic; old header is gone', (
    tester,
  ) async {
    await openCustomize(tester, <String, String>{});
    final header = find.text('HAPTICS');
    expect(header, findsOneWidget);
    expect(key('opening_sound_toggle'), findsOneWidget);
    expect(
      top(tester, header),
      lessThan(top(tester, key('opening_sound_toggle'))),
    );
    // HAPTICS comes after every appearance control.
    expect(top(tester, key('theme_LIGHT')), lessThan(top(tester, header)));
    expect(find.text('NAVIGATION & APPEARANCE'), findsNothing);
    await drainRealWork(tester);
  });

  testWidgets('nav labels toggle still writes the store', (tester) async {
    final map = <String, String>{};
    await openCustomize(tester, map);
    await reveal(tester, key('nav_labels_toggle'));
    expect(tester.widget<Switch>(switchIn('nav_labels_toggle')).value, isTrue);
    await tester.tap(switchIn('nav_labels_toggle'));
    await tester.pump();
    expect(map[SettingsStore.showNavLabelsKey], 'false');
    expect(tester.widget<Switch>(switchIn('nav_labels_toggle')).value, isFalse);
    await drainRealWork(tester);
  });

  testWidgets('navigation style labels center within their pills', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await openCustomize(tester, <String, String>{});
    for (final (buttonKey, label) in const [
      ('nav_style_solid', 'Solid'),
      ('nav_style_liquid_glass', 'Dark Glass'),
      ('nav_style_liquid_glass_light', 'Light Glass'),
    ]) {
      final pill = key(buttonKey);
      final text = find.descendant(of: pill, matching: find.text(label));
      expect(tester.widget<Text>(text).textAlign, TextAlign.center);
      expect(
        tester.getCenter(text).dx,
        closeTo(tester.getCenter(pill).dx, 0.5),
      );
    }
    await drainRealWork(tester);
  });

  testWidgets('nav style segment tap still writes the store', (tester) async {
    final map = <String, String>{};
    await openCustomize(tester, map);
    await reveal(tester, key('nav_style_liquid_glass'));
    await tester.tap(key('nav_style_liquid_glass'));
    await tester.pump();
    expect(map[SettingsStore.navBarStyleKey], 'liquid_glass');
    await drainRealWork(tester);
  });

  testWidgets('theme segment tap still writes the store', (tester) async {
    final map = <String, String>{};
    await openCustomize(tester, map);
    await reveal(tester, key('theme_LIGHT'));
    await tester.tap(key('theme_LIGHT'));
    await tester.pump();
    expect(map[SettingsStore.themeModeKey], 'LIGHT');
    await drainRealWork(tester);
  });

  testWidgets('opening sound toggle still writes the store', (tester) async {
    final map = <String, String>{};
    await openCustomize(tester, map);
    await reveal(tester, key('opening_sound_toggle'));
    await tester.tap(switchIn('opening_sound_toggle'));
    await tester.pump();
    expect(map[SettingsStore.openingSoundKey], 'false');
    await drainRealWork(tester);
  });
}
