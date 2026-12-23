import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/migraine_notification.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/streak_screen.dart';
import 'package:tabs_lab/src/features/onboarding/welcome_screen.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/heart_sleep_mode.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/shell/tablet_content_shell.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_screen.dart';
import 'package:tabs_lab/src/features/tools/medications_screen.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'onboarding_r32_test.dart' as r32;
import 'test_helpers.dart';

/// iPad layout pass (Apple readiness Item 8) — every main surface
/// pumped at the two iPad logical sizes Apple reviews:
/// portrait 820x1180 and landscape 1180x820 (DPR 1.0).
///
/// A surface PASSES when it pumps with no RenderFlex overflow /
/// render exception (the framework reports overflows as test
/// exceptions; [expectNoException] pins that explicitly) and its
/// primary content is present and reachable (scrollable surfaces
/// are dragged and must not throw).
///
/// Rigs/fakes are the existing per-surface test rigs, replicated
/// minimally: Home's mock weather client (home_screen_test),
/// Heart's FakeHeartHc (heart_r25_test), Sleep's fake HC +
/// profile backend (tools_r18b_test), Body's pull backend
/// (body_workout_test), Streak's seeded state (streak_screen_test),
/// Settings' fake backend + in-memory store (settings_r29_test),
/// and the welcome/AppFlow onboarding rig (welcome_screen_test).

const Size ipadPortrait = Size(820, 1180);
const Size ipadLandscape = Size(1180, 820);

void setIpadSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

void expectNoException(WidgetTester tester) {
  expect(tester.takeException(), isNull);
}

/// Scrolls the surface's primary vertical scrollable all the way
/// to its end in steps (building every sliver along the way, so
/// below-the-fold content is laid out at this size too) and
/// asserts no step threw — primary content stays reachable.
Future<void> expectScrollable(WidgetTester tester) async {
  for (final w in tester.widgetList<Scrollable>(find.byType(Scrollable))) {
    if (w.axisDirection != AxisDirection.down &&
        w.axisDirection != AxisDirection.up) {
      continue;
    }
    final finder = find.byWidget(w);
    var lastPixels = -1.0;
    for (var i = 0; i < 40; i++) {
      final state = tester.state<ScrollableState>(finder);
      final pixels = state.position.pixels;
      if (pixels == lastPixels) break;
      lastPixels = pixels;
      await tester.drag(finder, const Offset(0, -400));
      await tester.pump();
      expectNoException(tester);
    }
    return;
  }
}

// ── Home rig (home_screen_test) ─────────────────────────────────

MockClient _mockWeatherClient() {
  return MockClient((request) async {
    final host = request.url.host;
    if (host == 'ipinfo.io') {
      return http.Response(
          '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}', 200);
    }
    if (host == 'api.open-meteo.com') {
      return http.Response(
          '{"current":{"temperature_2m":72.0,"weather_code":2,"is_day":1}}',
          200);
    }
    return http.Response('not found', 404);
  });
}

// ── Heart rig (heart_r25_test) ──────────────────────────────────

class _FakeHeartHc extends HealthConnectService {
  _FakeHeartHc({this.byDate = const {}});

  final Map<String, List<HrSample>> byDate;

  @override
  Future<bool> isConnected() async => true;

  @override
  Future<HcAvailability> probeAvailability() async => HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async =>
      byDate[dateStr] ?? const [];

  /// Intraday heart-read fix (Dec 4, 2026): the Heart screen
  /// reads through the chunked day-reader over the RANGE path —
  /// the same byDate world, filtered to each window.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    final d = DateTime.fromMillisecondsSinceEpoch(startMs);
    final dateStr = '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    return HcReadOutcome(
      value: (byDate[dateStr] ?? const [])
          .where((x) => x.timeMs >= startMs && x.timeMs < endMs)
          .toList(),
    );
  }
}

String _todayStr() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

int _todayMs(int hour, [int minute = 0]) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, hour, minute)
      .millisecondsSinceEpoch;
}

// ── Sleep rig (tools_r18b_test) ─────────────────────────────────

