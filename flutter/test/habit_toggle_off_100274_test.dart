import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'dad_field_reports_test.dart'
    show FakeSummaryHc, MemoryStore, cacheWith, planStoreWith;
import 'test_helpers.dart';

/// Package A (VC 100274) — habit toggle-off fix, fail-first.
///
/// ROOT CAUSE (pinned by reproduction against the real jot-server
/// response shapes): the ON fix (1f23919e) gave [_writeHabit] a
/// write-time reconciliation retry — a habit write that answers
/// "habit not found" re-pulls the habits, resolves the replacement
/// id, and retries once. Its detector, `TabsBackend._habitNotFound`,
/// only recognizes a 404 body with `code == 'HABIT_NOT_FOUND'`.
/// The real server never sends that shape:
///   - POST /api/habits/log → 404 `{"error":"habit_not_found"}`
///     (jot-server/src/routes/habits.js, POST /log handler)
///   - PATCH /api/habits/:id → 404 `{"error":"Habit not found"}`
///     (same file, PATCH handler)
/// so against the real server the retry NEVER fires (the existing
/// client fakes model the 404 with the `code` field the client
/// expects, which is why the shipped suites stay green).
///
/// Field shape (Dad, VC 100273): the Habits screen loads fine —
/// the fetch-time reconciliation binds it to live ids, so
/// toggling ON works. When the habit row is deleted and recreated
/// server-side AFTER the screen loaded (Dad's documented
/// delete+recreate drift, cf. the p8 repro in
/// habit_reconciliation_p6_p9_test.dart), the OFF write goes to
/// the stale id, draws the real server's 404, and — with the
/// detector blind — is classified refused with no retry: the
/// screen reverts to the checked state ("all done") while the
/// Daily Summary, reading the recreated habit with no log for
/// today, counts the habit as remaining. The surfaces split and
/// the toggle fails.
///
/// These tests script the fake with the REAL server shapes. On
/// the base head the drift tests fail behaviorally (refusal copy,
/// revert, exactly one log POST — no retry); the guard tests pass
/// before and after.
class _RealServer {
  List<Map<String, dynamic>> habits;
  List<Map<String, dynamic>> entries = [];
  final List<String> requestLog = [];
  final List<Map<String, dynamic>> logPosts = [];

  _RealServer(this.habits);

  http.Client get client => MockClient(_handle);

  Map<String, dynamic> _pullBody() => {
        'entries': [
          for (final e in entries)
            {
              'id': '${e['id']}',
              'categoryId': '${e['categoryId']}',
              'body': e['body'],
              'chips': '[]',
              'manualText': '',
              'timestamp': '${e['timestamp']}',
              'updatedAt': '${e['timestamp']}',
            },
        ],
        'categories': [
          {'id': 4, 'name': 'Goals & Habits'},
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
    if (request.method == 'GET' && path == '/api/habits') {
      return http.Response(jsonEncode({'habits': habits}), 200);
    }
    if (request.method == 'POST' && path == '/api/habits/log') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      logPosts.add(body);
      final id = '${body['habit_id']}';
      final date = '${body['completed_date']}';
      final done = body['is_completed'] == true;
      if (!habits.any((h) => '${h['id']}' == id)) {
        // REAL jot-server shape (habits.js POST /log).
        return http.Response('{"error":"habit_not_found"}', 404);
      }
      habits = [
        for (final h in habits)
          if ('${h['id']}' == id)
            {
              ...h,
              'logs': done
                  ? {...(h['logs'] as List).map((e) => '$e'), date}.toList()
                  : (h['logs'] as List)
                      .map((e) => '$e')
                      .where((d) => d != date)
                      .toList(),
            }
          else
            h,
      ];
      return http.Response('{"success":true}', 200);
    }
    if (request.method == 'PATCH' && path.startsWith('/api/habits/')) {
      final id = Uri.decodeComponent(path.substring('/api/habits/'.length));
      final idx = habits.indexWhere((h) => '${h['id']}' == id);
      if (idx < 0) {
        // REAL jot-server shape (habits.js PATCH /:id).
        return http.Response('{"error":"Habit not found"}', 404);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      habits[idx] = {...habits[idx], ...body};
      return http.Response(jsonEncode({'habit': habits[idx]}), 200);
    }
    if (request.method == 'POST' && path == '/api/sync/entries') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      for (final raw in (body['entries'] as List)) {
        final row = (raw as Map).cast<String, dynamic>();
        entries.add({
          'id': row['id'],
          'categoryId': row['categoryClientId'] ?? row['categoryId'],
          'body': row['body'],
          'timestamp': row['timestamp'],
        });
      }
      return http.Response('{"success":true}', 200);
    }
    if (request.method == 'DELETE' && path.startsWith('/api/sync/entries/')) {
      final id = path.split('/').last;
      entries.removeWhere((e) => '${e['id']}' == id);
      return http.Response('{"deleted":true}', 200);
    }
    return http.Response('{}', 404);
  }

