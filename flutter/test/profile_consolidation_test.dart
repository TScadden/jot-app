import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/tools/research_screen.dart';
import 'package:tabs_lab/src/widgets/user_avatar.dart';

import 'settings_r29_test.dart' as r29;
import 'test_helpers.dart';

/// PROFILE CONSOLIDATION (Dec 27, 2026): the Settings User Profile
/// moved into the Home drawer's Profile screen as ONE scrollable
/// destination (see user_profile_panel.dart). These tests pin the
/// consolidation-specific behavior that the retargeted suites do
/// not: the single-destination shape, immediate hero reflection of
/// nickname/avatar edits (one shared data report), the delete
/// cancel/success paths, the analytics toggle, the actual drawer
/// entry and back behavior, the Research deep link, and
/// large-text/narrow rendering.
void main() {
  // The sync-pull cache is static and session-keyed (see
  // tools_r48c_test.dart): reset between cases so one case's
  // cached pull cannot be served to the next.
  setUp(TabsBackend.debugResetSharedCaches);

  group('Profile consolidation', () {
    CountingBackend backend() => CountingBackend()
      ..pullBody = r29.pull(
        profile: {
          'avatarId': 'avatar_03',
          'medications': jsonEncode([
            {'name': 'Ivabradine', 'dose': '5 mg', 'archived': false},
          ]),
          'conditions': jsonEncode(['POTS']),
          'userContext': '',
        },
      );

    Future<void> pumpProfile(
      WidgetTester tester,
      CountingBackend b, {
      Map<String, String>? storeMap,
      AccountActions? actions,
      VoidCallback? onLogout,
    }) async {
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            backend: b,
            settingsStore: r29.fakeStore(storeMap ?? const {}),
            accountActions: actions,
            onLogout: onLogout,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
        'one scrollable destination: hero, context, and every moved '
        'editor render together; the old deep-link row is gone',
        (tester) async {
      await pumpProfile(tester, backend(), storeMap: const {
        SettingsStore.userContextHiddenKey: 'false',
      });
      expect(find.byType(ProfileScreen), findsOneWidget);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byKey(const ValueKey('profile_hero')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('personal_context_field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('profile_user_profile_panel')),
        findsOneWidget,
      );
      // The moved editors, all present in the same scroll view.
      for (final key in const [
        'edit_profile_picture_button',
        'nickname_edit',
        'edit_profile_button',
        'auto_fill_button',
        'add_medication_button',
        'add_condition_button',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }
      // The pre-consolidation "Health profile" row that opened
      // Settings → User Profile no longer exists anywhere.
      expect(
        find.byKey(const ValueKey('profile_open_user_profile')),
        findsNothing,
      );
    });

    testWidgets('nickname save reflects in the hero immediately',
        (tester) async {
      final b = backend();
      await pumpProfile(tester, b);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('profile_hero')),
          matching: find.text('Tyson'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('nickname_edit')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('nickname_field')),
        'Alex',
      );
      await tester.tap(find.byKey(const ValueKey('nickname_save')));
      await tester.pumpAndSettle();
      // Hero and panel read the same reported data: both show the
      // new nickname without any second pull.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('profile_hero')),
          matching: find.text('Alex'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('nickname_value')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('nickname_value')))
            .data,
        'Alex',
      );
      expect(b.pullCount, 1);
    });

    testWidgets('avatar pick reflects in the hero immediately',
        (tester) async {
      final b = backend();
      await pumpProfile(tester, b);
      await tester.tap(
        find.byKey(const ValueKey('edit_profile_picture_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('avatar_option_avatar_04')),
      );
      await tester.pumpAndSettle();
      final heroAvatar = tester.widget<UserAvatar>(
        find.descendant(
          of: find.byKey(const ValueKey('profile_hero')),
          matching: find.byType(UserAvatar),
        ),
      );
      expect(heroAvatar.avatarId, 'avatar_04');
      expect(
        b.profilePushes,
        contains(
          predicate<Map<String, dynamic>>(
            (m) => m['avatarId'] == 'avatar_04',
          ),
        ),
      );
      expect(b.pullCount, 1);
    });

    Future<void> openDeleteDialog(
      WidgetTester tester,
      CountingBackend b, {
      AccountActions? actions,
      VoidCallback? onLogout,
    }) async {
      await pumpProfile(tester, b, actions: actions, onLogout: onLogout);
      await tester.tap(find.text('Privacy & Deletion'));
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('delete_account_button'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Delete Account and Data?'), findsOneWidget);
    }

    testWidgets('account delete: cancel keeps the session and profile',
        (tester) async {
      final b = backend();
      await openDeleteDialog(tester, b);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Delete Account and Data?'), findsNothing);
      expect(b.deleteCalls, 0);
      expect(find.byType(ProfileScreen), findsOneWidget);
    });

    testWidgets('account delete: success runs actions and logs out',
        (tester) async {
      final b = backend()..deleteResult = true;
      final session = FakeSessionStore()..token = 'tok';
      var loggedOut = false;
      final actions = AccountActions(
        backend: b,
        sessionStore: session,
        settingsStore: r29.fakeStore({}),
        clearCaches: () async {},
      );
      await openDeleteDialog(
        tester,
        b,
        actions: actions,
        onLogout: () => loggedOut = true,
      );
      await tester.tap(find.byKey(const ValueKey('confirm_delete_account')));
      await tester.pumpAndSettle();
      expect(b.deleteCalls, 1);
      expect(session.token, isNull);
      expect(loggedOut, isTrue);
    });

    testWidgets('usage analytics toggle persists to the store',
        (tester) async {
      final map = <String, String>{};
      final b = backend();
      await pumpProfile(tester, b, storeMap: map);
      await tester.tap(find.text('Privacy & Deletion'));
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('usage_analytics_toggle'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: row, matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(map[SettingsStore.usageAnalyticsKey], 'false');
    });

    testWidgets(
        'large text on a narrow screen renders the whole profile '
        'without overflow', (tester) async {
      tester.view.physicalSize = const Size(640, 1200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2.0),
            ),
            child: child!,
          ),
          home: ProfileScreen(
            backend: backend(),
            settingsStore: r29.fakeStore(const {
              SettingsStore.userContextHiddenKey: 'false',
            }),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Scroll the single list to the bottom: the last sections
      // must lay out at 2x text on a 320dp-wide screen too.
      await tester.drag(
        find.byType(ListView).first,
        const Offset(0, -4000),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Privacy & Deletion'), findsOneWidget);
    });

    testWidgets(
        'drawer entry opens the consolidated profile and the app-bar '
        'back returns straight to Home (no Settings behind it)',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(home: MainShell()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('home_drawer_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('home_drawer_profile')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(ProfileScreen), findsOneWidget);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(
        find.byKey(const ValueKey('profile_user_profile_panel')),
        findsOneWidget,
      );
      // App-bar back: straight back to Home, nothing in between.
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(ProfileScreen), findsNothing);
      expect(find.byType(SettingsScreen), findsNothing);
    });

    testWidgets(
        'Research no-conditions deep link opens the Profile screen '
        'directly and returns to Research', (tester) async {
      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final backend = TabsBackend(
        sessionStore: FakeSessionStore()
          ..token = 'tok'
          ..email = 'fixture@example.invalid',
        client: MockClient((request) async {
          if (request.url.path == '/api/sync/pull') {
            return http.Response(
              jsonEncode({
                'profile': {'conditions': '[]'},
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        }),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ResearchToolScreen(
            backend: backend,
            bundle: _FakeBundle(const {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No conditions saved yet'), findsOneWidget);
      await tester.tap(find.text('Go to Profile → Conditions'));
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen), findsOneWidget);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(
        find.byKey(const ValueKey('profile_user_profile_panel')),
        findsOneWidget,
      );
      // The conditions editor itself is right there on the
      // deep-linked destination.
      expect(
        find.byKey(const ValueKey('add_condition_button')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen), findsNothing);
      expect(find.text('No conditions saved yet'), findsOneWidget);
    });
  });
}

/// The r29 fake with a pull counter, so the consolidation tests
/// can prove the panel's single pull is the only one (no duplicate
/// pull from the host screen).
class CountingBackend extends r29.FakeSettingsBackend {
  int pullCount = 0;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async {
    pullCount++;
    return super.fetchSyncPull();
  }
}

/// In-memory AssetBundle for the Research deep-link test (same
/// pattern as tools_r48c_test.dart's fake).
class _FakeBundle extends AssetBundle {
  _FakeBundle(this.strings);

  final Map<String, String> strings;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      final manifest = <String, Object?>{
        for (final k in strings.keys)
          if (k.startsWith('assets/'))
            k: <Map<String, Object?>>[
              <String, Object?>{'asset': k},
            ],
      };
      return const StandardMessageCodec().encodeMessage(manifest)!;
    }
    throw UnsupportedError('not needed');
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final s = strings[key];
    if (s == null) throw FlutterError('asset not found: $key');
    return s;
  }
}
