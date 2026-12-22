import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'test_helpers.dart';

/// Opening sound setting (Dec 2, 2026): the SettingsStore side of
/// the Customize "Opening haptic" toggle. Default ON (the shipped
/// behavior); the splash reads the same key at the next cold
/// start. The splash-side gate is covered in
/// opening_splash_test.dart (group A5). The UI group below uses
/// the lab_settingsgear_test.dart shell harness: a real MainShell
/// over an in-memory SettingsStore, secure-storage channel mocked
/// to the signed-out answers.
void main() {
  // Intraday gate harness (Dec 4, 2026): fail the HC channel fast so
  // the background capture's sequential walk leaves no timers pending.
  setUp(mockHealthConnectUnavailable);
  SettingsStore storeOver(Map<String, String> map) =>
      SettingsStore.withStorage(
        read: (k) async => map[k],
        write: (k, v) async => map[k] = v,
        delete: (k) async => map.remove(k),
      );

  group('SettingsStore opening sound', () {
    test('unset reads as ON (default)', () async {
      final store = storeOver(<String, String>{});
      expect(await store.getOpeningSoundEnabled(), isTrue);
    });

    test('round-trip: OFF persists and a fresh store over the '
        'same storage reads it back', () async {
      final map = <String, String>{};
      final store = storeOver(map);
      await store.setOpeningSoundEnabled(false);
      expect(map[SettingsStore.openingSoundKey], 'false');
      expect(await store.getOpeningSoundEnabled(), isFalse);
      // A new store instance (the next cold start's read) sees
      // the persisted value, not the default.
      expect(await storeOver(map).getOpeningSoundEnabled(), isFalse);

      await store.setOpeningSoundEnabled(true);
      expect(map[SettingsStore.openingSoundKey], 'true');
      expect(await storeOver(map).getOpeningSoundEnabled(), isTrue);
    });

    test('a garbage stored value reads as ON', () async {
      final store = storeOver(
          <String, String>{SettingsStore.openingSoundKey: 'banana'});
      expect(await store.getOpeningSoundEnabled(), isTrue);
    });

    test('clear() wipes the key back to the ON default', () async {
      final map = <String, String>{};
      final store = storeOver(map);
      await store.setOpeningSoundEnabled(false);
      await store.clear();
      expect(map.containsKey(SettingsStore.openingSoundKey), isFalse);
      expect(await store.getOpeningSoundEnabled(), isTrue);
    });
  });

  group('Settings → Customize "Opening haptic" toggle', () {
    const secureStorageChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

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

    Future<void> drainRealWork(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> openCustomize(
        WidgetTester tester, Map<String, String> map) async {
      await tester.pumpWidget(
          MaterialApp(home: MainShell(settingsStore: storeOver(map))));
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
      await tester.ensureVisible(
          find.byKey(const ValueKey('opening_sound_toggle')));
      await tester.pump();
    }

    Finder toggleSwitch() => find.descendant(
        of: find.byKey(const ValueKey('opening_sound_toggle')),
        matching: find.byType(Switch));

    testWidgets('defaults ON; flipping it OFF writes the store',
        (tester) async {
      final map = <String, String>{};
      await openCustomize(tester, map);
      expect(find.text('Opening haptic'), findsOneWidget);
      expect(find.text('Opening sound'), findsNothing);
      expect(tester.widget<Switch>(toggleSwitch()).value, isTrue);
      await tester.tap(toggleSwitch());
      await tester.pump();
      expect(map[SettingsStore.openingSoundKey], 'false');
      expect(tester.widget<Switch>(toggleSwitch()).value, isFalse);
      await drainRealWork(tester);
    });

    testWidgets('preview requests the opening tap only while enabled',
        (tester) async {
      var taps = 0;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') taps++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await openCustomize(tester, <String, String>{});
      final preview = find.byKey(const ValueKey('opening_haptic_preview'));
      await tester.ensureVisible(preview);
      await tester.pump();
      expect(taps, 0);
      await tester.tap(preview);
      await tester.pump();
      expect(taps, 1);
      await tester.ensureVisible(toggleSwitch());
      await tester.tap(toggleSwitch());
      await tester.pump();
      expect(tester.widget<TextButton>(preview).onPressed, isNull);
      await drainRealWork(tester);
    });

    testWidgets('a stored OFF seeds the toggle OFF', (tester) async {
      final map = <String, String>{
        SettingsStore.openingSoundKey: 'false',
      };
      await openCustomize(tester, map);
      expect(tester.widget<Switch>(toggleSwitch()).value, isFalse);
      await drainRealWork(tester);
    });
  });
}