  /// Server-side delete + recreate under a new id (Dad's drift):
  /// same title/time/color, fresh row, no logs.
  void recreateAs(String newId) {
    final old = habits.single;
    habits = [
      {
        'id': newId,
        'title': old['title'],
        'target_time': old['target_time'] ?? 'Anytime',
        if (old.containsKey('color')) 'color': old['color'],
        'logs': <String>[],
      },
    ];
  }
}

String _todayStr() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-'
      '${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

const _connection =
    'Could not update that habit. Check your connection and try again.';
const _refused =
    'Could not update that habit. Our server did not accept the change.';

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  _RealServer checkedServer() {
    final s = _RealServer([
      {
        'id': 'old-id',
        'title': 'Morning walk',
        'target_time': 'Anytime',
        'logs': [_todayStr()],
      },
    ]);
    s.entries.add({
      'id': '3f6b8f2e-9c1d-4e5a-8b7c-1a2b3c4d5e6f',
      'categoryId': 4,
      'body': 'Completed habit: Morning walk',
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    return s;
  }

  group('Package A — toggle-off under server-side delete+recreate drift',
      () {
    testWidgets(
        'T1: OFF toggle retries against the recreated habit and '
        'completes with no error', (tester) async {
      final server = checkedServer();
      final session = FakeSessionStore()..token = 'tok';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      await tester.pumpWidget(MaterialApp(home: HabitsScreen(backend: backend)));
      await settle(tester);
      expect(find.text('1/1 DONE'), findsOneWidget);

      // Drift lands after the screen loaded (p8 state).
      server.recreateAs('new-id');

      await tester.tap(find.text('Morning walk'));
      await settle(tester);

      expect(find.text(_connection), findsNothing);
      expect(find.text(_refused), findsNothing);
      expect(find.text('0/1 DONE'), findsOneWidget,
          reason: 'the accepted OFF toggle stands on screen');
      // The write was retried exactly once, against the live id.
      expect(server.logPosts, hasLength(2));
      expect(server.logPosts[0]['habit_id'], 'old-id');
      expect(server.logPosts[1]['habit_id'], 'new-id');
      expect(server.logPosts[1]['is_completed'], isFalse);
      // The History mirror delete ran and the entry is gone.
      expect(server.requestLog,
          contains('DELETE /api/sync/entries/3f6b8f2e-9c1d-4e5a-8b7c-1a2b3c4d5e6f'));
      expect(server.entries, isEmpty);
    });

    testWidgets(
        'T2: after the drift OFF toggle, the Daily Summary remaining '
        'count agrees with the Habits screen', (tester) async {
      final server = checkedServer();
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      await tester.pumpWidget(MaterialApp(home: HabitsScreen(backend: backend)));
      await settle(tester);
      server.recreateAs('new-id');
      await tester.tap(find.text('Morning walk'));
      await settle(tester);
      expect(find.text('0/1 DONE'), findsOneWidget,
          reason: 'Habits screen: the habit is NOT done after OFF');

      final loader = TodaySummaryLoader(
        backend: backend,
        hc: FakeSummaryHc(),
        planStore: planStoreWith(MemoryStore()),
        cache: cacheWith(MemoryStore()),
        sessionStore: session,
      );
      final data = await loader.loadPlan();
      expect(data.pullSucceeded, isTrue);
      expect(data.plan.remainingCount, 1,
          reason: 'Daily Summary: the same habit counts as remaining');
      final item =
          data.plan.items.singleWhere((i) => i.title == 'Morning walk');
      expect(item.isCompleted, isFalse);
    });

    testWidgets(
        'T3: ON toggle under the same drift also retries and completes '
        '(the ON fix regression surface)', (tester) async {
      final server = _RealServer([
        {
          'id': 'old-id',
          'title': 'Morning walk',
          'target_time': 'Anytime',
          'logs': <String>[],
        },
      ]);
      final session = FakeSessionStore()..token = 'tok';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      await tester.pumpWidget(MaterialApp(home: HabitsScreen(backend: backend)));
      await settle(tester);
      expect(find.text('0/1 DONE'), findsOneWidget);
      server.recreateAs('new-id');

      await tester.tap(find.text('Morning walk'));
      await settle(tester);

      expect(find.text(_connection), findsNothing);
      expect(find.text(_refused), findsNothing);
      expect(find.text('1/1 DONE'), findsOneWidget);
      expect(server.logPosts, hasLength(2));
      expect(server.logPosts[1]['habit_id'], 'new-id');
      expect(server.logPosts[1]['is_completed'], isTrue);
      expect(server.habits.single['logs'], [_todayStr()]);
    });

    test(
        'T4: data layer — logHabitDetailed and logHabit retry the real '
        'server 404 shape; a truly deleted habit still reports '
        'not-found', () async {
      final server = checkedServer();
      final session = FakeSessionStore()..token = 'tok';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      // Bind the snapshot the retry reconciles against.
      expect(await backend.fetchHabits(), hasLength(1));
      server.recreateAs('new-id');

      final outcome = await backend.logHabitDetailed(
          habitId: 'old-id', date: _todayStr(), completed: false);
      expect(outcome, HabitWriteOutcome.success);
      expect(server.logPosts, hasLength(2));
      expect(server.logPosts[1]['habit_id'], 'new-id');

      // Bool path (Daily Summary): success, and onHabitNotFound is
      // NOT called — the habit was found, under its new id.
      final server2 = checkedServer();
      final backend2 =
          TabsBackend(client: server2.client, sessionStore: session);
      expect(await backend2.fetchHabits(), hasLength(1));
      server2.recreateAs('new-id');
      var notFound = false;
      final ok = await backend2.logHabit(
        habitId: 'old-id',
        date: _todayStr(),
        completed: false,
        onHabitNotFound: () => notFound = true,
      );
      expect(ok, isTrue);
      expect(notFound, isFalse);

      // Truly gone (deleted, never recreated): the detector still
      // recognizes the real shape, the retry finds no replacement,
      // and the write reports its honest failure class.
      final server3 = checkedServer();
      final backend3 =
          TabsBackend(client: server3.client, sessionStore: session);
      expect(await backend3.fetchHabits(), hasLength(1));
      server3.habits = [];
      final gone = await backend3.logHabitDetailed(
          habitId: 'old-id', date: _todayStr(), completed: false);
      expect(gone, HabitWriteOutcome.refused);
      var goneNotified = false;
      final goneOk = await backend3.logHabit(
        habitId: 'old-id',
        date: _todayStr(),
        completed: false,
        onHabitNotFound: () => goneNotified = true,
      );
      expect(goneOk, isFalse);
      expect(goneNotified, isTrue,
          reason: 'the real server 404 shape must reach the '
              'not-found callback the summary card relies on');
    });

    test(
        'T5: PATCH under drift retries with the real server 404 shape',
        () async {
      final server = checkedServer();
      final session = FakeSessionStore()..token = 'tok';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      expect(await backend.fetchHabits(), hasLength(1));
      server.recreateAs('new-id');

      var notFound = false;
      final ok = await backend.updateHabitTargetTime(
        habitId: 'old-id',
        targetTime: '07:30',
        onHabitNotFound: () => notFound = true,
      );
      expect(ok, isTrue);
      expect(notFound, isFalse);
      expect(server.habits.single['target_time'], '07:30');
    });

    test(
        'T6 (guard): a 404 with an unrelated error body does NOT '
        'trigger the reconciliation retry', () async {
      final client = MockClient((request) async {
        if (request.url.path == '/api/habits/log') {
          return http.Response('{"error":"rate_limited"}', 404);
        }
        return http.Response('{}', 404);
      });
      final backend = TabsBackend(
          client: client, sessionStore: FakeSessionStore()..token = 'tok');
      final outcome = await backend.logHabitDetailed(
          habitId: 'h1', date: _todayStr(), completed: false);
      expect(outcome, HabitWriteOutcome.refused);
    });

    test('T7: ship marker is present with its ruled value', () {
      expect(TabsBackend.habitToggleOffMarker, 'habit_toggle_off_v1');
    });
  });
}