class _FakeSleepHc extends HealthConnectService {
  _FakeSleepHc({this.minutes = const {}});

  final Map<String, int?> minutes;

  @override
  Future<bool> isConnected() async => true;

  @override
  Future<int?> readSleepMinutes(String dateStr) async => minutes[dateStr];

  @override
  Future<SleepStages?> readSleepStages(String dateStr) async => null;
}

TabsBackend _backendWithProfile(Map<String, dynamic> profile) {
  final store = FakeSessionStore()..token = 'tok';
  return TabsBackend(
    client: MockClient(
      (_) async => http.Response(jsonEncode({'profile': profile}), 200),
    ),
    sessionStore: store,
  );
}

// ── Body rig (body_workout_test) ────────────────────────────────

TabsBackend _bodyBackend() {
  final now = DateTime.now().millisecondsSinceEpoch;
  final pull = <String, dynamic>{
    'profile': {'conditions': '[]', 'gender': 'female'},
    'entries': [
      {
        'id': 5,
        'categoryId': 1,
        'body': 'leg workout 3 sets',
        'chips': 'Workout',
        'manualText': '',
        'timestamp': now - 60 * 60 * 1000,
      },
    ],
    'categories': [
      {'id': 3, 'name': 'Exercise', 'isDefault': false},
      {'id': 1, 'name': 'Notes', 'isDefault': true},
    ],
  };
  final store = FakeSessionStore()..token = 'tok';
  return TabsBackend(
    client: MockClient((request) async {
      if (request.url.path == '/api/ai/body-impacts') {
        return http.Response('{"result":{"impacts":[]}}', 200);
      }
      return http.Response(jsonEncode(pull), 200);
    }),
    sessionStore: store,
  );
}

// ── Settings rig (settings_r29_test) ────────────────────────────

class _FakeSettingsBackend extends TabsBackend {
  _FakeSettingsBackend() : super(sessionStore: FakeSessionStore());

  Map<String, dynamic>? pullBody;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pullBody;
}

SettingsStore _fakeSettingsStore(Map<String, String> map) =>
    SettingsStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

// ── Tablet-shell pass (iOS Phase 1) ─────────────────────────────

/// iOS Phase 1 — iPad layout pass. The app's top-level surfaces are
/// pumped at iPad logical sizes (iPad Air 820x1180, iPad Pro 12.9"
/// 1024x1366, both @2x) inside the same [TabletContentShell] the app
/// wraps every route in (main.dart's MaterialApp builder), so the
/// layouts under test are the ones an iPad user actually gets.
///
/// Fails on ANY framework exception (RenderFlex overflow included):
/// exceptions are drained per surface so one bad surface cannot mask
/// the rest, and the drained list is asserted empty. Also asserts
/// the nav dock lies fully on-screen.
///
/// Coverage:
/// - MainShell tabs: Home (+ scrolled), Tools, Quick Log, Heart,
///   and Sleep (the heart slot's Sleep mode, pre-seeded in the mode
///   store) — the real shell with the Health Connect / HealthKit
///   bridge unavailable (the same harness text_scale_survival_test
///   uses).
/// - Medications, Labs and Settings are pushed routes (drawer /
///   Tools tile / gear), not dock tabs; they are pumped standalone
///   inside the tablet shell with the fakes their own suites use
///   (light_backgrounds_sweep_test, labs_total_count_test).
class _UnavailableHc extends HealthConnectService {
  static const _snapshot = HcAvailability(
    serviceAvailable: false,
    grantedPermissions: {},
    bridgeErrorCode: null,
    stepsProbe: HcReadProbeOutcome.securityFailure,
    persistedConnected: false,
  );

  @override
  Future<HcAvailability> probeAvailability() async => _snapshot;

  @override
  Future<HcAvailability> probeGrantState() async => _snapshot;
}

class _FakeNotifier implements MigraineNotifier {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showAttack(int elapsedMin) async => true;
  @override
  Future<void> cancel() async {}
  @override
  Future<bool> areNotificationsEnabled() async => true;
  @override
  Future<bool> launchMigrainePayload() async => false;
}

