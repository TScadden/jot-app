import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/home/hc_repair_card.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'test_helpers.dart';

/// Dad's field reports (Dec 6, 2026, evening) — regression suite
/// for the three reports from the closed-track tester thread:
///
/// 1. The Health Connect re-approve flow looped: it spun, then
///    returned to the same re-approve button, and only an app
///    restart connected him. Convicted: the flow's verdict was
///    decided by re-probing ONLY the Steps type, while the card
///    is raised by ANY vitals core read (HR / calories / sleep)
///    failing with a SecurityException — the flow could certify
///    "cleared" for a wedge it never measured, and the host's
///    reload immediately re-derived the wedge from the same
///    reads. The verdict probe must measure the core types.
/// 2. A Today's Plan tap animated the row away and the item came
///    back. Convicted: the loader's completion write posted the
///    completion ENTRY — the plan's only completion evidence —
///    LAST, behind the notification re-projection whose bridge
///    calls can stall; a stall stranded the check-off with the
///    habit-side log landed and the entry never posted.
/// 3. A habit marked Done in the Habits panel still showed open
///    (then overdue) in Today's Plan. Convicted: the Habits
///    screen wrote only the habit-side record; Today's Plan
///    derives completion ONLY from the Round 41 log entry, which
///    that screen never wrote. Both surfaces must write the same
///    completion evidence (and un-completing must remove it).

// ---------------------------------------------------------------------------
// Shared in-memory stores / fakes
// ---------------------------------------------------------------------------

class MemoryStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

TodayPlanStore planStoreWith(MemoryStore s) {
  final store = TodayPlanStore.testInstance();
  store.debugSetStore(read: s.read, write: s.write, delete: s.delete);
  return store;
}

TodaySummaryCache cacheWith(MemoryStore s) {
  final cache = TodaySummaryCache.testInstance();
  cache.debugSetStore(read: s.read, write: s.write, delete: s.delete);
  return cache;
}

class FakeSummaryHc extends HealthConnectService {
  @override
  Future<int?> readSleepMinutes(String dateStr) async => null;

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

/// A notification service whose scheduling calls never complete —
/// the documented bridge-stall shape (a live channel call whose
/// completion can stall indefinitely).
class StuckNotificationService extends FakeReminderNotificationService {
  @override
  Future<void> scheduleOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required DateTime when,
    required bool highImportance,
  }) =>
      Completer<void>().future;

  @override
  Future<void> cancel(int id) => Completer<void>().future;
}

// ---------------------------------------------------------------------------
// Stateful fake server for items 2 + 3 (habits + sync entries)
// ---------------------------------------------------------------------------

class DadServer {
  final List<Map<String, dynamic>> habits;
  final List<Map<String, dynamic>> entries = [];
  final List<String> requestLog = [];
  bool failEntryPosts = false;

  DadServer(this.habits);

  http.Client get client => MockClient(_handle);

  List<Map<String, dynamic>> get completionEntries => entries
      .where((e) => '${e['body']}'.startsWith('Completed habit:'))
      .toList();

  Map<String, dynamic> _pullBody() => {
        'entries': [
          for (final e in entries)
            {
              'id': '${e['id']}',
              'categoryId': '${e['categoryId']}',
              'body': e['body'],
              'chips': e['chips'] ?? '[]',
              'manualText': e['manualText'] ?? '',
              'timestamp': '${e['timestamp']}',
              'updatedAt': '${e['updatedAt']}',
            },
        ],
        'categories': [
          {'id': 1, 'name': 'Symptoms'},
          {'id': 4, 'name': 'Goals & Habits'},
          {'id': 8, 'name': 'Medication'},
        ],
        'profile': {'medications': '[]', 'reminders': '[]'},
        'isUnlimited': true,
        'isAdmin': false,
      };

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    requestLog.add('${request.method} $path');
    if (request.method == 'GET' && path == '/api/sync/pull') {
      return http.Response(jsonEncode(_pullBody()), 200);
    }
    if (request.method == 'POST' && path == '/api/sync/entries') {
      if (failEntryPosts) return http.Response('{}', 500);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      for (final raw in (body['entries'] as List)) {
        final row = (raw as Map).cast<String, dynamic>();
        entries.removeWhere((e) => '${e['id']}' == '${row['id']}');
        entries.add({
          'id': row['id'],
          'categoryId': row['categoryClientId'] ?? row['categoryId'],
          'body': row['body'],
          'chips': row['chips'],
          'manualText': row['manualText'],
          'timestamp': row['timestamp'],
          'updatedAt': row['updatedAt'],
        });
      }
      return http.Response('{"success":true}', 200);
    }
    if (request.method == 'DELETE' && path.startsWith('/api/sync/entries/')) {
      final id = path.split('/').last;
      entries.removeWhere((e) => '${e['id']}' == id);
      return http.Response('{"success":true}', 200);
    }
    if (request.method == 'GET' && path == '/api/habits') {
      return http.Response(jsonEncode({'habits': habits}), 200);
    }
    if (request.method == 'POST' && path == '/api/habits/log') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final date = body['completed_date'] as String;
      for (var i = 0; i < habits.length; i++) {
        final h = habits[i];
        if ('${h['id']}' == '${body['habit_id']}') {
          final logs = (h['logs'] as List).cast<String>();
          habits[i] = {
            ...h,
            'logs': body['is_completed'] == true
                ? [...logs, date]
                : logs.where((l) => l != date).toList(),
          };
        }
      }
      return http.Response('{"success":true}', 200);
    }
    return http.Response('{}', 404);
  }
}

