import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';

import 'test_helpers.dart';

/// Stage 1 (A2) fail-first tests for Dad's habit check-in reconciliation
/// (p6..p9 from BUILD-BRIEF.md).
///
/// - p6: create-verify-bind repro (absent/unparseable pull surfaces failure and
///       is never offered as toggleable; positive branch binds to server id).
/// - p7: stuck-done reconciliation + sticking undo against a server-known habit.
/// - p8: exact Dad repro (delete + recreate under the same account, then toggle).
/// - p9: Daily Summary vs Habits tab surface consistency after reconcile.

class _MemoryStore {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

class _FakeSummaryHc extends HealthConnectService {
  @override
  Future<int?> readSleepMinutes(String dateStr) async => null;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
    int days,
  ) async =>
      const [];

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
    int days,
  ) async =>
      const [];
}

TabsBackend _backendWith(
  MockClient client, {
  String token = 'tok-dad',
  String email = 'dad@example.com',
}) {
  final store = FakeSessionStore()
    ..token = token
    ..email = email;
  return TabsBackend(client: client, sessionStore: store);
}

TodaySummaryLoader summaryLoaderWith(
  TabsBackend backend, {
  String token = 'tok-dad',
  String email = 'dad@example.com',
}) {
  final session = FakeSessionStore()
    ..token = token
    ..email = email;
  final planMem = _MemoryStore();
  final cacheMem = _MemoryStore();
  final planStore = TodayPlanStore.testInstance()
    ..debugSetStore(
      read: planMem.read,
      write: planMem.write,
      delete: planMem.delete,
    );
  final cache = TodaySummaryCache.testInstance()
    ..debugSetStore(
      read: cacheMem.read,
      write: cacheMem.write,
      delete: cacheMem.delete,
    );
  return TodaySummaryLoader(
    backend: backend,
    hc: _FakeSummaryHc(),
    planStore: planStore,
    cache: cache,
    sessionStore: session,
  );
}

/// In-memory mock server supporting `/api/habits`, `/api/habits/log`,
/// `DELETE /api/habits/{id}`, and `/api/sync/pull` for Daily Summary + Habits
/// tab reconciliation tests.
class _MockReconcileServer {
  /// Authoritative server-side habits.
  List<Map<String, dynamic>> habits;

  /// If non-null, served on the FIRST `GET /api/habits` call only.
  List<Map<String, dynamic>>? initialGetHabits;

  /// If non-null, served verbatim as `{"habits": rawGetHabitsOverride}` on
  /// `GET /api/habits` (used to test unparseable/malformed verification pulls).
  List<dynamic>? rawGetHabitsOverride;

  /// If true, `POST /api/habits` returns 200 `{}` (minimal 2xx body that hits
  /// the placeholder path in `createHabit`).
  bool createReturnsMinimalBody;

  /// If false, `POST /api/habits` answers 200 WITHOUT persisting the row into
  /// [habits] (so the verification pull will not contain it).
  bool createPersistsRow;

  /// Entries served by `GET /api/sync/pull` (e.g., stale `"Completed habit: …"`
  /// entries for Daily Summary drift tests).
  List<Map<String, dynamic>> syncEntries;

  final events = <String>[];
  final accepted = <String>[];
  final auth = <String?>{};
  bool shadowAfterCreate = false;
  int getHabitsCount = 0;
  final List<http.Request> createPosts = [];
  final List<http.Request> logPosts = [];
  final List<http.Request> deletes = [];
  int _nextId = 100;

  _MockReconcileServer({
    required this.habits,
    this.initialGetHabits,
    this.rawGetHabitsOverride,
    this.createReturnsMinimalBody = false,
    this.createPersistsRow = true,
    this.syncEntries = const [],
  });

