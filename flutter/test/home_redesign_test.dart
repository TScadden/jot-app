import 'dart:convert';

import 'package:flutter/material.dart';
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
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/checkin_summary_card.dart';
import 'package:tabs_lab/src/features/home/home_checkin_strip.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';
import 'package:tabs_lab/src/features/badges/badges_screen.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/tools/community_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';

import 'test_helpers.dart';

/// Home redesign (Lab, Nov 9, 2026) — the NEW behavior pins:
/// drawer + "AI Advocate" deep-link, vitals-pill centering and
/// compact size, streak-stack order, the Today Summary sheet
/// hosting the check-in, the header-trailing tap isolation
/// (seventh ruling), the progress fraction (ruling R1), and the
/// verdict chip on today's history row.
///
/// Fixtures follow feeling_checkin_r21_test.dart (mock backend
/// pull + outbox capture) and lab_blackglass_render_test.dart
/// (in-memory stores, cache-seeded plan).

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
    return const [];
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async =>
      const [];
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

/// Stateful fake backend: the pull serves [entries] plus the
/// streak profile (18 current / 68 best); POSTs are captured and
/// reflected into later pulls, like production.
MockClient _mockBackend({
  required List<Map<String, dynamic>> entries,
  required void Function(Map<String, dynamic>) onPost,
}) {
  final serverEntries = List<Map<String, dynamic>>.of(entries);
  return MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': serverEntries,
          'categories': [
            {'id': 1, 'name': 'Symptoms', 'icon': 'Pulse', 'colorHex': '#FF6B6B', 'isDefault': true, 'sortOrder': 1},
            {'id': 4, 'name': 'Goals & Habits', 'icon': 'Target', 'colorHex': '#4ECDC4', 'isDefault': true, 'sortOrder': 4},
            {'id': 6, 'name': 'Mood & Energy', 'icon': 'Mood', 'colorHex': '#FFD93D', 'isDefault': true, 'sortOrder': 6},
            {'id': 8, 'name': 'Medication', 'icon': 'Pill', 'colorHex': '#95E1D3', 'isDefault': true, 'sortOrder': 8},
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
    if (request.url.path == '/api/sync/entries' &&
        request.method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      onPost(body);
      for (final e in (body['entries'] as List)) {
        serverEntries.add((e as Map).cast<String, dynamic>());
      }
      return http.Response('{}', 200);
    }
    return http.Response('not found', 404);
  });
}

/// In-memory key/value store for the summary card's injected
/// plan store / cache in the standalone-card tests.
class _CardMemStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

Map<String, dynamic> _entry({
  required String id,
  required String categoryId,
  required String body,
  String chips = '[]',
}) =>
    {
      'id': id,
      'categoryId': categoryId,
      'body': body,
      'chips': chips,
      'manualText': '',
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    };

Future<void> _bridge(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
  }
  await tester.pump();
  // Elapse the staggered entrances (last timer 320ms) and the
  // vitals count-up so values are final when read.
  await tester.pump(const Duration(seconds: 3));
  await _drainScoreChain(tester);
}

/// Drives the Daily Score history-capture chain to completion:
/// its bounded HC reads park 30s timeout timers, and the
/// single-flight is shared across tests in this file, so a chain
/// left mid-flight in one test leaves pending timers in the
/// next. Alternating real-async drains with pumps (the
/// settingsgear harness pattern) runs it out, then the fake
/// clock elapses past any final bounded-read timer.
Future<void> _drainScoreChain(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.pump(const Duration(seconds: 31));
}

/// Streak upgrade (Nov 2026): committing the Daily Ranking
/// completes the Daily Summary, and a log-entry commit is one of
/// the completion triggers — so the celebration screen
/// legitimately covers Home right after the commit this file's
/// check-in test performs. Dismiss it when shown so the Today
/// Summary face (the surface under test) is onstage again.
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

