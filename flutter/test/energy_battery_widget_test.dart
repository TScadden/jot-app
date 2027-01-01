import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart' show kHcCoverageTypes;
import 'package:tabs_lab/src/data/hc_coverage_store.dart' show HcCoverageStore;
import 'package:tabs_lab/src/data/health_connect_service.dart'
    show HcReadOutcome, HealthConnectService, HrWindowLedger;
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/health_history_queries.dart'
    show historyDateStr;
import 'package:tabs_lab/src/data/health_history_store.dart'
    show DailyBiometrics, HealthHistoryStore;
import 'package:tabs_lab/src/data/health_history_sync.dart'
    show HealthHistorySync;
import 'package:tabs_lab/src/data/heart_day_series_store.dart'
    show HeartDaySeriesStore;
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/features/home/home_mock_widgets.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';

const _trackKey = ValueKey('energy-battery-glyph-track');
const _fillKey = ValueKey('energy-battery-glyph-fill');
const _stripKey = ValueKey('energy-battery-zone-strip');
const _sentence = 'You spent most of the day in Rest.';

final _stack = find.byType(EnergyBatteryStack, skipOffstage: false);
final _screen = find.byType(EnergyBatteryScreen, skipOffstage: false);

Finder _inside(Finder root, Finder leaf) =>
    find.descendant(of: root, matching: leaf, skipOffstage: false);

Finder _keyInside(Finder root, Key key) =>
    _inside(root, find.byKey(key, skipOffstage: false));

/// Home mock redesign (Dec 18, 2026): Home shows the energy battery
/// as the BATTERY tile (a glyph plus a one-line detail such as
/// "64% battery"), not the full [EnergyBatteryStack]. Home tests
/// find the battery through the tile.
final _homeBattery =
    find.byKey(const ValueKey('home_battery_tile'), skipOffstage: false);

Finder _homeBatteryPercent() => _inside(
  _homeBattery,
  find.textContaining('%', findRichText: true, skipOffstage: false),
);

Finder _stackPercent() => _inside(
  _stack,
  find.textContaining('%', findRichText: true, skipOffstage: false),
);

double _area(Size size) => size.width * size.height;

