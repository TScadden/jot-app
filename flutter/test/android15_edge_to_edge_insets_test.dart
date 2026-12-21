import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/migraine_attack_store.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/migraine_notification.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/shell/heart_sleep_mode.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';
import 'package:tabs_lab/src/features/shell/tablet_content_shell.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'test_helpers.dart';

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

bool _fontsLoaded = false;

Future<void> _loadFonts(WidgetTester tester) async {
  if (_fontsLoaded) return;
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await loader.load();
    final iconsFile = File(
      '${Platform.environment['FLUTTER_HOME'] ?? '/opt/flutter'}/bin/cache/'
      'artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (await iconsFile.exists()) {
      final icons = await iconsFile.readAsBytes();
      final iconLoader = FontLoader('MaterialIcons');
      iconLoader.addFont(
        Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
      );
      await iconLoader.load();
    }
  });
  _fontsLoaded = true;
}

void main() {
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

  group('Android 15 edge-to-edge helpers', () {
    test('navDockContentBottomClearance preserves base on 0/24 and grows on 48/64',
        () {
      expect(navDockContentBottomClearance(0), 110.0);
      expect(navDockContentBottomClearance(24), 110.0);
      expect(
        navDockContentBottomClearance(48),
        navDockBottomPadding(48) + kNavDockHeight + 16.0,
      );
      expect(navDockContentBottomClearance(48), 130.0);
      expect(navDockContentBottomClearance(64), 146.0);

      expect(navDockContentBottomClearance(0, baseClearance: 120.0), 120.0);
      expect(navDockContentBottomClearance(24, baseClearance: 120.0), 120.0);
      expect(navDockContentBottomClearance(48, baseClearance: 120.0), 130.0);
      expect(navDockContentBottomClearance(64, baseClearance: 120.0), 146.0);
    });

    test('notelSystemUiOverlayStyle sets transparent bars and matching icon contrast',
        () {
      final dark = notelSystemUiOverlayStyle(Brightness.dark);
      expect(dark.statusBarColor, Colors.transparent);
      expect(dark.systemNavigationBarColor, Colors.transparent);
      expect(dark.statusBarIconBrightness, Brightness.light);
      expect(dark.statusBarBrightness, Brightness.dark);
      expect(dark.systemNavigationBarIconBrightness, Brightness.light);

      final light = notelSystemUiOverlayStyle(Brightness.light);
      expect(light.statusBarColor, Colors.transparent);
      expect(light.systemNavigationBarColor, Colors.transparent);
      expect(light.statusBarIconBrightness, Brightness.dark);
      expect(light.statusBarBrightness, Brightness.light);
      expect(light.systemNavigationBarIconBrightness, Brightness.dark);
    });
  });

  group('MainShell Android 15 insets across screen sizes', () {
    final configs = <({
      String name,
      Size size,
      double dpr,
      FakeViewPadding viewPadding,
      FakeViewPadding viewInsets,
      String dockStyle,
      bool wrapTabletShell,
    })>[
      (
        name: 'compact portrait 360x780 3-button nav (liquid glass)',
        size: const Size(360, 780),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(top: 108, bottom: 144),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'liquid_glass',
        wrapTabletShell: false,
      ),
      (
        name: 'standard portrait 412x915 gesture nav (liquid glass)',
        size: const Size(412, 915),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(top: 144, bottom: 72),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'liquid_glass',
        wrapTabletShell: false,
      ),
      (
        name: 'standard portrait 412x915 3-button nav (solid)',
        size: const Size(412, 915),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(top: 144, bottom: 144),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'solid',
        wrapTabletShell: false,
      ),
      (
        name: 'landscape 844x390 cutout + side nav (liquid glass)',
        size: const Size(844, 390),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(
          left: 144,
          right: 144,
          top: 72,
          bottom: 72,
        ),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'liquid_glass',
        wrapTabletShell: false,
      ),
      (
        name: 'landscape 844x390 cutout + side nav (solid)',
        size: const Size(844, 390),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(
          left: 144,
          right: 144,
          top: 72,
          bottom: 72,
        ),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'solid',
        wrapTabletShell: false,
      ),
      (
        name: 'tablet 800x1280 3-button nav',
        size: const Size(800, 1280),
        dpr: 2.0,
        viewPadding: const FakeViewPadding(top: 48, bottom: 96),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'liquid_glass',
        wrapTabletShell: true,
      ),
      (
        name: 'tablet 1024x768 3-button nav',
        size: const Size(1024, 768),
        dpr: 2.0,
        viewPadding: const FakeViewPadding(top: 48, bottom: 96),
        viewInsets: FakeViewPadding.zero,
        dockStyle: 'solid',
        wrapTabletShell: true,
      ),
    ];

    for (final cfg in configs) {
      testWidgets('all tabs clear insets cleanly on ${cfg.name}',
          (tester) async {
        await _loadFonts(tester);
        tester.view.physicalSize = Size(
          cfg.size.width * cfg.dpr,
          cfg.size.height * cfg.dpr,
        );
        tester.view.devicePixelRatio = cfg.dpr;
        tester.view.viewPadding = cfg.viewPadding;
        tester.view.padding = cfg.viewPadding;
        tester.view.viewInsets = cfg.viewInsets;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);

        final settingsMap = <String, String>{
          SettingsStore.navBarStyleKey: cfg.dockStyle,
        };
        final settingsStore = SettingsStore.withStorage(
          read: (k) async => settingsMap[k],
          write: (k, v) async => settingsMap[k] = v,
          delete: (k) async => settingsMap.remove(k),
        );
        String? heartSleepRaw;
        final heartSleepStore = HeartSleepModeStore()
          ..debugSetIO(
            read: (_) async => heartSleepRaw,
            write: (_, v) async => heartSleepRaw = v,
          );

        final shell = MainShell(
          settingsStore: settingsStore,
          heartSleepModeStore: heartSleepStore,
          weatherApi: _testWeather(),
          healthConnectService: _UnavailableHc(),
          migraineController: _testMigraineController(),
        );

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: notelDarkTheme().copyWith(
              textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto'),
            ),
            home: cfg.wrapTabletShell
                ? TabletContentShell(child: shell)
                : shell,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);

        // Verify dock horizontal cutout clearance and bottom inset.
        final isSolid = cfg.dockStyle == 'solid';
        final dockFinder =
            isSolid ? find.byType(NavDockSolid) : find.byType(NavDock);
        expect(dockFinder, findsOneWidget);
        final dockClip = find
            .descendant(of: dockFinder, matching: find.byType(ClipRRect))
            .first;
        final dockRect = tester.getRect(dockClip);
        final leftInset = cfg.viewPadding.left / cfg.dpr;
        final rightInset = cfg.viewPadding.right / cfg.dpr;
        final bottomInset = cfg.viewPadding.bottom / cfg.dpr;

        if (!cfg.wrapTabletShell) {
          final expectedMargin =
              isSolid ? kNavDockSolidSideMargin : 16.0;
          expect(
            dockRect.left,
            greaterThanOrEqualTo(leftInset + expectedMargin - 0.5),
            reason: 'dock left clears left cutout/nav inset',
          );
          expect(
            dockRect.right,
            lessThanOrEqualTo(cfg.size.width - rightInset - expectedMargin + 0.5),
            reason: 'dock right clears right cutout/nav inset',
          );
        } else {
          expect(
            dockRect.width,
            lessThanOrEqualTo(TabletContentShell.maxContentWidth),
          );
        }

        final expectedBottomPad = isSolid
            ? navDockSolidBottomPadding(bottomInset)
            : navDockBottomPadding(bottomInset);
        expect(
          cfg.size.height - dockRect.bottom,
          closeTo(expectedBottomPad, 0.5),
          reason: 'dock bottom floats above system inset',
        );

        // Visit Home, Tools, Quick Log, Heart, and Sleep.
        expect(find.byType(HomeScreen), findsOneWidget);

        Finder dockIcon(IconData icon) =>
            find.descendant(of: dockFinder, matching: find.byIcon(icon));

        await tester.tap(dockIcon(Icons.assignment));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(ToolsScreen), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(dockIcon(Icons.edit));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(QuickLogScreen), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(dockIcon(Icons.favorite));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(HeartScreen), findsOneWidget);
        expect(tester.takeException(), isNull);

        final sleepToggle = find.byTooltip('Sleep');
        if (sleepToggle.evaluate().isNotEmpty) {
          await tester.tap(sleepToggle);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          expect(find.byType(SleepScreen), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        // Flush bounded-read timers so none outlive the tree.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(seconds: 31));
        }
      });
    }

    testWidgets('Quick Log and Tools stay overflow-free with soft keyboard open',
        (tester) async {
      await _loadFonts(tester);
      tester.view.physicalSize = const Size(360 * 3, 780 * 3);
      tester.view.devicePixelRatio = 3.0;
      tester.view.viewPadding = const FakeViewPadding(top: 108, bottom: 144);
      tester.view.padding = const FakeViewPadding(top: 108, bottom: 0);
      tester.view.viewInsets = const FakeViewPadding(bottom: 900); // 300dp IME
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);

      final settingsStore = SettingsStore.withStorage(
        read: (_) async => null,
        write: (_, _) async {},
        delete: (_) async {},
      );
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: notelDarkTheme().copyWith(
            textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto'),
          ),
          home: MainShell(
            settingsStore: settingsStore,
            weatherApi: _testWeather(),
            healthConnectService: _UnavailableHc(),
            migraineController: _testMigraineController(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      final dockFinder = find.byType(NavDockSolid).evaluate().isNotEmpty
          ? find.byType(NavDockSolid)
          : find.byType(NavDock);
      await tester.tap(
        find.descendant(of: dockFinder, matching: find.byIcon(Icons.assignment)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(ToolsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.descendant(of: dockFinder, matching: find.byIcon(Icons.edit)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(QuickLogScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(seconds: 31));
      }
    });

    testWidgets('HeartSpikeReviewScreen adds bottom viewPadding inset',
        (tester) async {
      await _loadFonts(tester);
      tester.view.physicalSize = const Size(360 * 3, 780 * 3);
      tester.view.devicePixelRatio = 3.0;
      tester.view.viewPadding = const FakeViewPadding(top: 108, bottom: 144);
      tester.view.padding = const FakeViewPadding(top: 108, bottom: 144);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: notelDarkTheme().copyWith(
            textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto'),
          ),
          home: const HeartSpikeReviewScreen(samples: []),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final scroll = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      final pad = scroll.padding! as EdgeInsets;
      expect(pad.bottom, closeTo(12.0 + 48.0, 0.01));
    });
  });

  group('Landscape Heart Connect Vital Signs scroll and tap above dock', () {
    final landscapeConfigs = <({
      String name,
      Size size,
      double dpr,
      FakeViewPadding viewPadding,
      String dockStyle,
    })>[
      (
        name: 'compact landscape 844x390 gesture nav (solid)',
        size: const Size(844, 390),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(
          left: 144,
          right: 144,
          top: 72,
          bottom: 72,
        ),
        dockStyle: 'solid',
      ),
      (
        name: 'compact landscape 844x390 gesture nav (liquid glass)',
        size: const Size(844, 390),
        dpr: 3.0,
        viewPadding: const FakeViewPadding(
          left: 144,
          right: 144,
          top: 72,
          bottom: 72,
        ),
        dockStyle: 'liquid_glass',
      ),
      (
        name: 'Pixel 6 landscape 914x411 3-button nav (solid)',
        size: const Size(914, 411),
        dpr: 2.625,
        viewPadding: const FakeViewPadding(
          left: 128,
          right: 0,
          top: 63,
          bottom: 126,
        ),
        dockStyle: 'solid',
      ),
    ];

    for (final cfg in landscapeConfigs) {
      testWidgets(
          'scrolls Connect Vital Signs and Link Health Connect above dock and opens disclosure on ${cfg.name}',
          (tester) async {
        await _loadFonts(tester);
        tester.view.physicalSize = Size(
          cfg.size.width * cfg.dpr,
          cfg.size.height * cfg.dpr,
        );
        tester.view.devicePixelRatio = cfg.dpr;
        tester.view.viewPadding = cfg.viewPadding;
        tester.view.padding = cfg.viewPadding;
        tester.view.viewInsets = FakeViewPadding.zero;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);

        final settingsMap = <String, String>{
          SettingsStore.navBarStyleKey: cfg.dockStyle,
        };
        final settingsStore = SettingsStore.withStorage(
          read: (k) async => settingsMap[k],
          write: (k, v) async => settingsMap[k] = v,
          delete: (k) async => settingsMap.remove(k),
        );

        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: notelDarkTheme().copyWith(
              textTheme: notelDarkTheme().textTheme.apply(fontFamily: 'Roboto'),
            ),
            home: MainShell(
              settingsStore: settingsStore,
              weatherApi: _testWeather(),
              healthConnectService: _UnavailableHc(),
              migraineController: _testMigraineController(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        final isSolid = cfg.dockStyle == 'solid';
        final dockFinder =
            isSolid ? find.byType(NavDockSolid) : find.byType(NavDock);
        expect(dockFinder, findsOneWidget);

        await tester.tap(
          find.descendant(of: dockFinder, matching: find.byIcon(Icons.favorite)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byType(HeartScreen), findsOneWidget);
        expect(find.text('Connect Vital Signs'), findsOneWidget);
        expect(find.text('Link Health Connect'), findsOneWidget);

        final heartScroll = find.descendant(
          of: find.byType(HeartScreen),
          matching: find.byType(SingleChildScrollView),
        );
        expect(heartScroll, findsOneWidget);

        await tester.drag(heartScroll, const Offset(0, -240));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.drag(heartScroll, const Offset(0, -240));
        await tester.pump(const Duration(milliseconds: 200));

        final appBarRect = tester.getRect(
          find.descendant(
            of: find.byType(HeartScreen),
            matching: find.byType(AppBar),
          ),
        );
        final dockRect = tester.getRect(
          find
              .descendant(of: dockFinder, matching: find.byType(ClipRRect))
              .first,
        );
        final titleRect = tester.getRect(find.text('Connect Vital Signs'));
        final buttonRect = tester.getRect(
          find
              .ancestor(
                of: find.text('Link Health Connect'),
                matching: find.byType(Material),
              )
              .first,
        );

        final titleClearance = dockRect.top - titleRect.bottom;
        final buttonClearance = dockRect.top - buttonRect.bottom;
        debugPrint(
          'LANDSCAPE_HEART_METRICS ${cfg.name}: '
          'appBar.bottom=${appBarRect.bottom.toStringAsFixed(1)} '
          'dock.top=${dockRect.top.toStringAsFixed(1)} '
          'title=[${titleRect.top.toStringAsFixed(1)}..${titleRect.bottom.toStringAsFixed(1)}] '
          'titleClearance=${titleClearance.toStringAsFixed(1)}dp '
          'button=[${buttonRect.top.toStringAsFixed(1)}..${buttonRect.bottom.toStringAsFixed(1)}] '
          'buttonClearance=${buttonClearance.toStringAsFixed(1)}dp',
        );

        expect(
          titleRect.top,
          greaterThanOrEqualTo(appBarRect.bottom - 0.5),
          reason: 'Connect Vital Signs title top clips behind AppBar',
        );
        expect(
          titleRect.bottom,
          lessThanOrEqualTo(dockRect.top),
          reason: 'Connect Vital Signs title bottom overlaps dock',
        );
        expect(
          buttonRect.top,
          greaterThanOrEqualTo(appBarRect.bottom - 0.5),
          reason: 'Link Health Connect button top clips behind AppBar',
        );
        expect(
          buttonRect.bottom,
          lessThanOrEqualTo(dockRect.top - 12.0),
          reason: 'Link Health Connect button must clear dock by >=12dp',
        );

        await tester.tap(find.text('Link Health Connect'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        expect(find.text('Connect Health Connect?'), findsOneWidget);
        expect(find.text('Continue'), findsOneWidget);
        expect(find.text('Not now'), findsOneWidget);

        await tester.tap(find.text('Not now'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Connect Health Connect?'), findsNothing);
        expect(tester.takeException(), isNull);

        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(seconds: 31));
        }
      });
    }
  });
}
