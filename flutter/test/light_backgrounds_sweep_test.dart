import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/weekly_notification.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/patterns_screen.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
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
///
/// Fix F-A (Vera ruling on Fix 3): the Progress Reports page's
/// OWN weekly entitlement resolver must read that same pull
/// parse — pre-fix it still used `fetchMembership().isUnlimited`,
/// so an admin-only account tapped through the fixed drawer
/// into a page whose generation flow stayed gated.
///
/// Fix F-B (Vera ruling on Fix 4): the medication edit dialog's
/// save must store the frequency field exactly as entered on
/// the EDIT flow (blank ⇒ "") — pre-fix a blank edit-save stored
/// "Once daily", converting the render-truth fix into stored
/// invented data. The ADD flow keeps its visible creation
/// default (blank ⇒ "Once daily"; no stored record exists yet).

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

/// F-A: a pull backend whose page-level loads resolve empty, so
/// the Progress Reports page can pump standalone with ONLY its
/// production weekly-entitlement path exercised.
class _ReportsBackend extends _PullBackend {
  _ReportsBackend({required super.pull, super.membership})
      : super(sessionStore: FakeSessionStore());

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => const [];

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => const [];

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => const [];
}

/// F-B: a pull backend that captures the `POST /api/sync/profile`
/// payloads the medication save path pushes.
class _MedSaveBackend extends _PullBackend {
  _MedSaveBackend({required super.pull})
      : super(sessionStore: FakeSessionStore());

  final List<Map<String, dynamic>> profilePosts = [];

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    profilePosts.add(fields);
    return true;
  }
}

class _NoopWeeklyNotifier implements WeeklyNotifier {
  @override
  Future<void> initialize() async {}

  @override
  Future<bool> showWeeklyReady() async => true;
}

class _NoopReportReadyNotifier implements ReportReadyNotifier {
  @override
  Future<void> initialize() async {}

  @override
  Future<bool> showReportReady() async => true;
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
      // 'Splash' is NOT a palette case: the opening splash
      // replacement (Dec 1, 2026) fixes its background at the
      // branded #080E1A in BOTH themes (founder render). It is
      // pinned by the dedicated Splash tests below instead.
      // Injected loaders: the defaults reach for the backend /
      // cache and leave a pending retry timer at teardown.
      'Patterns': () => PatternsScreen(
          records: const [], isUnlimited: true, recordsLoader: () async => const [], initialTab: PatternsScreenTab.dailyScore),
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

