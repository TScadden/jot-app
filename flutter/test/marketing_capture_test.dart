// Marketing capture harness (Dec 26, 2026) — renders the REAL
// 100339 screens (Home, Quick Log, Heart, Tools, Battery) from the
// widget tree with purely fictional fixture data, following the
// repo's existing capture precedents (heart_redesign_capture_test,
// log_polish_capture_test, tools_bento_capture_test,
// badges_capture_test, PR #414's key-metrics capture).
//
// Runs only when MARKETING_CAPTURE_OUT is set; skipped otherwise,
// so the normal suite is unaffected. No native build, no device,
// no real account data: every value below is invented for a
// fictional user ("Alex", alex@example.invalid).
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/heart/heart_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'test_helpers.dart';

const _owner = 'alex@example.invalid';

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Fictional Health Connect: a watch-like day of heart samples.
class _FakeHc extends HealthConnectService {
  _FakeHc(this.samples);
  final List<HrSample> samples;

  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: true,
        grantedPermissions: HealthConnectService.requiredPermissions,
        bridgeErrorCode: null,
        stepsProbe: null,
        persistedConnected: true,
      );

  @override
  Future<bool> hasPersistedConnection() async => true;

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome({
    required int startMs,
    required int endMs,
  }) async =>
      HcReadOutcome(
        value:
            samples.where((x) => x.timeMs >= startMs && x.timeMs < endMs).toList(),
      );

  @override
  Future<HcReadOutcome<List<HrMinuteBucket>>> readHrMinuteAggregates({
    required int startMs,
    required int endMs,
  }) async =>
      const HcReadOutcome(value: []);
}

/// A plausible fictional day: quiet night, active afternoon, a few
/// short spikes (same generator shape as the Heart capture precedent).
List<HrSample> _fictionalDay(DateTime day) {
  final rnd = math.Random(11);
  final start = DateTime(day.year, day.month, day.day);
  final spikes = <int, int>{
    9 * 60 + 40: 128,
    12 * 60 + 20: 136,
    15 * 60 + 5: 124,
    17 * 60 + 45: 118,
    19 * 60 + 30: 131,
  };
  final out = <HrSample>[];
  for (var m = 0; m < 24 * 60; m++) {
    final h = m / 60;
    var base = h < 7 ? 55.0 : (h < 9 ? 65.0 : 74.0);
    base += rnd.nextDouble() * 9 - 4;
    var bpm = base;
    for (final e in spikes.entries) {
      final d = (m - e.key).abs();
      if (d <= 4) bpm = math.max(bpm, e.value - d * 8.0);
    }
    out.add(HrSample(
      timeMs: start.add(Duration(minutes: m)).millisecondsSinceEpoch,
      bpm: bpm.round(),
    ));
  }
  return out;
}

/// Repository fake: the weekly snapshot and today's vitals resolve
/// immediately with fictional values, so Home paints its populated
/// state (the real repository's loads time out at 30 s of fake time
/// when the platform channels behind them never answer).
class _FakeRepo extends HealthRepository {
  _FakeRepo({required super.hc, required super.backend});

  WeeklySnapshotMetricData _week(SnapshotMetric metric) {
    final now = DateTime.now();
    final (values, text) = switch (metric) {
      SnapshotMetric.sleepHours => (
          [7.2, 6.8, 7.6, 7.0, 7.9, 7.4, 7.5],
          'avg 7.3 h'
        ),
      SnapshotMetric.restingHeartRate => (
          [59.0, 61.0, 58.0, 60.0, 59.0, 57.0, 59.0],
          'avg 59 bpm'
        ),
      SnapshotMetric.hrSpikes => (
          [14.0, 22.0, 18.0, 26.0, 12.0, 19.0, 16.0],
          '127 this week'
        ),
      _ => ([59.0, 61.0, 58.0, 60.0, 59.0, 57.0, 59.0], 'avg 59 bpm'),
    };
    const labels = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return WeeklySnapshotMetricData(
      metric: metric,
      points: [
        for (var i = 0; i < 7; i++)
          DailySnapshotPoint(
            dateStr: _ds(now.subtract(Duration(days: 6 - i))),
            dayLabel:
                labels[now.subtract(Duration(days: 6 - i)).weekday - 1],
            value: values[i],
          ),
      ],
      averageOrTotalText: text,
      lastSyncedAt: now,
    );
  }

