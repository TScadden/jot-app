// Home's vitals rings re-read their Weekly Snapshot metrics when Home
// refreshes (a new TodayVitals), so an empty first read or a stale
// value does not stick while Home stays mounted.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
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

  testWidgets('exact Total Cal gauges against a typical day on narrow Home',
      (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    try {
      final total = Completer<int?>();
      SnapshotMetric? chosen;

      await tester.pumpWidget(MaterialApp(
        theme: notelDarkTheme(),
        home: Scaffold(
          body: HomeVitalsRings(
            metrics: const [
              SnapshotMetric.calories,
              SnapshotMetric.sleepHours,
              SnapshotMetric.logs,
            ],
            vitals: null,
            readTodayHealth: (_, _) => total.future,
            onMetricChanged: (_, metric) => chosen = metric,
          ),
        ),
      ));

      final outline = find.byKey(const ValueKey('home_total_calorie_outline'));
      final slot = find.byKey(const ValueKey('home_ring_0'));
      final paint = find.descendant(of: slot, matching: find.byType(CustomPaint));
      expect(outline, findsOneWidget);
      expect(paint, findsNothing);
      expect(find.descendant(of: slot, matching: find.text('--')), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          'Total Calories Burned, No total available today. Tap to change',
        ),
        findsOneWidget,
      );

      total.complete(1125);
      await tester.pumpAndSettle();
      expect(find.text('TOTAL CAL'), findsOneWidget);
      expect(find.text('1,125'), findsOneWidget);
      // The outline gives way to a gauge filled against a typical
      // adult's whole-day burn — half of 2,250 is half a ring.
      final ring = find.byKey(const ValueKey('home_total_calorie_ring'));
      expect(outline, findsNothing);
      expect(ring, findsOneWidget);
      expect(paint, findsOneWidget);
      expect(
        find.bySemanticsLabel(
          'Total Calories Burned, 1,125 kilocalories today. Tap to change',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(ring);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(
        ValueKey('home_ring_option_${SnapshotMetric.sleepHours.stableKey}'),
      ));
      await tester.pumpAndSettle();
      expect(chosen, SnapshotMetric.sleepHours);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('the Total cal ring gauges against the personal reference',
      (tester) async {
    // 1,500 of a 3,000 kcal personal day is half a ring, where the
    // adult average (2,250) would have made it two thirds.
    await tester.pumpWidget(MaterialApp(
      theme: notelDarkTheme(),
      home: Scaffold(
        body: HomeVitalsRings(
          metrics: const [
            SnapshotMetric.calories,
            SnapshotMetric.sleepHours,
            SnapshotMetric.logs,
          ],
          vitals: null,
          totalEnergyReference: 3000,
          readTodayHealth: (_, _) async => 1500,
          onMetricChanged: (_, _) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final ring = find.byKey(const ValueKey('home_total_calorie_ring'));
    expect(ring, findsOneWidget);
    final painter =
        (tester.widget<CustomPaint>(ring)).painter as dynamic;
    expect(painter.fraction, closeTo(0.5, 0.0001));
  });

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

  testWidgets('confirmed rings paint on tab return, process restart and resume',
      (tester) async {
    const owner = 'synthetic-ring@example.test';
    const cal = SnapshotMetric.calories;
    const spike = SnapshotMetric.hrSpikes;
    final cache = HomeDataCache.instance;
    final disk = <String, String>{};
    cache.debugReset();
    addTearDown(cache.debugReset);
    cache.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async => disk[key] = value,
      delete: (key) async => disk.remove(key),
    );
    await cache.warmFromDisk(currentEmail: owner);
    var pendingCalories = Completer<int?>();
    var pendingSpikes = Completer<HomeRingReading>();
    int? currentHeart;

    Widget home({String email = owner}) {
      final generation = cache.ringGeneration;
      return MaterialApp(
        theme: notelDarkTheme(),
        home: Scaffold(
          body: HomeVitalsRings(
            key: ValueKey(email),
            metrics: const [cal, spike, SnapshotMetric.sleepHours],
            vitals: const TodayVitals(activeCalories: 444, sleepMinutes: 420),
            onMetricChanged: (_, _) {},
            readTodayHealth: (_, _) => pendingCalories.future,
            readTodaySpikes: (_) => pendingSpikes.future,
            peekTodaySpikes: (_) => currentHeart,
            cachedRing: (metric, date) => cache.peekRing(metric, date, email),
            saveRing: (metric, date, value) =>
                cache.applyRing(metric, date, email, generation, value),
          ),
        ),
      );
    }

    await tester.pumpWidget(home());
    pendingCalories.complete(1432);
    pendingSpikes.complete((value: 18, canonical: true));
    await tester.pumpAndSettle();
    expect(find.text('1,432'), findsOneWidget);
    expect(find.text('18'), findsOneWidget);
    expect(find.text('444'), findsNothing);
    expect(disk[HomeDataCache.storageKey], isNotNull);

    // MainShell disposes Home when switching tabs.
    await tester.pumpWidget(const SizedBox.shrink());
    pendingCalories = Completer<int?>();
    pendingSpikes = Completer<HomeRingReading>();
    await tester.pumpWidget(home());
    expect(find.text('1,432'), findsOneWidget);
    expect(find.text('18'), findsOneWidget);
    pendingCalories.completeError(StateError('transient provider failure'));
    pendingSpikes.complete((value: 11, canonical: false));
    await tester.pumpAndSettle();
    expect(find.text('1,432'), findsOneWidget);
    expect(find.text('18'), findsOneWidget);
    expect(find.text('11'), findsNothing);

    // Clearing process memory simulates swiping away, not a sign-out.
    await tester.pumpWidget(const SizedBox.shrink());
    cache.debugReset();
    await cache.warmFromDisk(currentEmail: owner);
    pendingCalories = Completer<int?>();
    pendingSpikes = Completer<HomeRingReading>();
    await tester.pumpWidget(home());
    expect(find.text('1,432'), findsOneWidget);
    expect(find.text('18'), findsOneWidget);
    pendingCalories.complete(1433);
    pendingSpikes.complete((value: 18, canonical: true));
    await tester.pumpAndSettle();

    // Refresh quietly on resume. A newer, lower Heart value is valid.
    pendingCalories = Completer<int?>();
    pendingSpikes = Completer<HomeRingReading>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('1,433'), findsOneWidget);
    expect(find.text('18'), findsOneWidget);
    currentHeart = 15;
    pendingCalories.complete(null);
    pendingSpikes.complete((value: 15, canonical: true));
    await tester.pumpAndSettle();
    expect(find.text('1,433'), findsNothing);
    expect(find.text('15'), findsOneWidget);

    // Confirmed grant loss beats even the lingering Heart cache.
    pendingCalories = Completer<int?>();
    pendingSpikes = Completer<HomeRingReading>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    pendingCalories.complete(null);
    pendingSpikes.complete((value: null, canonical: true));
    await tester.pumpAndSettle();
    expect(find.text('15'), findsNothing);

    // A genuine provider read after re-grant may recover an empty ring,
    // even if no canonical Heart day has loaded yet.
    currentHeart = null;
    pendingCalories = Completer<int?>();
    pendingSpikes = Completer<HomeRingReading>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    pendingCalories.complete(null);
    pendingSpikes.complete((value: 12, canonical: false));
    await tester.pumpAndSettle();
    expect(find.text('12'), findsOneWidget);

    // Account change stays isolated even before the next provider response.
    pendingCalories = Completer<int?>();
    pendingSpikes = Completer<HomeRingReading>();
    await tester.pumpWidget(home(email: 'other-ring@example.test'));
    expect(find.text('1,432'), findsNothing);
    expect(find.text('18'), findsNothing);
    expect(find.text('12'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('an older or thinner Home read cannot overwrite Heart’s series', () {
    final heart = HeartDataCache.instance;
    heart.debugReset();
    addTearDown(heart.debugReset);
    const owner = 'synthetic-heart@example.test';
    const date = '2026-12-19';
    final beforeHeart = DateTime(2026, 12, 19, 10);
    final heartAt = beforeHeart.add(const Duration(minutes: 5));
    final afterHeart = heartAt.add(const Duration(minutes: 5));
    final generation = heart.homeReadGeneration;
    const original = [
      HrSample(timeMs: 100, bpm: 70),
      HrSample(timeMs: 200, bpm: 120),
      HrSample(timeMs: 300, bpm: 70),
    ];
    const corrected = [
      HrSample(timeMs: 100, bpm: 70),
      HrSample(timeMs: 200, bpm: 95),
      HrSample(timeMs: 300, bpm: 70),
    ];
    heart.apply(date, original, ownerEmail: owner, now: heartAt);
    heart.applyHomeRead(date, corrected, beforeHeart,
        owner: owner, generation: generation);
    expect(heart.snapshot(date)!.samples[1].bpm, 120);
    heart.applyHomeRead(date, corrected.take(2).toList(), afterHeart,
        owner: owner, generation: generation);
    expect(heart.snapshot(date)!.samples[1].bpm, 120);
    heart.applyHomeRead(date, corrected, afterHeart,
        owner: owner, generation: generation);
    expect(heart.snapshot(date)!.samples[1].bpm, 95);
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
