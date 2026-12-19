import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/tools/habit_strings.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';

import 'dad_field_reports_test.dart' show FakeSummaryHc, MemoryStore, cacheWith, planStoreWith;

import 'test_helpers.dart';

/// Package B (Juno ruling, Dec 11, 2026): the Habits screen's
/// check-in failure copy is split by failure class.
///
/// A check-in is two writes: `POST /api/habits/log`, then the
/// completion-entry mirror (`POST /api/sync/entries` when checking,
/// `DELETE /api/sync/entries/:id` when un-checking). Before the fix
/// both writes collapsed to a 200-only bool, so a COMPLETED response
/// the server refused (the Dec 11 tester's 400) showed "Check your
/// connection". Ruling: a completed non-success response (other than
/// a 401 the refresh path handled) shows the refusal string; every
/// no-answer class shows the connection string; a 2xx is never a
/// refusal.
///
/// The strings are spelled out here as literals (not the
/// HabitStrings constants) so these tests also pin the ruled text
/// byte-exact.
const _connection =
    'Could not update that habit. Check your connection and try again.';
const _refused =
    'Could not update that habit. Our server did not accept the change.';

class _ToggleServer {
  final List<Map<String, dynamic>> habits;
  final List<Map<String, dynamic>> entries = [];
  final List<String> requestLog = [];

  /// Status for `POST /api/habits/log` (null = normal 200 success).
  int? logStatus;

  /// Status for `POST /api/sync/entries` (null = normal 200 success).
  int? entryPostStatus;

  /// Status for `DELETE /api/sync/entries/:id` (null = normal 200).
  int? entryDeleteStatus;

  /// Transport failure (no response at all) on the entries POST.
  bool entryPostThrows = false;

  /// Transport failure (no response at all) on the log POST.
  bool logThrows = false;

  /// Transport failure (no response at all) on the entries DELETE.
  bool entryDeleteThrows = false;

  _ToggleServer(this.habits);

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
      if (logThrows) throw http.ClientException('socket closed');
      if (logStatus != null && logStatus != 200) {
        return http.Response('{"error":"refused"}', logStatus!);
      }
      return http.Response('{"success":true}', 200);
    }
    if (request.method == 'POST' && path == '/api/sync/entries') {
      if (entryPostThrows) throw http.ClientException('socket closed');
      final status = entryPostStatus ?? 200;
      if (status < 200 || status > 299) {
        return http.Response('{"error":"Invalid category"}', status);
      }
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
      return http.Response(status == 204 ? '' : '{"success":true}', status);
    }
    if (request.method == 'DELETE' && path.startsWith('/api/sync/entries/')) {
      if (entryDeleteThrows) throw http.ClientException('socket closed');
      final status = entryDeleteStatus ?? 200;
      if (status != 200) {
        return http.Response('{"error":"refused"}', status);
      }
      final id = path.split('/').last;
      entries.removeWhere((e) => '${e['id']}' == id);
      return http.Response('{"success":true}', 200);
    }
    return http.Response('{}', 404);
  }
}

