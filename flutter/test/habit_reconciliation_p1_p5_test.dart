import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/today_summary.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'habit_reconciliation_p6_p9_test.dart'
    show summaryLoaderWith, pumpHabitFrames;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// Stage 1 (A1) fail-first tests for Dad's habit check-in reconciliation
/// (p1..p5 from BUILD-BRIEF.md).
///
/// - p1..p4 reproduce the phantom-id drift and fail behaviorally on base.
/// - p5 is the regression guard and must pass BOTH before and after the fix.

TabsBackend _backendWith(MockClient client, {String token = 'tok-dad'}) {
  final store = FakeSessionStore()..token = token;
  return TabsBackend(client: client, sessionStore: store);
}

/// In-memory mock habits server modeled after `_HabitTimeServer` in
/// `habits_time_100137_test.dart`, extended with realistic `404 HABIT_NOT_FOUND`
/// enforcement, optional stale initial GET response, and request counters.
class _MockHabitsServer {
  /// Authoritative server-side habits.
  List<Map<String, dynamic>> habits;

  /// If non-null, served on the FIRST `GET /api/habits` call only, to seed
  /// local/cached state with phantom entries that do not exist in [habits].
  List<Map<String, dynamic>>? initialGetHabits;

  /// Optional forced HTTP status for `POST /api/habits/log`.
  int? logStatusOverride;

  /// Optional forced HTTP status for `PATCH /api/habits/{id}`.
  int? patchStatusOverride;

  /// Optional forced HTTP status for `POST /api/habits`.
  int? createStatusOverride;

  /// When true, `POST /api/habits/log` always responds 404 HABIT_NOT_FOUND
  /// even if the id is in [habits] (used to pin the exact 1-retry cap).
  bool always404Log = false;

  final events = <String>[];
  int mirrors = 0;
  int getHabitsCount = 0;
  final List<http.Request> logPosts = [];
  final List<http.Request> patches = [];
  final List<http.Request> createPosts = [];
  int _nextId = 100;

  _MockHabitsServer({
    required this.habits,
    this.initialGetHabits,
  });

