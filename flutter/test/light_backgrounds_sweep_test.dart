import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/patterns_screen.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';
import 'package:tabs_lab/src/features/tools/medications_screen.dart';
import 'package:tabs_lab/src/features/tools/tool_placeholder_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'test_helpers.dart';

/// Regression guards for the Light-mode page-backgrounds sweep
/// + nav dock centering + drawer report gate package
/// (Nov 30, 2026).
///
/// Fix 1: every page background (Scaffold / AppBar) paints
/// `NotelColors.palette.background`, NOT `NotelColors.background`
/// — the latter resolves through the dev-only
/// AppBackgroundController override, whose presets are all dark,
/// so a persisted dark override kept every swept page black in
/// Light mode while its cards (palette surfaces) went light
/// (founder screenshots Nov 29, 2026: Settings + Customize).
/// Reverting any swept paint site to `NotelColors.background`
/// must fail the Light cases below.
///
/// Fix 2: in the labeled (Solid) dock, the icon+label group must
/// be vertically centered in its cell — level with the selection
/// capsule. Pre-fix the cells row shrink-wrapped and sat at the
/// top of the bar (measured group-center offset −10.25dp, the
/// Home icon poking 5dp above the capsule's top edge).
///
/// Fix 3: the Home drawer's "Generate Weekly Report" gate reads
/// the Membership screen's own entitlement —
/// `SettingsProfileData.fromPull(pull).isUnlimited`, where an
/// admin-only pull (`isAdmin` true, `isUnlimited` false) counts
/// as a member. Pre-fix the gate was a separate one-shot
/// `TabsBackend.fetchMembership()` check resolved at first
/// build; on the founder's Admin + Unlimited account the entry
/// rendered dimmed while his Membership screen showed Admin /
/// Unlimited (founder screenshots Nov 30, 2026).

const _lightBg = Color(0xFFF4F4F8);
const _darkBg = Color(0xFF0A0A0B);

class _PullBackend extends TabsBackend {
  _PullBackend({super.sessionStore, required this.pull, this.membership});
  final Map<String, dynamic> pull;

  /// When set, the parallel membership path returns this —
  /// modelling the production divergence the founder hit: the
  /// drawer's old gate (fetchMembership) disagreeing with the
  /// sync pull the Membership screen renders from.
  final ({bool isUnlimited, bool isAdmin})? membership;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pull;

  @override
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      membership ?? (isUnlimited: pull['isUnlimited'] == true, isAdmin: pull['isAdmin'] == true);
}

SettingsStore _fakeStore() => SettingsStore.withStorage(
      read: (k) async => null,
      write: (k, v) async {},
      delete: (k) async {},
    );

Map<String, dynamic> _pull({bool admin = false, bool unlimited = false}) => {
      'isUnlimited': unlimited,
      'isAdmin': admin,
      'nickname': 'Tyson',
      'tag': '1234',
      'profile': <String, dynamic>{},
      'insights': const [],
    };

Future<void> _loadRoboto(WidgetTester tester) async {
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await loader.load();
  });
}

