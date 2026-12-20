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
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/features/home/home_checkin_strip.dart';
import 'package:tabs_lab/src/features/home/home_mock_widgets.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'test_helpers.dart';

/// Home mock redesign (Dec 18, 2026): the new Home face — Bandit
/// bar in the header, three swappable vitals rings, the Today
/// Summary card (Daily Score ring in its corner) beside the LOGS and
/// BATTERY tiles, then Weekly Snapshot. Asserts the structure at
/// 360/390dp in Dark and Light and, when HOME_MOCK_CAPTURE_OUT is
/// set, writes full-screen PNGs there for visual review.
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
  bool get supportsExactHomeHealth => true;

  @override
  Future<int?> readHomeHealthValue(String dateStr, {required bool totalCalories}) async =>
      totalCalories ? 275 : 58;

  @override
  Future<int?> readSleepMinutes(String dateStr) async => 510;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async {
    return const [];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      const [];
}

MockClient _mockWeather() => MockClient((request) async {
  if (request.url.host == 'ipinfo.io') {
    return http.Response(
      '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
      200,
    );
  }
  return http.Response(
    '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
    200,
  );
});

MockClient _mockBackend() {
  final now = DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> entry(
    int id,
    int categoryId,
    String body,
    String chips,
  ) => {
    'id': id,
    'categoryId': categoryId,
    'body': body,
    'chips': chips,
    'manualText': '',
    'timestamp': now,
  };
  final entries = <Map<String, dynamic>>[
    for (var i = 0; i < 10; i++) entry(100 + i, 1, 'entry $i', '[]'),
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
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  }
  await tester.pump();
  await tester.pump(const Duration(seconds: 3));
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
    NotelColors.clearBackgroundOverride();
    NotelColors.setBrightness(Brightness.dark);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          null,
        );
  });

  testWidgets('Home mock redesign layout, dark + light at 360/390dp', (
    tester,
  ) async {
    // Founder-device simulation for the Light-background fix:
    // a persisted dev background override (dark) is in effect
    // for every capture below. Home must ignore it for its page
    // background and follow the active palette instead.
    NotelColors.backgroundOverride = NotelColors.defaultBackground;
    final outPath = Platform.environment['HOME_MOCK_CAPTURE_OUT'];
    final outDir = outPath == null ? null : Directory(outPath);
    outDir?.createSync(recursive: true);

    final disk = <String, String>{};
    Future<String?> read(String k) async => disk[k];
    Future<void> write(String k, String v) async => disk[k] = v;
    Future<void> delete(String k) async => disk.remove(k);
    LogEntryOutbox.instance.debugSetStore(
      read: read,
      write: write,
      delete: delete,
    );
    LogEntryOutbox.instance.debugReset();

    final scoreStore = HealthHistoryStore.testInstance();
    scoreStore.debugSetStore(read: read, write: write, delete: delete);
    scoreStore.debugReset();
    final today = historyDateStr(DateTime.now());
    await scoreStore.mergeRefresh([
      DailyBiometrics(date: today, restingHrBpm: 60),
    ]);
    await scoreStore.replaceScore(
      today,
      dailyScore: 73,
      scoreHrv: 73,
      scoreRestingHr: 73,
    );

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
          '${Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/workspace/tools/flutter'}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ).readAsBytes();
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
          Future.value(ByteData.view(Uint8List.fromList(icons).buffer)),
        );
        await iconLoader.load();
      } catch (_) {}
    });

    final rootBoundaryKey = GlobalKey();

    Future<void> pumpHome({required Brightness brightness}) async {
      NotelColors.setBrightness(brightness);
      TabsBackend.debugResetSharedCaches();
      LogEntryOutbox.instance.debugReset();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final backend = TabsBackend(
        client: _mockBackend(),
        sessionStore: FakeSessionStore()..token = 'tok',
      );
      await tester.pumpWidget(
        RepaintBoundary(
          key: rootBoundaryKey,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: brightness == Brightness.light
                ? notelLightTheme()
                : notelDarkTheme(),
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: HomeScreen(
                weatherApi: WeatherApiClient(client: _mockWeather()),
                tabsBackend: backend,
                logEntryOutbox: LogEntryOutbox.instance,
                healthConnectService: _FakeHc(),
                healthRepository: HealthRepository(
                  hc: _FakeHc(),
                  backend: backend,
                ),
                healthHistoryStore: scoreStore,
                dailyScoreSnapshotCapture: ({bool force = false}) async => true,
              ),
            ),
          ),
        ),
      );
      await _bridge(tester);
    }

    Future<void> capture(String name) async {
      if (outDir == null) return;
      final boundary =
          rootBoundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 3.0);
        final want = tester.view.physicalSize;
        if (image.width != want.width || image.height != want.height) {
          throw StateError(
            'capture $name size ${image.width}x${image.height}, '
            'want ${want.width}x${want.height}',
          );
        }
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(byteData!.buffer.asUint8List());
      });
    }

    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    for (final (name, brightness, widthPx) in [
      ('home_mock_390_dark', Brightness.dark, 1170.0),
      ('home_mock_360_dark', Brightness.dark, 1080.0),
      ('home_mock_390_light', Brightness.light, 1170.0),
    ]) {
      tester.view.physicalSize = Size(widthPx, (widthPx * 844 / 390).roundToDouble());
      await pumpHome(brightness: brightness);
      // The badge settlement hook may raise the one-time unlock
      // dialog over Home (the seeded history crosses badge
      // rungs — the production backfill case). Dismiss it before
      // capturing, as a user would (redesign harness precedent).
      if (find.byType(BadgeUnlockDialog).evaluate().isNotEmpty) {
        await tester.tap(
          find.descendant(
            of: find.byType(BadgeUnlockDialog),
            matching: find.text('Done'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }
      expect(
        tester.takeException(),
        isNull,
        reason: 'no render errors in $name',
      );
      // Header: the Bandit bar replaces the vitals pill — or, while
      // the morning check-in is due (this fixture has none), the
      // 1–5 strip takes the bar's place.
      expect(find.byType(HomeCheckInStrip), findsOneWidget);
      expect(find.byType(HomeBanditBar), findsNothing);
      expect(find.byType(VitalsStrip), findsNothing);
      // Rings: the three defaults, with today's live vitals.
      expect(find.byType(HomeVitalsRings), findsOneWidget);
      expect(find.text('TOTAL CAL'), findsOneWidget);
      expect(find.text('SLEEP'), findsOneWidget);
      expect(find.text('RHR'), findsOneWidget);
      expect(find.text('275'), findsOneWidget);
      expect(find.text('58'), findsOneWidget);
      expect(find.text('159'), findsNothing, reason: 'the Home ring uses total, not active calories');
      expect(find.text('8h 30'), findsOneWidget);
      // The Daily Score ring sits in the Today Summary card.
      final face = find.byType(DailyScoreFace);
      expect(face, findsOneWidget);
      expect(
        find.descendant(of: find.byType(TodaySummaryCard), matching: face),
        findsOneWidget,
      );
      // LOGS + BATTERY tiles beside the card, same total height.
      final card = tester.getRect(find.byType(TodaySummaryCard));
      final logs = tester.getRect(find.byKey(const ValueKey('home_logs_tile')));
      final battery =
          tester.getRect(find.byKey(const ValueKey('home_battery_tile')));
      expect(logs.left, greaterThan(card.right));
      expect(logs.top, moreOrLessEquals(card.top, epsilon: 0.5));
      expect(battery.bottom, moreOrLessEquals(card.bottom, epsilon: 0.5));
      // Off Home now: streak pills (drawer), Bandit's reading slot.
      expect(find.byType(HomeStreakStack), findsNothing);
      await capture(name);
    }

    // Flush the last mount's background sync before teardown:
    // its reads are chained 30s bounded reads (health_history_
    // sync), each leaving a fake-async timer the harness
    // invariant rejects if still pending at dispose. Advance
    // fake time in bounded-read steps until the chain drains,
    // then dispose.
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
  });

  testWidgets('mock components: Bandit bar, rings, ring swap, battery', (
    tester,
  ) async {
    final outPath = Platform.environment['HOME_MOCK_CAPTURE_OUT'];
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
    });
    WeeklySnapshotMetricData today(SnapshotMetric m, double v) {
      final base = emptyMetricData(m);
      final pts = [...base.points];
      final last = pts.last;
      pts[pts.length - 1] = DailySnapshotPoint(
        dateStr: last.dateStr,
        dayLabel: last.dayLabel,
        value: v,
      );
      return WeeklySnapshotMetricData(
        metric: m,
        points: pts,
        averageOrTotalText: '',
      );
    }

    var metrics = kDefaultHomeRingMetrics;
    var coachTaps = 0;
    final boundary = GlobalKey();
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(1170, 1500);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: notelDarkTheme(),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 62, vertical: 10),
                      child: HomeBanditBar(onTap: () => coachTaps++),
                    ),
                    const SizedBox(height: 18),
                    HomeVitalsRings(
                      metrics: metrics,
                      vitals: const TodayVitals(
                        activeCalories: 1450,
                        sleepMinutes: 419,
                        logCountToday: 12,
                      ),
                      localData: (m) => switch (m) {
                        SnapshotMetric.restingHeartRate => today(m, 68),
                        SnapshotMetric.morningScore => today(m, 3),
                        _ => null,
                      },
                      onMetricChanged: (i, m) => setState(() {
                        metrics = [...metrics]..[i] = m;
                      }),
                    ),
                    const SizedBox(height: 16),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: SizedBox(
                        height: 142,
                        child: Row(
                          children: [
                            const Spacer(),
                            SizedBox(
                              width: 160,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const Expanded(
                                    child: HomeMiniTile(
                                      icon: Icon(Icons.assignment_rounded, size: 22),
                                      tint: Colors.deepPurple,
                                      label: 'LOGS',
                                      value: '12',
                                      detail: 'Entries today',
                                      semanticsLabel: 'Logs',
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Expanded(
                                    child: HomeMiniTile(
                                      icon: const HomeBatteryGlyph(
                                        state: BatteryStackState.active(
                                            remainingPercent: 50),
                                      ),
                                      tint: EnergyBatteryColors.midBand,
                                      label: 'BATTERY',
                                      detail: homeBatteryDetail(
                                        const BatteryStackState.active(
                                            remainingPercent: 50),
                                      ),
                                      semanticsLabel: 'Battery',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Talk with Bandit...'), findsOneWidget);
    expect(find.text('1,450'), findsOneWidget);
    expect(find.text('6h 59'), findsOneWidget);
    expect(find.text('68'), findsOneWidget);
    expect(find.text('50% battery'), findsOneWidget);
    await tester.tap(find.byType(HomeBanditBar));
    expect(coachTaps, 1);

    if (outPath != null) {
      await tester.runAsync(() async {
        final ro = boundary.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await ro.toImage(pixelRatio: 3.0);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        Directory(outPath).createSync(recursive: true);
        await File('$outPath/home_mock_components.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    // Swap the RHR ring to Morning Score through the picker.
    await tester.tap(find.byKey(const ValueKey('home_ring_2')));
    await tester.pumpAndSettle();
    final option = find.byKey(const ValueKey('home_ring_option_morning_score'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(metrics[2], SnapshotMetric.morningScore);
    expect(find.text('MORNING'), findsOneWidget);
    expect(find.text('RHR'), findsNothing);
  });

  test('ring metric keys parse with per-slot defaults', () {
    expect(parseHomeRingMetrics(null), kDefaultHomeRingMetrics);
    expect(
      parseHomeRingMetrics(['logs', 'nope']),
      [SnapshotMetric.logs, SnapshotMetric.sleepHours,
        SnapshotMetric.restingHeartRate],
    );
    expect(homeRingText(SnapshotMetric.sleepHours, const HomeRingValue(6.98)),
        '6h 59');
    expect(homeRingText(SnapshotMetric.calories, const HomeRingValue(1450)),
        '1,450');
    expect(homeRingText(SnapshotMetric.restingHeartRate,
        const HomeRingValue(null)), '--');
  });
}
