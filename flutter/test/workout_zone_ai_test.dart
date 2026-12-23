import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/workout_table.dart';
import 'package:tabs_lab/src/data/workout_zone_ai.dart';
import 'package:tabs_lab/src/data/workout_zone_cache.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart';

import 'test_helpers.dart';

/// AI fallback for workout zones (founder call, Dec 23, 2026):
/// the on-device table is always tried first, the AI is asked only
/// for a line it cannot read, and the answer is cached by phrase so
/// it is asked once.

/// The logger sits below the zones list; its TextField is not
/// built until it is scrolled into view.
Future<void> _showLogger(WidgetTester tester) async {
  for (var i = 0; i < 14 && find.byType(TextField).evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
  }
  expect(find.byType(TextField), findsOneWidget);
  await tester.ensureVisible(find.byType(TextField));
  await tester.pumpAndSettle();
}

void main() {
  group('normalizeWorkoutPhrase', () {
    test('drops counts, units and punctuation', () {
      expect(
        normalizeWorkoutPhrase('Chest Press 3x10, heavy!'),
        normalizeWorkoutPhrase('chest press 4 sets heavy'),
      );
      expect(normalizeWorkoutPhrase('45 min rower'), 'rower');
    });

    test('different exercises do not collide', () {
      expect(
        normalizeWorkoutPhrase('rower 20 min') ==
            normalizeWorkoutPhrase('rowing machine 20 min'),
        isFalse,
      );
    });
  });

  group('parseWorkoutZonesResponse', () {
    const allowed = ['chest', 'core', 'quad_l'];

    test('reads both shapes and keeps only known zones', () {
      expect(
        parseWorkoutZonesResponse({
          'zones': ['chest', 'core', 'left_eyebrow'],
        }, allowed),
        ['chest', 'core'],
      );
      expect(
        parseWorkoutZonesResponse({
          'result': {
            'zones': ['quad_l', 'quad_l'],
          },
        }, allowed),
        ['quad_l'],
      );
    });

    test('nothing usable is null, never an empty light', () {
      expect(parseWorkoutZonesResponse(null, allowed), isNull);
      expect(parseWorkoutZonesResponse({'zones': []}, allowed), isNull);
      expect(
        parseWorkoutZonesResponse({
          'zones': ['invented_muscle'],
        }, allowed),
        isNull,
      );
      expect(parseWorkoutZonesResponse({'zones': 'chest'}, allowed), isNull);
    });
  });

  group('WorkoutZoneCache', () {
    test('round-trips, and junk storage reads as empty', () async {
      String? saved;
      final cache = WorkoutZoneCache(
        read: (_) async => saved,
        write: (_, v) async => saved = v,
      );
      expect(await cache.load(), isEmpty);
      await cache.remember('the knee squeeze machine', ['quad_l', 'quad_r']);

      final reloaded = WorkoutZoneCache(
        read: (_) async => saved,
        write: (_, v) async => saved = v,
      );
      await reloaded.load();
      expect(reloaded.lookup('The Knee Squeeze Machine 3x10'), [
        'quad_l',
        'quad_r',
      ]);

      saved = 'not json';
      final broken = WorkoutZoneCache(
        read: (_) async => saved,
        write: (_, v) async => saved = v,
      );
      expect(await broken.load(), isEmpty);
    });

    test('oldest phrases drop past the cap', () async {
      String? saved;
      final cache = WorkoutZoneCache(
        read: (_) async => saved,
        write: (_, v) async => saved = v,
      );
      await cache.load();
      String word(int i) {
        var n = i;
        final buf = StringBuffer();
        do {
          buf.write(String.fromCharCode(97 + n % 26));
          n ~/= 26;
        } while (n > 0);
        return buf.toString();
      }

      for (var i = 0; i < WorkoutZoneCache.maxEntries + 5; i++) {
        await cache.remember('machine ${word(i)}', ['chest']);
      }
      expect(cache.entries.length, WorkoutZoneCache.maxEntries);
      expect(cache.lookup('machine ${word(0)}'), isNull);
      expect(cache.lookup('machine ${word(WorkoutZoneCache.maxEntries + 4)}'),
          ['chest']);
    });
  });

  group('evaluateBodyWorkouts with cached zones', () {
    test('the table wins; the cache only fills a line it cannot read', () {
      final table = WorkoutTable.fromJson({
        'exercises': [
          {
            'name': 'Bench Press',
            'phrases': ['bench press'],
            'primary': ['chest'],
          },
        ],
      });
      final now = DateTime.now().millisecondsSinceEpoch;
      final entries = [
        QuickLogEntry(
          id: '1',
          categoryId: '3',
          body: 'bench press 3 sets',
          chips: kWorkoutChip,
          manualText: '',
          timestamp: now - 60 * 60 * 1000,
        ),
        QuickLogEntry(
          id: '2',
          categoryId: '3',
          body: 'the knee squeeze machine',
          chips: kWorkoutChip,
          manualText: '',
          timestamp: now - 2 * 60 * 60 * 1000,
        ),
      ];

      final without = evaluateBodyWorkouts(entries, table, now);
      expect(without.recentEntries, hasLength(1));
      expect(without.zones.keys, contains('chest'));

      final with_ = evaluateBodyWorkouts(
        entries,
        table,
        now,
        zoneOverrides: {
          normalizeWorkoutPhrase('the knee squeeze machine'): [
            'quad_l',
            'quad_r',
          ],
          // An override for the bench press must NOT displace the table.
          normalizeWorkoutPhrase('bench press 3 sets'): ['head'],
        },
      );
      expect(with_.recentEntries, hasLength(2));
      expect(with_.zones.keys, containsAll(['chest', 'quad_l', 'quad_r']));
      expect(with_.zones.keys, isNot(contains('head')));
    });
  });

  group('workoutLabelForZones', () {
    test('groups zones the way the rows read', () {
      expect(workoutLabelForZones(['quad_l', 'calf_r']), 'Legs');
      expect(workoutLabelForZones(['chest', 'tricep_l']), 'Chest & Arms');
      expect(
        workoutLabelForZones(['chest', 'back', 'core', 'quad_l']),
        'Full body',
      );
      expect(workoutLabelForZones([]), 'Workout');
    });
  });

  group('BodyInfoScreen AI fallback', () {
    setUp(TabsBackend.debugResetSharedCaches);

    TabsBackend backendWith(List<Map<String, dynamic>> entries) => TabsBackend(
          client: MockClient((request) async {
            if (request.url.path == '/api/ai/body-impacts') {
              return http.Response('{"result":{"impacts":[]}}', 200);
            }
            if (request.url.path == '/api/sync/entries' &&
                request.method == 'POST') {
              return http.Response('{"ok":true}', 200);
            }
            return http.Response(
              jsonEncode({
                'profile': {'conditions': '[]'},
                'entries': entries,
                'categories': [
                  {'id': 3, 'name': 'Exercise', 'isDefault': false},
                  {'id': 1, 'name': 'Notes', 'isDefault': true},
                ],
              }),
              200,
            );
          }),
          sessionStore: FakeSessionStore()..token = 'tok',
        );

    testWidgets('an unreadable line is sent to the AI once, then cached', (
      tester,
    ) async {
      var calls = 0;
      String? saved;
      final cache = WorkoutZoneCache(
        read: (_) async => saved,
        write: (_, v) async => saved = v,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BodyInfoScreen(
            backend: backendWith(const []),
            zoneCache: cache,
            zoneResolver: ({
              required backend,
              required text,
              required allowedZones,
            }) async {
              calls++;
              return ['quad_l', 'quad_r'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _showLogger(tester);

      await tester.enterText(
        find.byType(TextField),
        'the knee squeeze machine',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(calls, 1);
      expect(find.textContaining('legs lit up'), findsOneWidget);
      expect(cache.lookup('the knee squeeze machine'), ['quad_l', 'quad_r']);
    });

    testWidgets('a line the table reads never calls the AI', (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: BodyInfoScreen(
            backend: backendWith(const []),
            zoneCache: WorkoutZoneCache(
              read: (_) async => null,
              write: (_, _) async {},
            ),
            zoneResolver: ({
              required backend,
              required text,
              required allowedZones,
            }) async {
              calls++;
              return ['head'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _showLogger(tester);
      await tester.enterText(find.byType(TextField), 'leg workout 3 sets');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(find.text('Workout logged — zones are lit.'), findsOneWidget);
    });

    testWidgets('a failed AI call leaves the entry a plain note', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: BodyInfoScreen(
            backend: backendWith(const []),
            zoneCache: WorkoutZoneCache(
              read: (_) async => null,
              write: (_, _) async {},
            ),
            zoneResolver: ({
              required backend,
              required text,
              required allowedZones,
            }) async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _showLogger(tester);
      await tester.enterText(find.byType(TextField), 'qqq zzz nonsense');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        find.text('Logged as a note — no zones matched, so nothing lit up.'),
        findsOneWidget,
      );
    });
  });
}
