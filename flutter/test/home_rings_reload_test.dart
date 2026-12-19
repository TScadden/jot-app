// Home's vitals rings re-read their Weekly Snapshot metrics when Home
// refreshes (a new TodayVitals), so an empty first read or a stale
// value does not stick while Home stays mounted.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/features/home/home_mock_widgets.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

WeeklySnapshotMetricData _today(SnapshotMetric m, double? v) {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('an empty first read is retried when Home refreshes', (
    tester,
  ) async {
    double? rhr; // Health Connect has nothing yet.
    var loads = 0;
    Future<WeeklySnapshotMetricData> load(SnapshotMetric m) async {
      if (m == SnapshotMetric.restingHeartRate) loads++;
      return _today(m, m == SnapshotMetric.restingHeartRate ? rhr : null);
    }

    Widget rings(TodayVitals vitals) => MaterialApp(
          theme: notelDarkTheme(),
          home: Scaffold(
            body: HomeVitalsRings(
              metrics: const [
                SnapshotMetric.calories,
                SnapshotMetric.restingHeartRate,
                SnapshotMetric.logs,
              ],
              vitals: vitals,
              loadData: load,
              onMetricChanged: (_, _) {},
            ),
          ),
        );

    await tester.pumpWidget(rings(TodayVitals(logCountToday: 1)));
    await tester.pumpAndSettle();
    expect(loads, 1);
    expect(find.text('66'), findsNothing);

    // A rebuild with the same vitals does not re-read.
    final same = TodayVitals(logCountToday: 1);
    await tester.pumpWidget(rings(same));
    await tester.pumpAndSettle();
    expect(loads, 2, reason: 'a new vitals object is a Home refresh');
    await tester.pumpWidget(rings(same));
    await tester.pumpAndSettle();
    expect(loads, 2, reason: 'the same vitals is not a refresh');

    // Health Connect reconnects; Home refreshes with new vitals.
    rhr = 66;
    await tester.pumpWidget(rings(TodayVitals(logCountToday: 2)));
    await tester.pumpAndSettle();
    expect(loads, 3);
    expect(find.text('66'), findsOneWidget);

    // Permission revoked: a load that succeeds with nothing for
    // today clears the ring back to '--' instead of the stale 66.
    rhr = null;
    await tester.pumpWidget(rings(TodayVitals(logCountToday: 3)));
    await tester.pumpAndSettle();
    expect(loads, 4);
    expect(find.text('66'), findsNothing);
  });

  testWidgets('rings Home vitals already cover read no snapshot', (
    tester,
  ) async {
    final loaded = <SnapshotMetric>[];
    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      home: Scaffold(
        body: HomeVitalsRings(
          metrics: const [
            SnapshotMetric.calories,
            SnapshotMetric.sleepHours,
            SnapshotMetric.logs,
          ],
          // Calories missing from vitals: that ring falls back.
          vitals: TodayVitals(sleepMinutes: 420, logCountToday: 2),
          loadData: (m) async {
            loaded.add(m);
            return _today(m, null);
          },
          onMetricChanged: (_, _) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(loaded, [SnapshotMetric.calories]);
  });

  test(
    'exact health reads distinguish records, missing data, and errors',
    () async {
      const channel = MethodChannel('test.home.exact.health');
      final hc = HealthConnectService(channel: channel);
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        final date = call.arguments['dateStr'];
        if (date == '2026-12-18') {
          throw PlatformException(code: 'FAILED', details: 'SecurityException');
        }
        if (date == '2026-12-17') {
          throw PlatformException(code: 'FAILED', details: 'IOException');
        }
        return call.method == 'readTotalCalories' ? 1597 : 59;
      });
      expect(
        await hc.readHomeHealthValue('2026-12-19', totalCalories: true),
        1597,
      );
      expect(
        await hc.readHomeHealthValue('2026-12-19', totalCalories: false),
        59,
      );
      expect(
        await hc.readHomeHealthValue('2026-12-18', totalCalories: true),
        isNull,
      );
      await expectLater(
        hc.readHomeHealthValue('2026-12-17', totalCalories: false),
        throwsA(isA<PlatformException>()),
      );
      expect(calls, [
        'readTotalCalories',
        'readRestingHeartRate',
        'readTotalCalories',
        'readRestingHeartRate',
      ]);
    },
  );

  testWidgets(
    'exact health rings do not wait for vitals or borrow chart data',
    (tester) async {
      final pending = <SnapshotMetric, List<Completer<int?>>>{};
      Future<int?> read(SnapshotMetric metric, String date) {
        final result = Completer<int?>();
        (pending[metric] ??= []).add(result);
        return result.future;
      }

      Widget rings(TodayVitals? vitals, {String owner = 'one'}) => MaterialApp(
        theme: notelDarkTheme(),
        home: Scaffold(
          body: HomeVitalsRings(
            key: ValueKey(owner),
            metrics: const [
              SnapshotMetric.calories,
              SnapshotMetric.restingHeartRate,
              SnapshotMetric.sleepHours,
            ],
            vitals: vitals,
            readTodayHealth: read,
            localData: (m) => _today(m, 75),
            onMetricChanged: (_, _) {},
          ),
        ),
      );
      final cal = SnapshotMetric.calories;
      final rhr = SnapshotMetric.restingHeartRate;
      await tester.pumpWidget(rings(null));
      expect(pending[cal], hasLength(1));
      expect(pending[rhr], hasLength(1));
      expect(find.text('75'), findsNothing);

      // Home completes its slower vitals load during these requests.
      await tester.pumpWidget(rings(TodayVitals(activeCalories: 296)));
      pending[cal]![0].complete(1597);
      pending[rhr]![0].complete(59);
      await tester.pumpAndSettle();
      expect(
        pending[cal],
        hasLength(2),
        reason: 'overlapping refresh is queued',
      );
      expect(find.text('1,597'), findsOneWidget);
      expect(find.text('59'), findsOneWidget);
      expect(find.text('296'), findsNothing);

      pending[cal]![1].completeError(StateError('provider temporarily failed'));
      pending[rhr]![1].complete(null);
      await tester.pumpAndSettle();
      expect(find.text('1,597'), findsOneWidget);
      expect(
        find.text('59'),
        findsNothing,
        reason: 'clean no-data clears the ring',
      );

      // Returning from the tracker refreshes the direct reads immediately,
      // even when TodayVitals has not finished its wider refresh.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(pending[cal], hasLength(3));
      expect(pending[rhr], hasLength(3));
      pending[cal]!.last.complete(1600);
      pending[rhr]!.last.complete(60);
      await tester.pumpAndSettle();
      expect(find.text('1,600'), findsOneWidget);
      expect(find.text('60'), findsOneWidget);

      await tester.pumpWidget(
        rings(TodayVitals(activeCalories: 296), owner: 'two'),
      );
      expect(find.text('1,600'), findsNothing);
      pending[cal]!.last.complete(null);
      pending[rhr]!.last.complete(null);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('disposing Home cancels exact health deadlines', (tester) async {
    final pending = Completer<int?>();
    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      home: Scaffold(
        body: HomeVitalsRings(
          metrics: const [SnapshotMetric.calories, SnapshotMetric.restingHeartRate],
          vitals: null,
          readTodayHealth: (_, _) => pending.future,
          onMetricChanged: (_, _) {},
        ),
      ),
    ));
    // No fake time advance: a native read can stay pending when leaving Home.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    // Late provider completion cannot repaint the disposed screen.
    pending.complete(120);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  test('Blood Pressure is not offered for a ring (founder, Dec 18 2026)',
      () {
    expect(kHomeRingChoices, isNot(contains(SnapshotMetric.bloodPressure)));
    // A ring saved as Blood Pressure falls back to its default.
    final parsed = parseHomeRingMetrics([
      SnapshotMetric.calories.stableKey,
      SnapshotMetric.bloodPressure.stableKey,
      SnapshotMetric.hrSpikes.stableKey,
    ]);
    expect(parsed, [
      SnapshotMetric.calories,
      kDefaultHomeRingMetrics[1],
      SnapshotMetric.hrSpikes,
    ]);
  });
}