class _FakeGateway implements MigraineTrendsGateway {
  @override
  Future<bool> postEntry(QuickLogEntry entry) async => true;
  @override
  Future<String> resolveMigraineCategoryId() async => '7';
  @override
  Future<String> generateEntryId() async => '100';
  @override
  Future<bool?> entryExists(String entryId) async => true;
}

class _PullBackend extends TabsBackend {
  _PullBackend({required this.pull}) : super(sessionStore: FakeSessionStore());
  final Map<String, dynamic> pull;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => pull;

  @override
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      (isUnlimited: pull['isUnlimited'] == true, isAdmin: false);
}

class _FakeLabsApi extends LabsApi {
  // This fixture supplies live DTOs, not an authenticated device
  // storage session. Explicitly model a cache miss; the separate Labs
  // offline suite exercises the real owner-bound cache.
  @override
  Future<List<LabReportSummary>?> lastKnownReports() async => null;

  @override
  Future<LabReportDetail?> lastKnownReport(String id) async => null;

  @override
  Future<LabTrend?> lastKnownTrend(String id) async => null;

  @override
  Future<List<LabReportSummary>> listReports() async => [
        const LabReportSummary(
          id: 'r1',
          drawDate: '2026-11-19',
          reportedDate: null,
          orderingClinician: null,
          source: 'labcorp_pdf',
          panelCount: 2,
          resultCount: 23,
          flaggedCount: 1,
          panelNames: ['Comprehensive Metabolic Panel', 'Lipid Panel'],
          includeInReports: true,
          includeInFriendSharing: true,
        ),
      ];
}

MigraineController _testMigraineController() {
  final map = <String, String>{};
  return MigraineController(
    store: MigraineAttackStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    ),
    notifier: _FakeNotifier(),
    gateway: _FakeGateway(),
  );
}

WeatherApiClient _testWeather() => WeatherApiClient(
      client: MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
            200,
          );
        }
        return http.Response('not found', 404);
      }),
    );

SettingsStore _memSettingsStore() {
  final map = <String, String>{SettingsStore.navBarStyleKey: 'solid'};
  return SettingsStore.withStorage(
    read: (k) async => map[k],
    write: (k, v) async => map[k] = v,
    delete: (k) async => map.remove(k),
  );
}

HeartSleepModeStore _memModeStore() {
  final map = <String, String>{};
  return HeartSleepModeStore()
    ..debugSetIO(
      read: (key) async => map[key],
      write: (key, value) async => map[key] = value,
    );
}

const Map<String, Size> _ipadSizes = {
  'iPad 820x1180': Size(820, 1180),
  'iPad Pro 1024x1366': Size(1024, 1366),
};

// ── Tests ───────────────────────────────────────────────────────