  MockClient client() => MockClient((request) async {
        final path = request.url.path;
        auth.add(request.headers['authorization']);
        if (path.startsWith('/api/habits')) {
          events.add('${request.method} $path');
        }
        if (request.method == 'PATCH' && path.startsWith('/api/habits/')) {
          final row = habits
              .singleWhere((h) => h['id'] == request.url.pathSegments.last);
          row['target_time'] = jsonDecode(request.body)['target_time'];
          return http.Response(jsonEncode({'habit': row}), 200);
        }
        if (request.method == 'DELETE' &&
            path.startsWith('/api/sync/entries/')) {
          syncEntries = syncEntries
              .where((e) => e['id'] != request.url.pathSegments.last)
              .toList();
          return http.Response('{"success":true}', 200);
        }
        if (request.method == 'POST' && path == '/api/sync/entries') {
          syncEntries = [
            ...syncEntries,
            for (final e in jsonDecode(request.body)['entries'])
              {...Map<String, dynamic>.from(e), 'categoryId': '4'}
          ];
          return http.Response('{"success":true}', 200);
        }

        if (request.method == 'GET' && path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': syncEntries,
              'categories': [
                {
                  'id': 4,
                  'name': 'Goals & Habits',
                  'icon': 'EmojiEvents',
                  'colorHex': '#4D96FF',
                  'isDefault': true,
                  'sortOrder': 4,
                },
                {
                  'id': 8,
                  'name': 'Medication',
                  'icon': 'Medication',
                  'colorHex': '#4ECDC4',
                  'isDefault': true,
                  'sortOrder': 3,
                },
              ],
              'profile': {'medications': '[]', 'reminders': '[]'},
              'isUnlimited': true,
              'isAdmin': false,
            }),
            200,
          );
        }

        if (request.method == 'GET' && path == '/api/habits') {
          getHabitsCount++;
          // The first post-create pull has an unusable duplicate ahead
          // of the persisted row. Only the latter can accept a log.
          if (shadowAfterCreate && createPosts.isNotEmpty) {
            shadowAfterCreate = false;
            return http.Response(
                jsonEncode({
                  'habits': [
                    {...habits.single, 'id': ''},
                    ...habits,
                  ]
                }),
                200);
          }
          if (rawGetHabitsOverride != null) {
            return http.Response(
              jsonEncode({'habits': rawGetHabitsOverride}),
              200,
            );
          }
          final payload = (getHabitsCount == 1 && initialGetHabits != null)
              ? initialGetHabits!
              : habits;
          return http.Response(jsonEncode({'habits': payload}), 200);
        }

        if (request.method == 'POST' && path == '/api/habits') {
          createPosts.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final created = <String, dynamic>{
            'id': 'server-${_nextId++}',
            'title': body['title'],
            'target_time': body['target_time'] ?? 'Anytime',
            if (body.containsKey('color')) 'color': body['color'],
            'logs': <String>[],
          };
          if (createPersistsRow) {
            habits = [...habits, created];
          }
          if (createReturnsMinimalBody) {
            return http.Response(jsonEncode(<String, dynamic>{}), 200);
          }
          return http.Response(jsonEncode({'habit': created}), 200);
        }

        if (request.method == 'DELETE' && path.startsWith('/api/habits/')) {
          deletes.add(request);
          final id = Uri.decodeComponent(path.substring('/api/habits/'.length));
          final before = habits.length;
          habits = habits.where((h) => '${h['id']}' != id).toList();
          if (habits.length == before) {
            return http.Response(
              jsonEncode({
                'code': 'HABIT_NOT_FOUND',
                'error': 'Habit not found',
              }),
              404,
            );
          }
          return http.Response(jsonEncode({'success': true}), 200);
        }

        if (request.method == 'POST' && path == '/api/habits/log') {
          logPosts.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final habitId = '${body['habit_id']}';
          final completedDate = body['completed_date'] as String;
          final isCompleted = body['is_completed'] == true;
          final exists = habits.any((h) => '${h['id']}' == habitId);
          if (!exists) {
            return http.Response(
              jsonEncode({
                'code': 'HABIT_NOT_FOUND',
                'error': 'Habit not found',
              }),
              404,
            );
          }
          accepted.add(habitId);
          habits = [
            for (final h in habits)
              if ('${h['id']}' == habitId)
                {
                  ...h,
                  'logs': isCompleted
                      ? {
                          ...(h['logs'] as List).map((e) => '$e'),
                          completedDate,
                        }.toList()
                      : (h['logs'] as List)
                          .map((e) => '$e')
                          .where((d) => d != completedDate)
                          .toList(),
                }
              else
                h,
          ];
          return http.Response(jsonEncode({'success': true}), 200);
        }

        return http.Response('{}', 404);
      });
}

