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
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'test_helpers.dart';

/// Home QC capture (Nov 29, 2026): the Home top region in Dark
/// and Light themes after (a) the UXPeak item 2 revert — the
/// Daily Score is back in the corner band at 54dp and OFF the
/// Today Summary card face — and (b) the Light-mode Home
/// background fix: Home's page background reads the active
/// palette, so a persisted dev background override (every preset
/// is a dark color, set on the founder's device) can no longer
/// pin Home black in Light while the cards go light. To prove
/// (b) this harness sets that override for the whole run; the
/// Dark captures must look exactly as they did before the fix.
///
/// Output dir: $UXPEAK_CAPTURE_OUT, default
/// ~/workspace/build-uxpeak-fixes/qc. Frames are full-height
/// (@ DPR 3.0) at 360dp (Dark + Light) and 390dp (Light).
///
/// Fixture mirrors home_redesign_capture_test: score 73, streak
/// 18, vitals via the fake HC, a cache-seeded two-item plan. The
/// Bandit slot renders its still path in the harness.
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

  testWidgets('capture Home top region, dark + light at 360/390dp', (
    tester,
  ) async {
    // Founder-device simulation for the Light-background fix:
    // a persisted dev background override (dark) is in effect
    // for every capture below. Home must ignore it for its page
    // background and follow the active palette instead.
    NotelColors.backgroundOverride = NotelColors.defaultBackground;
    final outDir = Directory(
      Platform.environment['UXPEAK_CAPTURE_OUT'] ??
          '${Platform.environment['HOME']}/workspace/build-uxpeak-fixes/qc',
    );
    outDir.createSync(recursive: true);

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
          '${Platform.environment['HOME']}/workspace/tools/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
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
      ('home_top_360_dark', Brightness.dark, 1080.0),
      ('home_top_360_light', Brightness.light, 1080.0),
      ('home_top_390_light', Brightness.light, 1170.0),
    ]) {
      tester.view.physicalSize = Size(widthPx, 2400);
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
      // Item 2 revert: the score face is back in the corner band
      // at 54dp; the Today Summary card face carries NO score.
      final face = find.byType(DailyScoreFace);
      expect(face, findsOneWidget);
      expect(
        find.descendant(of: find.byType(TodaySummaryCard), matching: face),
        findsNothing,
      );
      expect(find.byType(HomeStreakStack), findsOneWidget);
      final faceRect = tester.getRect(face);
      final cardRect = tester.getRect(find.byType(TodaySummaryCard));
      expect(
        faceRect.top,
        lessThan(cardRect.top),
        reason: 'score face in the band, above the card in $name',
      );
      expect(faceRect.width, 54);
      expect(faceRect.height, 54);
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
}