Future<void> _pumpStack(WidgetTester tester, BatteryStackState state) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(child: EnergyBatteryStack(state: state)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// Home's first body band keeps the score face in the 62 dp right slot.
// Add the battery directly below that face in the same slot.
Widget _homeBand(BatteryStackState state) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggeredEntrance(
            index: 0,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(width: 62, height: 34),
                      const Expanded(child: SizedBox(height: 34)),
                      SizedBox(
                        width: 62,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 62,
                              child: Semantics(
                                button: true,
                                child: InkWell(
                                  onTap: () {},
                                  borderRadius: BorderRadius.circular(12),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minWidth: 48,
                                      minHeight: 48,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      child: DailyScoreFace(
                                        score: 81,
                                        size: 54,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            EnergyBatteryStack(state: state),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 62),
                      child: const SizedBox(height: 34),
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
);

final _summary = BatteryDaySummary(
  date: '2026-12-15',
  rhrBaselineUsed: 62,
  tHigh: 92,
  tPeak: 112,
  b0InForce: 306.25,
  startPercent: 75,
  hold: BatteryHold.none,
  scoreValue: 62,
  legsPresent: 3,
  startTimestampMs: 1797346800000,
  euSpent: 98,
  zoneMinutesRest: 492,
  zoneMinutesSteady: 160,
  zoneMinutesHigh: 34,
  zoneMinutesPeak: 12,
  endRemainingPercent: 43,
  crashFlag: false,
  calibrationValidFlag: true,
  computedAtMs: 1797408000000,
  version: 'energy_battery_v1',
);

Future<void> _pumpBreakdown(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      home: EnergyBatteryScreen(
        data: BatteryBreakdownData.fromSummary(
          _summary,
          pace: BatteryPace.ahead,
          sentence: _sentence,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('w1 Home stack', () {
    testWidgets('active shows remaining percent and fills to that fraction', (
      tester,
    ) async {
      for (final remaining in [43.0, 18.0]) {
        await _pumpStack(
          tester,
          BatteryStackState.active(remainingPercent: remaining),
        );
        expect(
          _inside(
            _stack,
            find.text('${remaining.toInt()}%', findRichText: true),
          ),
          findsOneWidget,
        );
        expect(_stackPercent(), findsOneWidget);

        final track = tester.getSize(_keyInside(_stack, _trackKey));
        final fill = tester.getSize(_keyInside(_stack, _fillKey));
        expect(_area(track), greaterThan(0));
        expect(_area(fill) / _area(track), closeTo(remaining / 100, 0.01));
      }
    });

    testWidgets('learning shows its day and the named calibration total', (
      tester,
    ) async {
      for (final validDays in [0, CALIBRATION_VALID_DAYS - 1]) {
        await _pumpStack(
          tester,
          BatteryStackState.learning(validDays: validDays),
        );
        expect(
          _inside(
            _stack,
            find.text('Day ${validDays + 1} of $CALIBRATION_VALID_DAYS'),
          ),
          findsOneWidget,
        );
        expect(_stackPercent(), findsNothing);
      }
    });

    testWidgets('pre-start keeps the glyph and has no percent in its subtree', (
      tester,
    ) async {
      await _pumpStack(tester, BatteryStackState.preStart());
      expect(
        tester.getSize(_keyInside(_stack, _trackKey)).height,
        greaterThan(0),
      );
      expect(_stackPercent(), findsNothing);
    });

    testWidgets(
      'no-data shows an empty glyph without a percent or day counter',
      (tester) async {
        await _pumpStack(tester, BatteryStackState.noData());
        expect(
          tester.getSize(_keyInside(_stack, _trackKey)).height,
          greaterThan(0),
        );
        final fill = _keyInside(_stack, _fillKey);
        if (fill.evaluate().isNotEmpty) {
          expect(_area(tester.getSize(fill)), 0);
        }
        expect(_stackPercent(), findsNothing);
        expect(
          _inside(_stack, find.textContaining(RegExp(r'Day \d+ of'))),
          findsNothing,
        );
      },
    );

    testWidgets(
      'battery stack and Daily Score disc share the Home center axis',
      (tester) async {
        await tester.pumpWidget(
          _homeBand(BatteryStackState.active(remainingPercent: 43)),
        );
        await tester.pumpAndSettle();

        final face = find.byType(DailyScoreFace);
        final disc = _inside(face, find.byType(CustomPaint));
        expect(tester.getSize(disc), const Size(54, 54));
        expect(
          tester.getCenter(_stack).dx,
          closeTo(tester.getCenter(disc).dx, 0.01),
        );
        expect(
          tester.getCenter(_stack).dy,
          greaterThan(tester.getCenter(disc).dy),
        );
      },
    );
  });

  testWidgets('Spent uses a Unicode minus only for rounded overage above 100%',
      (tester) async {
    for (final (spent, expected) in <(double?, String)>[
      (null, '0%'),
      (0, '0%'),
      (32.49, '32%'),
      (32.5, '33%'),
      (95, '95%'),
      (99.49, '99%'),
      (99.5, '100%'),
      (100, '100%'),
      (100.01, '100%'),
      (100.49, '100%'),
      (100.5, '−1%'),
      (105, '−5%'),
      (120, '−20%'),
      (127, '−27%'),
      (127.49, '−27%'),
      (127.5, '−28%'),
    ]) {
      final data = BatteryBreakdownData(
        remainingPercent: 90.0 - (spent ?? 0.0),
        startPercent: 90,
        spentPercent: spent,
        pace: BatteryPace.behind,
        zoneMinutesRest: 60,
        zoneMinutesSteady: 10,
        zoneMinutesHigh: 5,
        zoneMinutesPeak: 0,
        sentence: _sentence,
      );
      await tester.pumpWidget(MaterialApp(
        home: EnergyBatteryScreen(data: data),
      ));
      await tester.pumpAndSettle();
      final figure = _keyInside(_screen, EnergyBatteryScreen.spentKey);
      expect(_inside(figure, find.text('Spent')), findsOneWidget);
      expect(_inside(figure, find.text(expected, findRichText: true)),
          findsOneWidget, reason: 'raw spent = $spent');
      expect(_inside(figure, find.text('−0%', findRichText: true)),
          findsNothing);
      expect(tester.widget<EnergyBatteryScreen>(_screen).data.spentPercent,
          spent, reason: 'display formatting must not mutate raw spending');
      expect(_inside(_keyInside(_screen, EnergyBatteryScreen.startedKey),
          find.text('90%', findRichText: true)), findsOneWidget);
      expect(_inside(_keyInside(_screen, EnergyBatteryScreen.paceKey),
          find.text('Behind')), findsOneWidget);
    }
  });

  testWidgets(
    'w2 breakdown shows the exact figures, zones and text inventory',
    (tester) async {
      await _pumpBreakdown(tester);

      for (final (id, label, value) in [
        ('started', 'Started', '75%'),
        ('spent', 'Spent', '32%'),
        ('pace', 'Pace', 'Ahead'),
      ]) {
        final figure = _keyInside(_screen, ValueKey('energy-battery-$id'));
        expect(_inside(figure, find.text(label)), findsOneWidget);
        expect(
          _inside(figure, find.text(value, findRichText: true)),
          findsOneWidget,
        );
      }

      final strip = _keyInside(_screen, _stripKey);
      final stripWidth = tester.getSize(strip).width;
      expect(stripWidth, greaterThan(0));
      var segmentWidthSum = 0.0;
      for (final (zone, name, minutes, formatted) in [
        ('rest', 'Rest', 492, '8h 12m'),
        ('steady', 'Steady', 160, '2h 40m'),
        ('high', 'High', 34, '34m'),
        ('peak', 'Peak', 12, '12m'),
      ]) {
        final segment = _keyInside(
          strip,
          ValueKey('energy-battery-zone-$zone'),
        );
        final width = tester.getSize(segment).width;
        expect(width, greaterThan(0));
        expect(width / stripWidth, closeTo(minutes / 698, 0.003), reason: zone);
        segmentWidthSum += width;

        final legend = _keyInside(
          _screen,
          ValueKey('energy-battery-legend-$zone'),
        );
        expect(_inside(legend, find.text(name)), findsOneWidget);
        expect(_inside(legend, find.text(formatted)), findsOneWidget);
      }
      expect(segmentWidthSum, closeTo(stripWidth, 1.0));

      final textWidgets = tester.widgetList<Text>(
        _inside(_screen, find.byType(Text, skipOffstage: false)),
      );
      expect(
        textWidgets.map((text) => text.data ?? text.textSpan!.toPlainText()),
        unorderedEquals(const [
          '43%',
          'Started',
          'Spent',
          'Pace',
          'Ahead',
          'Rest',
          'Steady',
          'High',
          'Peak',
          '8h 12m',
          '2h 40m',
          '34m',
          '12m',
          _sentence,
        ]),
      );
    },
  );

  group('group 1 Home-to-breakdown score-existence gate', () {
    const owner = 'owner@example.com';

    WeatherApiClient makeWeatherApi() => WeatherApiClient(
      client: MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
            200,
          );
        }
        return http.Response(
          '{"current":{"temperature_2m":55.0,"weather_code":2,"is_day":1}}',
          200,
        );
      }),
    );

    Future<bool> instantSnapshot({bool force = false}) async => true;

    Future<EnergyBatteryStore> makeBatteryStore({
      required String today,
      int calibrationDays = CALIBRATION_VALID_DAYS,
      Map<String, String>? sharedDisk,
    }) async {
      final disk = sharedDisk ?? <String, String>{};
      final store = EnergyBatteryStore.testInstance();
      store.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );
      await store.warmFromDisk(currentEmail: owner);
      final stamp = store.ownerStamp;
      final todayDate = batteryCalendarDate(today);
      for (var i = 1; i <= calibrationDays; i++) {
        final date = batteryDateKey(todayDate.subtract(Duration(days: i)));
        final dayMs = DateTime.parse(date).millisecondsSinceEpoch;
        await store.finalizeDay(
          BatteryDaySummary(
            date: date,
            rhrBaselineUsed: 62,
            tHigh: 92,
            tPeak: 112,
            b0InForce: 50,
            startPercent: 75,
            hold: BatteryHold.none,
            scoreValue: 65,
            legsPresent: 3,
            startTimestampMs: dayMs,
            euSpent: 50,
            zoneMinutesRest: 400,
            zoneMinutesSteady: 100,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: 25,
            crashFlag: false,
            calibrationValidFlag: true,
            computedAtMs: dayMs,
          ),
          stamp: stamp,
        );
      }
      await store.updateCalibration(asOfDate: today, stamp: stamp);
      return store;
    }

    Future<HealthHistoryStore> makeHistoryStore({
      required String today,
      DailyBiometrics? todayRow,
      int? landedScore,
      int? landedSleep,
      int? landedHrv,
      int? landedRhr,
    }) async {
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );
      await store.warmFromDisk(currentEmail: owner);
      final todayDate = batteryCalendarDate(today);
      final rows = <DailyBiometrics>[
        for (var i = 28; i >= 1; i--)
          DailyBiometrics(
            date: batteryDateKey(todayDate.subtract(Duration(days: i))),
            restingHrBpm: 62,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
          ),
        ?todayRow,
      ];
      await store.mergeCaptureLeg(
        rows,
        stamp: store.ownerStamp,
        obtainedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (landedScore != null) {
        final persisted = await store.persistScore(
          today,
          dailyScore: landedScore,
          scoreSleep: landedSleep,
          scoreHrv: landedHrv,
          scoreRestingHr: landedRhr,
        );
        expect(persisted, isTrue);
      }
      return store;
    }

    Future<void> pumpHome(
      WidgetTester tester, {
      required HealthHistoryStore historyStore,
      required EnergyBatteryStore batteryStore,
      Future<bool> Function({bool force})? snapshotCapture,
      HealthConnectService? healthConnectService,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: HomeScreen(
              email: owner,
              weatherApi: makeWeatherApi(),
              healthHistoryStore: historyStore,
              energyBatteryStore: batteryStore,
              dailyScoreSnapshotCapture: snapshotCapture ?? instantSnapshot,
              healthConnectService: healthConnectService,
              debugEnableBatteryAutoRetry: healthConnectService != null,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
    }

    Future<void> openBreakdownFromHome(WidgetTester tester) async {
      expect(_homeBattery, findsOneWidget);
      await tester.tap(_homeBattery);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_screen, findsOneWidget);
    }

    void expectNoPreStartFigures() {
      expect(
        _inside(
          _screen,
          find.textContaining('%', findRichText: true, skipOffstage: false),
        ),
        findsNothing,
      );
      expect(
        _inside(
          _keyInside(_screen, EnergyBatteryScreen.startedKey),
          find.textContaining(
            RegExp(r'\d'),
            findRichText: true,
            skipOffstage: false,
          ),
        ),
        findsNothing,
      );
      expect(
        _inside(
          _keyInside(_screen, EnergyBatteryScreen.spentKey),
          find.textContaining(
            RegExp(r'\d'),
            findRichText: true,
            skipOffstage: false,
          ),
        ),
        findsNothing,
      );
      expect(
        _inside(_screen, find.text('Over', findRichText: true)),
        findsNothing,
      );
    }

    testWidgets('Home Battery opens Over detail with signed overage, raw spending intact',
        (tester) async {
      final today = historyDateStr(DateTime.now());
      final battery = await makeBatteryStore(today: today);
      final history = await makeHistoryStore(
        today: today,
        todayRow: DailyBiometrics(date: today, sleepMinutes: 480,
            hrvRmssdMs: 50, restingHrBpm: 62),
        landedScore: 75, landedSleep: 100, landedHrv: 70, landedRhr: 70,
      );
      // Synthetic 60 min of High activity at 1 EU/min, B0 = 50 EU:
      // the calculated spent amount remains 120%, displayed as −20%.
      final from = DateTime.parse(today)
          .add(const Duration(hours: 8)).millisecondsSinceEpoch;
      await battery.writeSamples(
        daySeed: BatteryDaySummary(
          date: today, rhrBaselineUsed: 62, tHigh: 92, tPeak: 112,
          b0InForce: 50, startPercent: 90, hold: BatteryHold.none,
          scoreValue: 75, legsPresent: 3, startTimestampMs: from,
          euSpent: 0, zoneMinutesRest: 0, zoneMinutesSteady: 0,
          zoneMinutesHigh: 0, zoneMinutesPeak: 0, endRemainingPercent: null,
          crashFlag: false, calibrationValidFlag: false, computedAtMs: from,
        ),
        samples: [
          // Accrual counts one represented minute for the initial sample.
          for (var m = 0; m < 60; m++)
            HrSample(timeMs: from + m * 60000, bpm: 92),
        ],
        computedAtMs: from + 59 * 60000, stamp: battery.ownerStamp,
      );

      await pumpHome(tester, historyStore: history, batteryStore: battery);
      await openBreakdownFromHome(tester);
      final data = tester.widget<EnergyBatteryScreen>(_screen).data;
      expect(data.remainingPercent, lessThan(0));
      expect(data.spentPercent, closeTo(120, 0.001));
      expect(_inside(_screen, find.text('Over', findRichText: true)),
          findsOneWidget);
      final figure = _keyInside(_screen, EnergyBatteryScreen.spentKey);
      expect(_inside(figure, find.text('−20%', findRichText: true)),
          findsOneWidget);
      expect(_inside(figure, find.text('120%', findRichText: true)),
          findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'g1-4a zero legs landed shows no percent and no Started or Spent numbers in breakdown',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(today: today);
        final historyStore = await makeHistoryStore(today: today);

        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
        );
        expect(_homeBatteryPercent(), findsNothing);

        await openBreakdownFromHome(tester);
        expectNoPreStartFigures();
      },
    );

    testWidgets(
      'g1-4b one leg landed shows no percent and no Started or Spent numbers in breakdown',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(today: today);
        final historyStore = await makeHistoryStore(
          today: today,
          todayRow: DailyBiometrics(date: today, sleepMinutes: 480),
          landedScore: 100,
          landedSleep: 100,
        );

        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
        );
        expect(_homeBatteryPercent(), findsNothing);

        await openBreakdownFromHome(tester);
        expectNoPreStartFigures();
      },
    );

    testWidgets(
      'g1-4c two raw legs with unlanded score shows no percent on Home or breakdown and no Started/Spent numbers',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(today: today);
        // Seed live watch HR samples accrued from local midnight before score lands.
        final dayStart = DateTime.parse(today);
        final samples = <HrSample>[
          for (var m = 0; m < 40; m++)
            HrSample(
              timeMs: dayStart
                  .add(Duration(hours: 8, minutes: m))
                  .millisecondsSinceEpoch,
              bpm: 80,
            ),
        ];
        await batteryStore.writeSamples(
          daySeed: BatteryDaySummary(
            date: today,
            rhrBaselineUsed: 62,
            tHigh: 92,
            tPeak: 112,
            b0InForce: 50,
            startPercent: null,
            hold: BatteryHold.none,
            scoreValue: null,
            legsPresent: 0,
            startTimestampMs: null,
            euSpent: 0,
            zoneMinutesRest: 0,
            zoneMinutesSteady: 0,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: null,
            crashFlag: false,
            calibrationValidFlag: false,
            computedAtMs: dayStart.millisecondsSinceEpoch,
          ),
          samples: samples,
          computedAtMs: dayStart
              .add(const Duration(hours: 8, minutes: 40))
              .millisecondsSinceEpoch,
          stamp: batteryStore.ownerStamp,
        );

        // Two calculable raw legs (sleep + HRV) but dailyScore is still null.
        final historyStore = await makeHistoryStore(
          today: today,
          todayRow: DailyBiometrics(
            date: today,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
          ),
        );

        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
        );
        expect(_homeBatteryPercent(), findsNothing);

        await openBreakdownFromHome(tester);
        expectNoPreStartFigures();
      },
    );

    testWidgets(
      'Battery retries pending history in Home and stops on a completed check',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(
          today: today,
          calibrationDays: 0,
        );
        final historyStore = await makeHistoryStore(today: today);
        var retries = 0;
        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
          healthConnectService: _BatteryRetryHealthConnect(),
          snapshotCapture: ({bool force = false}) async {
            if (!force) return false;
            retries++;
            batteryStore.noteRecentHistoryCheck(
              stamp: batteryStore.ownerStamp,
              date: today,
              complete: retries == 2,
            );
            return true;
          },
        );
        expect(retries, 0);
        expect(find.text('Waiting for history'), findsOneWidget);
        await tester.pump(const Duration(seconds: 76));
        await tester.pump();
        expect(retries, 1);
        expect(find.text('Recent data incomplete'), findsOneWidget);
        await tester.pump(const Duration(minutes: 1));
        expect(retries, 1);
        await tester.pump(const Duration(minutes: 5));
        await tester.pump();
        expect(retries, 2);
        expect(find.text('Not enough history'), findsOneWidget);
        await tester.pump(const Duration(minutes: 35));
        expect(retries, 2);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'Battery does not auto retry without heart-rate permission',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(
          today: today,
          calibrationDays: 0,
        );
        final historyStore = await makeHistoryStore(today: today);
        var retries = 0;
        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
          healthConnectService: _BatteryRetryHealthConnect(grantHeartRate: false),
          snapshotCapture: ({bool force = false}) async {
            if (force) retries++;
            return false;
          },
        );
        await tester.pump(const Duration(seconds: 76));
        await tester.pump();
        await tester.pump(const Duration(minutes: 35));
        expect(retries, 0);
        expect(find.text('Waiting for history'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets('Battery history retry permits scrolling, leaving and reopening before it lands',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(today: today, calibrationDays: 0);
        final historyStore = await makeHistoryStore(today: today);
        final finishRetry = Completer<bool>();
        var retries = 0;
        await pumpHome(tester, historyStore: historyStore, batteryStore: batteryStore,
          snapshotCapture: ({bool force = false}) async {
            if (!force) return false;
            retries++;
            final complete = await finishRetry.future;
            batteryStore.noteRecentHistoryCheck(stamp: batteryStore.ownerStamp,
              date: today, complete: complete);
            return complete;
          });
        await openBreakdownFromHome(tester);
        await tester.tap(find.text('Retry history sync'));
        await tester.pump();
        expect(find.text('Syncing history…'), findsOneWidget);
        await tester.drag(find.byType(EnergyBatteryScreen), const Offset(0, -240));
        await tester.pump();
        await tester.pageBack();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Waiting for history'), findsOneWidget);
        await openBreakdownFromHome(tester);
        expect(retries, 1);
        finishRetry.complete(true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('No qualifying heart-rate history is available to Battery yet.'),
          findsOneWidget);
        expect(tester.takeException(), isNull);
      });

    testWidgets(
      'unchecked Battery history offers retry and shows the real check result',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(
          today: today,
          calibrationDays: 0,
        );
        final historyStore = await makeHistoryStore(today: today);
        var retries = 0;
        final finishRetry = Completer<bool>();
        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
          snapshotCapture: ({bool force = false}) async {
            if (!force) return false;
            retries++;
            final complete = await finishRetry.future;
            batteryStore.noteRecentHistoryCheck(
              stamp: batteryStore.ownerStamp,
              date: today,
              complete: complete,
            );
            return complete;
          },
        );
        expect(find.text('Waiting for history'), findsOneWidget);
        expect(find.text('Learning · Day 1'), findsNothing);
        await openBreakdownFromHome(tester);
        await tester.tap(find.text('Retry history sync'));
        await tester.pump();
        expect(retries, 1);
        expect(find.text('Syncing history…'), findsOneWidget);
        finishRetry.complete(true);
        await tester.pump();
        await tester.pump();
        expect(find.text('Retry history sync'), findsNothing);
        expect(
          find.text('No qualifying heart-rate history is available to Battery yet.'),
          findsOneWidget,
        );
        expectNoPreStartFigures();
        await tester.pageBack();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Not enough history'), findsOneWidget);
        expect(find.text('Learning · Day 1'), findsNothing);
      },
    );

    testWidgets(
      'g1-5 learning state breakdown shows no percentages',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(
          today: today,
          calibrationDays: 2,
        );
        expect(batteryStore.calibration, isNull);
        final historyStore = await makeHistoryStore(
          today: today,
          todayRow: DailyBiometrics(
            date: today,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
            restingHrBpm: 62,
          ),
          landedScore: 85,
          landedSleep: 100,
          landedHrv: 70,
          landedRhr: 70,
        );

        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
        );
        expect(
          _inside(_homeBattery, find.text('Learning · Day 3')),
          findsOneWidget,
        );
        expect(_homeBatteryPercent(), findsNothing);

        await openBreakdownFromHome(tester);
        expectNoPreStartFigures();
      },
    );

    testWidgets(
      'g1-7 stored start from earlier pass with null current gate renders pre-start with no percent or stale Started figure',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final batteryStore = await makeBatteryStore(today: today);
        final dayStart = DateTime.parse(today);
        final samples = <HrSample>[
          for (var m = 0; m < 20; m++)
            HrSample(
              timeMs: dayStart
                  .add(Duration(hours: 8, minutes: m))
                  .millisecondsSinceEpoch,
              bpm: 80,
            ),
        ];
        // Seed a stale stored start (90%) from an earlier pass.
        await batteryStore.writeSamples(
          daySeed: BatteryDaySummary(
            date: today,
            rhrBaselineUsed: 62,
            tHigh: 92,
            tPeak: 112,
            b0InForce: 50,
            startPercent: 90,
            hold: BatteryHold.none,
            scoreValue: 75,
            legsPresent: 2,
            startTimestampMs: dayStart.millisecondsSinceEpoch,
            euSpent: 0,
            zoneMinutesRest: 0,
            zoneMinutesSteady: 0,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: 90,
            crashFlag: false,
            calibrationValidFlag: false,
            computedAtMs: dayStart.millisecondsSinceEpoch,
          ),
          samples: samples,
          computedAtMs: dayStart
              .add(const Duration(hours: 8, minutes: 20))
              .millisecondsSinceEpoch,
          stamp: batteryStore.ownerStamp,
        );

        // Current history gate has no landed score for today.
        final historyStore = await makeHistoryStore(today: today);

        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
        );
        expect(_homeBatteryPercent(), findsNothing);

        await openBreakdownFromHome(tester);
        expectNoPreStartFigures();
      },
    );

    testWidgets(
      'Home and open Battery detail adopt a same-owner background HR commit on resume',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final disk = <String, String>{};
        final battery = await makeBatteryStore(today: today, sharedDisk: disk);
        final history = await makeHistoryStore(
          today: today,
          todayRow: DailyBiometrics(date: today, sleepMinutes: 480,
            hrvRmssdMs: 50, restingHrBpm: 62),
          landedScore: 85, landedSleep: 100, landedHrv: 70, landedRhr: 70,
        );
        await pumpHome(tester, historyStore: history, batteryStore: battery);
        // The score has landed, so the battery shows its starting percent
        // immediately, before today's HR walk has produced any zone minutes.
        expect(find.text('Waiting for heart rate'), findsNothing);
        expect(_homeBatteryPercent(), findsOneWidget);
        await openBreakdownFromHome(tester);
        expect(tester.widget<EnergyBatteryScreen>(_screen).data.mode,
            BatteryStackMode.active);
        expect(tester.widget<EnergyBatteryScreen>(_screen).data.spentPercent, 0.0);

        // A separate warmed store instance simulates the WorkManager isolate.
        final background = EnergyBatteryStore.testInstance();
        background.debugSetStore(
          read: (key) async => disk[key],
          write: (key, value) async => disk[key] = value,
          delete: (key) async => disk.remove(key),
        );
        await background.warmFromDisk(currentEmail: owner);
        final day = DateTime.parse(today);
        final from = day.add(const Duration(hours: 8)).millisecondsSinceEpoch;
        await background.writeSamples(
          daySeed: BatteryDaySummary(
            date: today, rhrBaselineUsed: 62, tHigh: 92, tPeak: 112,
            b0InForce: 50, startPercent: 85, hold: BatteryHold.none,
            scoreValue: 85, legsPresent: 3, startTimestampMs: from,
            euSpent: 0, zoneMinutesRest: 0, zoneMinutesSteady: 0,
            zoneMinutesHigh: 0, zoneMinutesPeak: 0, endRemainingPercent: null,
            crashFlag: false, calibrationValidFlag: false, computedAtMs: from,
          ),
          samples: [
            for (var m = 0; m <= 20; m++)
              HrSample(timeMs: from + m * 60000, bpm: 80),
          ],
          computedAtMs: from + 20 * 60000, stamp: background.ownerStamp,
        );
        expect(battery.peekDay(today), isNull,
            reason: 'Warm foreground store has not adopted the background commit.');
        final home = tester.state(find.byType(HomeScreen, skipOffstage: false))
            as WidgetsBindingObserver;
        home.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.widget<EnergyBatteryScreen>(_screen).data.mode,
            BatteryStackMode.active);
        expect(tester.widget<EnergyBatteryScreen>(_screen).data.remainingPercent,
            isNotNull);
        await tester.pageBack();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(_homeBatteryPercent(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'g1-8 landed score present with empty HR walk shows the starting battery with nothing spent and no exception',
      (tester) async {
        final now = DateTime.now();
        final today = historyDateStr(now);
        final batteryStore = await makeBatteryStore(today: today);
        final historyStore = await makeHistoryStore(
          today: today,
          todayRow: DailyBiometrics(
            date: today,
            sleepMinutes: 480,
            hrvRmssdMs: 50,
            restingHrBpm: 62,
          ),
          landedScore: 85,
          landedSleep: 100,
          landedHrv: 70,
          landedRhr: 70,
        );

        // Run the real capture seam with an HR walk returning no samples.
        final coverageDisk = <String, String>{};
        final coverageStore = HcCoverageStore.testInstance();
        coverageStore.debugSetStore(
          read: (k) async => coverageDisk[k],
          write: (k, v) async => coverageDisk[k] = v,
          delete: (k) async => coverageDisk.remove(k),
        );
        await coverageStore.warmFromDisk(currentEmail: owner);
        final todayDate = batteryCalendarDate(today);
        final pastDates = [
          for (var i = 1; i <= 180; i++)
            batteryDateKey(todayDate.subtract(Duration(days: i))),
        ];
        final coveredAtMs = now
            .add(const Duration(days: 2))
            .millisecondsSinceEpoch;
        for (final type in kHcCoverageTypes) {
          await coverageStore.markRead(
            dates: pastDates,
            type: type,
            readAtMs: coveredAtMs,
            now: now,
          );
        }

        final seriesFiles = <String, String>{};
        String? seriesIndex;
        final seriesStore = HeartDaySeriesStore.testInstance();
        seriesStore.debugSetIO(
          readDay: (d) async => seriesFiles[d],
          writeDay: (d, json) async => seriesFiles[d] = json,
          deleteDay: (d) async => seriesFiles.remove(d),
          readIndex: () async => seriesIndex,
          writeIndex: (json) async => seriesIndex = json,
        );

        final sync = HealthHistorySync.withDeps(
          hc: _EmptyHrHealthConnect(),
          store: historyStore,
          now: () => now,
          coverageStore: coverageStore,
          seriesStore: seriesStore,
          batteryStore: batteryStore,
        );

        await pumpHome(
          tester,
          historyStore: historyStore,
          batteryStore: batteryStore,
          snapshotCapture: ({bool force = false}) async {
            await sync.captureInBackground();
            return true;
          },
        );
        expect(tester.takeException(), isNull);
        expect(_homeBatteryPercent(), findsOneWidget);
        expect(
          tester
              .getSize(_inside(_homeBattery, find.byType(HomeBatteryGlyph)))
              .height,
          greaterThan(0),
        );

        await openBreakdownFromHome(tester);
        expect(tester.takeException(), isNull);
        final data = tester.widget<EnergyBatteryScreen>(_screen).data;
        // The start comes from the landed score, not from HR, so it shows.
        // Nothing is spent until the walk returns samples.
        expect(data.mode, BatteryStackMode.active);
        expect(data.startPercent, isNotNull);
        expect(data.remainingPercent, data.startPercent!.toDouble());
        expect(data.spentPercent, 0.0);
        expect(
          _inside(_screen, find.text('Over', findRichText: true)),
          findsNothing,
        );
      },
    );
  });

  group('group 2 production owner isolation (Home binding and stamp fence)', () {
    const ownerA = 'account-a@example.com';
    const ownerB = 'account-b@example.com';

    WeatherApiClient makeWeatherApi() => WeatherApiClient(
      client: MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
            200,
          );
        }
        return http.Response(
          '{"current":{"temperature_2m":55.0,"weather_code":2,"is_day":1}}',
          200,
        );
      }),
    );

    Future<bool> instantSnapshot({bool force = false}) async => true;

    Future<void> seedCalibratedOwner({
      required EnergyBatteryStore store,
      required String email,
      required String today,
      int? todayStartPercent,
      double todayEuSpent = 15,
    }) async {
      await store.warmFromDisk(currentEmail: email);
      final stamp = store.ownerStamp;
      final todayDate = batteryCalendarDate(today);
      for (var i = 1; i <= CALIBRATION_VALID_DAYS; i++) {
        final date = batteryDateKey(todayDate.subtract(Duration(days: i)));
        final dayMs = DateTime.parse(date).millisecondsSinceEpoch;
        await store.finalizeDay(
          BatteryDaySummary(
            date: date,
            rhrBaselineUsed: 62,
            tHigh: 92,
            tPeak: 112,
            b0InForce: 50,
            startPercent: 75,
            hold: BatteryHold.none,
            scoreValue: 65,
            legsPresent: 3,
            startTimestampMs: dayMs,
            euSpent: 50,
            zoneMinutesRest: 400,
            zoneMinutesSteady: 100,
            zoneMinutesHigh: 0,
            zoneMinutesPeak: 0,
            endRemainingPercent: 25,
            crashFlag: false,
            calibrationValidFlag: true,
            computedAtMs: dayMs,
          ),
          stamp: stamp,
        );
      }
      await store.updateCalibration(asOfDate: today, stamp: stamp);

      final dayStart = DateTime.parse(today);
      // 15 minutes at 92 bpm (High, 1.0 EU/min) -> 15 EU spent (30% of B0=50).
      final samples = <HrSample>[
        for (var m = 0; m <= 15; m++)
          HrSample(
            timeMs: dayStart
                .add(Duration(hours: 8, minutes: m))
                .millisecondsSinceEpoch,
            bpm: 92,
          ),
      ];
      await store.writeSamples(
        daySeed: BatteryDaySummary(
          date: today,
          rhrBaselineUsed: 62,
          tHigh: 92,
          tPeak: 112,
          b0InForce: 50,
          startPercent: todayStartPercent,
          hold: BatteryHold.none,
          scoreValue: todayStartPercent == null ? null : 75,
          legsPresent: todayStartPercent == null ? 0 : 3,
          startTimestampMs: todayStartPercent == null
              ? null
              : dayStart.millisecondsSinceEpoch,
          euSpent: todayEuSpent,
          zoneMinutesRest: 0,
          zoneMinutesSteady: 0,
          zoneMinutesHigh: 0,
          zoneMinutesPeak: 0,
          endRemainingPercent: todayStartPercent == null
              ? null
              : todayStartPercent - (todayEuSpent / 50 * 100),
          crashFlag: false,
          calibrationValidFlag: false,
          computedAtMs: dayStart.millisecondsSinceEpoch,
        ),
        samples: samples,
        computedAtMs: dayStart
            .add(const Duration(hours: 8, minutes: 15))
            .millisecondsSinceEpoch,
        stamp: stamp,
      );
    }

    Future<HealthHistoryStore> makeOwnerHistory({
      required String email,
      required String today,
      int? landedScore,
    }) async {
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );
      await store.warmFromDisk(currentEmail: email);
      final todayDate = batteryCalendarDate(today);
      await store.mergeCaptureLeg(
        [
          for (var i = 10; i >= 1; i--)
            DailyBiometrics(
              date: batteryDateKey(todayDate.subtract(Duration(days: i))),
              restingHrBpm: 62,
              sleepMinutes: 480,
              hrvRmssdMs: 50,
            ),
          if (landedScore != null)
            DailyBiometrics(
              date: today,
              restingHrBpm: 62,
              sleepMinutes: 480,
              hrvRmssdMs: 50,
            ),
        ],
        stamp: store.ownerStamp,
        obtainedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (landedScore != null) {
        await store.persistScore(
          today,
          dailyScore: landedScore,
          scoreSleep: 100,
          scoreHrv: 70,
          scoreRestingHr: 70,
        );
      }
      return store;
    }

    testWidgets(
      'g2-1 pre-loaded singleton for account A shows none of A numbers when Home builds for account B',
      (tester) async {
        final today = historyDateStr(DateTime.now());
        final singletonDisk = <String, String>{};
        final singleton = EnergyBatteryStore.instance;
        singleton.debugSetStore(
          read: (key) async => singletonDisk[key],
          write: (key, value) async => singletonDisk[key] = value,
          delete: (key) async => singletonDisk.remove(key),
        );

        try {
          // Pre-load the singleton with account A's calibrated active day (90% - 30% = 60%).
          await singleton.clear();
          await seedCalibratedOwner(
            store: singleton,
            email: ownerA,
            today: today,
            todayStartPercent: 90,
            todayEuSpent: 15,
          );
          expect(singleton.ownerEmail, ownerA);
          expect(singleton.calibration, isNotNull);
          expect(singleton.peekDay(today)?.endRemainingPercent, isNotNull);

          // Account B has its own history and no battery data.
          final historyB = await makeOwnerHistory(email: ownerB, today: today);

          // Build Home for account B using the production singleton binding path
          // (no energyBatteryStore override).
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: HomeScreen(
                  email: ownerB,
                  weatherApi: makeWeatherApi(),
                  healthHistoryStore: historyB,
                  dailyScoreSnapshotCapture: instantSnapshot,
                ),
              ),
            ),
          );

          // First paint must not leak account A's percentage.
          expect(
            _homeBatteryPercent(),
            findsNothing,
            reason: 'First paint for account B must not show account A percent',
          );

          // Drive production bind and refresh with bounded pumps (no pumpAndSettle).
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));

          // Account B's Home battery area must show none of A's numbers:
          // not A's start/remaining percent and not A's calibration state.
          expect(
            _homeBatteryPercent(),
            findsNothing,
            reason:
                'Post-refresh Home for account B must not show account A percent',
          );
          expect(
            singleton.calibration,
            isNull,
            reason:
                'Home for account B must not retain account A calibration state',
          );
        } finally {
          // Clean up inside the FakeAsync zone so teardown cannot deadlock on
          // a cross-zone _disk Future.
          await singleton.clear();
        }
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    testWidgets(
      'g2-3 refresh whose awaited storage read completes after owner stamp advances discards stale result',
      (tester) async {
        final today = historyDateStr(DateTime.now());

        // Prepare a persisted calibrated blob for account B (pre-start with live watch HR).
        final bDisk = <String, String>{};
        final bSeeder = EnergyBatteryStore.testInstance();
        bSeeder.debugSetStore(
          read: (key) async => bDisk[key],
          write: (key, value) async => bDisk[key] = value,
          delete: (key) async => bDisk.remove(key),
        );
        await seedCalibratedOwner(
          store: bSeeder,
          email: ownerB,
          today: today,
          todayStartPercent: null,
          todayEuSpent: 15,
        );
        final bBlobJson = bDisk[EnergyBatteryStore.storageKey]!;
        expect(
          (jsonDecode(bBlobJson) as Map<String, dynamic>)['ownerEmail'],
          ownerB,
        );

        // Prepare a persisted HealthHistoryStore blob for account A (landed score 85 -> tier 100%).
        final aHistoryDisk = <String, String>{};
        final aHistorySeeder = HealthHistoryStore.testInstance();
        aHistorySeeder.debugSetStore(
          read: (key) async => aHistoryDisk[key],
          write: (key, value) async => aHistoryDisk[key] = value,
          delete: (key) async => aHistoryDisk.remove(key),
        );
        await aHistorySeeder.warmFromDisk(currentEmail: ownerA);
        final todayDate = batteryCalendarDate(today);
        await aHistorySeeder.mergeCaptureLeg(
          [
            for (var i = 10; i >= 1; i--)
              DailyBiometrics(
                date: batteryDateKey(todayDate.subtract(Duration(days: i))),
                restingHrBpm: 62,
                sleepMinutes: 480,
                hrvRmssdMs: 50,
              ),
            DailyBiometrics(
              date: today,
              restingHrBpm: 62,
              sleepMinutes: 480,
              hrvRmssdMs: 50,
            ),
          ],
          stamp: aHistorySeeder.ownerStamp,
          obtainedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        await aHistorySeeder.persistScore(
          today,
          dailyScore: 85,
          scoreSleep: 100,
          scoreHrv: 70,
          scoreRestingHr: 70,
        );
        final aHistoryBlob = aHistoryDisk[HealthHistoryStore.storageKey]!;

        // Gate account A's initial history storage read with a Completer so we can
        // genuinely advance the battery store's owner stamp mid-await.
        final inFlightHistoryRead = Completer<String?>();
        var historyReadCount = 0;
        final historyA = HealthHistoryStore.testInstance();
        historyA.debugSetStore(
          read: (key) {
            historyReadCount++;
            if (historyReadCount == 1) return inFlightHistoryRead.future;
            return Future.value(aHistoryDisk[key]);
          },
          write: (key, value) async => aHistoryDisk[key] = value,
          delete: (key) async => aHistoryDisk.remove(key),
        );

        final batteryStore = EnergyBatteryStore.testInstance();
        batteryStore.debugSetStore(
          read: (key) async => bDisk[key],
          write: (key, value) async => bDisk[key] = value,
          delete: (key) async => bDisk.remove(key),
        );
        final stampBefore = batteryStore.ownerStamp;

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: HomeScreen(
                email: ownerA,
                weatherApi: makeWeatherApi(),
                healthHistoryStore: historyA,
                energyBatteryStore: batteryStore,
                dailyScoreSnapshotCapture: instantSnapshot,
              ),
            ),
          ),
        );
        // Pump to start _loadDailyScore -> historyA.readAll(), which suspends on
        // inFlightHistoryRead.future before _refreshEnergyBattery runs.
        await tester.pump();
        await tester.pump();
        expect(historyReadCount, greaterThanOrEqualTo(1));
        expect(_homeBatteryPercent(), findsNothing);

        // Mid-await, genuinely advance the battery store's owner stamp by binding owner B.
        await batteryStore.warmFromDisk(currentEmail: ownerB);
        expect(batteryStore.ownerEmail, ownerB);
        expect(batteryStore.stampIsCurrent(stampBefore), isFalse);

        // Now complete account A's awaited history storage read.
        inFlightHistoryRead.complete(aHistoryBlob);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        // The stale refresh for A must be discarded (or rebound cleanly) rather than
        // serving a cross-account percentage computed from A's score over B's store.
        expect(
          _homeBatteryPercent(),
          findsNothing,
          reason:
              'Stale in-flight refresh completed after owner stamp advanced must not serve cross-account percent',
        );
      },
    );
  });
}

class _EmptyHrHealthConnect extends HealthConnectService {
  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async => const [];

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(int days) async =>
      const [];

  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(int days) async =>
      const [];

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)?
    onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
    Future<void> Function(List<HrSample> samples, int windowStartMs,
        int coveredThroughMs)? onCaptureWindow,
  }) async => const HcReadOutcome(value: []);
}

class _BatteryRetryHealthConnect extends HealthConnectService {
  _BatteryRetryHealthConnect({this.grantHeartRate = true});

  final bool grantHeartRate;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<Set<String>> getGrantedPermissions() async => grantHeartRate
      ? const {'android.permission.health.READ_HEART_RATE'}
      : const {};
}
