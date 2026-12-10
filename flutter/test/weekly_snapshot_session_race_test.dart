// VERA-WSNAP REVISION (Dec 9, 2026) — fail-first:
//  C1 the session cache fences writes by session generation:
//     a load that started before a clear (logout / switch)
//     cannot write its result into the new session's cache.
//  C2 per-metric load tokens: a superseded load's late result
//     cannot overwrite the newest load's entry, even within
//     one session (the disposed-card race).
//  C3 card level: a card whose load is in flight across a
//     session clear leaves the new session's cache empty.
//  C4 an empty refresh never replaces a painted week: the
//     painted data stays on screen and the empty result is
//     not cached over it.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';

WeeklySnapshotMetricData _week(String average) {
  final now = DateTime.now();
  return WeeklySnapshotMetricData(
    metric: SnapshotMetric.sleepHours,
    averageOrTotalText: average,
    points: [
      for (var i = 6; i >= 0; i--)
        DailySnapshotPoint(
          dateStr: WeeklySnapshotCache.dayKeyFor(
              DateTime(now.year, now.month, now.day - i)),
          dayLabel: 'D$i',
          value: 7.0,
        ),
    ],
  );
}

void main() {
  test('C1: a write pinned to a pre-clear generation is dropped',
      () {
    final cache = WeeklySnapshotCache.testInstance();
    final gen = cache.generation;
    cache.store(SnapshotMetric.sleepHours, _week('7h 0m'),
        generation: gen);
    expect(cache.lookup(SnapshotMetric.sleepHours), isNotNull);
    cache.clear();
    cache.store(SnapshotMetric.sleepHours, _week('9h 9m'),
        generation: gen);
    expect(cache.lookup(SnapshotMetric.sleepHours), isNull,
        reason: 'the old session\'s late write must not land '
            'in the new session\'s cache');
  });

  test('C2: a superseded load token cannot overwrite the '
      'newest load\'s entry', () {
    final cache = WeeklySnapshotCache.testInstance();
    final t1 = cache.beginLoad(SnapshotMetric.sleepHours);
    final t2 = cache.beginLoad(SnapshotMetric.sleepHours);
    cache.store(SnapshotMetric.sleepHours, _week('8h 0m'),
        loadToken: t2);
    cache.store(SnapshotMetric.sleepHours, _week('6h 0m'),
        loadToken: t1);
    expect(
        cache.lookup(SnapshotMetric.sleepHours)?.averageOrTotalText,
        '8h 0m',
        reason: 'the older load\'s late result is dropped');
  });

  testWidgets('C3: a card load in flight across a session '
      'clear leaves the new cache empty', (tester) async {
    final cache = WeeklySnapshotCache.testInstance();
    final gate = Completer<WeeklySnapshotMetricData>();
    await tester.pumpWidget(MaterialApp(
      home: WeeklySnapshotCard(
        cache: cache,
        loadData: (m) => gate.future,
      ),
    ));
    await tester.pump();
    // The session ends (logout): main.dart clears the caches.
    cache.clear();
    gate.complete(_week('7h 0m'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(cache.lookup(SnapshotMetric.sleepHours), isNull,
        reason: 'the dead session\'s result is never cached '
            'for the next session');
    // VERA-FENCE (Dec 9, 2026): the mounted card must not
    // PAINT the completion its cache fence rejected either.
    expect(find.text('7h 0m'), findsNothing,
        reason: 'a completion from the dead session never '
            'reaches the screen, even on a card that stayed '
            'mounted across the clear');
  });

  testWidgets('C4: an empty refresh keeps the painted week '
      'and is not cached over it', (tester) async {
    final cache = WeeklySnapshotCache.testInstance();
    final local = _week('7h 26m');
    final refresh = Completer<WeeklySnapshotMetricData>();
    await tester.pumpWidget(MaterialApp(
      home: WeeklySnapshotCard(
        cache: cache,
        localData: (m) => local,
        loadData: (m) => refresh.future,
      ),
    ));
    await tester.pump();
    // The local week painted on the first frame.
    expect(find.text('7h 26m'), findsOneWidget);
    // The background revalidation lands EMPTY (HC briefly
    // unavailable — the repository's honest empty).
    refresh.complete(emptyMetricData(SnapshotMetric.sleepHours));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('7h 26m'), findsOneWidget,
        reason: 'the painted week survives an empty refresh');
    expect(cache.lookup(SnapshotMetric.sleepHours), isNull,
        reason: 'the empty result is not cached over the '
            'painted week');
  });
}