  MockClient client() => MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/sync/pull') {
          return http.Response(
              jsonEncode({
                'entries': [],
                'categories': [
                  {'id': 4, 'name': 'Goals & Habits'}
                ],
                'profile': {'medications': '[]', 'reminders': '[]'},
              }),
              200);
        }
        if (path == '/api/sync/entries' && request.method == 'POST') {
          mirrors++;
          return http.Response('{"success":true}', 200);
        }
        if (path == '/api/habits') events.add(request.method);
        if (path == '/api/habits/log') {
          events.add('log:${jsonDecode(request.body)['habit_id']}');
        }

        if (request.method == 'GET' && path == '/api/habits') {
          getHabitsCount++;
          final payload = (getHabitsCount == 1 && initialGetHabits != null)
              ? initialGetHabits!
              : habits;
          return http.Response(jsonEncode({'habits': payload}), 200);
        }

        if (request.method == 'POST' && path == '/api/habits') {
          createPosts.add(request);
          if (createStatusOverride != null) {
            return http.Response(
              jsonEncode({'error': 'create failed'}),
              createStatusOverride!,
            );
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final created = <String, dynamic>{
            'id': 'server-${_nextId++}',
            'title': body['title'],
            'target_time': body['target_time'] ?? 'Anytime',
            if (body.containsKey('color')) 'color': body['color'],
            'logs': <String>[],
          };
          habits = [...habits, created];
          return http.Response(jsonEncode({'habit': created}), 200);
        }

        if (request.method == 'POST' && path == '/api/habits/log') {
          logPosts.add(request);
          if (logStatusOverride != null) {
            return http.Response(
              jsonEncode({'code': 'OTHER_ERROR', 'error': 'server error'}),
              logStatusOverride!,
            );
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final habitId = '${body['habit_id']}';
          final completedDate = body['completed_date'] as String;
          final isCompleted = body['is_completed'] == true;
          final exists =
              !always404Log && habits.any((h) => '${h['id']}' == habitId);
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

        if (request.method == 'PATCH' && path.startsWith('/api/habits/')) {
          patches.add(request);
          if (patchStatusOverride != null) {
            return http.Response(
              jsonEncode({'code': 'OTHER_ERROR', 'error': 'server error'}),
              patchStatusOverride!,
            );
          }
          final id = Uri.decodeComponent(path.substring('/api/habits/'.length));
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          Map<String, dynamic>? updated;
          habits = [
            for (final h in habits)
              if ('${h['id']}' == id)
                (updated = {
                  ...h,
                  if (body.containsKey('target_time'))
                    'target_time': body['target_time'],
                  if (body.containsKey('color')) 'color': body['color'],
                })
              else
                h,
          ];
          if (updated == null) {
            return http.Response(
              jsonEncode({
                'code': 'HABIT_NOT_FOUND',
                'error': 'Habit not found',
              }),
              404,
            );
          }
          return http.Response(jsonEncode({'habit': updated}), 200);
        }

        return http.Response('{}', 404);
      });
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  for (final surface in ['Habits', 'Daily Summary']) {
    for (final scenario in [
      'p1 existing',
      'p1 recreate',
      'p3a create refused',
      'p3b retry refused',
      'p5 normal',
      'p5 other 404',
      'p5 500',
    ]) {
      testWidgets('$scenario via $surface', (tester) async {
        final guard = scenario.startsWith('p5');
        final missing = scenario == 'p1 recreate' || scenario.startsWith('p3a');
        final success = scenario.startsWith('p1') || scenario == 'p5 normal';
        final first = guard ? 'known' : 'stale';
        final target = guard
            ? 'known'
            : missing
                ? 'server-100'
                : 'replacement';
        Map<String, dynamic> row(String id) => {
              'id': id,
              'title': 'Walk',
              'target_time': 'Anytime',
              'logs': <String>[],
            };
        final server = _MockHabitsServer(
          initialGetHabits: [row(first)],
          habits: [if (!missing) row(target)],
        )
          ..createStatusOverride = scenario.startsWith('p3a') ? 500 : null
          ..always404Log = scenario.startsWith('p3b')
          ..logStatusOverride = scenario.endsWith('404')
              ? 404
              : scenario.endsWith('500')
                  ? 500
                  : null;
        final backend = _backendWith(server.client());
        final now = DateTime.now();
        if (surface == 'Habits') {
          await tester
              .pumpWidget(MaterialApp(home: HabitsScreen(backend: backend)));
          await pumpHabitFrames(tester);
          expect(find.byKey(ValueKey('habit_time_$first')), findsOneWidget);
          await tester.tap(find.text('Walk'));
          await pumpHabitFrames(tester);
          expect(
              find.text(
                  'Could not update that habit. Our server did not accept the change.'),
              success ? findsNothing : findsOneWidget);
          expect(find.text('\u2713 Done'),
              success ? findsOneWidget : findsNothing);
          if (!success && !missing) {
            expect(find.text('Check in'), findsOneWidget);
          }
        } else {
          final loader = summaryLoaderWith(backend);
          final item = (await loader.loadPlan(now: now)).plan.items.single;
          expect(item.habitId, first);
          expect(await loader.setHabitCompleted(item, true, now: now), success);
        }
        // Only a refused HABIT_NOT_FOUND can be reissued safely:
        // the original log never landed.
        expect(server.events, [
          'GET',
          'log:$first',
          if (!guard) 'GET',
          if (missing) 'POST',
          if (scenario == 'p1 recreate') 'GET',
          if (!guard && !scenario.startsWith('p3a')) 'log:$target',
        ]);
        expect(server.mirrors, success ? 1 : 0);
        if (success) {
          expect(server.habits.single['id'], target);
          expect(server.habits.single['logs'], [dateStrOf(now)]);
        }
      });
    }
  }

  group('p1: phantom-id toggle reconciliation', () {
    test(
      'p1a: logHabit 404 HABIT_NOT_FOUND re-fetches, maps to server id, '
      'and succeeds exactly once against the server id',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'phantom-1',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-42',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        );
        final backend = _backendWith(server.client());

        // Seed the local/cached list with the phantom id.
        final initial = await backend.fetchHabits();
        expect(initial.map((h) => h.id), ['phantom-1']);
        expect(server.getHabitsCount, 1);

        final ok = await backend.logHabit(
          habitId: 'phantom-1',
          date: '2026-12-14',
          completed: true,
        );

        expect(ok, isTrue);
        expect(server.getHabitsCount, 2,
            reason: '404 HABIT_NOT_FOUND must invalidate cache and re-fetch');
        expect(server.createPosts, isEmpty,
            reason: 'server already had the habit under server-42');
        expect(server.logPosts, hasLength(2),
            reason:
                '1 failed phantom POST + exactly 1 retry against server id');

        final firstBody =
            jsonDecode(server.logPosts[0].body) as Map<String, dynamic>;
        final retryBody =
            jsonDecode(server.logPosts[1].body) as Map<String, dynamic>;
        expect(firstBody['habit_id'], 'phantom-1');
        expect(retryBody['habit_id'], 'server-42');
        expect(retryBody['completed_date'], '2026-12-14');
        expect(retryBody['is_completed'], isTrue);
        expect(server.habits.single['logs'], contains('2026-12-14'));
      },
    );

    test(
      'p1b: logHabit 404 HABIT_NOT_FOUND when habit is absent on server '
      're-creates it and succeeds exactly once against the new server id',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'phantom-1',
              'title': 'Walk 10 min',
              'target_time': '08:00',
              'color': '#8B5CF6',
              'logs': <String>[],
            },
          ],
          habits: [],
        );
        final backend = _backendWith(server.client());

        await backend.fetchHabits();
        expect(server.getHabitsCount, 1);

        final ok = await backend.logHabit(
          habitId: 'phantom-1',
          date: '2026-12-14',
          completed: true,
        );

        expect(ok, isTrue);
        expect(server.getHabitsCount, greaterThanOrEqualTo(2));
        expect(server.getHabitsCount, lessThanOrEqualTo(3));
        expect(server.createPosts, hasLength(1));
        expect(server.logPosts, hasLength(2),
            reason:
                '1 failed phantom POST + exactly 1 retry against created id');

        final retryBody =
            jsonDecode(server.logPosts[1].body) as Map<String, dynamic>;
        expect(retryBody['habit_id'], 'server-100');
        expect(retryBody['completed_date'], '2026-12-14');
        expect(retryBody['is_completed'], isTrue);
        expect(server.habits.single['id'], 'server-100');
        expect(server.habits.single['logs'], contains('2026-12-14'));
      },
    );
  });

  group('p2: phantom-id PATCH reconciliation', () {
    test(
      'p2a: updateHabitTargetTime 404 HABIT_NOT_FOUND reconciles and retries '
      'once against the server id',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'phantom-1',
              'title': 'Read 15 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-55',
              'title': 'Read 15 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        );
        final backend = _backendWith(server.client());

        await backend.fetchHabits();

        final ok = await backend.updateHabitTargetTime(
          habitId: 'phantom-1',
          targetTime: '08:30',
        );

        expect(ok, isTrue);
        expect(server.getHabitsCount, 2);
        expect(server.patches, hasLength(2),
            reason:
                '1 failed phantom PATCH + exactly 1 retry against server id');
        expect(server.patches[0].url.path, '/api/habits/phantom-1');
        expect(server.patches[1].url.path, '/api/habits/server-55');
        expect(
          (jsonDecode(server.patches[1].body)
              as Map<String, dynamic>)['target_time'],
          '08:30',
        );
        expect(server.habits.single['target_time'], '08:30');
      },
    );

    test(
      'p2b: updateHabitColor 404 HABIT_NOT_FOUND reconciles and retries '
      'once against the server id',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'phantom-1',
              'title': 'Read 15 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-55',
              'title': 'Read 15 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        );
        final backend = _backendWith(server.client());

        await backend.fetchHabits();

        final ok = await backend.updateHabitColor(
          habitId: 'phantom-1',
          color: '#4CAF50',
        );

        expect(ok, isTrue);
        expect(server.getHabitsCount, 2);
        expect(server.patches, hasLength(2),
            reason:
                '1 failed phantom PATCH + exactly 1 retry against server id');
        expect(server.patches[0].url.path, '/api/habits/phantom-1');
        expect(server.patches[1].url.path, '/api/habits/server-55');
        expect(
          (jsonDecode(server.patches[1].body) as Map<String, dynamic>)['color'],
          '#4CAF50',
        );
        expect(server.habits.single['color'], '#4CAF50');
      },
    );
  });

  group('p3: honest failure with exactly one retry maximum', () {
    test(
      'p3a: phantom genuinely absent after re-fetch and re-create fails -> '
      'returns false honestly, cache re-fetched, no retry loop',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'phantom-gone',
              'title': 'Ghost Habit',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          habits: [],
        )..createStatusOverride = 500;
        final backend = _backendWith(server.client());

        await backend.fetchHabits();
        expect(server.getHabitsCount, 1);

        final ok = await backend.logHabit(
          habitId: 'phantom-gone',
          date: '2026-12-14',
          completed: true,
        );

        expect(ok, isFalse);
        expect(server.getHabitsCount, 2,
            reason: '404 HABIT_NOT_FOUND must invalidate and re-fetch once');
        expect(server.createPosts, hasLength(1));
        expect(server.logPosts, hasLength(1), reason: 'no server ID to retry');
      },
    );

    test(
      'p3b: retry itself receives 404 HABIT_NOT_FOUND -> stops after '
      'exactly one retry and returns false',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'phantom-1',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-42',
              'title': 'Walk 10 min',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        )..always404Log = true;
        final backend = _backendWith(server.client());

        await backend.fetchHabits();
        expect(server.getHabitsCount, 1);

        final ok = await backend.logHabit(
          habitId: 'phantom-1',
          date: '2026-12-14',
          completed: true,
        );

        expect(ok, isFalse);
        expect(server.getHabitsCount, 2,
            reason: 'exactly one cache invalidation + re-fetch');
        expect(server.logPosts, hasLength(2),
            reason: '1 initial attempt + exactly 1 retry maximum');
      },
    );
  });

  group('p4: reconcile-before-toggle (re-create and drop branches)', () {
    test(
      'p4a: titled phantom in local list is re-created and id-swapped on '
      'refresh; title-less phantom is dropped',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
            {
              'id': 'phantom-titled',
              'title': 'Stretch',
              'target_time': '07:30',
              'color': '#8B5CF6',
              'logs': <String>[],
            },
            {
              'id': 'phantom-notitle',
              'title': '',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        );
        final backend = _backendWith(server.client());

        // Initial load seeds the local/cached list with real + phantom entries.
        await backend.fetchHabits();

        // Refresh cycle: server list meets local list.
        backend.invalidateHabits();
        final actionable = await backend.fetchHabits();

        // Titled phantom must be re-created with its title/target_time/color.
        expect(server.createPosts, hasLength(1),
            reason:
                'only the titled phantom is re-created; title-less is dropped');
        final createBody =
            jsonDecode(server.createPosts.single.body) as Map<String, dynamic>;
        expect(createBody['title'], 'Stretch');
        expect(createBody['target_time'], '07:30');
        expect(createBody['color'], '#8B5CF6');

        // Actionable list contains ONLY server ids (phantom swapped, blank dropped).
        expect(
            actionable.map((h) => h.id).toList(), ['server-1', 'server-100']);
        expect(actionable.map((h) => h.title).toList(), ['Water', 'Stretch']);
        expect(
          actionable.any((h) => h.id.startsWith('phantom-')),
          isFalse,
        );
      },
    );

    test(
      'p4b: titled phantom whose re-create POST fails is dropped from the '
      'actionable list (never offered with phantom id)',
      () async {
        final server = _MockHabitsServer(
          initialGetHabits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
            {
              'id': 'phantom-titled',
              'title': 'Stretch',
              'target_time': '07:30',
              'color': '#8B5CF6',
              'logs': <String>[],
            },
          ],
          habits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        )..createStatusOverride = 500;
        final backend = _backendWith(server.client());

        await backend.fetchHabits();

        backend.invalidateHabits();
        final actionable = await backend.fetchHabits();

        expect(server.createPosts, hasLength(1),
            reason:
                'reconciliation attempts to re-create the titled phantom once');
        expect(actionable.map((h) => h.id).toList(), ['server-1'],
            reason: 'un-creatable phantom must be dropped, not offered');
      },
    );
  });

  group('p5: guard (must pass before AND after)', () {
    test(
      'p5a: normal toggle against a server-known id issues exactly one POST '
      'and no re-fetch storm',
      () async {
        final server = _MockHabitsServer(
          habits: [
            {
              'id': 'server-1',
              'title': 'Water',
              'target_time': 'Anytime',
              'logs': <String>[],
            },
          ],
        );
        final backend = _backendWith(server.client());

        await backend.fetchHabits();
        expect(server.getHabitsCount, 1);

        final ok = await backend.logHabit(
          habitId: 'server-1',
          date: '2026-12-14',
          completed: true,
        );

        expect(ok, isTrue);
        expect(server.logPosts, hasLength(1));
        expect(server.getHabitsCount, 1,
            reason: 'normal toggle must not trigger a re-fetch storm');
        expect(server.createPosts, isEmpty);

        final body =
            jsonDecode(server.logPosts.single.body) as Map<String, dynamic>;
        expect(body['habit_id'], 'server-1');
        expect(body['completed_date'], '2026-12-14');
        expect(body['is_completed'], isTrue);
      },
    );

    for (final status in [500, 404]) {
      test(
        'p5b: unrelated failure ($status) on logHabit or PATCH triggers NO retry '
        'and NO re-fetch',
        () async {
          final server = _MockHabitsServer(
            habits: [
              {
                'id': 'server-1',
                'title': 'Water',
                'target_time': 'Anytime',
                'logs': <String>[],
              },
            ],
          )
            ..logStatusOverride = status
            ..patchStatusOverride = status;
          final backend = _backendWith(server.client());

          await backend.fetchHabits();
          expect(server.getHabitsCount, 1);

          final logOk = await backend.logHabit(
            habitId: 'server-1',
            date: '2026-12-14',
            completed: true,
          );
          expect(logOk, isFalse);
          expect(server.logPosts, hasLength(1),
              reason: '$status must not trigger any retry');
          expect(server.getHabitsCount, 1,
              reason: '$status must not trigger any re-fetch');
          expect(server.createPosts, isEmpty);

          final timeOk = await backend.updateHabitTargetTime(
            habitId: 'server-1',
            targetTime: '09:00',
          );
          expect(timeOk, isFalse);
          expect(server.patches, hasLength(1),
              reason:
                  '$status on PATCH target_time must not trigger any retry');
          expect(server.getHabitsCount, 1);

          final colorOk = await backend.updateHabitColor(
            habitId: 'server-1',
            color: '#4CAF50',
          );
          expect(colorOk, isFalse);
          expect(server.patches, hasLength(2),
              reason: '$status on PATCH color must not trigger any retry');
          expect(server.getHabitsCount, 1);
        },
      );
    }
  });
}