void main() {
  tearDown(() {
    NotelColors.clearBackgroundOverride();
    NotelColors.setBrightness(Brightness.dark);
  });

  group('Fix 1 — swept page backgrounds follow the palette', () {
    Future<void> pumpScreen(
        WidgetTester tester, Widget screen, Brightness b) async {
      NotelColors.setBrightness(b);
      await tester.pumpWidget(MaterialApp(
        theme: b == Brightness.light ? notelLightTheme() : notelDarkTheme(),
        home: screen,
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    final cases = <String, Widget Function()>{
      'Tools': () => const ToolsScreen(),
      'ToolPlaceholder': () => const ToolPlaceholderScreen(
          tile: ToolTile('habits', 'Habits', Icons.check_circle, 'x')),
      'Welcome': () => WelcomeScreen(onRegister: () {}, onLogin: () {}),
      'Splash': () => const SplashScreen(),
      // Injected loaders: the defaults reach for the backend /
      // cache and leave a pending retry timer at teardown.
      'Patterns': () => PatternsScreen(
          records: const [], isUnlimited: true, recordsLoader: () async => const []),
      'Badges': () => const BadgesScreen(),
    };

    for (final entry in cases.entries) {
      testWidgets(
          '${entry.key}: Light + dark override paints the light palette '
          'background', (tester) async {
        NotelColors.backgroundOverride = NotelColors.defaultBackground;
        await pumpScreen(tester, entry.value(), Brightness.light);
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(scaffold.backgroundColor, _lightBg);
      });

      testWidgets('${entry.key}: Dark + no override unchanged',
          (tester) async {
        NotelColors.clearBackgroundOverride();
        await pumpScreen(tester, entry.value(), Brightness.dark);
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(scaffold.backgroundColor, _darkBg);
      });
    }

    testWidgets(
        'Settings (incl. the Customize page): Light + dark override '
        'paints the light palette background on Scaffold AND AppBar',
        (tester) async {
      await _loadRoboto(tester);
      NotelColors.backgroundOverride = NotelColors.defaultBackground;
      NotelColors.setBrightness(Brightness.light);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: SettingsScreen(
          backend: _PullBackend(
              sessionStore: FakeSessionStore(), pull: _pull(admin: true)),
          settingsStore: _fakeStore(),
          notificationService: FakeReminderNotificationService(),
          urlLauncher: (uri) async => true,
        ),
      ));
      await tester.pumpAndSettle();
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, _lightBg);
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor, _lightBg);
      // The Customize page lives in this same Scaffold.
      await tester.tap(find.text('Customize'));
      await tester.pumpAndSettle();
      final scaffold2 = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold2.backgroundColor, _lightBg);
    });

    testWidgets('Settings: Dark + no override unchanged', (tester) async {
      await _loadRoboto(tester);
      NotelColors.clearBackgroundOverride();
      NotelColors.setBrightness(Brightness.dark);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: SettingsScreen(
          backend: _PullBackend(
              sessionStore: FakeSessionStore(), pull: _pull()),
          settingsStore: _fakeStore(),
          notificationService: FakeReminderNotificationService(),
          urlLauncher: (uri) async => true,
        ),
      ));
      await tester.pumpAndSettle();
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, _darkBg);
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor, _darkBg);
    });
  });

  group('Fix 2 — labeled dock content is vertically centered', () {
    Future<void> pumpDock(WidgetTester tester, DockTab selected) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: NavDockSolid(selected: selected, onSelect: (_) {}),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    void expectCentered(WidgetTester tester, IconData icon, String label) {
      final pillRect =
          tester.getRect(find.byKey(const ValueKey('solid_dock_selection_pill')));
      final iconRect = tester.getRect(find.byIcon(icon));
      final labelRect = tester.getRect(find.text(label));
      final groupCenter = (iconRect.top + labelRect.bottom) / 2;
      // Centered: group center level with the capsule center.
      expect((groupCenter - pillRect.center.dy).abs(), lessThanOrEqualTo(1.0),
          reason: 'icon+label group must center in its cell');
      // And the icon must not poke above the capsule's top edge.
      expect(iconRect.top, greaterThanOrEqualTo(pillRect.top));
      expect(labelRect.bottom, lessThanOrEqualTo(pillRect.bottom));
    }

    testWidgets('Home selected: group centered in the capsule',
        (tester) async {
      await pumpDock(tester, DockTab.home);
      expectCentered(tester, Icons.home, 'Home');
    });

    testWidgets('Heart selected: group centered in the capsule',
        (tester) async {
      await pumpDock(tester, DockTab.heart);
      expectCentered(tester, Icons.favorite, 'Heart');
    });
  });

  group('Fix 3 — drawer Generate Weekly Report gate', () {
    WeatherApiClient testWeather() => WeatherApiClient(
          client: MockClient((request) async {
            if (request.url.host == 'ipinfo.io') {
              return http.Response(
                  '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
                  200);
            }
            return http.Response('not found', 404);
          }),
        );

    Future<void> pumpHome(WidgetTester tester, TabsBackend backend) async {
      tester.view.physicalSize = const Size(360 * 3, 800 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await _loadRoboto(tester);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: HomeScreen(
          weatherApi: testWeather(),
          tabsBackend: backend,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    Future<void> openDrawer(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('home_drawer_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.byType(Drawer), findsOneWidget);
    }

    double entryOpacity(WidgetTester tester) {
      final entry =
          find.byKey(const ValueKey('home_drawer_generate_weekly_report'));
      final opacity = tester.widget<Opacity>(
          find.ancestor(of: entry, matching: find.byType(Opacity)).first);
      return opacity.opacity;
    }

    testWidgets(
        'admin-only entitlement (isAdmin, no subscription): entry is '
        'full-strength even when the parallel membership path disagrees, '
        'and tapping opens the generation flow', (tester) async {
      final backend = _PullBackend(
        sessionStore: FakeSessionStore(),
        pull: _pull(admin: true, unlimited: false),
        // The old gate's source, disagreeing with the pull —
        // the founder's on-device state (Membership: Admin /
        // Unlimited; drawer: dimmed).
        membership: (isUnlimited: false, isAdmin: false),
      );
      await pumpHome(tester, backend);
      await openDrawer(tester);
      expect(entryOpacity(tester), 1.0);
      await tester.tap(
          find.byKey(const ValueKey('home_drawer_generate_weekly_report')));
      await tester.pumpAndSettle();
      expect(find.byType(ProgressReportsPage), findsOneWidget);
    });

    testWidgets('genuinely free account: entry stays dimmed-but-tappable '
        'and routes to Membership', (tester) async {
      final backend = _PullBackend(
        sessionStore: FakeSessionStore(),
        pull: _pull(admin: false, unlimited: false),
      );
      await pumpHome(tester, backend);
      await openDrawer(tester);
      expect(entryOpacity(tester), lessThan(1.0));
      await tester.tap(
          find.byKey(const ValueKey('home_drawer_generate_weekly_report')));
      await tester.pumpAndSettle();
      expect(find.byType(ProgressReportsPage), findsNothing);
      expect(find.text('Membership'), findsWidgets);
    });

    testWidgets('unlimited member: entry is full-strength', (tester) async {
      final backend = _PullBackend(
        sessionStore: FakeSessionStore(),
        pull: _pull(admin: false, unlimited: true),
      );
      await pumpHome(tester, backend);
      await openDrawer(tester);
      expect(entryOpacity(tester), 1.0);
    });
  });

  group('Fix 4 — medication frequency render-truth', () {
    Map<String, dynamic> medRow({
      required String id,
      required String name,
      required String dose,
      required String frequency,
    }) =>
        {
          'id': id,
          'name': name,
          'startDate': 'Sep 1, 2026',
          'endDate': 'Present',
          'isPresent': true,
          'dose': dose,
          'frequency': frequency,
          'updatedAt': 1000,
          'isDeleted': false,
        };

    Future<void> pumpMeds(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final rows = [
        // The founder's ivabradine shape: frequency stored EMPTY.
        medRow(id: 'a', name: 'Ivabradine', dose: '7.5mg', frequency: ''),
        medRow(
            id: 'b',
            name: 'Carvedilol',
            dose: '25mg',
            frequency: 'Twice daily'),
      ];
      final pull = <String, dynamic>{
        'isUnlimited': true,
        'isAdmin': false,
        'nickname': 'Tyson',
        'tag': '1234',
        'profile': <String, dynamic>{'medications': jsonEncode(rows)},
        'insights': const [],
      };
      await tester.pumpWidget(MaterialApp(
        home: MedicationsScreen(
          backend:
              _PullBackend(sessionStore: FakeSessionStore(), pull: pull),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Ivabradine'), findsOneWidget);
      expect(find.text('Carvedilol'), findsOneWidget);
    }

    testWidgets(
        'empty stored frequency: subtitle shows dose only, no invented '
        'frequency anywhere; stored frequency renders verbatim',
        (tester) async {
      await pumpMeds(tester);
      // Dose only — no bullet, no frequency segment.
      expect(find.text('7.5mg'), findsOneWidget);
      // The invented default appears nowhere on the screen.
      expect(find.textContaining('Once daily'), findsNothing);
      // A stored frequency survives verbatim.
      expect(find.text('25mg  •  Twice daily'), findsOneWidget);
    });

    testWidgets(
        'empty stored frequency: the edit dialog opens with an empty '
        'frequency field, not the synthesized default', (tester) async {
      await pumpMeds(tester);
      await tester.tap(find.text('Ivabradine'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
          find.byKey(const ValueKey('med_edit_frequency')));
      expect(field.controller!.text, '');
    });

    testWidgets(
        'stored frequency: the edit dialog prefills it verbatim',
        (tester) async {
      await pumpMeds(tester);
      await tester.tap(find.text('Carvedilol'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
          find.byKey(const ValueKey('med_edit_frequency')));
      expect(field.controller!.text, 'Twice daily');
    });
  });
}