String todayStr() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-'
      '${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

/// A target time two hours ago, so a still-open habit reads
/// overdue in the plan (guarded by the caller near midnight).
String pastTarget() {
  final t = DateTime.now().subtract(const Duration(hours: 2));
  return '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);
  setUp(() {
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    HealthHistoryStore.instance.debugReset();
  });
  setUp(mockHealthConnectUnavailable);

  ({TodaySummaryLoader loader, TabsBackend backend}) loaderFor(
      DadServer server,
      {ReminderNotificationService? notificationService}) {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    final backend = TabsBackend(client: server.client, sessionStore: session);
    final loader = TodaySummaryLoader(
      backend: backend,
      hc: FakeSummaryHc(),
      planStore: planStoreWith(MemoryStore()),
      cache: cacheWith(MemoryStore()),
      sessionStore: session,
      notificationService: notificationService,
    );
    return (loader: loader, backend: backend);
  }

  Future<List<TodayPlanItem>> openItems(TodaySummaryLoader loader) async =>
      (await loader.loadPlan()).plan.items;

  // -------------------------------------------------------------------------
  group('Item 3 — Habits panel and Today\'s Plan share one completion '
      'record', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets(
        'checking off in the Habits panel posts the completion entry '
        'and Today\'s Plan no longer shows the habit open',
        (tester) async {
      final server = DadServer([
        {
          'id': 'h1',
          'title': 'Morning walk',
          'target_time': pastTarget(),
          'logs': <String>[],
        },
      ]);
      final session = FakeSessionStore()..token = 'tok';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      await tester.pumpWidget(MaterialApp(
        home: HabitsScreen(backend: backend),
      ));
      await settle(tester);
      expect(find.text('Morning walk'), findsOneWidget);

      await tester.tap(find.text('Check in'));
      await settle(tester);

      expect(server.completionEntries, hasLength(1),
          reason: 'the Habits-panel check-off must write the same '
              'completion entry the plan reads; requests: '
              '${server.requestLog}');
      expect(server.completionEntries.single['body'],
          'Completed habit: Morning walk');

      final h = loaderFor(server);
      final items = await tester.runAsync(() => openItems(h.loader));
      expect(items!.where((i) => i.title == 'Morning walk'), isEmpty,
          reason: 'a habit completed in the Habits panel must not '
              'stand open (and overdue) in Today\'s Plan');
    });

    testWidgets(
        'un-checking in the Habits panel removes the completion entry '
        'and the habit stands open in Today\'s Plan again',
        (tester) async {
      final now = DateTime.now();
      final server = DadServer([
        {
          'id': 'h1',
          'title': 'Morning walk',
          'target_time': pastTarget(),
          'logs': [todayStr()],
        },
      ]);
      server.entries.add({
        'id': 'seed-entry-1',
        'categoryId': 4,
        'body': 'Completed habit: Morning walk',
        'chips': '[]',
        'manualText': '',
        'timestamp': now.millisecondsSinceEpoch,
        'updatedAt': now.millisecondsSinceEpoch,
      });
      final session = FakeSessionStore()..token = 'tok';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      await tester.pumpWidget(MaterialApp(
        home: HabitsScreen(backend: backend),
      ));
      await settle(tester);

      await tester.tap(find.textContaining('Done'));
      await settle(tester);

      expect(server.completionEntries, isEmpty,
          reason: 'un-checking must remove the standing completion '
              'entry, or the plan keeps reading the habit complete');
      final h = loaderFor(server);
      final items = await tester.runAsync(() => openItems(h.loader));
      expect(items!.where((i) => i.title == 'Morning walk'), hasLength(1),
          reason: 'the un-checked habit must stand open in the plan');
    });
  });

  // -------------------------------------------------------------------------
  group('Item 2 — the plan check-off lands its evidence promptly', () {
    test(
        'with the notification bridge stalled, setHabitCompleted still '
        'posts the completion entry and completes', () async {
      final server = DadServer([
        {
          'id': 'h1',
          'title': 'Morning walk',
          'target_time': 'Anytime',
          'logs': <String>[],
        },
      ]);
      final h = loaderFor(server,
          notificationService: StuckNotificationService());
      final items = await openItems(h.loader);
      final item = items.singleWhere((i) => i.title == 'Morning walk');

      final done = h.loader.setHabitCompleted(item, true);
      // The entry — the plan's only completion evidence — must land
      // promptly, NOT behind the stalled re-projection.
      final sw = Stopwatch()..start();
      while (server.completionEntries.isEmpty) {
        if (sw.elapsed > const Duration(seconds: 5)) {
          fail('completion entry never posted behind a stalled '
              'notification re-projection; requests: '
              '${server.requestLog}');
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // And the write itself must complete (bounded), so the card's
      // action chain drains and its reconciling reload can run.
      expect(await done.timeout(const Duration(seconds: 20)), isTrue);
      final after = await openItems(h.loader);
      expect(after.where((i) => i.title == 'Morning walk'), isEmpty);
    });

    test('un-completing from the plan path removes the completion entry',
        () async {
      final now = DateTime.now();
      final server = DadServer([
        {
          'id': 'h1',
          'title': 'Morning walk',
          'target_time': 'Anytime',
          'logs': [todayStr()],
        },
      ]);
      server.entries.add({
        'id': 'seed-entry-1',
        'categoryId': 4,
        'body': 'Completed habit: Morning walk',
        'chips': '[]',
        'manualText': '',
        'timestamp': now.millisecondsSinceEpoch,
        'updatedAt': now.millisecondsSinceEpoch,
      });
      final h = loaderFor(server);
      final planItem = TodayPlanItem(
        id: 'habit_h1',
        kind: PlanItemKind.habit,
        title: 'Morning walk',
        timeDisplay: '',
        isCompleted: true,
        habitId: 'h1',
      );
      expect(await h.loader.setHabitCompleted(planItem, false), isTrue);
      expect(server.completionEntries, isEmpty,
          reason: 'un-completing must delete the standing entry, or '
              'the plan keeps reading the habit complete');
      final after = await openItems(h.loader);
      expect(after.where((i) => i.title == 'Morning walk'), hasLength(1));
    });

    test('a failed entry post no longer fails a landed check-off '
        '(no restore-then-vanish flicker on the Daily Summary)',
        () async {
      final server = DadServer([
        {
          'id': 'h1',
          'title': 'Morning walk',
          'target_time': 'Anytime',
          'logs': <String>[],
        },
      ])
        ..failEntryPosts = true;
      final h = loaderFor(server);
      final items = await openItems(h.loader);
      final item = items.singleWhere((i) => i.title == 'Morning walk');
      expect(await h.loader.setHabitCompleted(item, true), isTrue);
      final after = await openItems(h.loader);
      expect(after.where((i) => i.title == 'Morning walk'), isEmpty,
          reason: 'the habit log landed, so the plan reads it done');
    });
  });

  // -------------------------------------------------------------------------
  group('Item 1 — the repair verdict measures the reads that raised '
      'the card', () {
    testWidgets(
        'Steps clean but the HR read still SecurityException-blocked: '
        'the flow must NOT certify the repair cleared',
        (tester) async {
      final hc = _CoreWedgeHc()..hrWedged = true;
      final outcomes = <HcRepairOutcome>[];
      await tester.pumpWidget(MaterialApp(
        home: _FlowHost(service: hc, outcomes: outcomes),
      ));
      await tester.pump();

      await tester.tap(find.text(hcRepairCardButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Continue'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      // Let the verdict probes and the bounded re-probe run.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(outcomes, hasLength(1));
      expect(outcomes.single, HcRepairOutcome.stillWedged,
          reason: 'the HR read — the evidence that raises the card — '
              'is still wedged, so the repair did not clear it; a '
              'Steps-only verdict certifies a repair that the '
              'host\'s reload immediately contradicts');
      expect(find.text(HealthConnectService.staleGrantMessage),
          findsOneWidget);
    });

    testWidgets(
        'a core wedge that settles during the bounded re-probe '
        'clears the repair', (tester) async {
      final hc = _CoreWedgeHc()..hrWedgeReadsRemaining = 1;
      final outcomes = <HcRepairOutcome>[];
      await tester.pumpWidget(MaterialApp(
        home: _FlowHost(service: hc, outcomes: outcomes),
      ));
      await tester.pump();

      await tester.tap(find.text(hcRepairCardButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Continue'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(outcomes, hasLength(1));
      expect(outcomes.single, HcRepairOutcome.cleared,
          reason: 'the first verdict probe can catch the grant '
              'still propagating; one bounded re-probe gives it '
              'seconds to settle inside the flow');
      expect(hc.hrReadCalls, greaterThanOrEqualTo(2),
          reason: 'the verdict must be re-probed, not taken from '
              'the first instantaneous read');
    });

    testWidgets('all core reads clean → cleared (existing behavior)',
        (tester) async {
      final hc = _CoreWedgeHc();
      final outcomes = <HcRepairOutcome>[];
      await tester.pumpWidget(MaterialApp(
        home: _FlowHost(service: hc, outcomes: outcomes),
      ));
      await tester.pump();
      await tester.tap(find.text(hcRepairCardButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Continue'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(outcomes, [HcRepairOutcome.cleared]);
    });
  });
}

/// Repair-flow fake: full grant, Steps probe clean throughout —
/// the wedge lives ONLY in the heart-rate read, the shape the
/// pre-fix flow could not see.
class _CoreWedgeHc extends HealthConnectService {
  bool hrWedged = false;

  /// Number of HR reads that still fail before the grant settles.
  int hrWedgeReadsRemaining = 0;
  int hrReadCalls = 0;

  @override
  Future<HcAvailability> probeAvailability() async => fakeHcSnapshot(
        granted: HealthConnectService.requiredPermissions.toSet(),
        stepsProbe: HcReadProbeOutcome.ok,
        persistedConnected: true,
      );

  @override
  Future<Set<String>> requestPermissions() async =>
      HealthConnectService.requiredPermissions.toSet();

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    hrReadCalls++;
    if (hrWedged || hrWedgeReadsRemaining > 0) {
      if (hrWedgeReadsRemaining > 0) hrWedgeReadsRemaining--;
      return HcReadOutcome(
        value: const [],
        errorCode: 'READ_FAILED',
        errorDetails: 'SecurityException: app was not granted',
      );
    }
    return HcReadOutcome(value: const []);
  }

  @override
  Future<int?> readSleepMinutes(String dateStr) async => 400;

  @override
  Future<int?> readActiveCalories(String dateStr) async => 200;
}

/// Minimal repair-flow host: runs the REAL flow on tap and applies
/// the outcome the way Home/Heart do (stillWedged → second step).
class _FlowHost extends StatefulWidget {
  final HealthConnectService service;
  final List<HcRepairOutcome> outcomes;
  const _FlowHost({required this.service, required this.outcomes});

  @override
  State<_FlowHost> createState() => _FlowHostState();
}

class _FlowHostState extends State<_FlowHost> {
  bool _secondStep = false;
  bool _repairing = false;

  Future<void> _onTap() async {
    setState(() => _repairing = true);
    final result = await runHcRepairFlow(context, widget.service);
    widget.outcomes.add(result.outcome);
    if (!mounted) return;
    setState(() {
      _repairing = false;
      if (result.outcome == HcRepairOutcome.stillWedged) {
        _secondStep = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: HcRepairCard(
        secondStep: _secondStep,
        requesting: _repairing,
        onRepairTap: _onTap,
      ),
    );
  }
}