  @override
  Future<WeeklySnapshotMetricData> loadHomeSnapshot(SnapshotMetric metric,
          {String? owner}) async =>
      _week(metric);

  @override
  WeeklySnapshotMetricData? peekLocalSnapshot(SnapshotMetric metric,
          {String? owner}) =>
      _week(metric);

  @override
  Future<TodayVitals> loadTodayVitals({
    required HcAvailability snapshot,
    String? sessionEmail,
  }) async =>
      const TodayVitals(
        heartRate: 72,
        activeCalories: 320,
        sleepMinutes: 452,
        logCountToday: 5,
      );
}

TabsBackend _fictionalBackend() {
  final store = FakeSessionStore()
    ..token = 'capture-token'
    ..email = _owner;
  final now = DateTime.now();
  DateTime at(int daysAgo, int h, int m) =>
      DateTime(now.year, now.month, now.day - daysAgo, h, m);
  Map<String, dynamic> e(int id, String body, int categoryId, DateTime when,
          {String chips = '[]'}) =>
      {
        'id': '$id',
        'body': body,
        'categoryId': '$categoryId',
        'timestamp': '${when.millisecondsSinceEpoch}',
        'chips': chips,
      };
  final entries = [
    e(1, 'Feeling: 4/5 Today', 6, at(0, 8, 5), chips: '["Daily Ranking"]'),
    e(2, 'Took Vitamin D', 4, at(0, 8, 10)),
    e(3, 'Morning walk · 25 min', 5, at(0, 9, 30),
        chips: '["Health Connect"]'),
    e(4, 'Mild headache', 1, at(0, 13, 15), chips: '["Headache"]'),
    e(5, 'Drank a glass of water', 7, at(0, 14, 2)),
    e(6, 'Afternoon nap · 40 min', 6, at(1, 15, 20)),
    e(7, 'Stretching routine', 5, at(1, 18, 45)),
    e(8, 'Feeling: 3/5 Today', 6, at(2, 8, 12), chips: '["Daily Ranking"]'),
  ];
  const categories = <Map<String, dynamic>>[
    {'id': 4, 'name': 'Medication', 'colorHex': '#4ECDC4', 'sortOrder': 0},
    {'id': 1, 'name': 'Symptoms', 'colorHex': '#FF6B6B', 'sortOrder': 1},
    {'id': 2, 'name': 'Mood & Energy', 'colorHex': '#FFD93D', 'sortOrder': 2},
    {'id': 5, 'name': 'Goals & Habits', 'colorHex': '#4D8EFF', 'sortOrder': 3},
    {'id': 6, 'name': 'Sleep', 'colorHex': '#A66BFF', 'sortOrder': 4},
    {'id': 7, 'name': 'General', 'colorHex': '#9A9AA3', 'sortOrder': 5},
  ];
  final todayStr = _ds(now);
  final client = MockClient((request) async {
    if (request.url.path == '/api/habits') {
      return http.Response(
        jsonEncode({
          'habits': [
            {
              'id': 'h1',
              'title': 'Walk 20 min',
              'logs': [todayStr],
              'target_time': 'Anytime',
              'color': '#4D8EFF',
            },
            {
              'id': 'h2',
              'title': 'No soda',
              'logs': [todayStr],
              'target_time': 'Anytime',
              'color': '#4ECDC4',
            },
            {
              'id': 'h3',
              'title': 'Stretch',
              'logs': <String>[],
              'target_time': 'Evening',
              'color': '#FFD93D',
            },
          ],
        }),
        200,
      );
    }
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': entries,
          'categories': categories,
          'profile': <String, dynamic>{'name': 'Alex'},
          'isUnlimited': true,
          'isAdmin': false,
        }),
        200,
      );
    }
    return http.Response('{}', 200);
  });
  return TabsBackend(client: client, sessionStore: store);
}