    // Opening splash replacement (Dec 1, 2026): fixed branded
    // background #080E1A regardless of palette / override.
    testWidgets('Splash: Light + dark override still paints the '
        'fixed branded #080E1A', (tester) async {
      NotelColors.backgroundOverride = NotelColors.defaultBackground;
      await pumpScreen(tester, const SplashScreen(), Brightness.light);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, const Color(0xFF080E1A));
    });

    testWidgets('Splash: Dark + no override still paints the fixed '
        'branded #080E1A', (tester) async {
      NotelColors.clearBackgroundOverride();
      await pumpScreen(tester, const SplashScreen(), Brightness.dark);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, const Color(0xFF080E1A));
    });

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

  group('Fix F-A — Progress Reports page weekly entitlement', () {
    // Fixture week Mon Nov 9 – Sun Nov 15, 2026; the page clock
    // is Sunday night (the due week's trigger), exactly the
    // weekly_bg_ask_page_test harness shape: the due week is
    // seeded into the archive so the first-open automation
    // check is a pure no-op. The entitlement probe is the Juno
    // background-access ask — it renders ONLY when the page's
    // resolved weekly entitlement is Premium (and the grant is
    // verified absent, via the seam below). NO
    // weeklyEntitlementCheck override is passed: the page's
    // PRODUCTION resolver runs.
    final week =
        WeeklyWeekWindow(DateTime(2026, 11, 9), DateTime(2026, 11, 15));
    final clock = DateTime(2026, 11, 15, 21, 30);

    Future<void> pumpReportsPage(
        WidgetTester tester, TabsBackend backend) async {
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final weeklyStore = WeeklyReportStore.inMemory(<String, String>{});
      await weeklyStore.upsert(WeeklyArchiveRecord(
        weekStartKey: week.startKey,
        weekEndKey: week.endKey,
        generatedAtMs: clock.millisecondsSinceEpoch,
        fileName: 'weekly.pdf',
        savedPath: '/tmp/weekly.pdf',
        label: WeeklyCompleteness.complete,
        blockedSections: const [],
        dailyScoreDays: 7,
        sleepNights: 7,
        loggedDays: 5,
        completeDays: 6,
        avgScoreCompleteDays: 60.0,
      ));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProgressReportsPage(
            profileData: const SettingsProfileData(),
            backend: backend,
            store: _fakeStore(),
            healthConnectService: HealthConnectService(),
            reportReadyNotifier: _NoopReportReadyNotifier(),
            savePdf: (bytes, name) async => '/tmp/$name',
            saveToDownloads: (bytes, name) async => true,
            sharePdf: (bytes, name) async {},
            weeklyStore: weeklyStore,
            weeklyNotifier: WeeklySilentNotifier(),
            weeklyAutoNotifier: _NoopWeeklyNotifier(),
            weeklyBackgroundAccessCheck: () async => false,
            weeklyClock: () => clock,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'admin-only pull (isAdmin true, membership endpoint '
        'disagreeing false/false): the page resolves Premium — '
        'the generation flow is NOT gated', (tester) async {
      final backend = _ReportsBackend(
        pull: _pull(admin: true, unlimited: false),
        // The old page gate's source, disagreeing with the pull
        // — the founder's on-device state.
        membership: (isUnlimited: false, isAdmin: false),
      );
      await pumpReportsPage(tester, backend);
      // The Premium-only background-access ask renders ⇒ the
      // page's own entitlement resolution landed Premium.
      expect(find.text(weeklyBgTitle), findsOneWidget);
    });

    testWidgets(
        'unlimited pull: the page resolves Premium', (tester) async {
      final backend = _ReportsBackend(
        pull: _pull(admin: false, unlimited: true),
      );
      await pumpReportsPage(tester, backend);
      expect(find.text(weeklyBgTitle), findsOneWidget);
    });

    testWidgets(
        'genuinely free pull: the page stays gated (no Premium '
        'surface renders)', (tester) async {
      final backend = _ReportsBackend(
        pull: _pull(admin: false, unlimited: false),
      );
      await pumpReportsPage(tester, backend);
      expect(find.text(weeklyBgTitle), findsNothing);
    });
  });

  group('Fix F-B — medication save stores frequency as entered (Edit)',
      () {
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

    Future<_MedSaveBackend> pumpMedsSaving(WidgetTester tester) async {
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
      final backend = _MedSaveBackend(pull: pull);
      await tester.pumpWidget(MaterialApp(
        home: MedicationsScreen(backend: backend),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Ivabradine'), findsOneWidget);
      return backend;
    }

    List<Map<String, dynamic>> pushedRows(_MedSaveBackend backend) {
      final posts = backend.profilePosts
          .where((p) => p.containsKey('medications'))
          .toList();
      expect(posts, hasLength(1));
      return (jsonDecode(posts.single['medications'] as String) as List)
          .cast<Map<String, dynamic>>();
    }

    Future<void> saveDialog(WidgetTester tester) async {
      await tester.tap(find.text('Save Medication'));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'edit-save with the frequency field left blank on an '
        'existing med stores "" — and the card renders dose only',
        (tester) async {
      final backend = await pumpMedsSaving(tester);
      await tester.tap(find.byKey(const ValueKey('edit_med_at_0')));
      await tester.pumpAndSettle();
      expect(find.text('Edit Medication'), findsOneWidget);
      // The field opens empty (stored ""); save WITHOUT touching
      // it — the pre-fix save stored 'Once daily' here.
      final field = tester.widget<TextField>(
          find.byKey(const ValueKey('med_edit_frequency')));
      expect(field.controller!.text, '');
      await saveDialog(tester);

      final row = pushedRows(backend)
          .singleWhere((r) => r['name'] == 'Ivabradine');
      expect(row['frequency'], '');
      // The card renders dose only — no invented frequency.
      expect(find.text('7.5mg'), findsOneWidget);
      expect(find.textContaining('Once daily'), findsNothing);
    });

    testWidgets(
        'edit-save CLEARING a stored frequency stores ""',
        (tester) async {
      final backend = await pumpMedsSaving(tester);
      await tester.tap(find.byKey(const ValueKey('edit_med_at_1')));
      await tester.pumpAndSettle();
      expect(find.text('Edit Medication'), findsOneWidget);
      await tester.enterText(
          find.byKey(const ValueKey('med_edit_frequency')), '');
      await tester.pumpAndSettle();
      await saveDialog(tester);

      final row = pushedRows(backend)
          .singleWhere((r) => r['name'] == 'Carvedilol');
      expect(row['frequency'], '');
      expect(find.text('25mg'), findsOneWidget);
      expect(find.textContaining('Twice daily'), findsNothing);
    });

    testWidgets(
        'add-save with a blank frequency field still lands the '
        'Add creation default', (tester) async {
      final backend = await pumpMedsSaving(tester);
      await tester.tap(find.byKey(const ValueKey('add_medication')));
      await tester.pumpAndSettle();
      expect(find.text('Add New Medication'), findsOneWidget);
      // The Add flow's visible prefill is the creation default.
      final field = tester.widget<TextField>(
          find.byKey(const ValueKey('med_edit_frequency')));
      expect(field.controller!.text, 'Once daily');
      await tester.enterText(
          find.byKey(const ValueKey('med_edit_name')), 'NewMed');
      await tester.enterText(
          find.byKey(const ValueKey('med_edit_dose')), '10mg');
      // Blank the field: the Add fallback still applies (no
      // stored record exists to falsify).
      await tester.enterText(
          find.byKey(const ValueKey('med_edit_frequency')), '');
      await tester.pumpAndSettle();
      await saveDialog(tester);

      final row =
          pushedRows(backend).singleWhere((r) => r['name'] == 'NewMed');
      expect(row['frequency'], 'Once daily');
    });
  });
}
