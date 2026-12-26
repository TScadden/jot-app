import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart'
    show historyDateStr;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_overlay.dart';

import 'test_helpers.dart';

/// First-run walkthrough — visual capture harness (Dec 24, 2026).
/// Pumps the REAL Home with the fixtures of the Home redesign
/// harness, runs the spotlight tour over it and writes one frame
/// per stop. The nav-dock stop is absent here by construction:
/// the dock lives in main_shell, not in HomeScreen, so the tour's
/// own "skip a spot that is not on screen" path takes it out.
///
/// Output dir: $WALKTHROUGH_CAPTURE_OUT.
///
/// Originally modeled on (and fixture-identical to)
/// home_redesign_capture_test.dart —
/// morning_score_capture_test.dart / lab_blackglass_render_test).
///
/// Frames (all @ DPR 3.0, animations disabled):
/// - home_360 / home_390: the redesigned Home (score 73, streaks
///   68 best / 18 current, vitals 74 / 159 / 10 logs / 8h30m, plan
///   marker mid-track from a cache-seeded plan: planned 4, two
///   open meds, one taken + one SKIPPED dose resolved — the
///   subtitle's remainingCount 3 keeps its pre-existing semantics
///   while the bar reads (4−2)/4 = 0.5).
/// - drawer_open_360: the one-row "AI Advocate" drawer.
/// - sheet_unchecked_360 / sheet_checked_360: the Today Summary
///   sheet hosting the check-in (checked fixture logs
///   'Feeling: 3/5 Today' → '3 · Average').
///
/// Output dir: $WALKTHROUGH_CAPTURE_OUT, default
/// ~/workspace/jotapp-walkthrough/captures.
///
/// Note: the Bandit slot renders its still path here —
/// video_player cannot initialize inside the widget-test
/// harness (the slot's FLUTTER_TEST gate), so the frames show
/// the approved mascot figure where the reading loop plays on
/// device.

class _FakeHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: HcReadProbeOutcome.ok,
        persistedConnected: true,
      );

  @override
  Future<List<HrSample>> readHeartRateSamples(String dateStr) async {
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    return [HrSample(timeMs: noon.millisecondsSinceEpoch, bpm: 74)];
  }

  @override
  Future<int?> readActiveCalories(String dateStr) async => 159;

  @override
  Future<int?> readSleepMinutes(String dateStr) async => 510;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    return const [];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async =>
      const [];
}

MockClient _mockWeather() => MockClient((request) async {
      if (request.url.host == 'ipinfo.io') {
        return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}', 200);
      }
      return http.Response(
          '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
          200);
    });

MockClient _mockBackend({required bool checked, bool devAccess = false}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> entry(
          int id, int categoryId, String body, String chips) =>
      {
        'id': id,
        'categoryId': categoryId,
        'body': body,
        'chips': chips,
        'manualText': '',
        'timestamp': now,
      };
  final entries = <Map<String, dynamic>>[
    for (var i = 0; i < (checked ? 9 : 10); i++)
      entry(100 + i, 1, 'entry $i', '[]'),
    if (checked)
      entry(200, 6, 'Feeling: 3/5 Today', '["Daily Ranking"]'),
  ];
  return MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': entries,
          'categories': [
            {'id': 1, 'name': 'Symptoms'},
            {'id': 4, 'name': 'Goals & Habits'},
            {'id': 6, 'name': 'Mood & Energy'},
            {'id': 8, 'name': 'Medication'},
          ],
          'profile': {
            'currentStreak': 18,
            'bestStreak': 68,
            if (devAccess) 'dev_access': true,
            'medications': '[]',
            'reminders': '[]',
          },
          'isUnlimited': true,
          'isAdmin': false,
        }),
        200,
      );
    }
    if (request.url.path == '/api/habits') {
      return http.Response('{"habits":[]}', 200);
    }
    if (request.url.path == '/api/sync/entries') {
      return http.Response('{}', 200);
    }
    return http.Response('not found', 404);
  });
}

Future<void> _bridge(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
  }
  await tester.pump();
  await tester.pump(const Duration(seconds: 3));
}