WeatherApiClient _fictionalWeather() => WeatherApiClient(
      client: MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
              '{"city":"Cedar Falls","loc":"42.5349,-92.4453","country":"US"}',
              200);
        }
        return http.Response('not found', 404);
      }),
    );

void main() {
  final outPath = Platform.environment['MARKETING_CAPTURE_OUT'];
  final skip = outPath == null;
  final rootKey = GlobalKey();

  Future<void> loadFonts(WidgetTester tester) async {
    await tester.runAsync(() async {
      // The app's real bundled families (pubspec fonts:) — loading
      // them is what keeps numerals and chart labels from rendering
      // as test-renderer blocks.
      final families = <String, List<String>>{
        'Nunito': ['assets/fonts/Nunito-Variable.ttf'],
        'Anton': ['assets/fonts/Anton-Regular.ttf'],
        'Montserrat': [
          'assets/fonts/Montserrat-Regular.ttf',
          'assets/fonts/Montserrat-Bold.ttf',
          'assets/fonts/Montserrat-ExtraBold.ttf',
        ],
        'Roboto': [
          'assets/fonts/Roboto-Regular.ttf',
          'assets/fonts/Roboto-Bold.ttf',
        ],
      };
      for (final entry in families.entries) {
        final loader = FontLoader(entry.key);
        for (final asset in entry.value) {
          loader.addFont(rootBundle.load(asset));
        }
        await loader.load();
      }
      final candidates = <String>[
        if (Platform.environment['MATERIAL_ICONS_OTF'] != null)
          Platform.environment['MATERIAL_ICONS_OTF']!,
        '${Platform.environment['HOME']}/workspace/toolchain/flutter-sdk/bin/'
            'cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
      ];
      for (final p in candidates) {
        final f = File(p);
        if (await f.exists()) {
          final bytes = await f.readAsBytes();
          final l = FontLoader('MaterialIcons');
          l.addFont(Future.value(ByteData.view(bytes.buffer)));
          await l.load();
          break;
        }
      }
    });
  }

  Future<void> capture(WidgetTester tester, String name) async {
    final b =
        rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final img = await b.toImage(pixelRatio: 2.0);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      await Directory(outPath!).create(recursive: true);
      await File('$outPath/$name.png').writeAsBytes(bd!.buffer.asUint8List());
    });
  }

  Widget host(Widget child, {DockTab? dock}) => RepaintBoundary(
        key: rootKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: notelDarkTheme(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              devicePixelRatio: 3,
              padding: EdgeInsets.only(top: 24),
              disableAnimations: true,
            ),
            child: TickerMode(
              enabled: false,
              child: Stack(
                children: [
                  child,
                  if (dock != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: NavDock(selected: dock, onSelect: (_) {}),
                    ),
                ],
              ),
            ),
          ),
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void useViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
  }

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final yesterday = today.subtract(const Duration(days: 1));

  Future<void> homeCapture(WidgetTester tester) async {
    await loadFonts(tester);
    useViewport(tester);
    TabsBackend.debugResetSharedCaches();
    HomeDataCache.instance.debugReset();
    HeartDataCache.instance.debugReset();

    // Fictional history: 28 steady baseline days, then a livelier
    // recent week, scored by the real engine.
    final disk = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    store.bindToAccount(_owner);
    final days = <DailyBiometrics>[];
    for (var i = 35; i >= 8; i--) {
      final d = today.subtract(Duration(days: i));
      days.add(DailyBiometrics(
        date: _ds(d),
        restingHrBpm: 60,
        hrvRmssdMs: 50,
        sleepMinutes: 440,
      ));
    }
    final recentRhr = [58, 61, 59, 62, 57, 60, 59];
    final recentHrv = [55.0, 48.0, 52.0, 46.0, 58.0, 51.0, 54.0];
    final recentSleep = [455, 430, 470, 415, 480, 445, 460];
    final recentSpikes = [14, 22, 18, 26, 12, 19, 16];
    for (var i = 7; i >= 1; i--) {
      final d = today.subtract(Duration(days: i));
      days.add(DailyBiometrics(
        date: _ds(d),
        restingHrBpm: recentRhr[7 - i],
        hrvRmssdMs: recentHrv[7 - i],
        sleepMinutes: recentSleep[7 - i],
        spikeCount: recentSpikes[7 - i],
      ));
    }
    days.add(DailyBiometrics(
      date: _ds(today),
      restingHrBpm: 59,
      hrvRmssdMs: 54,
      sleepMinutes: 452,
      spikeCount: 16,
    ));
    await store.mergeRefresh(days);
    await DailyScoreEngine(store: store).computeMissingScores();

    // Battery store seeded the way the battery widget tests seed
    // it: a full calibration week of finalized fictional days.
    final batteryDisk = <String, String>{};
    final battery = EnergyBatteryStore.testInstance();
    battery.debugSetStore(
      read: (k) async => batteryDisk[k],
      write: (k, v) async => batteryDisk[k] = v,
      delete: (k) async => batteryDisk.remove(k),
    );
    await battery.warmFromDisk(currentEmail: _owner);
    final stamp = battery.ownerStamp;
    final todayDate = batteryCalendarDate(_ds(today));
    for (var i = 1; i <= CALIBRATION_VALID_DAYS; i++) {
      final date = batteryDateKey(todayDate.subtract(Duration(days: i)));
      final dayMs = DateTime.parse(date).millisecondsSinceEpoch;
      await battery.finalizeDay(
        BatteryDaySummary(
          date: date,
          rhrBaselineUsed: 59,
          tHigh: 94,
          tPeak: 114,
          b0InForce: 52,
          startPercent: 82,
          hold: BatteryHold.none,
          scoreValue: 71,
          legsPresent: 3,
          startTimestampMs: dayMs,
          euSpent: 38,
          zoneMinutesRest: 380,
          zoneMinutesSteady: 120,
          zoneMinutesHigh: 24,
          zoneMinutesPeak: 6,
          endRemainingPercent: 44,
          crashFlag: false,
          calibrationValidFlag: true,
          computedAtMs: dayMs,
        ),
        stamp: stamp,
      );
    }
    await battery.updateCalibration(asOfDate: _ds(today), stamp: stamp);


    await tester.pumpWidget(host(
      HomeScreen(
        email: _owner,
        weatherApi: _fictionalWeather(),
        healthConnectService: _FakeHc(_fictionalDay(today)),
        healthRepository: _FakeRepo(
          hc: _FakeHc(_fictionalDay(today)),
          backend: _fictionalBackend(),
        ),
        healthHistoryStore: store,
        energyBatteryStore: battery,
        tabsBackend: _fictionalBackend(),
        dailyScoreSnapshotCapture: ({bool force = false}) async => false,
      ),
      dock: DockTab.home,
    ));
    await settle(tester);
    // Let every load timeout in Home's fixture-starved chains fire
    // (20 s / 2 min Future.timeouts) so the screen reaches its
    // settled state and no timer is left pending at teardown.
    for (var i = 0; i < 26; i++) {
      await tester.pump(const Duration(seconds: 5));
    }
    await capture(tester, 'home');
    // Unmount inside the test so dispose-path timers are created
    // (and can be flushed) here, not after the body returns.
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 5));
    }
  }

  testWidgets('capture Home', (tester) async {
    await homeCapture(tester);
  }, skip: skip);

  testWidgets('capture Quick Log', (tester) async {
    await loadFonts(tester);
    useViewport(tester);
    TabsBackend.debugResetSharedCaches();
    QuickLogCache.instance.debugReset();
    LogEntryOutbox.instance.debugReset();
    final disk = <String, String>{};
    LogEntryOutbox.instance.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    await tester.pumpWidget(host(
      QuickLogScreen(backend: _fictionalBackend()),
      dock: DockTab.quickLog,
    ));
    await settle(tester);
    await capture(tester, 'quick_log');
  }, skip: skip);

  testWidgets('capture Heart', (tester) async {
    await loadFonts(tester);
    useViewport(tester);
    HeartDataCache.instance.debugReset();
    final samples = _fictionalDay(yesterday);
    final values = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => values[k],
      write: (k, v) async => values[k] = v,
      delete: (k) async => values.remove(k),
    );
    store.bindToAccount(_owner);
    final dayMap = <String, String>{};
    String? idx;
    final series = HeartDaySeriesStore.testInstance();
    series.debugSetIO(
      readDay: (d) async => dayMap[d],
      writeDay: (d, j) async => dayMap[d] = j,
      deleteDay: (d) async => dayMap.remove(d),
      readIndex: () async => idx,
      writeIndex: (j) async => idx = j,
    );
    await series.writeDay(
      dateStr: _ds(yesterday),
      samples: samples,
      coveredThroughMs: today.millisecondsSinceEpoch,
      complete: true,
      ownerEmail: _owner,
    );
    await tester.pumpWidget(host(
      HeartScreen(
        email: _owner,
        healthConnectService: _FakeHc(samples),
        cache: HeartDataCache.instance,
        historyStore: store,
        seriesStore: series,
        initialDate: yesterday,
        staleCaptureTrigger: () async => false,
      ),
      dock: DockTab.heart,
    ));
    await settle(tester);
    await capture(tester, 'heart');
  }, skip: skip);

  testWidgets('capture Tools', (tester) async {
    await loadFonts(tester);
    useViewport(tester);
    final map = <String, String>{};
    final orderStore = ToolOrderStore()
      ..debugSetIO(
        read: (k) async => map[k],
        write: (k, v) async => map[k] = v,
      );
    Map<String, ToolLive> live() => {
          'habits': const ToolLive(
            value: '3',
            unit: '/5',
            caption: 'done today',
            items: [
              ToolLiveItem('Walk 20 min', true),
              ToolLiveItem('No soda', true),
              ToolLiveItem('Stretch', false),
            ],
          ),
          'water': const ToolLive(
              value: '40', unit: ' / 64 fl oz', caption: 'today', fill: 0.62),
          'blood_pressure': const ToolLive(value: '118/76', caption: '7:40 AM'),
          'runs': const ToolLive(
            value: '3.1',
            unit: ' mi',
            caption: 'Tue · 148 bpm',
            spark: [120, 128, 126, 140, 136, 150, 146, 158, 152],
          ),
        };
    await tester.pumpWidget(host(
      ToolsScreen(
        orderStore: orderStore,
        liveLoader: () async => live(),
        membershipReader: () async => {'isUnlimited': true},
      ),
      dock: DockTab.tools,
    ));
    await settle(tester);
    await capture(tester, 'tools');
  }, skip: skip);

  testWidgets('capture Battery', (tester) async {
    await loadFonts(tester);
    useViewport(tester);
    await tester.pumpWidget(host(
      const EnergyBatteryScreen(
        data: BatteryBreakdownData(
          remainingPercent: 64,
          startPercent: 88,
          spentPercent: 24,
          pace: BatteryPace.onPace,
          paceTickPercent: 58,
          zoneMinutesRest: 305,
          zoneMinutesSteady: 152,
          zoneMinutesHigh: 38,
          zoneMinutesPeak: 7,
          sentence:
              'A steady day so far. Most of your time sits in the rest and steady zones.',
        ),
      ),
    ));
    await settle(tester);
    await capture(tester, 'battery');
  }, skip: skip);
}