String _todayStr() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-'
      '${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<_ToggleServer> pumpScreen(WidgetTester tester,
      {bool checkedToday = false,
      void Function(_ToggleServer s)? configure}) async {
    final server = _ToggleServer([
      {
        'id': 'h1',
        'title': 'Morning walk',
        'logs': checkedToday ? [_todayStr()] : <String>[],
      },
    ]);
    if (checkedToday) {
      server.entries.add({
        'id': 'seed-entry-1',
        'categoryId': 4,
        'body': 'Completed habit: Morning walk',
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
    }
    configure?.call(server);
    final session = FakeSessionStore()..token = 'tok';
    final backend = TabsBackend(client: server.client, sessionStore: session);
    await tester.pumpWidget(MaterialApp(
      home: HabitsScreen(backend: backend),
    ));
    await settle(tester);
    expect(find.text('Morning walk'), findsOneWidget);
    return server;
  }

  Future<void> tapHabit(WidgetTester tester) async {
    await tester.tap(find.text('Morning walk'));
    await settle(tester);
  }

  group('Package B — habit check-in failure copy split', () {
    testWidgets(
        'T1: log succeeds, entries POST answers 400 → the landed '
        'check-in stands, no toggle failure shown', (tester) async {
      final server =
          await pumpScreen(tester, configure: (s) => s.entryPostStatus = 400);
      await tapHabit(tester);

      expect(server.requestLog, contains('POST /api/habits/log'));
      expect(server.requestLog, contains('POST /api/sync/entries'));
      expect(find.text(_connection), findsNothing);
      expect(find.text(_refused), findsNothing);
      expect(find.text('1/1 DONE'), findsOneWidget,
          reason: 'the habit log landed; a failed mirror never reverts it');
    });

    testWidgets(
        'T2: entries POST fails with no response (flaky network) → '
        'the landed check-in stands, no toggle failure shown',
        (tester) async {
      await pumpScreen(tester, configure: (s) => s.entryPostThrows = true);
      await tapHabit(tester);

      expect(find.text(_connection), findsNothing);
      expect(find.text(_refused), findsNothing);
      expect(find.text('1/1 DONE'), findsOneWidget);
    });

    testWidgets('T3: the LOG write itself answered 400 → refusal string',
        (tester) async {
      final server =
          await pumpScreen(tester, configure: (s) => s.logStatus = 400);
      await tapHabit(tester);

      expect(server.requestLog, isNot(contains('POST /api/sync/entries')),
          reason: 'a failed log write stops before the mirror');
      expect(find.text(_refused), findsOneWidget);
      expect(find.text(_connection), findsNothing);
      expect(find.text('0/1 DONE'), findsOneWidget);
    });

    for (final status in [201, 204]) {
      testWidgets(
          'T4: entries POST answers $status (a non-200 2xx) → success '
          'treatment: no refusal, no connection string, check-in stands',
          (tester) async {
        await pumpScreen(tester, configure: (s) => s.entryPostStatus = status);
        await tapHabit(tester);

        expect(find.text(_refused), findsNothing,
            reason: 'a 2xx must never be shown as a refusal');
        expect(find.text(_connection), findsNothing,
            reason: 'any 2xx counts as success on the habit paths');
        expect(find.text('1/1 DONE'), findsOneWidget);
      });
    }

    testWidgets(
        'un-check direction: the mirror DELETE answered 403 → the '
        'landed un-check stands, no toggle failure shown', (tester) async {
      await pumpScreen(tester,
          checkedToday: true, configure: (s) => s.entryDeleteStatus = 403);
      expect(find.text('1/1 DONE'), findsOneWidget);
      await tapHabit(tester);

      expect(find.text(_refused), findsNothing);
      expect(find.text(_connection), findsNothing);
      expect(find.text('0/1 DONE'), findsOneWidget);
    });

    for (final (label, configure) in <(String, void Function(_ToggleServer))>[
      ('drops the connection', (s) => s.entryDeleteThrows = true),
      ('answers 500', (s) => s.entryDeleteStatus = 500),
      ('answers 404 (already gone)', (s) => s.entryDeleteStatus = 404),
    ]) {
      testWidgets(
          'Dec 19 — un-checking on the Habits screen when the History '
          'DELETE $label: the habit stays un-checked, never snaps back '
          'to done', (tester) async {
        final server =
            await pumpScreen(tester, checkedToday: true, configure: configure);
        expect(find.text('1/1 DONE'), findsOneWidget);
        await tapHabit(tester);

        expect(server.requestLog, contains('POST /api/habits/log'));
        expect(server.requestLog,
            contains('DELETE /api/sync/entries/seed-entry-1'));
        expect(find.text('0/1 DONE'), findsOneWidget,
            reason: 'the un-check landed on the habit log; a failed '
                'History mirror must not revert it');
        expect(find.text(_refused), findsNothing);
        expect(find.text(_connection), findsNothing);
      });
    }

    test('deleteLogEntryDetailed treats 404 (already gone) as success',
        () async {
      final server = _ToggleServer([])..entryDeleteStatus = 404;
      final backend = TabsBackend(
          client: server.client,
          sessionStore: FakeSessionStore()..token = 'tok');
      expect(await backend.deleteLogEntryDetailed('gone'),
          HabitWriteOutcome.success);
    });

    testWidgets('log write answered 503 → refusal string (5xx is case 7)',
        (tester) async {
      await pumpScreen(tester, configure: (s) => s.logStatus = 503);
      await tapHabit(tester);

      expect(find.text(_refused), findsOneWidget);
      expect(find.text(_connection), findsNothing);
    });

    testWidgets(
        'log write transport failure → connection string (case 1)',
        (tester) async {
      await pumpScreen(tester, configure: (s) => s.logThrows = true);
      await tapHabit(tester);

      expect(find.text(_connection), findsOneWidget);
      expect(find.text(_refused), findsNothing);
    });

    testWidgets(
        'log write answered 401 and the refresh could not clear it → '
        'connection string (case 5), never the refusal string',
        (tester) async {
      // FakeSessionStore has no refresh token: the refresh path
      // classifies that as a TEMPORARY failure and hands the
      // original 401 back.
      await pumpScreen(tester, configure: (s) => s.logStatus = 401);
      await tapHabit(tester);

      expect(find.text(_connection), findsOneWidget);
      expect(find.text(_refused), findsNothing);
    });
  });
  group('Package B — strings and scope', () {
    test('HabitStrings carry the ruled text byte-exact', () {
      expect(HabitStrings.toggleConnectionMessage, _connection);
      expect(HabitStrings.toggleRefusedMessage, _refused);
      expect(HabitStrings.toggleConnectionMessage.length, 65);
      expect(HabitStrings.toggleRefusedMessage.length, 66);
    });

    ({TodaySummaryLoader loader, TabsBackend backend}) loaderFor(
        _ToggleServer server) {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      final backend =
          TabsBackend(client: server.client, sessionStore: session);
      final loader = TodaySummaryLoader(
        backend: backend,
        hc: FakeSummaryHc(),
        planStore: planStoreWith(MemoryStore()),
        cache: cacheWith(MemoryStore()),
        sessionStore: session,
      );
      return (loader: loader, backend: backend);
    }

    test(
        'detailed mirror classifies 400 as refused, transport as '
        'noAnswer, 201 as success', () async {
      final refused = _ToggleServer([])..entryPostStatus = 400;
      expect(
          await loaderFor(refused)
              .loader
              .postHabitCompletionEntryDetailed('Morning walk'),
          HabitWriteOutcome.refused);

      final dropped = _ToggleServer([])..entryPostThrows = true;
      expect(
          await loaderFor(dropped)
              .loader
              .postHabitCompletionEntryDetailed('Morning walk'),
          HabitWriteOutcome.noAnswer);

      final created = _ToggleServer([])..entryPostStatus = 201;
      expect(
          await loaderFor(created)
              .loader
              .postHabitCompletionEntryDetailed('Morning walk'),
          HabitWriteOutcome.success);
    });

    test(
        'Daily Summary bool contract unchanged: postHabitCompletionEntry '
        'stays 200-only, and a 400 on the mirror no longer fails a '
        'landed setHabitCompleted (Dec 19)',
        () async {
      final ok = _ToggleServer([]);
      expect(await loaderFor(ok).loader.postHabitCompletionEntry('Walk'),
          isTrue);

      final created = _ToggleServer([])..entryPostStatus = 201;
      expect(
          await loaderFor(created).loader.postHabitCompletionEntry('Walk'),
          isFalse,
          reason: 'the bool path keeps its pre-Package-B 200-only rule');

      final refused = _ToggleServer([
        {'id': 'h1', 'title': 'Walk', 'logs': <String>[]},
      ])
        ..entryPostStatus = 400;
      final item = (await loaderFor(refused).loader.loadPlan())
          .plan
          .items
          .where((i) => i.title == 'Walk');
      expect(item, hasLength(1));
      expect(
          await loaderFor(refused).loader.setHabitCompleted(item.first, true),
          isTrue,
          reason: 'the habit log landed; a refused History mirror must '
              'not restore the row on the Daily Summary');
    });

    test('backend detailed habit writes classify by the ruling line',
        () async {
      Future<HabitWriteOutcome> logWith(int status) async {
        final server = _ToggleServer([])..logStatus = status;
        final backend = TabsBackend(
            client: server.client,
            sessionStore: FakeSessionStore()..token = 'tok');
        return backend.logHabitDetailed(
            habitId: 'h1', date: _todayStr(), completed: true);
      }

      expect(await logWith(200), HabitWriteOutcome.success);
      for (final s in [400, 403, 404, 409, 422, 429, 500, 503]) {
        expect(await logWith(s), HabitWriteOutcome.refused, reason: '$s');
      }
      expect(await logWith(401), HabitWriteOutcome.noAnswer);

      final noSession = TabsBackend(
          client: _ToggleServer([]).client, sessionStore: FakeSessionStore());
      expect(
          await noSession.logHabitDetailed(
              habitId: 'h1', date: _todayStr(), completed: true),
          HabitWriteOutcome.noAnswer);
    });
  });
}