// Checked cards animate continuously, so pump a bounded interval as in
// habit_toggle_error_copy_test rather than waiting for global quiescence.
Future<void> pumpHabitFrames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const walk = 'Walk 10 min';
Map<String, dynamic> _row(String id, String title, {bool done = false}) => {
      'id': id,
      'title': title,
      'target_time': 'Anytime',
      'logs': [if (done) dateStrOf(DateTime.now())],
    };
Map<String, dynamic> _entry() => {
      'id': 'entry-1',
      'categoryId': '4',
      'body': 'Completed habit: $walk',
      'chips': '[]',
      'manualText': '',
      'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
    };

Future<TabsBackend> _open(WidgetTester t, _MockReconcileServer server) async {
  final backend = _backendWith(server.client());
  await t.pumpWidget(MaterialApp(home: HabitsScreen(backend: backend)));
  await pumpHabitFrames(t);
  expect(server.getHabitsCount, 1);
  return backend;
}

// Exercise the mounted screen's nullable refresh via a schedule save.
// There is no pull-to-refresh gesture. The fixture already uses Anytime.
Future<void> _refresh(
    WidgetTester t, _MockReconcileServer server, String id) async {
  final before = server.getHabitsCount;
  await t.tap(find.byKey(ValueKey('habit_time_$id')));
  await pumpHabitFrames(t);
  await t.tap(find.widgetWithText(TextButton, 'Anytime'));
  await pumpHabitFrames(t);
  expect(server.getHabitsCount, greaterThan(before));
}

Future<void> _add(WidgetTester t) async {
  await t.tap(find.text('+ Add new routine habit...'));
  await pumpHabitFrames(t);
  await t.enterText(find.byType(TextField), walk);
  await t.ensureVisible(find.text('Add habit'));
  await t.tap(find.text('Add habit'));
  await pumpHabitFrames(t);
}