void main() {
  group('iPad portrait 820x1180', () {
    testWidgets('Home pumps clean', (tester) async {
      setIpadSize(tester, ipadPortrait);
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
            weatherApi: WeatherApiClient(client: _mockWeatherClient())),
      ));
      await tester.pump();
      expectNoException(tester);
      expect(find.byKey(const ValueKey('home_header_center')), findsOneWidget);
      await expectScrollable(tester);
      // Let the staggered-entrance delay timers fire.
      await tester.pump(const Duration(milliseconds: 700));
      expectNoException(tester);
    });

    testWidgets('Heart pumps clean', (tester) async {
      setIpadSize(tester, ipadPortrait);
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: _FakeHeartHc(byDate: {
            _todayStr(): [
              HrSample(timeMs: _todayMs(8), bpm: 70),
              HrSample(timeMs: _todayMs(9), bpm: 80),
              HrSample(timeMs: _todayMs(11), bpm: 130),
            ],
          }),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pumpAndSettle();
      expectNoException(tester);
      expect(find.text('Heart'), findsOneWidget);
      await expectScrollable(tester);
    });

    testWidgets('Sleep pumps clean', (tester) async {
      setIpadSize(tester, ipadPortrait);
      await tester.pumpWidget(MaterialApp(
        home: SleepScreen(
          backend: _backendWithProfile({'todaySleepMins': 522}),
          healthConnect: _FakeSleepHc(minutes: const {}),
        ),
      ));
      await tester.pumpAndSettle();
      expectNoException(tester);
      await expectScrollable(tester);
    });

    testWidgets('Body pumps clean', (tester) async {
      setIpadSize(tester, ipadPortrait);
      TabsBackend.debugResetSharedCaches();
      await tester.pumpWidget(
        MaterialApp(home: BodyInfoScreen(backend: _bodyBackend())),
      );
      await tester.pumpAndSettle();
      expectNoException(tester);
      expect(find.textContaining('carrying load'), findsOneWidget);
      await expectScrollable(tester);
    });

    testWidgets('Streak pumps clean', (tester) async {
      setIpadSize(tester, ipadPortrait);
      final s = streakSeed(
          current: 5, best: 12, now: DateTime(2026, 11, 1, 12));
      await tester.pumpWidget(MaterialApp(
        home: StreakScreen(state: s, now: DateTime(2026, 11, 4, 12)),
      ));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('Streak'), findsOneWidget);
      await expectScrollable(tester);
    });

    testWidgets('Settings pumps clean', (tester) async {
      setIpadSize(tester, ipadPortrait);
      final backend = _FakeSettingsBackend()
        ..pullBody = {
          'isUnlimited': false,
          'isAdmin': false,
          'nickname': 'Tyson',
          'tag': '1234',
          'profile': <String, dynamic>{},
          'insights': const [],
        };
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            backend: backend,
            settingsStore: _fakeSettingsStore(<String, String>{}),
            notificationService: FakeReminderNotificationService(),
            urlLauncher: (uri) async => true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expectNoException(tester);
      expect(find.text('Settings'), findsWidgets);
      await expectScrollable(tester);
    });

    testWidgets('Onboarding welcome + register step pump clean',
        (tester) async {
      setIpadSize(tester, ipadPortrait);
      await tester.pumpWidget(MaterialApp(
        home: WelcomeScreen(onRegister: () {}, onLogin: () {}),
      ));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('For the days that'), findsOneWidget);
      expect(find.text('Get started'), findsOneWidget);
    });

    testWidgets('Onboarding flow: welcome -> create account pumps clean',
        (tester) async {
      setIpadSize(tester, ipadPortrait);
      await tester.pumpWidget(MaterialApp(
        home: AppFlow(
          authApi: AuthApiClient(
              client: MockClient((_) async => http.Response('{}', 200))),
          sessionStore: FakeSessionStore(),
          onboardingStore: r32.fakeOnboardingStore({}),
          weatherApi: WeatherApiClient(client: _mockWeatherClient()),
        ),
      ));
      // Fast-forward past the splash (3900ms opening + 550ms exit).
      await tester.pump(const Duration(milliseconds: 3900));
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('For the days that'), findsOneWidget);
      // Create-account is reached via Log In -> Sign Up toggle
      // (Welcome's entry now starts the pre-account value flow).
      await tester.tap(find.text('Log In'));
      await tester.pump();
      await tester.tap(find.text("Don't have an account? Sign Up"));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('Create Your Account'), findsOneWidget);
    });
  });

  group('iPad landscape 1180x820', () {
    testWidgets('Home pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
            weatherApi: WeatherApiClient(client: _mockWeatherClient())),
      ));
      await tester.pump();
      expectNoException(tester);
      expect(find.byKey(const ValueKey('home_header_center')), findsOneWidget);
      await expectScrollable(tester);
      await tester.pump(const Duration(milliseconds: 700));
      expectNoException(tester);
    });

    testWidgets('Heart pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      HeartDataCache.instance.debugReset();
      final store = <String, String>{};
      HeartDataCache.instance.debugSetStore(
        read: (k) async => store[k],
        write: (k, v) async => store[k] = v,
        delete: (k) async => store.remove(k),
      );
      await tester.pumpWidget(MaterialApp(
        home: HeartScreen(
          email: 'a@b.c',
          healthConnectService: _FakeHeartHc(byDate: {
            _todayStr(): [
              HrSample(timeMs: _todayMs(8), bpm: 70),
              HrSample(timeMs: _todayMs(9), bpm: 80),
              HrSample(timeMs: _todayMs(11), bpm: 130),
            ],
          }),
          cache: HeartDataCache.instance,
        ),
      ));
      await tester.pumpAndSettle();
      expectNoException(tester);
      expect(find.text('Heart'), findsOneWidget);
      await expectScrollable(tester);
    });

    testWidgets('Sleep pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      await tester.pumpWidget(MaterialApp(
        home: SleepScreen(
          backend: _backendWithProfile({'todaySleepMins': 522}),
          healthConnect: _FakeSleepHc(minutes: const {}),
        ),
      ));
      await tester.pumpAndSettle();
      expectNoException(tester);
      await expectScrollable(tester);
    });

    testWidgets('Body pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      TabsBackend.debugResetSharedCaches();
      await tester.pumpWidget(
        MaterialApp(home: BodyInfoScreen(backend: _bodyBackend())),
      );
      await tester.pumpAndSettle();
      expectNoException(tester);
      expect(find.textContaining('carrying load'), findsOneWidget);
      await expectScrollable(tester);
    });

    testWidgets('Streak pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      final s = streakSeed(
          current: 5, best: 12, now: DateTime(2026, 11, 1, 12));
      await tester.pumpWidget(MaterialApp(
        home: StreakScreen(state: s, now: DateTime(2026, 11, 4, 12)),
      ));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('Streak'), findsOneWidget);
      await expectScrollable(tester);
    });

    testWidgets('Settings pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      final backend = _FakeSettingsBackend()
        ..pullBody = {
          'isUnlimited': false,
          'isAdmin': false,
          'nickname': 'Tyson',
          'tag': '1234',
          'profile': <String, dynamic>{},
          'insights': const [],
        };
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            backend: backend,
            settingsStore: _fakeSettingsStore(<String, String>{}),
            notificationService: FakeReminderNotificationService(),
            urlLauncher: (uri) async => true,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expectNoException(tester);
      expect(find.text('Settings'), findsWidgets);
      await expectScrollable(tester);
    });

    testWidgets('Onboarding welcome pumps clean', (tester) async {
      setIpadSize(tester, ipadLandscape);
      await tester.pumpWidget(MaterialApp(
        home: WelcomeScreen(onRegister: () {}, onLogin: () {}),
      ));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('For the days that'), findsOneWidget);
      expect(find.text('Get started'), findsOneWidget);
    });

    testWidgets('Onboarding flow: welcome -> create account pumps clean',
        (tester) async {
      setIpadSize(tester, ipadLandscape);
      await tester.pumpWidget(MaterialApp(
        home: AppFlow(
          authApi: AuthApiClient(
              client: MockClient((_) async => http.Response('{}', 200))),
          sessionStore: FakeSessionStore(),
          onboardingStore: r32.fakeOnboardingStore({}),
          weatherApi: WeatherApiClient(client: _mockWeatherClient()),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 3900));
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('For the days that'), findsOneWidget);
      // Create-account is reached via Log In -> Sign Up toggle
      // (Welcome's entry now starts the pre-account value flow).
      await tester.tap(find.text('Log In'));
      await tester.pump();
      await tester.tap(find.text("Don't have an account? Sign Up"));
      await tester.pump();
      expectNoException(tester);
      expect(find.text('Create Your Account'), findsOneWidget);
    });
  });

  _tabletShellPass();
}