Future<void> _pumpHome(
  WidgetTester tester, {
  required Size physicalSize,
  required List<Map<String, dynamic>> entries,
  void Function(Map<String, dynamic>)? onPost,
}) async {
  tester.view.physicalSize = physicalSize;
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);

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
  await scoreStore.mergeRefresh([DailyBiometrics(date: today, restingHrBpm: 60)]);
  await scoreStore.replaceScore(today,
      dailyScore: 73, scoreHrv: 73, scoreRestingHr: 73);

  final backend = TabsBackend(
    client: _mockBackend(entries: entries, onPost: onPost ?? (_) {}),
    sessionStore: FakeSessionStore()..token = 'tok',
  );

  // Real font metrics: the default test font is ~1.5x wider than
  // Roboto and overflows fixed rows at 360dp that fit on device
  // (the capture harnesses load Roboto for the same reason).
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await loader.load();
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: HomeScreen(
          weatherApi: WeatherApiClient(client: _mockWeather()),
          tabsBackend: backend,
          logEntryOutbox: LogEntryOutbox.instance,
          healthConnectService: _FakeHc(),
          // Home builds its repository from the HC service alone
          // (default production backend) unless one is injected —
          // the streak/log-count loads ride the repository's
          // backend, so inject it over the mock.
          healthRepository: HealthRepository(hc: _FakeHc(), backend: backend),
          healthHistoryStore: scoreStore,
          dailyScoreSnapshotCapture: ({bool force = false}) async => true,
        ),
      ),
    ),
  );
  await _bridge(tester);
}

