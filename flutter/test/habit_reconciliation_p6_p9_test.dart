import 'dart:convert';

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
/// Matches the harness and mock patterns of `habit_reconciliation_p1_p5_test.dart`
/// and uses ONLY existing public APIs (`TabsBackend`, `TodaySummaryLoader`,
/// `TodayPlanStore`, `TodaySummaryCache`, `HealthConnectService`) so the file
/// compiles cleanly on the unmodified base:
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

TodaySummaryLoader _summaryLoaderWith(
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
            reason: 'createHabit must verify the created row via GET /api/habits');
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
          reason: 'placeholder/empty-id rows must never be offered as toggleable',
        );
      },
    );

    test(
      'p6c: positive branch — POST /api/habits 2xx verified by pull binds to '
      'the server-returned id and the first toggle succeeds',
      () async {
        final server = _MockReconcileServer(
          habits: [],
          createReturnsMinimalBody: true,
          createPersistsRow: true,
        );
        final backend = _backendWith(server.client());

        final created = await backend.createHabit(
          'Walk 10 min',
          targetTime: 'Anytime',
        );

        expect(server.createPosts, hasLength(1));
        expect(server.getHabitsCount, greaterThanOrEqualTo(1),
            reason: 'createHabit must verify by pull and bind to server id');
        expect(created, isNotNull);
        expect(created!.id, 'server-100',
            reason: 'local entry must bind to the server-returned id, never ""');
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
  });

  group('p7: stuck-done reconciliation and sticking undo', () {
    test(
      'p7a: local/summary done state with NO server habit log for today '
      'reconciles away to not-done on pull',
      () async {
        final now = DateTime(2026, 12, 14, 18, 0);
        final todayStr = dateStrOf(now);
        final server = _MockReconcileServer(
          habits: [
            {
              'id': 'server-1',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          syncEntries: [
            {
              'id': 'entry-stale-1',
              'categoryId': '4',
              'body': 'Completed habit: Walk 10 min',
              'chips': '[]',
              'manualText': '',
              'timestamp':
                  DateTime(2026, 12, 14, 9, 0).millisecondsSinceEpoch.toString(),
            },
          ],
        );
        final backend = _backendWith(server.client());
        final loader = _summaryLoaderWith(backend);

        final habits = await backend.fetchHabits();
        expect(habits.single.id, 'server-1');
        expect(habits.single.logs, isNot(contains(todayStr)));

        final summary = await loader.loadPlan(now: now);
        expect(summary.pullSucceeded, isTrue);
        expect(summary.plan.remainingCount, 1,
            reason: 'stale local/entry done without a server habit log must '
                'reconcile away to not-done');
        final habitItems = summary.plan.items
            .where((i) => i.kind == PlanItemKind.habit)
            .toList();
        expect(habitItems, hasLength(1));
        expect(habitItems.single.habitId, 'server-1');
        expect(habitItems.single.isCompleted, isFalse);
      },
    );

    test(
      'p7b: undo (is_completed=false) against a server-known done habit '
      'issues exactly one log write and stays undone',
      () async {
        final now = DateTime(2026, 12, 14, 18, 0);
        final todayStr = dateStrOf(now);
        final server = _MockReconcileServer(
          habits: [
            {
              'id': 'server-1',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[todayStr],
            },
          ],
          syncEntries: [
            {
              'id': 'entry-stale-1',
              'categoryId': '4',
              'body': 'Completed habit: Walk 10 min',
              'chips': '[]',
              'manualText': '',
              'timestamp':
                  DateTime(2026, 12, 14, 9, 0).millisecondsSinceEpoch.toString(),
            },
          ],
        );
        final backend = _backendWith(server.client());
        final loader = _summaryLoaderWith(backend);

        final before = await backend.fetchHabits();
        expect(before.single.logs, contains(todayStr));

        final undone = await backend.logHabit(
          habitId: 'server-1',
          date: todayStr,
          completed: false,
        );
        expect(undone, isTrue);
        expect(server.logPosts, hasLength(1),
            reason: 'undo against a server-known habit must issue exactly one write');
        final undoBody =
            jsonDecode(server.logPosts.single.body) as Map<String, dynamic>;
        expect(undoBody['habit_id'], 'server-1');
        expect(undoBody['completed_date'], todayStr);
        expect(undoBody['is_completed'], isFalse);

        final after = await backend.fetchHabits();
        expect(after.single.logs, isNot(contains(todayStr)),
            reason: 'undone state must stick on subsequent pull');

        final summary = await loader.loadPlan(now: now);
        expect(summary.pullSucceeded, isTrue);
        expect(summary.plan.remainingCount, 1,
            reason: 'Daily Summary must also reflect the undone server log');
        expect(
          summary.plan.items
              .where((i) => i.kind == PlanItemKind.habit)
              .map((i) => i.habitId)
              .toList(),
          ['server-1'],
        );
      },
    );
  });

  group('p8: exact Dad repro (delete + recreate + toggle)', () {
    test(
      'p8: delete then recreate a plain anytime habit under the same account '
      'verifies, binds to the new server id, and the toggle logs',
      () async {
        const todayStr = '2026-12-14';
        final server = _MockReconcileServer(
          habits: [
            {
              'id': 'server-old',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          createReturnsMinimalBody: true,
          createPersistsRow: true,
        );
        final backend = _backendWith(server.client());

        // 1. Existing habit is loaded.
        final initial = await backend.fetchHabits();
        expect(initial.map((h) => h.id).toList(), ['server-old']);

        // 2. Delete the habit.
        final deleted = await backend.deleteHabit('server-old');
        expect(deleted, isTrue);
        expect(server.deletes, hasLength(1));
        expect(server.deletes.single.url.path, '/api/habits/server-old');
        expect(server.habits, isEmpty);

        // 3. Recreate as a plain anytime habit (no timer).
        final recreated = await backend.createHabit(
          'Walk 10 min',
          targetTime: 'Anytime',
        );
        expect(recreated, isNotNull);
        expect(recreated!.id, 'server-100',
            reason: 'recreated habit must be verified by pull and bound to '
                'its new server id');
        expect(recreated.title, 'Walk 10 min');
        expect(recreated.targetTime, 'Anytime');

        // 4. Toggle the recreated habit — must log against the new server id.
        final logged = await backend.logHabit(
          habitId: recreated.id,
          date: todayStr,
          completed: true,
        );
        expect(logged, isTrue,
            reason: 'toggling the recreated habit must succeed on the server');
        expect(server.logPosts, hasLength(1));
        final logBody =
            jsonDecode(server.logPosts.single.body) as Map<String, dynamic>;
        expect(logBody['habit_id'], 'server-100');
        expect(logBody['completed_date'], todayStr);
        expect(logBody['is_completed'], isTrue);

        // 5. Fresh pull shows only the recreated habit, marked done for today.
        final refreshed = await backend.fetchHabits();
        expect(refreshed.map((h) => h.id).toList(), ['server-100']);
        expect(refreshed.single.logs, contains(todayStr));
      },
    );
  });

  group('p9: Daily Summary vs Habits tab surface consistency', () {
    test(
      'p9a: after pull, Daily Summary and Habits tab agree on habit ids and '
      'done states for today even when sync entries disagree',
      () async {
        final now = DateTime(2026, 12, 14, 18, 0);
        final todayStr = dateStrOf(now);
        final server = _MockReconcileServer(
          habits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[todayStr],
            },
            {
              'id': 'server-2',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          // Deliberately inverted sync-pull completion entries: no entry for
          // Water (which IS logged done on server) and a stale entry for
          // Walk 10 min (which has NO server habit log).
          syncEntries: [
            {
              'id': 'entry-stale-walk',
              'categoryId': '4',
              'body': 'Completed habit: Walk 10 min',
              'chips': '[]',
              'manualText': '',
              'timestamp':
                  DateTime(2026, 12, 14, 9, 0).millisecondsSinceEpoch.toString(),
            },
          ],
        );
        final backend = _backendWith(server.client());
        final loader = _summaryLoaderWith(backend);

        final habitsTab = await backend.fetchHabits();
        final summary = await loader.loadPlan(now: now);
        expect(summary.pullSucceeded, isTrue);

        // Habits tab view: server-1 done, server-2 not done.
        final tabIds = habitsTab.map((h) => h.id).toList();
        final tabOpenIds = habitsTab
            .where((h) => !h.logs.contains(todayStr))
            .map((h) => h.id)
            .toList();
        expect(tabIds, ['server-1', 'server-2']);
        expect(tabOpenIds, ['server-2']);

        // Daily Summary view must match identically: 2 planned, 1 remaining,
        // and the open habit row is server-2 (not server-1).
        final summaryOpenHabitIds = summary.plan.items
            .where((i) => i.kind == PlanItemKind.habit)
            .map((i) => i.habitId)
            .toList();
        expect(summary.plan.plannedCount, habitsTab.length);
        expect(summary.plan.remainingCount, tabOpenIds.length);
        expect(summaryOpenHabitIds, tabOpenIds,
            reason: 'Daily Summary and Habits tab must agree on which habits '
                'are open vs done for today');
      },
    );

    test(
      'p9b: after a phantom-id reconcile cycle, Daily Summary and Habits tab '
      'carry identical server ids and identical done states',
      () async {
        final now = DateTime(2026, 12, 14, 18, 0);
        final todayStr = dateStrOf(now);
        final server = _MockReconcileServer(
          initialGetHabits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[todayStr],
            },
            {
              'id': 'phantom-titled',
              'title': 'Stretch',
              'target_time': '08:00',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[todayStr],
            },
          ],
        );
        final backend = _backendWith(server.client());
        final loader = _summaryLoaderWith(backend);

        // Seed initial local/cached list with the phantom entry.
        await backend.fetchHabits();

        // Trigger reconcile cycle.
        backend.invalidateHabits();
        final habitsTab = await backend.fetchHabits();
        final summary = await loader.loadPlan(now: now);
        expect(summary.pullSucceeded, isTrue);

        // Both surfaces must see only server ids (phantom re-created as server-100).
        expect(habitsTab.map((h) => h.id).toList(), ['server-1', 'server-100']);
        expect(habitsTab.any((h) => h.id.startsWith('phantom-')), isFalse);

        final tabOpenIds = habitsTab
            .where((h) => !h.logs.contains(todayStr))
            .map((h) => h.id)
            .toList();
        expect(tabOpenIds, ['server-100']);

        final summaryOpenHabitIds = summary.plan.items
            .where((i) => i.kind == PlanItemKind.habit)
            .map((i) => i.habitId)
            .toList();
        expect(summary.plan.plannedCount, habitsTab.length);
        expect(summary.plan.remainingCount, tabOpenIds.length);
        expect(summaryOpenHabitIds, tabOpenIds,
            reason: 'Daily Summary and Habits tab must read the same '
                'reconciled list with identical server ids and done states');
      },
    );
  });
}