/// iOS Phase 1 tablet-shell group: real MainShell tabs plus the
/// pushed Medications / Labs / Settings routes, at 820x1180 and
/// 1024x1366 @2x inside [TabletContentShell].
void _tabletShellPass() {
  group('tablet shell @2x', () {
    setUp(mockHealthConnectUnavailable);
    setUp(() {
      final mem = <String, String>{};
      HealthHistoryStore.instance.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      HealthHistoryStore.instance.debugReset();
    });

    Future<void> loadFonts(WidgetTester tester) async {
      await tester.runAsync(() async {
        final loader = FontLoader('Roboto');
        loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await loader.load();
      });
    }

    void setIpad(WidgetTester tester, Size logical) {
      TestWidgetsFlutterBinding.ensureInitialized();
      tester.view.devicePixelRatio = 2.0;
      tester.view.physicalSize = logical * 2.0;
      // iPad status bar + home indicator insets (logical 24 / 20 @2x).
      tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 40);
      tester.view.padding = const FakeViewPadding(top: 48, bottom: 40);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
    }

    /// The app's own wrapping (main.dart): every route lays out inside
    /// the capped, centered tablet column.
    Widget app(Widget home) => MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: notelDarkTheme(),
          builder: (context, child) =>
              TabletContentShell(child: child ?? const SizedBox.shrink()),
          home: home,
        );

    void drain(WidgetTester tester, String where, List<String> sink) {
      var e = tester.takeException();
      while (e != null) {
        final s = e.toString().replaceAll('\n', ' ');
        sink.add('[$where] ${s.length > 600 ? s.substring(0, 600) : s}');
        e = tester.takeException();
      }
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
    }

    Future<void> scrollLast(
        WidgetTester tester, String where, List<String> sink) async {
      final scrollables = find.byType(Scrollable);
      if (scrollables.evaluate().isEmpty) return;
      await tester.fling(scrollables.last, const Offset(0, -900), 1000);
      await settle(tester);
      drain(tester, '$where-scrolled', sink);
    }

    void expectOnScreen(
        WidgetTester tester, Finder f, Size logical, String where,
        List<String> sink) {
      if (f.evaluate().isEmpty) {
        sink.add('[$where] not found');
        return;
      }
      final r = tester.getRect(f.first);
      final screen = Offset.zero & logical;
      if (!(screen.contains(r.topLeft) &&
          screen.contains(r.bottomRight - const Offset(0.01, 0.01)))) {
        sink.add('[$where] off-screen: $r not inside $screen');
      }
    }

    /// Flush the shell services' one-shot timers (bounded HC reads,
    /// retry/debounce timers) so the binding's pending-timer check
    /// does not fail the test for reasons unrelated to layout. Any
    /// layout exception raised meanwhile is still drained.
    Future<void> flushTimers(
        WidgetTester tester, String where, List<String> sink) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 31));
      }
      drain(tester, '$where-after-time', sink);
    }

    for (final entry in _ipadSizes.entries) {
      final label = entry.key;
      final size = entry.value;

      group(label, () {
        testWidgets('MainShell tabs: Home, Tools, Quick Log, Heart',
            (tester) async {
          final failures = <String>[];
          await loadFonts(tester);
          setIpad(tester, size);

          await tester.pumpWidget(app(MainShell(
            settingsStore: _memSettingsStore(),
            heartSleepModeStore: _memModeStore(),
            weatherApi: _testWeather(),
            healthConnectService: _UnavailableHc(),
            migraineController: _testMigraineController(),
          )));
          await settle(tester);
          drain(tester, 'home', failures);
          expectOnScreen(
              tester, find.byType(NavDockSolid), size, 'dock@home', failures);
          await scrollLast(tester, 'home', failures);

          for (final (icon, name) in <(IconData, String)>[
            (Icons.assignment, 'tools'),
            (Icons.edit, 'quicklog'),
            (Icons.favorite, 'heart'),
          ]) {
            final dockIcon = find.descendant(
              of: find.byType(NavDockSolid),
              matching: find.byIcon(icon),
            );
            if (dockIcon.evaluate().isEmpty) {
              failures.add('[$name] dock icon not found');
              continue;
            }
            await tester.tap(dockIcon);
            await settle(tester);
            drain(tester, name, failures);
          if (name == 'heart' &&
              find.byType(HeartScreen).evaluate().isEmpty) {
            failures.add('[heart] HeartScreen not shown');
          }
            expectOnScreen(tester, find.byType(NavDockSolid), size,
                'dock@$name', failures);
            await scrollLast(tester, name, failures);
          }

          await flushTimers(tester, 'shell', failures);
          expect(failures, isEmpty, reason: failures.join('\n'));
        });

        testWidgets('MainShell heart slot in Sleep mode', (tester) async {
          final failures = <String>[];
          await loadFonts(tester);
          setIpad(tester, size);
          final modeStore = _memModeStore();
          await tester.runAsync(() => modeStore.saveMode(HeartSleepMode.sleep));

          await tester.pumpWidget(app(MainShell(
            settingsStore: _memSettingsStore(),
            heartSleepModeStore: modeStore,
            weatherApi: _testWeather(),
            healthConnectService: _UnavailableHc(),
            migraineController: _testMigraineController(),
          )));
          await settle(tester);
          drain(tester, 'home', failures);
          // The heart slot's glyph follows the mode; tap the slot by
          // its position (the dock's last cell) rather than its icon.
          final cells = find.descendant(
            of: find.byType(NavDockSolid),
            matching: find.byType(Icon),
          );
          if (cells.evaluate().isEmpty) {
            failures.add('[sleep] dock cells not found');
          } else {
            await tester.tap(cells.last);
            await settle(tester);
            drain(tester, 'sleep', failures);
            if (find.byType(SleepScreen).evaluate().isEmpty) {
              failures.add('[sleep] SleepScreen not shown in heart slot');
            }
            expectOnScreen(tester, find.byType(NavDockSolid), size,
                'dock@sleep', failures);
            await scrollLast(tester, 'sleep', failures);
          }

          await flushTimers(tester, 'sleep', failures);
          expect(failures, isEmpty, reason: failures.join('\n'));
        });

        testWidgets('Medications screen', (tester) async {
          final failures = <String>[];
          await loadFonts(tester);
          setIpad(tester, size);
          final rows = [
            {
              'id': 'a',
              'name': 'Ivabradine',
              'dose': '5mg',
              'frequency': 'Twice daily',
            },
            {
              'id': 'b',
              'name': 'Carvedilol',
              'dose': '25mg',
              'frequency': 'Twice daily',
            },
          ];
          await tester.pumpWidget(app(MedicationsScreen(
            backend: _PullBackend(pull: {
              'isUnlimited': true,
              'isAdmin': false,
              'nickname': 'Tester',
              'tag': '1234',
              'profile': <String, dynamic>{'medications': jsonEncode(rows)},
              'insights': const [],
            }),
          )));
          await settle(tester);
          drain(tester, 'medications', failures);
          if (find.text('Ivabradine').evaluate().isEmpty) {
            failures.add('[medications] seeded rows not rendered');
          }
          await scrollLast(tester, 'medications', failures);
          await flushTimers(tester, 'medications', failures);
          expect(failures, isEmpty, reason: failures.join('\n'));
        });

        testWidgets('Labs screen', (tester) async {
          final failures = <String>[];
          await loadFonts(tester);
          setIpad(tester, size);
          await tester.pumpWidget(app(LabsScreen(api: _FakeLabsApi())));
          await settle(tester);
          drain(tester, 'labs', failures);
          if (find.byType(LabsScreen).evaluate().isEmpty) {
            failures.add('[labs] LabsScreen not shown');
          }
          await scrollLast(tester, 'labs', failures);
          await flushTimers(tester, 'labs', failures);
          expect(failures, isEmpty, reason: failures.join('\n'));
        });

        testWidgets('Settings screen', (tester) async {
          final failures = <String>[];
          await loadFonts(tester);
          setIpad(tester, size);
          await tester.pumpWidget(app(SettingsScreen(
            backend: _PullBackend(pull: {
              'isUnlimited': false,
              'isAdmin': false,
              'nickname': 'Tester',
              'tag': '1234',
              'profile': <String, dynamic>{},
              'insights': const [],
            }),
            settingsStore: _memSettingsStore(),
            notificationService: FakeReminderNotificationService(),
            urlLauncher: (uri) async => true,
          )));
          await settle(tester);
          drain(tester, 'settings', failures);
          expectOnScreen(
              tester, find.byType(AppBar), size, 'settings-appbar', failures);
          await scrollLast(tester, 'settings', failures);
          await flushTimers(tester, 'settings', failures);
          expect(failures, isEmpty, reason: failures.join('\n'));
        });
      });
    }
  });
}