/// Opens the summary sheet with fixed pumps (the loaded weather
/// icon animates indefinitely, so pumpAndSettle never settles).
Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.text('Today Summary'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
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

  group('drawer deep-links (AI Advocate + Event Counters + Community)',
      () {
    // Round 5 (founder, Nov 10, 2026) supersedes the Nov 9
    // redesign's "drawer holds exactly one entry" rule: the
    // drawer holds AI Advocate AND Event Counters, and neither
    // has a Settings menu row anymore. Added scope #7 (founder,
    // Nov 20, 2026) adds a third row UNDER Event Counters:
    // Community, moved out of Tools.
    Future<void> openDrawer(WidgetTester tester) async {
      // BADGES package (Nov 20, 2026): Home's settlement hook may
      // have raised the one-time badge unlock dialog over Home —
      // the seeded history crosses badge rungs, exactly the
      // production backfill case. Dismiss it (its 'Done' button)
      // before opening the drawer, as a user would.
      if (find.byType(BadgeUnlockDialog).evaluate().isNotEmpty) {
        await tester.tap(find.descendant(
            of: find.byType(BadgeUnlockDialog),
            matching: find.text('Done')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }
      await tester.tap(find.byKey(const ValueKey('home_drawer_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.byType(Drawer), findsOneWidget);
      expect(find.text('AI Advocate'), findsOneWidget);
      expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
      expect(find.text('Event Counters'), findsOneWidget);
      expect(find.byIcon(Icons.timer), findsOneWidget);
      expect(find.text('Community'), findsOneWidget);
      expect(find.byIcon(Icons.people), findsOneWidget);
      expect(find.text('Badges'), findsOneWidget);
      expect(find.text('Medications'), findsOneWidget);
      expect(find.byIcon(Icons.medication), findsOneWidget);
      // Exactly seven rows: seven tappables inside the drawer —
      // AI Advocate, Event Counters, Community, Wrapped (Wrapped
      // package, Dec 2026), Medications, Badges, plus the Unified
      // Report entry "Generate Weekly Report" in the BOTTOM area
      // (Lane 2, Nov 29, 2026). R5 moved Medications above Badges.
      expect(find.text('Generate Weekly Report'), findsOneWidget);
      expect(find.text('Wrapped'), findsOneWidget);
      // Home mock redesign (Dec 18, 2026): Streak and Gems rows
      // keep those screens reachable now that the pills left
      // Home. CHEST SET package (Dec 22, 2026) adds Profile at the
      // top — ten rows.
      expect(find.text('Streak'), findsOneWidget);
      expect(find.text('Gems'), findsOneWidget);
      expect(find.text('Profile'), findsOneWidget);
      expect(
        find.descendant(
            of: find.byType(Drawer), matching: find.byType(InkWell)),
        findsNWidgets(10),
      );
      expect(
        tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_ai_advocate')))
            .dy,
        lessThan(tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_event_counters')))
            .dy),
      );
      expect(
        tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_event_counters')))
            .dy,
        lessThan(tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_community')))
            .dy),
      );
      // R5 (Wrapped package, Dec 2026): Medications moved above
      // Badges — Badges is last in its group.
      expect(
        tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_community')))
            .dy,
        lessThan(tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_medications')))
            .dy),
      );
      expect(
        tester
            .getTopLeft(
                find.byKey(const ValueKey('home_drawer_medications')))
            .dy,
        lessThan(tester
            .getTopLeft(find.byKey(const ValueKey('home_drawer_badges')))
            .dy),
      );
    }

    testWidgets(
        'tapping "AI Advocate" pushes Settings at the AI page, and '
        'back exits to Home', (tester) async {
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
      );

      await openDrawer(tester);

      await tester
          .tap(find.byKey(const ValueKey('home_drawer_ai_advocate')));
      await _bridge(tester);

      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(
        find.descendant(
            of: find.byType(AppBar),
            matching: find.text('AI & Clinical Advocate')),
        findsOneWidget,
      );

      // Back from the deep-linked AI page exits to Home (the
      // openAiKnowledge special case), not to the Settings menu.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      await _drainScoreChain(tester);
    });

    testWidgets(
        'tapping "Event Counters" pushes Settings at the Event '
        'Counters page, and back exits to Home', (tester) async {
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
      );

      await openDrawer(tester);

      await tester
          .tap(find.byKey(const ValueKey('home_drawer_event_counters')));
      await _bridge(tester);

      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(
        find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Event Counters')),
        findsOneWidget,
      );

      // Back from the deep-linked counters page exits to Home
      // (the openEventCounters special case), not to the
      // Settings menu — the menu no longer lists counters.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      await _drainScoreChain(tester);
    });

    testWidgets(
        'tapping "Community" pushes the Community screen (the same '
        'screen the Tools tile opened), and back exits to Home',
        (tester) async {
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
      );

      await openDrawer(tester);

      await tester.tap(find.byKey(const ValueKey('home_drawer_community')));
      await _bridge(tester);

      // The SAME Community screen: same widget, same AppBar title.
      expect(find.byType(CommunityToolScreen), findsOneWidget);
      expect(
        find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Community')),
        findsOneWidget,
      );

      // Back from Community exits to Home.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.byType(CommunityToolScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      await _drainScoreChain(tester);
    });
  });

  group('header corner buttons (Vera F1/F3, Juno C3)', () {
    Finder circleIn(Finder ancestor) => find.descendant(
          of: ancestor,
          matching: find.byWidgetPredicate((widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).shape ==
                  BoxShape.circle),
        );

    void expectBorderedCircle(WidgetTester tester, Finder circle) {
      expect(circle, findsOneWidget);
      final rect = tester.getRect(circle);
      expect(rect.width, 40);
      expect(rect.height, 40);
      final decoration =
          tester.widget<Container>(circle).decoration as BoxDecoration;
      // Home finish (Dec 3, 2026): in Dark the circle carries
      // the shared NotelGlass construction (gradient fill +
      // glass border) instead of the flat surface fill +
      // hairline this helper originally pinned. Geometry,
      // border width, and the same-construction-both-buttons
      // invariant are unchanged.
      final gradient = decoration.gradient as LinearGradient;
      expect(gradient.colors,
          [NotelGlass.fillTop, NotelGlass.fillBottom]);
      final border = decoration.border as Border;
      expect(border.top.color, NotelGlass.borderColor);
      expect(border.top.width, 1);
    }

    testWidgets(
        'gear renders inside a 40dp bordered circle; drawer-button '
        'hit rect is 48x48 with its 40dp circle centered; the drawer '
        'button carries the Menu tooltip and semantics label',
        (tester) async {
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
      );

      final drawerBtn = find.byKey(const ValueKey('home_drawer_button'));
      final gear = find.byKey(const ValueKey('home_settings_gear'));

      // F3: the keyed InkWell covers the full 48x48 slot (slot
      // edges unmoved), CircleBorder retained, and the 40dp
      // bordered circle is centered inside it.
      final drawerRect = tester.getRect(drawerBtn);
      expect(drawerRect.width, 48);
      expect(drawerRect.height, 48);
      expect(tester.widget<InkWell>(drawerBtn).customBorder,
          isA<CircleBorder>());
      final drawerCircle = circleIn(drawerBtn);
      expectBorderedCircle(tester, drawerCircle);
      expect(tester.getRect(drawerCircle).center, drawerRect.center);

      // Juno C3: accessible name 'Menu' — tooltip AND semantics.
      expect(find.byTooltip('Menu'), findsOneWidget);
      expect(find.bySemanticsLabel('Menu'), findsWidgets);
      final semanticsWidget = tester.widgetList<Semantics>(find
          .ancestor(of: drawerBtn, matching: find.byType(Semantics)));
      expect(
        semanticsWidget.any((s) => s.properties.label == 'Menu'),
        isTrue,
      );

      // F1: the gear glyph (24dp, textPrimary) renders inside a
      // 40dp bordered circle with the same construction as the
      // hamburger, centered in the gear's slot.
      // Header alignment package (Nov 10, 2026): the slot widened
      // 48 → 62dp wide (height stays 48) so the gear's center axis
      // matches the Daily Score slot in the corner band below.
      final gearRect = tester.getRect(gear);
      expect(gearRect.width, 62);
      expect(gearRect.height, 48);
      final gearCircle = circleIn(gear);
      expectBorderedCircle(tester, gearCircle);
      expect(tester.getRect(gearCircle).center, gearRect.center);
      final glyph = tester.widget<Icon>(find.descendant(
          of: gear, matching: find.byIcon(Icons.settings)));
      expect(glyph.size, 24);
      expect(glyph.color, NotelColors.textPrimary);
      expect(find.byTooltip('Settings'), findsOneWidget);
      await _drainScoreChain(tester);
    });
  });

  group('check-in relocation + Bandit overlap (round 4)', () {

    testWidgets(
        'tapping 3 in the strip commits Daily Ranking through Home '
        '(same write path); the strip clears and the score shows '
        'on the Today Summary face + sheet summary; the sheet has '
        'no 1–5 input', (tester) async {
      Map<String, dynamic>? posted;
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
        onPost: (body) => posted = body,
      );

      await tester.tap(find.descendant(
        of: find.byType(HomeCheckInStrip),
        matching: find.text('3'),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      // The commit completed the summary → the celebration may
      // be covering Home (see _dismissCelebrationIfShown).
      await _dismissCelebrationIfShown(tester);

      expect(posted, isNotNull);
      final rows = posted!['entries'] as List<dynamic>;
      expect(rows, hasLength(1));
      final row = rows.single as Map<String, dynamic>;
      expect(row['categoryId'], 6);
      expect(row['body'], 'Feeling: 3/5 Today');
      expect(row['chips'], '["Daily Ranking"]');

      // Top area cleared; the score is on the card face.
      expect(find.byType(HomeCheckInStrip), findsNothing);
      expect(find.text('how are you feeling?'), findsNothing);
      expect(
          find.byKey(const ValueKey('todaySummaryCheckInLine')),
          findsOneWidget);
      // Juno reconciliation Q2: the face line carries the
      // 'Morning Score: ' prefix over the Item 7.1 label.
      expect(find.text('Morning Score: 3 · Average'), findsOneWidget);

      // The sheet's check-in section is display-only now: the
      // summary row, and NO 1–5 input anywhere in the sheet.
      await _openSheet(tester);
      expect(find.byType(CheckInSummaryCard), findsOneWidget);
      expect(find.byType(FeelingCheckInCard), findsNothing);
      expect(find.byType(HomeCheckInStrip), findsNothing);
      // The full-screen page (Dec 19, 2026) covers the face line,
      // so only the page's bare Item 7.1 summary label shows.
      expect(find.text('Morning Score: 3 · Average'), findsNothing);
      expect(find.text('3 · Average'), findsOneWidget);
      // The commit re-ran Home's health load, which starts a
      // fresh history-capture flight — drain it before teardown.
      await _drainScoreChain(tester);
    });

    testWidgets(
        'unscored sheet section is display-only: prompt row, no '
        'input, tapping it writes nothing', (tester) async {
      Map<String, dynamic>? posted;
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
        onPost: (body) => posted = body,
      );

      await _openSheet(tester);
      expect(
          find.byKey(const ValueKey('todaySheetCheckInDisplayOnly')),
          findsOneWidget);
      expect(find.byType(FeelingCheckInCard), findsNothing);
      // The top strip (the real input) is covered by the full-screen
      // page (Dec 19, 2026); the page's display-only row is the
      // label + 'one tap on Home' supporting text.
      expect(find.text('how are you feeling?'), findsNothing);
      expect(find.text('Morning Score'), findsOneWidget);
      expect(
          find.text("one tap on Home, whenever you're ready"),
          findsOneWidget);

      await tester.tap(
          find.byKey(const ValueKey('todaySheetCheckInDisplayOnly')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(posted, isNull);
      await _drainScoreChain(tester);
    });

  });

  group('summary card header trailing (seventh ruling)', () {
    testWidgets(
        'the trailing widget (weather on Home) takes its OWN tap '
        'and does NOT open the summary sheet', (tester) async {
      var trailingTaps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TodaySummaryCard(
              backend: TabsBackend(
                client: MockClient(
                    (request) async => http.Response('boom', 500)),
                sessionStore: FakeSessionStore()..token = 'tok',
              ),
              healthConnectService: _FakeHc(),
              headerTrailing: IconButton(
                key: const ValueKey('fake_weather_trailing'),
                onPressed: () => trailingTaps++,
                icon: const Icon(Icons.cloud),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byKey(const ValueKey('fake_weather_trailing')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(trailingTaps, 1);
      expect(find.text("Today's Plan"), findsNothing);

      // Control: the title region still opens the sheet.
      await tester.tap(find.text('Today Summary'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text("Today's Plan"), findsOneWidget);
    });

    testWidgets(
        'Home screen: tapping the middle of TodaySummaryCard opens Daily '
        'Summary while the Daily Score ring corner still opens DailyScoreScreen',
        (tester) async {
      await _pumpHome(
        tester,
        physicalSize: const Size(1080, 2400),
        entries: [_entry(id: '41', categoryId: '1', body: 'headache')],
      );
      if (find.byType(BadgeUnlockDialog).evaluate().isNotEmpty) {
        await tester.tap(find.descendant(
          of: find.byType(BadgeUnlockDialog),
          matching: find.text('Done'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
      }

      final cardRect = tester.getRect(find.byType(TodaySummaryCard));
      final scoreRing = find.byKey(const ValueKey('home_daily_score_corner'));
      expect(scoreRing, findsOneWidget);
      final scoreRingRect = tester.getRect(scoreRing);
      expect(scoreRingRect.contains(cardRect.center), isFalse,
          reason: 'card center must be in the card body, not the score ring');

      // Tap the middle of the Today Summary card body on Home.
      await tester.tapAt(cardRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text("Today's Plan"), findsOneWidget);
      expect(find.byType(DailyScoreScreen), findsNothing);

      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text("Today's Plan"), findsNothing);

      // Existing inner control: tapping the Daily Score ring still opens
      // DailyScoreScreen and does not open Daily Summary.
      await tester.tap(scoreRing);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.byType(DailyScoreScreen), findsOneWidget);
      expect(find.text("Today's Plan"), findsNothing);

      await _drainScoreChain(tester);
    });
  });

  group('progress bar (ruling R1)', () {
    Future<void> pumpSeededCard(
      WidgetTester tester, {
      required TodayPlanData plan,
    }) async {
      final planMem = _CardMemStore();
      final cacheMem = _CardMemStore();
      final planStore = TodayPlanStore.testInstance();
      planStore.debugSetStore(
          read: planMem.read, write: planMem.write, delete: planMem.delete);
      final cache = TodaySummaryCache.testInstance();
      cache.debugSetStore(
          read: cacheMem.read,
          write: cacheMem.write,
          delete: cacheMem.delete);
      await cache.save(
        email: 'a@x.com',
        todayStr: dateStrOf(DateTime.now()),
        plan: plan,
        trends: const [],
      );
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: TodaySummaryCard(
                // The pull fails honestly, so the card stands on
                // its cache seed — the production offline path.
                backend: TabsBackend(
                  client: MockClient(
                      (request) async => http.Response('boom', 500)),
                  sessionStore: session,
                ),
                healthConnectService: _FakeHc(),
                planStore: planStore,
                summaryCache: cache,
                sessionStore: session,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
    }

    testWidgets(
        'skipped dose counts as resolved: planned 4 with 2 open '
        'items puts the marker at the track midpoint', (tester) async {
      // This plan is hand-constructed to isolate the BAR: its
      // resolved = planned − open items = 2 (one taken + one
      // skipped), so progress is exactly 0.5. (The remainingCount
      // literal here is inert for the bar; plans built by
      // buildTodayPlan now count a skipped dose as resolved in
      // remainingCount too — founder ruling, Nov 25, 2026.)
      await pumpSeededCard(
        tester,
        plan: const TodayPlanData(
          items: [
            TodayPlanItem(
              kind: PlanItemKind.medication,
              id: 'med_a_Daily',
              title: 'Med A',
              timeDisplay: 'Daily',
              isCompleted: false,
              dose: '1',
              medKey: 'med-a',
              slot: 'Daily',
            ),
            TodayPlanItem(
              kind: PlanItemKind.medication,
              id: 'med_b_Daily',
              title: 'Med B',
              timeDisplay: 'Daily',
              isCompleted: false,
              dose: '1',
              medKey: 'med-b',
              slot: 'Daily',
            ),
          ],
          plannedCount: 4,
          remainingCount: 3,
          overdueCount: 0,
          summaryText: '3 items remaining',
        ),
      );

      expect(
          find.byKey(const ValueKey('todaySummaryProgressBar')),
          findsOneWidget);
      final track = tester
          .getRect(find.byKey(const ValueKey('todaySummaryProgressTrack')));
      final marker = tester
          .getRect(find.byKey(const ValueKey('todaySummaryProgressMarker')));
      expect(marker.center.dx, closeTo(track.center.dx, 1.5));
      expect(find.byKey(const ValueKey('todaySummaryProgressFinish')),
          findsOneWidget);
      expect(find.byIcon(Icons.sports_score), findsOneWidget);
    });

    testWidgets(
        'skip-only plan: card subtitle, sheet header, and sheet '
        'plan line ALL read complete and progress is 1.0 (the '
        'founder\'s Nov 25, 2026 screenshots as a regression test)',
        (tester) async {
      // The founder's evening: the only open item was a
      // deliberately SKIPPED dose. Before the ruling fix the card
      // read "1 item remaining" over a FULL progress bar and the
      // sheet contradicted itself the same way.
      final now = DateTime.now();
      final plan = buildTodayPlan(
        medications: const [
          SummaryMedication(key: 'uuid-1', name: 'Ivabradine', dose: '7.5 mg'),
        ],
        reminders: const [],
        habits: const [],
        localState: const TodayPlanLocalState(),
        entries: [
          QuickLogEntry(
            id: '10',
            categoryId: '8',
            body: '[Corrected to Skipped] Took Ivabradine 7.5 mg',
            chips: '[]',
            manualText: '',
            timestamp:
                now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
          ),
        ],
        medicationCategoryId: '8',
        now: now,
      );
      expect(plan.remainingCount, 0);
      expect(plan.items, isEmpty);
      await pumpSeededCard(tester, plan: plan);

      // Card face: subtitle complete, progress full (marker at
      // the track's right edge = progress 1.0).
      expect(find.text('Everything planned for today is complete'),
          findsOneWidget);
      expect(find.text('1 item remaining'), findsNothing);
      final track = tester
          .getRect(find.byKey(const ValueKey('todaySummaryProgressTrack')));
      final marker = tester
          .getRect(find.byKey(const ValueKey('todaySummaryProgressMarker')));
      expect(marker.right, closeTo(track.right, 1.0));

      // Full-screen page (Dec 19, 2026): it covers the card, and its
      // header carries the complete line once, none reading remaining.
      await tester.tap(find.text('Today Summary'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text("Today's Plan"), findsOneWidget);
      expect(find.text('Everything planned for today is complete'),
          findsOneWidget);
      expect(find.text('1 item remaining'), findsNothing);
    });

    testWidgets(
        'finish flag badge: fully opaque gradient with the dark '
        'flag (Nov 10, 2026 see-through invariant, kept; paint '
        'superseded by the Home finish, Dec 3, 2026)',
        (tester) async {
      await pumpSeededCard(
        tester,
        plan: const TodayPlanData(
          items: [],
          plannedCount: 4,
          remainingCount: 3,
          overdueCount: 0,
          summaryText: '3 items remaining',
        ),
      );
      final badgeFinder =
          find.byKey(const ValueKey('todaySummaryProgressFinish'));
      expect(badgeFinder, findsOneWidget);
      final badgeRect = tester.getRect(badgeFinder);
      expect(badgeRect.width, 30);
      expect(badgeRect.height, 30);
      final badge = tester.widget<Container>(badgeFinder);
      final decoration = badge.decoration as BoxDecoration;
      // Home finish: the R8 mock's badge — vertical gradient
      // #9A87FF → #6D57EE + the purple glow.
      final gradient = decoration.gradient as LinearGradient;
      expect(gradient.colors,
          [const Color(0xFF9A87FF), const Color(0xFF6D57EE)]);
      expect(decoration.boxShadow, isNotEmpty);
      // The Nov 10, 2026 invariant survives the new paint: the
      // badge is FULLY OPAQUE — no alpha tint anywhere (the
      // see-through badge sampled 1.25:1 against the card).
      for (final stop in gradient.colors) {
        expect(stop.a, 1.0);
      }
      final flag = tester.widget<Icon>(find.byIcon(Icons.sports_score));
      expect(flag.color, const Color(0xFF14102A));
      expect(flag.size, 18);
    });

    testWidgets('plannedCount == 0 renders NO bar (never a fake 0)',
        (tester) async {
      await pumpSeededCard(
        tester,
        plan: const TodayPlanData(
          items: [],
          plannedCount: 0,
          remainingCount: 0,
          overdueCount: 0,
          summaryText: 'No plans recorded today',
        ),
      );
      expect(find.byKey(const ValueKey('todaySummaryProgressBar')),
          findsNothing);
      expect(find.byKey(const ValueKey('todaySummaryProgressTrack')),
          findsNothing);
    });
  });

  group('daily score history verdict chip', () {
    testWidgets(
        "today's row carries the verdict chip; other rows do not",
        (tester) async {
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      store.debugReset();
      final now = DateTime.now();
      final today = historyDateStr(now);
      final yesterday =
          historyDateStr(calendarDaysBefore(now, 1));
      await store.mergeRefresh([
        DailyBiometrics(date: today, restingHrBpm: 60),
        DailyBiometrics(date: yesterday, restingHrBpm: 60),
      ]);
      await store.replaceScore(today,
          dailyScore: 73, scoreHrv: 73, scoreRestingHr: 73);
      await store.replaceScore(yesterday,
          dailyScore: 100, scoreHrv: 100, scoreRestingHr: 100);

      await tester.pumpWidget(
        MaterialApp(
          home: DailyScoreScreen(
            store: store,
            snapshotCapture: ({bool force = false}) async => true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      final chip =
          find.byKey(const ValueKey('daily_score_today_verdict_chip'));
      expect(chip, findsOneWidget);
      expect(
        find.descendant(of: chip, matching: find.text('Good')),
        findsOneWidget,
      );
    });
  });
}