// Read each actual card's keyed schedule and its own check-in pill.
Map<String, bool> _cards(WidgetTester t) {
  final result = <String, bool>{};
  for (final w in t.widgetList<InkWell>(find.byType(InkWell))) {
    final key = w.key;
    if (key is! ValueKey<String> || !key.value.startsWith('habit_time_')) {
      continue;
    }
    final id = key.value.substring('habit_time_'.length);
    final card = find
        .ancestor(
            of: find.byWidget(w),
            matching: find.byWidgetPredicate((v) =>
                v is GestureDetector &&
                v.onLongPress != null &&
                v.onTap != null))
        .first;
    final done = find.descendant(of: card, matching: find.text('\u2713 Done'));
    final open = find.descendant(of: card, matching: find.text('Check in'));
    expect(done.evaluate().length + open.evaluate().length, 1);
    expect(result.containsKey(id), isFalse);
    result[id] = done.evaluate().isNotEmpty;
  }
  return result;
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('p6: create-verify-bind (create repro + positive branch)', () {
    test(
      'p6a: POST /api/habits 2xx whose row is absent from verification pull '
      'surfaces failure (returns null) and is never offered as toggleable',
      () async {
        final server = _MockReconcileServer(
          habits: [],
          createReturnsMinimalBody: true,
          createPersistsRow: false,
        );
        final backend = _backendWith(server.client());

        final created = await backend.createHabit(
          'Walk 10 min',
          targetTime: 'Anytime',
        );

        expect(server.createPosts, hasLength(1));
        expect(server.getHabitsCount, greaterThanOrEqualTo(1),
            reason:
                'createHabit must verify the created row via GET /api/habits');
        expect(created, isNull,
            reason: 'unverified create must surface failure instead of '
                'returning a placeholder habit');

        final actionable = await backend.fetchHabits();
        expect(actionable, isEmpty,
            reason: 'unverified habit must never reach the actionable list');
      },
    );

    test(
      'p6b: POST /api/habits 2xx whose verification pull carries only an '
      'unparseable/unusable row surfaces failure and never offers a phantom',
      () async {
        final server = _MockReconcileServer(
          habits: [],
          createReturnsMinimalBody: true,
          createPersistsRow: false,
          rawGetHabitsOverride: [
            'not-a-habit-map',
            {'id': '', 'title': 'Walk 10 min', 'target_time': 'Anytime'},
          ],
        );
        final backend = _backendWith(server.client());

        final created = await backend.createHabit(
          'Walk 10 min',
          targetTime: 'Anytime',
        );

        expect(server.createPosts, hasLength(1));
        expect(server.getHabitsCount, greaterThanOrEqualTo(1));
        expect(created, isNull,
            reason: 'row dropped by DTO parse or lacking a server id must '
                'fail create verification');

        final actionable = await backend.fetchHabits();
        expect(
          actionable.any((h) => h.id.trim().isEmpty),
          isFalse,
          reason:
              'placeholder/empty-id rows must never be offered as toggleable',
        );
      },
    );

    for (final minimal in [false, true]) {
      test(
        'p6c minimal=$minimal: positive branch — POST /api/habits 2xx verified by pull binds to '
        'the server-returned id and the first toggle succeeds',
        () async {
          final server = _MockReconcileServer(
            habits: [],
            createReturnsMinimalBody: minimal,
            createPersistsRow: true,
          );
          final backend = _backendWith(server.client());

          final created = await backend.createHabit(
            'Walk 10 min',
            targetTime: 'Anytime',
          );

          expect(server.createPosts, hasLength(1));
          expect(server.events, ['POST /api/habits', 'GET /api/habits']);
          expect(created, isNotNull);
          expect(created!.id, 'server-100',
              reason:
                  'local entry must bind to the server-returned id, never ""');
          expect(created.title, 'Walk 10 min');

          final ok = await backend.logHabit(
            habitId: created.id,
            date: '2026-12-14',
            completed: true,
          );
          expect(ok, isTrue,
              reason: 'first toggle against the bound server id must succeed');
          expect(server.logPosts, hasLength(1));
          final logBody =
              jsonDecode(server.logPosts.single.body) as Map<String, dynamic>;
          expect(logBody['habit_id'], 'server-100');
          expect(logBody['completed_date'], '2026-12-14');
          expect(logBody['is_completed'], isTrue);
          expect(server.habits.single['logs'], contains('2026-12-14'));
        },
      );
    }
    for (final minimal in [false, true]) {
      for (final malformed in [false, true]) {
        testWidgets('p6 unverified add minimal=$minimal malformed=$malformed',
            (t) async {
          final s = _MockReconcileServer(
              habits: [],
              createReturnsMinimalBody: minimal,
              createPersistsRow: false);
          await _open(t, s);
          if (malformed) s.rawGetHabitsOverride = [_row('', walk)];
          await _add(t);
          expect(s.events,
              ['GET /api/habits', 'POST /api/habits', 'GET /api/habits']);
          expect([
            _cards(t),
            find.byType(TextField).evaluate().length,
            find
                .text(
                    'Could not add that habit. Check your connection and try again.')
                .evaluate()
                .length
          ], [
            isEmpty,
            1,
            1
          ],
              reason:
                  'no actionable placeholder, sheet stays open with inline failure');
        });
      }
    }
  });

  for (final undo in [false, true]) {
    testWidgets(
        undo
            ? 'p7b real undo survives refresh'
            : 'p7a stale mirror after checked card refresh', (t) async {
      final s = _MockReconcileServer(
          habits: [_row('known', walk, done: true)], syncEntries: [_entry()]);
      final backend = await _open(t, s);
      expect(_cards(t), {'known': true});
      if (undo) {
        await t.tap(find.text(walk));
        await pumpHabitFrames(t);
        expect(_cards(t), {'known': false});
        expect(s.syncEntries, isEmpty);
      } else {
        s.habits = [_row('known', walk)];
      }
      await _refresh(t, s, 'known');
      expect(_cards(t), {'known': false});
      expect(s.habits.single['logs'], isEmpty);
      expect(s.logPosts, hasLength(undo ? 1 : 0));
      if (undo) {
        final body = jsonDecode(s.logPosts.single.body);
        expect(body['habit_id'], 'known');
        expect(body['completed_date'], dateStrOf(DateTime.now()));
        expect(body['is_completed'], false);
      } else {
        expect(s.syncEntries, hasLength(1));
      }
      final summary =
          await summaryLoaderWith(backend).loadPlan(now: DateTime.now());
      expect(summary.pullSucceeded, true);
      expect(summary.plan.items.map((i) => i.habitId), ['known']);
      expect(summary.plan.remainingCount, 1);
    });
  }

  for (final shadow in [false, true]) {
    testWidgets(
        'p8 delete, recreate Anytime and tap first displayed card shadow=$shadow',
        (t) async {
      final s = _MockReconcileServer(
          habits: [_row('server-old', walk)], createReturnsMinimalBody: true)
        ..shadowAfterCreate = shadow;
      await _open(t, s);
      expect(_cards(t), {'server-old': false});
      await t.longPress(find.text(walk));
      await pumpHabitFrames(t);
      await t.ensureVisible(find.text('Delete habit'));
      await t.tap(find.text('Delete habit'));
      await pumpHabitFrames(t);
      expect(s.deletes.single.url.path, '/api/habits/server-old');
      expect(s.habits, isEmpty);
      expect(_cards(t), isEmpty);
      s.events.clear();
      await _add(t);
      final create = jsonDecode(s.createPosts.single.body);
      expect(create['title'], walk);
      expect(create['target_time'], 'Anytime');
      expect(s.events.take(2), ['POST /api/habits', 'GET /api/habits']);
      expect(s.logPosts, isEmpty);
      // Capture binding before tapping, but always execute the base-flow
      // tap so a duplicate placeholder's actual refused write is observable.
      final before = _cards(t);
      await t.tap(find.text(walk).first);
      await pumpHabitFrames(t);
      final attempts =
          s.logPosts.map((r) => jsonDecode(r.body)['habit_id']).toList();
      expect([
        before,
        attempts,
        s.accepted
      ], [
        {'server-100': false},
        ['server-100'],
        ['server-100'],
      ]);
      final log = jsonDecode(s.logPosts.single.body);
      expect(log['completed_date'], dateStrOf(DateTime.now()));
      expect(log['is_completed'], true);
      expect(s.syncEntries, hasLength(1));
      expect(_cards(t), {'server-100': true});
      await _refresh(t, s, 'server-100');
      expect(_cards(t), {'server-100': true});
      expect(s.logPosts, hasLength(1));
      expect(s.auth, {'Bearer tok-dad'});
    });
  }
  for (final drift in [false, true]) {
    testWidgets(
        drift
            ? 'p9b recreate and drop phantoms'
            : 'p9a inverted completion entries', (t) async {
      final water = _row('water', 'Water', done: true);
      final s = _MockReconcileServer(
        initialGetHabits: drift
            ? [water, _row('phantom', 'Stretch'), _row('untitled', '')]
            : null,
        habits: [water, if (!drift) _row('walk', walk)],
        syncEntries: [if (!drift) _entry()],
      );
      final backend = await _open(t, s);
      if (drift) expect(_cards(t), contains('phantom'));
      await _refresh(t, s, 'water');
      final tab = _cards(t);
      final loader = summaryLoaderWith(backend);
      final summary = await loader.loadPlan(now: DateTime.now());
      expect(summary.pullSucceeded, true);
      final plan = summary.plan;
      final open =
          plan.items.where((i) => i.kind == PlanItemKind.habit).toList();
      // Completed IDs are absent from the rendered plan. Check the
      // full cardinality and the exact unresolved complement.
      expect(tab, {'water': true, (drift ? 'server-100' : 'walk'): false});
      if (drift) {
        expect(jsonDecode(s.createPosts.single.body)['title'], 'Stretch');
      }
      expect(plan.plannedCount, tab.length);
      expect(open.map((i) => i.habitId),
          unorderedEquals(tab.keys.where((id) => !tab[id]!)));
      expect(plan.remainingCount, open.length);
      for (final item in open) {
        expect(item.isCompleted, tab[item.habitId]);
      }
      // Expose the omitted ID too. Once Water has no log, both IDs
      // must be independently visible in the same loader's next plan.
      water['logs'] = <String>[];
      await _refresh(t, s, 'water');
      final allOpen = _cards(t);
      expect(allOpen, {for (final id in tab.keys) id: false});
      final next = await loader.loadPlan(now: DateTime.now());
      expect(next.pullSucceeded, true);
      expect(
          next.plan.items.map((i) => i.habitId), unorderedEquals(allOpen.keys));
    });
  }
}
