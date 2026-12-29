// Full-screen Daily Summary (Dec 19, 2026, Tyson): tapping the Today
// Summary card opens a full page of everything left to do, grouped
// by time of day, with a progress ring, Meds/Habits counts and a
// "done today" strip.
//
// Set DAILY_SUMMARY_CAPTURE_OUT=<dir> to also write light/dark PNGs.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/daily_summary_groups.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

import 'test_helpers.dart';

class _MemStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

class _NoHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() async => const HcAvailability(
        serviceAvailable: false,
        grantedPermissions: <String>{},
        bridgeErrorCode: null,
        stepsProbe: HcReadProbeOutcome.ok,
        persistedConnected: false,
      );
}

TodayPlanItem _habit(String id, String title, String time,
        {bool done = false}) =>
    TodayPlanItem(
      kind: PlanItemKind.habit,
      id: 'habit_$id',
      title: title,
      timeDisplay: time,
      isCompleted: done,
      habitId: id,
      habitTargetTime: time,
    );

TodayPlanItem _med(String key, String title, String dose,
        {String slot = 'Daily',
        DoseStatus status = DoseStatus.pending}) =>
    TodayPlanItem(
      kind: PlanItemKind.medication,
      id: 'med_${key}_$slot',
      title: title,
      timeDisplay: slot,
      isCompleted: status == DoseStatus.taken,
      status: status,
      dose: dose,
      medKey: key,
      slot: slot,
    );

