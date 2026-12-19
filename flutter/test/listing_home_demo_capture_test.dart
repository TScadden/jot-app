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
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart'
    show historyDateStr;
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';

import 'test_helpers.dart';

/// Home redesign — visual capture harness (modeled on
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
/// Output dir: $HOME_REDESIGN_CAPTURE_OUT, default
/// ~/workspace/jotapp-home-redesign/captures.
///
/// Note: the Bandit slot renders its still path here —
/// video_player cannot initialize inside the widget-test
/// harness (the slot's FLUTTER_TEST gate), so the frames show
/// the approved mascot figure where the reading loop plays on
/// device.

const _demoOwner = 'screenshot-demo@example.com';
int _dayTimeMs(String date, int hour) => DateTime.parse(date).add(Duration(hours: hour)).millisecondsSinceEpoch;
BatteryDaySummary _validDaySummary(
  String date, {
  double euSpent = 50,
  double b0 = 50,
  int startPercent = 75,
  double remaining = 25,
  bool crash = false,
}) => BatteryDaySummary(
  date: date,
  rhrBaselineUsed: 62,
  tHigh: 92,
  tPeak: 112,
  b0InForce: b0,
  startPercent: startPercent,
  hold: BatteryHold.none,
  scoreValue: 65,
  legsPresent: 3,
  startTimestampMs: _dayTimeMs(date, 7),
  euSpent: euSpent,
  zoneMinutesRest: 400,
  zoneMinutesSteady: 100,
  zoneMinutesHigh: 0,
  zoneMinutesPeak: 0,
  endRemainingPercent: remaining,
  crashFlag: crash,
  calibrationValidFlag: true,
  computedAtMs: _dayTimeMs(date, 23),
);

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
    return [
      for (var i = 6; i >= 0; i--)
        (date: historyDateStr(DateTime.now().subtract(Duration(days: i))), mins: [474,435,462,420,486,450,510][6-i], deep: 74),
    ];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async => [for (var i=6;i>=0;i--) (date:historyDateStr(DateTime.now().subtract(Duration(days:i))), bpm:59+i%3)];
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

MockClient _mockBackend({required bool checked}) {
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
            'medications': jsonEncode([
            {'id':'demo-med-a','name':'Morning medication','dose':'','isPresent':true},
            {'id':'demo-med-b','name':'Afternoon medication','dose':'','isPresent':true},
            {'id':'demo-med-c','name':'Evening medication','dose':'','isPresent':true},
          ]),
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

  testWidgets('capture the redesigned Home frames', (tester) async {
    final outDir = Directory(
      Platform.environment['HOME_REDESIGN_CAPTURE_OUT'] ??
          '${Platform.environment['HOME']}/workspace/jotapp-home-redesign/captures',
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

    final battery = EnergyBatteryStore.testInstance();
    battery.debugSetStore(read: read, write: write, delete: delete);
    await battery.warmFromDisk(currentEmail: _demoOwner);
    final stamp = battery.ownerStamp;
    for (var i=1;i<=CALIBRATION_VALID_DAYS;i++) {
      final d=batteryDateKey(batteryCalendarDate(today).subtract(Duration(days:i)));
      await battery.finalizeDay(_validDaySummary(d), stamp:stamp);
    }
    await battery.updateCalibration(asOfDate:today,stamp:stamp);
    await battery.finalizeDay(_validDaySummary(today,startPercent:88,remaining:68,euSpent:10),stamp:stamp);

    // Plan seed through the card's own cache fallback (the card's
    // default backend has no session in the harness, so its pull
    // fails honestly and the seed stands — the production
    // offline path, as in the blackglass harness).
    final summaryCache = TodaySummaryCache.instance;
    summaryCache.debugSetStore(read: read, write: write, delete: delete);
    summaryCache.debugReset();
    await summaryCache.save(
      email: _demoOwner,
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
          '${Platform.environment['MATERIAL_ICONS_OTF']}',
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
        sessionStore: (FakeSessionStore()..token = 'tok'..email = _demoOwner),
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
                email: _demoOwner,
                energyBatteryStore: battery,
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
    await pumpHome(checked: true);
    if (find.byType(BadgeUnlockDialog).evaluate().isNotEmpty) {
      await tester.tap(find.descendant(
        of: find.byType(BadgeUnlockDialog), matching: find.text('Done')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }
    expect(find.byType(BadgeUnlockDialog), findsNothing);
    await capture('home_demo', 1170, 2532);
    // Drain the score chain so no bounded-read timer is left
    // pending at teardown.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(seconds: 31));
  });
}
