// Home's vitals rings re-read their Weekly Snapshot metrics when Home
// refreshes (a new TodayVitals), so an empty first read or a stale
// value does not stick while Home stays mounted.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
  testWidgets('total calorie ring never substitutes active or weekly data', (
    tester,
  ) async {
    var fallbackReads = 0;
    Widget rings(TodayVitals vitals) => MaterialApp(
          theme: notelDarkTheme(),
          home: Scaffold(
            body: HomeVitalsRings(
              metrics: const [SnapshotMetric.calories],
              vitals: vitals,
              showTotalCalories: true,
              onMetricChanged: (_, _) {},
              loadData: (metric) async {
                fallbackReads++;
                return _today(metric, 700);
              },
            ),
          ),
        );
    await tester.pumpWidget(rings(const TodayVitals(activeCalories: 450)));
    await tester.pumpAndSettle();
    expect(find.text('TOTAL CAL'), findsOneWidget);
    expect(find.text('--'), findsOneWidget);
    await tester.pumpWidget(rings(const TodayVitals(
      activeCalories: 450,
      totalCalories: 2200,
    )));
    await tester.pumpAndSettle();
    expect(find.text('2,200'), findsOneWidget);
    expect(find.text('450'), findsNothing);
    expect(fallbackReads, 0);
  });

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