void main() {
  test('Anytime today renders first, above Overdue (Tyson, Dec 19)', () {
    expect(DailySummaryGroup.values.first, DailySummaryGroup.anytime);
    expect(DailySummaryGroup.values[1], DailySummaryGroup.overdue);
  });

  group('grouping helpers', () {
    final afternoon = DateTime(2026, 12, 19, 14, 10);

    test('habits group by their target time; past ones are overdue', () {
      expect(dailySummaryGroupOf(_habit('a', 'Stretch', '09:00'), afternoon),
          DailySummaryGroup.overdue);
      expect(dailySummaryGroupOf(_habit('b', 'Walk', '15:00'), afternoon),
          DailySummaryGroup.afternoon);
      expect(dailySummaryGroupOf(_habit('c', 'Read', '21:30'), afternoon),
          DailySummaryGroup.evening);
      expect(
          dailySummaryGroupOf(
              _habit('d', 'Stretch', '09:00'), DateTime(2026, 12, 19, 8)),
          DailySummaryGroup.morning);
      expect(dailySummaryGroupOf(_habit('e', 'Water', 'Anytime'), afternoon),
          DailySummaryGroup.anytime);
    });

    test('meds group by slot; a Daily dose is overdue after 6 PM', () {
      expect(dailySummaryGroupOf(_med('v', 'Vitamin D', '2000 IU'), afternoon),
          DailySummaryGroup.anytime);
      expect(
          dailySummaryGroupOf(_med('v', 'Vitamin D', '2000 IU'),
              DateTime(2026, 12, 19, 19)),
          DailySummaryGroup.overdue);
      expect(
          dailySummaryGroupOf(
              _med('m', 'Magnesium', '200 mg', slot: 'Evening'), afternoon),
          DailySummaryGroup.evening);
    });

    test('next up is the soonest timed item that is not overdue', () {
      final next = dailySummaryNextUp([
        _habit('a', 'Stretch', '09:00'),
        _habit('c', 'Read', '21:30'),
        _habit('b', 'Walk', '15:00'),
        _habit('e', 'Water', 'Anytime'),
      ], afternoon);
      expect(next, isNotNull);
      expect(next!.title, 'Walk');
      expect(next.time, '3 PM');
      expect(dailySummaryNextUp([_habit('e', 'Water', 'Anytime')], afternoon),
          isNull);
    });

    test('labels', () {
      expect(dailySummaryTimeLabel(21 * 60 + 30), '9:30 PM');
      expect(dailySummaryTimeLabel(0), '12 AM');
      expect(dailySummaryTimeLabel(12 * 60), '12 PM');
      expect(dailySummaryDateLabel(DateTime(2026, 12, 19)), 'Saturday, Dec 19');
      expect(dailySummaryRowDetail(_med('v', 'Vitamin D', '2000 IU')),
          '2000 IU · Daily');
      expect(dailySummaryRowDetail(_habit('b', 'Walk', '15:00')), '3 PM');
      expect(dailySummaryRowDetail(_habit('e', 'Water', 'Anytime')), 'Anytime');
    });
  });

  test('TodayPlanData carries resolved items through JSON (cache path)', () {
    final plan = TodayPlanData(
      items: [_habit('w', 'Walk', '15:00')],
      resolvedItems: [
        _habit('j', 'Journal', 'Anytime', done: true),
        _med('l', 'Lisinopril', '10 mg', status: DoseStatus.skipped),
      ],
      plannedCount: 3,
      remainingCount: 1,
      overdueCount: 0,
      summaryText: '1 item remaining',
    );
    final back = TodayPlanData.fromJson(plan.toJson())!;
    expect(back.resolvedItems.map((i) => i.title), ['Journal', 'Lisinopril']);
    expect(back.items.single.title, 'Walk');
    // A pre-Dec-19 blob has no resolvedItems key: parses as empty.
    final legacy = plan.toJson()..remove('resolvedItems');
    expect(TodayPlanData.fromJson(legacy)!.resolvedItems, isEmpty);
  });

  // A fixed, time-of-day-independent plan for the widget assertions:
  // Anytime habits only, plus done items (meds included).
  final seededPlan = TodayPlanData(
    items: [
      _habit('w', 'Drink 8 glasses of water', 'Anytime'),
      _habit('s', 'Stretch 10 minutes', 'Anytime'),
    ],
    resolvedItems: [
      _habit('j', 'Journal', 'Anytime', done: true),
      _med('l', 'Lisinopril', '10 mg', status: DoseStatus.taken),
    ],
    plannedCount: 4,
    remainingCount: 2,
    overdueCount: 0,
    summaryText: '2 items remaining',
  );

  Future<void> pumpSeeded(WidgetTester tester, TodayPlanData plan,
      {Brightness brightness = Brightness.dark,
      Key? boundaryKey,
      String? checkInScoredLine,
      Widget? headerTrailing,
      double headerTrailingReserve = 0,
      double headerTrailingTop = 1,
      double? minHeight,
      double? cardWidth}) async {
    NotelColors.setBrightness(brightness);
    final planStore = TodayPlanStore.testInstance();
    final planMem = _MemStore();
    planStore.debugSetStore(
        read: planMem.read, write: planMem.write, delete: planMem.delete);
    final cacheMem = _MemStore();
    final cache = TodaySummaryCache.testInstance();
    cache.debugSetStore(
        read: cacheMem.read, write: cacheMem.write, delete: cacheMem.delete);
    await cache.save(
      email: 'a@x.com',
      todayStr: dateStrOf(DateTime.now()),
      plan: plan,
      trends: const [],
    );
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    Widget card = TodaySummaryCard(
      // The pull fails honestly, so the card stands on its
      // cache seed — the production offline path.
      backend: TabsBackend(
        // Every call fails; habit writes fail only after 30s,
        // so a test can see the optimistic state first.
        client: MockClient((request) async {
          if (request.url.path.contains('habit')) {
            await Future<void>.delayed(const Duration(seconds: 30));
          }
          return http.Response('boom', 500);
        }),
        sessionStore: session,
      ),
      healthConnectService: _NoHc(),
      planStore: planStore,
      summaryCache: cache,
      sessionStore: session,
      margin: cardWidth != null
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      checkInScoredLine: checkInScoredLine,
      headerTrailing: headerTrailing,
      headerTrailingReserve: headerTrailingReserve,
      headerTrailingTop: headerTrailingTop,
    );
    if (minHeight != null || cardWidth != null) {
      card = Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: cardWidth,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight ?? 0),
            child: card,
          ),
        ),
      );
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: brightness == Brightness.light
              ? notelLightTheme()
              : notelDarkTheme(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: card,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
  }

  Future<void> openPage(WidgetTester tester) async {
    await tester.tap(find.text('Today Summary'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  testWidgets(
      'tapping the card opens a full-screen page: header counts, '
      'grouped rows, done strip, Back returns', (tester) async {
    await pumpSeeded(tester, seededPlan);
    await openPage(tester);

    // Full screen: the card behind is covered (its subtitle hidden).
    expect(find.text('2 items remaining'), findsNothing);
    expect(find.text('Today Summary'), findsOneWidget);
    expect(find.text(dailySummaryDateLabel(DateTime.now())), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.byTooltip('History'), findsOneWidget);

    // Header: 2 of 4 done, counts per kind.
    expect(find.text('2 things left'), findsOneWidget);
    expect(find.text('2/4'), findsOneWidget);
    expect(find.text('Meds 1/1'), findsOneWidget);
    expect(find.text('Habits 1/3'), findsOneWidget);

    // Rows: open items only, under their group.
    expect(find.text('ANYTIME TODAY'), findsOneWidget);
    expect(find.text('Drink 8 glasses of water'), findsOneWidget);
    expect(find.text('Stretch 10 minutes'), findsOneWidget);
    expect(find.byTooltip('Mark complete'), findsNWidgets(2));

    // Done items appear by name in the strip, never as rows.
    expect(find.text('Journal'), findsNothing);
    expect(find.text('2 done today: Journal, Lisinopril'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text("Today's Plan"), findsNothing);
    expect(find.text('2 items remaining'), findsOneWidget);
  });

  testWidgets(
      'tapping the middle of the card body (not an inner control) opens '
      'Daily Summary while keeping the corner control working', (tester) async {
    var innerControlTaps = 0;
    await pumpSeeded(
      tester,
      seededPlan,
      // Match Home's narrow two-column layout with the scored line,
      // progress bar, and corner control.
      cardWidth: 200,
      minHeight: 142,
      checkInScoredLine: 'Morning Score: 3 · Average',
      headerTrailingReserve: 44,
      headerTrailingTop: 44,
      headerTrailing: InkWell(
        key: const ValueKey('test_inner_corner_control'),
        onTap: () => innerControlTaps++,
        customBorder: const CircleBorder(),
        child: const SizedBox(
          width: 48,
          height: 48,
          child: Center(child: Icon(Icons.circle_outlined)),
        ),
      ),
    );

    final cardRect = tester.getRect(find.byType(TodaySummaryCard));
    final tapTargetRect =
        tester.getRect(find.byKey(const ValueKey('todaySummaryCardTapTarget')));
    expect(tapTargetRect.width, closeTo(cardRect.width - 2, 0.5));
    expect(tapTargetRect.height, closeTo(cardRect.height - 2, 0.5));

    final innerControlRect =
        tester.getRect(find.byKey(const ValueKey('test_inner_corner_control')));
    expect(innerControlRect.contains(cardRect.center), isFalse,
        reason: 'card center must be in the card body, not the inner control');

    // Tap the exact middle of the card body.
    await tester.tapAt(cardRect.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    expect(innerControlTaps, 0);
    expect(find.text("Today's Plan"), findsOneWidget);
    expect(find.text('2 things left'), findsOneWidget);
    expect(find.text('Meds 1/1'), findsOneWidget);
    expect(find.text('Habits 1/3'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text("Today's Plan"), findsNothing);

    // Tapping the Average row, the progress bar, and the items-remaining
    // subtitle also open Daily Summary.
    for (final target in [
      find.text('2 items remaining'),
      find.text('Morning Score: 3 · Average'),
      find.byKey(const ValueKey('todaySummaryProgressBar')),
    ]) {
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text("Today's Plan"), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text("Today's Plan"), findsNothing);
    }

    // Inner corner control keeps its own tap behavior and does not open
    // Daily Summary.
    await tester.tap(find.byKey(const ValueKey('test_inner_corner_control')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(innerControlTaps, 1);
    expect(find.text("Today's Plan"), findsNothing);
  });

  testWidgets(
      'tapping the lower body of a minHeight-stretched card opens Daily Summary',
      (tester) async {
    const emptyPlan = TodayPlanData(
      items: [],
      resolvedItems: [],
      plannedCount: 0,
      remainingCount: 0,
      overdueCount: 0,
      summaryText: 'No plans recorded today',
    );
    await pumpSeeded(
      tester,
      emptyPlan,
      cardWidth: 200,
      minHeight: 142,
      headerTrailingReserve: 44,
      headerTrailingTop: 44,
    );

    final cardRect = tester.getRect(find.byType(TodaySummaryCard));
    expect(cardRect.height, greaterThanOrEqualTo(142));

    // Tap near the bottom of the stretched card surface (well below the header).
    await tester.tapAt(Offset(cardRect.center.dx, cardRect.bottom - 16));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    expect(find.text("Today's Plan"), findsOneWidget);
    expect(find.text('Nothing planned'), findsOneWidget);
  });

  testWidgets('a check-off moves the item into the done count at once',
      (tester) async {
    await pumpSeeded(tester, seededPlan);
    await openPage(tester);
    await tester.tap(find.byTooltip('Mark complete').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('1 thing left'), findsOneWidget);
    expect(find.text('3/4'), findsOneWidget);
    expect(find.textContaining('3 done today'), findsOneWidget);
    // Let the (failing) write land: the row honestly comes back.
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('2 things left'), findsOneWidget);
  });

  testWidgets('capture light and dark frames (only with an out dir)',
      (tester) async {
    final out = Platform.environment['DAILY_SUMMARY_CAPTURE_OUT'];
    if (out == null) return;
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      try {
        final icons = await File(
          '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ).readAsBytes();
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
            Future.value(ByteData.view(Uint8List.fromList(icons).buffer)));
        await iconLoader.load();
      } catch (_) {}
    });
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(1170, 2532);
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    String hm(int h, int m) =>
        '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
    int clampH(int h) => h.clamp(0, 23);
    final plan = TodayPlanData(
      items: [
        _habit('st', 'Stretch 10 minutes', hm(clampH(now.hour - 1), 0)),
        _habit('wk', 'Walk 20 minutes', hm(clampH(now.hour + 1), 0)),
        _habit('rd', 'Read before bed', hm(clampH(now.hour + 3), 30)),
        _habit('wa', 'Drink 8 glasses of water', 'Anytime'),
        _med('vd', 'Vitamin D', '2000 IU'),
        _med('mg', 'Magnesium', '200 mg'),
      ],
      resolvedItems: [
        _habit('mw', 'Morning walk', '07:00', done: true),
        _habit('jn', 'Journal', 'Anytime', done: true),
        _med('ls', 'Lisinopril', '10 mg', status: DoseStatus.taken),
      ],
      plannedCount: 9,
      remainingCount: 6,
      overdueCount: 0,
      summaryText: '6 items remaining',
    );
    final key = GlobalKey();
    for (final (name, b) in [
      ('daily_summary_page_dark', Brightness.dark),
      ('daily_summary_page_light', Brightness.light),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await pumpSeeded(tester, plan, brightness: b, boundaryKey: key);
      await openPage(tester);
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 3.0);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(out).create(recursive: true);
        await File('$out/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
    }
  });
}