/// Streak upgrade (Nov 2026): in the checked fixture the Daily
/// Summary is complete, and Home load is one of the completion
/// triggers — so the celebration screen legitimately covers
/// Home after load, leaving the Today Summary card offstage.
/// Dismiss it when shown; the captured frames are Home states,
/// and the celebration is not a frame subject.
Future<void> _dismissCelebrationIfShown(WidgetTester tester) async {
  final yay = find.byKey(const Key('celebrationYay'));
  if (yay.evaluate().isEmpty) return;
  // Sequence adaptation (Nov 18, 2026): the celebration plays the
  // ignition sequence and its buttons are not tappable during it —
  // the first tap skips to the final state, the second dismisses.
  await tester.tap(yay);
  await tester.pump();
  final yayAgain = find.byKey(const Key('celebrationYay'));
  if (yayAgain.evaluate().isNotEmpty) {
    await tester.tap(yayAgain);
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  // Intraday gate harness (Dec 4, 2026): fail the HC channel fast so
  // the background capture's sequential walk leaves no timers pending.
  setUp(mockHealthConnectUnavailable);
  setUp(() {
    TabsBackend.debugResetSharedCaches();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => call.method == 'readAll' ? <String, String>{} : null,
    );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
  });

  testWidgets('capture the first-run walkthrough frames', (tester) async {
    final outDir = Directory(
      Platform.environment['WALKTHROUGH_CAPTURE_OUT'] ??
          '${Platform.environment['HOME']}/workspace/jotapp-walkthrough/captures',
    );
    // createSync, NOT await create(): a real-IO await in the
    // fake-async test zone deadlocks (blackglass harness lesson).
    outDir.createSync(recursive: true);

    // Shared in-memory stores.
    final disk = <String, String>{};
    Future<String?> read(String k) async => disk[k];
    Future<void> write(String k, String v) async => disk[k] = v;
    Future<void> delete(String k) async => disk.remove(k);
    LogEntryOutbox.instance.debugSetStore(
        read: read, write: write, delete: delete);
    LogEntryOutbox.instance.debugReset();

    final scoreStore = HealthHistoryStore.testInstance();
    scoreStore.debugSetStore(read: read, write: write, delete: delete);
    scoreStore.debugReset();
    final today = historyDateStr(DateTime.now());
    await scoreStore
        .mergeRefresh([DailyBiometrics(date: today, restingHrBpm: 60)]);
    await scoreStore.replaceScore(today,
        dailyScore: 73, scoreHrv: 73, scoreRestingHr: 73);

    // Plan seed through the card's own cache fallback (the card's
    // default backend has no session in the harness, so its pull
    // fails honestly and the seed stands — the production
    // offline path, as in the blackglass harness).
    final summaryCache = TodaySummaryCache.instance;
    summaryCache.debugSetStore(read: read, write: write, delete: delete);
    summaryCache.debugReset();
    await summaryCache.save(
      email: null,
      todayStr: dateStrOf(DateTime.now()),
      plan: const TodayPlanData(
        items: [
          TodayPlanItem(
            kind: PlanItemKind.medication,
            id: 'med_med-uuid-ss31_Daily',
            title: 'SS-31 Peptide',
            timeDisplay: 'Daily',
            isCompleted: false,
            dose: '0.05',
            medKey: 'med-uuid-ss31',
            slot: 'Daily',
          ),
          TodayPlanItem(
            kind: PlanItemKind.medication,
            id: 'med_med-uuid-iva_Daily',
            title: 'Ivabradine',
            timeDisplay: 'Daily',
            isCompleted: false,
            dose: '7.5mg',
            medKey: 'med-uuid-iva',
            slot: 'Daily',
          ),
        ],
        plannedCount: 4,
        remainingCount: 3,
        overdueCount: 0,
        summaryText: '3 items remaining',
      ),
      trends: const [],
    );

    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      try {
        final icons = await File(
          '${Platform.environment['HOME']}/workspace/tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ).readAsBytes();
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
          Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
        );
        await iconLoader.load();
      } catch (_) {}
      for (final (family, path) in [
        (
          'Noto Color Emoji',
          '/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf',
        ),
        (
          'Noto Sans Symbols 2',
          '/usr/share/fonts/truetype/noto/NotoSansSymbols2-Regular.ttf',
        ),
      ]) {
        try {
          final bytes = await File(path).readAsBytes();
          final emojiLoader = FontLoader(family);
          emojiLoader.addFont(
            Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)),
          );
          await emojiLoader.load();
        } catch (_) {}
      }
    });

    final rootBoundaryKey = GlobalKey();

    Future<void> pumpHome({required bool checked}) async {
      TabsBackend.debugResetSharedCaches();
      LogEntryOutbox.instance.debugReset();
      // Dispose the previous Home outright: a same-position
      // pumpWidget would UPDATE the live HomeScreen state, whose
      // loads (bound to the old fixture's backend at initState)
      // would never rerun.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final backend = TabsBackend(
        client: _mockBackend(checked: checked),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: rootBoundaryKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              fontFamily: 'Roboto',
              fontFamilyFallback: const [
                'Noto Color Emoji',
                'Noto Sans Symbols 2',
              ],
            ),
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: HomeScreen(
                weatherApi: WeatherApiClient(client: _mockWeather()),
                tabsBackend: backend,
                logEntryOutbox: LogEntryOutbox.instance,
                healthConnectService: _FakeHc(),
                healthRepository:
                    HealthRepository(hc: _FakeHc(), backend: backend),
                healthHistoryStore: scoreStore,
                dailyScoreSnapshotCapture: ({bool force = false}) async =>
                    true,
              ),
            ),
          ),
        ),
      );
      await _bridge(tester);
      await _dismissCelebrationIfShown(tester);
    }

    Future<void> capture(String name, int wantW, int wantH) async {
      final boundary = rootBoundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 3.0);
        if (image.width != wantW || image.height != wantH) {
          throw StateError(
              'capture $name size ${image.width}x${image.height}, want ${wantW}x$wantH');
        }
        final byteData =
            await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(byteData!.buffer.asUint8List());
      });
    }
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    WalkthroughAnchors.reset();
    await pumpHome(checked: false);
    if (find.byType(BadgeUnlockDialog).evaluate().isNotEmpty) {
      await tester.tap(find.descendant(
          of: find.byType(BadgeUnlockDialog), matching: find.text('Done')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }

    showFirstRunWalkthrough(tester.element(find.byType(HomeScreen)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await capture('walk_00_intro', 1170, 2532);

    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    var frame = 1;
    while (find.byKey(const ValueKey('walkthrough_next')).evaluate().isNotEmpty) {
      await capture('walk_${frame.toString().padLeft(2, '0')}_step', 1170, 2532);
      frame++;
      await tester.tap(find.byKey(const ValueKey('walkthrough_next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }
    await capture('walk_${frame.toString().padLeft(2, '0')}_done', 1170, 2532);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pumpAndSettle();
  });

  testWidgets('dev Settings replays on real Home and preserves onboarding flags',
      (tester) async {
    const owner = 'dev@example.com';
    final flags = <String, String>{
      OnboardingStore.onboardingCompleteKey: 'true',
      OnboardingStore.flow3CompletedKey: 'true',
      OnboardingStore.flow3NotifPromptShownKey: 'true',
      OnboardingStore.walkthroughShownKey: 'true',
    };
    final originalFlags = Map<String, String>.of(flags);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (call.method == 'readAll') return Map<String, String>.of(flags);
        final args = call.arguments;
        if (args is Map && flags.containsKey(args['key'])) {
          final key = args['key'] as String;
          if (call.method == 'read') return flags[key];
          if (call.method == 'write') flags[key] = args['value'] as String;
          if (call.method == 'delete') flags.remove(key);
        }
        return null;
      },
    );

    final disk = <String, String>{};
    Future<String?> read(String k) async => disk[k];
    Future<void> write(String k, String v) async => disk[k] = v;
    Future<void> delete(String k) async => disk.remove(k);
    LogEntryOutbox.instance.debugSetStore(
      read: read, write: write, delete: delete,
    );
    LogEntryOutbox.instance.debugReset();
    final scoreStore = HealthHistoryStore.testInstance();
    scoreStore.debugSetStore(read: read, write: write, delete: delete);
    scoreStore.debugReset();
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = owner;
    final backend = TabsBackend(
      client: _mockBackend(checked: true, devAccess: true),
      sessionStore: session,
    );
    final hc = _FakeHc();
    final settings = SettingsStore.withStorage(
      read: read, write: write, delete: delete,
    );
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    WalkthroughAnchors.reset();
    var dockTaps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Stack(
        children: [
          HomeScreen(
            email: owner,
            weatherApi: WeatherApiClient(client: _mockWeather()),
            tabsBackend: backend,
            healthRepository: HealthRepository(hc: hc, backend: backend),
            healthConnectService: hc,
            healthHistoryStore: scoreStore,
            dailyScoreSnapshotCapture: ({bool force = false}) async => true,
            settingsStore: settings,
          ),
          Positioned(
            left: 0, right: 0, bottom: 0,
            child: WalkthroughAnchor(
              spot: WalkthroughSpot.dock,
              child: NavDock(
                selected: DockTab.home,
                onSelect: (_) => dockTaps++,
              ),
            ),
          ),
        ],
      ),
    ));
    await _bridge(tester);
    await _dismissCelebrationIfShown(tester);
    if (find.byType(BadgeUnlockDialog).evaluate().isNotEmpty) {
      await tester.tap(find.descendant(
        of: find.byType(BadgeUnlockDialog), matching: find.text('Done'),
      ));
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> openDevOptions() async {
      await tester.tap(find.byKey(const ValueKey('home_settings_gear')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byType(SettingsScreen), findsOneWidget);
      final settingsScroll = find.descendant(
        of: find.byType(SettingsScreen), matching: find.byType(Scrollable),
      ).first;
      final dev = find.byKey(const ValueKey('developer_terminal_entry'));
      await tester.scrollUntilVisible(dev, 400, scrollable: settingsScroll);
      await tester.tap(dev);
      await tester.pump();
      final replay = find.byKey(
        const ValueKey('dev_replay_onboarding_walkthrough'),
      );
      // Center the real tile in the scroll viewport before tapping;
      // a merely built tile can still sit underneath the AppBar.
      await tester.scrollUntilVisible(replay, 300, scrollable: settingsScroll);
      await Scrollable.ensureVisible(tester.element(replay), alignment: 0.5);
      await tester.pump();
      expect(replay.hitTestable(), findsOneWidget);
    }

    Future<void> requestReplay() async {
      await tester.tap(find.byKey(
        const ValueKey('dev_replay_onboarding_walkthrough'),
      ));
      // The result of Navigator.push resolves before the reverse
      // transition. Replay must not surface over the closing Settings.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text("You're all set up"), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await openDevOptions();
    await requestReplay();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.text("You're all set up"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('walkthrough_start')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('How are you feeling?'), findsNothing);
    expect(find.text('Your day at a glance'), findsOneWidget);
    // Walk to the dock using actual Home's currently visible anchors.
    for (var i = 0; i < kWalkthroughSteps.length; i++) {
      if (find.text('Getting around').evaluate().isNotEmpty) break;
      await tester.tap(find.byKey(const ValueKey('walkthrough_next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.text('Getting around'), findsOneWidget);
    final dockRect = WalkthroughAnchors.rectOf(WalkthroughSpot.dock)!;
    await tester.tapAt(dockRect.centerRight - const Offset(20, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(dockTaps, 0);
    await tester.tap(find.byKey(const ValueKey('walkthrough_skip')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('walkthrough_coach_card')), findsNothing);

    await openDevOptions();
    await requestReplay();
    expect(find.text("You're all set up"), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text("You're all set up"), findsNothing);
    expect(find.byKey(const ValueKey('home_settings_gear')), findsOneWidget);

    // A stale Developer Terminal must never replay on a new auth epoch,
    // even if the replacement account is the same email.
    await openDevOptions();
    await session.saveSession(
      token: 'replacement',
      refreshToken: 'refresh',
      email: owner,
    );
    await requestReplay();
    expect(find.text("You're all set up"), findsNothing);
    expect(flags, originalFlags);
    await _bridge(tester);
  });
}
