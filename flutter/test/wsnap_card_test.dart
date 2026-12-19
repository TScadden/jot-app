import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';

/// PACKAGE WSNAP (Dec 9, 2026) — Weekly Snapshot card lifecycle
/// (AUDIT-MILES F1):
/// (d) a load that completes after the card unmounts still lands
///     in WeeklySnapshotCache, so the next mount paints instantly;
/// (e) the empty state shows only on genuinely empty data — a
///     failed foreground refresh never wipes data already painted.
void main() {
  WeeklySnapshotMetricData week(SnapshotMetric metric, double base) {
    final now = DateTime.now();
    return WeeklySnapshotMetricData(
      metric: metric,
      points: List.generate(7, (i) {
        final d = DateTime(now.year, now.month, now.day - (6 - i));
        return DailySnapshotPoint(
          dateStr: d.toIso8601String().substring(0, 10),
          dayLabel: 'D$i',
          value: base + i * 0.25,
        );
      }),
      averageOrTotalText: '7-Day Avg: ${base.toStringAsFixed(1)} hrs',
    );
  }

  Widget card(
    Future<WeeklySnapshotMetricData> Function(SnapshotMetric) load,
    WeeklySnapshotCache cache,
  ) {
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: WeeklySnapshotCard(loadData: load, cache: cache),
        ),
      ),
    );
  }

  group('(d) unmounted completion still caches', () {
    testWidgets('a load finishing after the card is gone is stored, and '
        'the next mount paints it with no loading state', (tester) async {
      final cache = WeeklySnapshotCache.testInstance();
      final first = Completer<WeeklySnapshotMetricData>();
      await tester.pumpWidget(card((_) => first.future, cache));
      await tester.pump();
      expect(find.text('Loading your week...'), findsOneWidget);

      // Leave Home (MainShell destroys the tree) before it lands.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      first.complete(week(SnapshotMetric.sleepHours, 7.0));
      await tester.pump();

      expect(cache.lookup(SnapshotMetric.sleepHours), isNotNull,
          reason: 'the late result must land in the session cache');

      // Return: instant paint from the cache, revalidation behind.
      final second = Completer<WeeklySnapshotMetricData>();
      await tester.pumpWidget(card((_) => second.future, cache));
      expect(find.text('Weekly Average: 7.0 hrs'), findsOneWidget);
      expect(find.text('Loading your week...'), findsNothing);
      second.complete(week(SnapshotMetric.sleepHours, 7.0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('an older superseded load never overwrites a newer '
        'cached result for the same metric', (tester) async {
      final cache = WeeklySnapshotCache.testInstance();
      final loads = <Completer<WeeklySnapshotMetricData>>[];
      await tester.pumpWidget(card((_) {
        final c = Completer<WeeklySnapshotMetricData>();
        loads.add(c);
        return c.future;
      }, cache));
      await tester.pump();
      // Refresh starts a second foreground load for the same metric.
      await tester.tap(find.byTooltip('Refresh weekly snapshot'));
      await tester.pump();
      expect(loads, hasLength(2));
      loads[1].complete(week(SnapshotMetric.sleepHours, 8.0));
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      loads[0].complete(week(SnapshotMetric.sleepHours, 5.0));
      await tester.pump();
      expect(cache.lookup(SnapshotMetric.sleepHours)!.averageOrTotalText,
          '7-Day Avg: 8.0 hrs');
    });
  });

  group('(e) empty state only on genuinely empty data', () {
    testWidgets('a throwing foreground refresh keeps the painted week',
        (tester) async {
      final cache = WeeklySnapshotCache.testInstance()
        ..store(SnapshotMetric.sleepHours, week(SnapshotMetric.sleepHours, 7.0));
      var calls = 0;
      await tester.pumpWidget(card((_) async {
        calls++;
        if (calls == 1) return week(SnapshotMetric.sleepHours, 7.0);
        throw StateError('bridge');
      }, cache));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.byTooltip('Refresh weekly snapshot'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.text('Not enough sleep data yet'), findsNothing);
      expect(find.text('Weekly Average: 7.0 hrs'), findsOneWidget);
    });

    testWidgets('a refresh in flight past the 30 s timer keeps the '
        'painted week', (tester) async {
      final cache = WeeklySnapshotCache.testInstance()
        ..store(SnapshotMetric.sleepHours, week(SnapshotMetric.sleepHours, 7.0));
      final pending = Completer<WeeklySnapshotMetricData>();
      var calls = 0;
      await tester.pumpWidget(card((_) {
        calls++;
        return calls == 1
            ? Future.value(week(SnapshotMetric.sleepHours, 7.0))
            : pending.future;
      }, cache));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(find.byTooltip('Refresh weekly snapshot'));
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('Not enough sleep data yet'), findsNothing);
      expect(find.text('Weekly Average: 7.0 hrs'), findsOneWidget);
      pending.complete(week(SnapshotMetric.sleepHours, 7.0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('a completed genuinely-empty load with no local data '
        'shows the empty state', (tester) async {
      final cache = WeeklySnapshotCache.testInstance();
      await tester.pumpWidget(
          card((m) async => emptyMetricData(m), cache));
      await tester.pump();
      expect(find.text('Not enough sleep data yet'), findsOneWidget);
    });
  });
}
