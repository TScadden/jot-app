import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/habit_color.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/streak_flame.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

import 'test_helpers.dart';

/// Habits mosaic package (§4) — card + sheet widget pins:
/// tint/border derivation (§2.3), the always-visible streak badge,
/// both pill states, exactly-one toggle per gesture target, the
/// long-press edit sheet (§2.4, incl. the color PATCH), and the
/// creation sheet's order/defaults/blank/IME-Done (§2.5).

TabsBackend _backendWith(MockClient client, {String? token}) {
  final store = FakeSessionStore()..token = token;
  return TabsBackend(client: client, sessionStore: store);
}

String _todayStr() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-'
      '${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

/// In-memory habits server with the mosaic PATCH contract (color
/// and/or target_time, each applied only when present).
class _Server {
  List<Map<String, dynamic>> habits;
  final List<http.Request> posts = [];
  final List<http.Request> patches = [];
  final List<http.Request> deletes = [];
  final List<http.Request> logs = [];

  /// Sync-entry rows (Dad's field reports, Dec 6, 2026): the
  /// Habits toggle now mirrors the Round 41 completion entry, so
  /// the fake serves the sync surface the mirror writes through
  /// (pull + entry post/delete), like the projection suite's
  /// loader harness already did.
  final List<Map<String, dynamic>> entries = [];
  int _nextId = 100;

  /// Fix-round test controls: hold a request in flight, or fail it.
  Completer<void>? postGate;
  Completer<void>? patchGate;
  bool failPosts = false;
  bool failPatches = false;
  bool failGets = false;

  _Server(this.habits);

  MockClient client() => MockClient((request) async {
        final path = request.url.path;
        if (request.method == 'GET' && path == '/api/habits') {
          if (failGets) return http.Response('{}', 500);
          return http.Response(jsonEncode({'habits': habits}), 200);
        }
        if (request.method == 'POST' && path == '/api/habits') {
          posts.add(request);
          if (postGate != null) await postGate!.future;
          if (failPosts) return http.Response('{}', 500);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final habit = <String, dynamic>{
            'id': '${_nextId++}',
            'title': body['title'],
            'target_time': body['target_time'],
            'logs': <String>[],
          };
          if (body['color'] != null) habit['color'] = body['color'];
          habits = [...habits, habit];
          return http.Response(jsonEncode({'habit': habit}), 200);
        }
        if (request.method == 'PATCH' && path.startsWith('/api/habits/')) {
          patches.add(request);
          if (patchGate != null) await patchGate!.future;
          if (failPatches) return http.Response('{}', 500);
          final id = path.split('/').last;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          habits = [
            for (final h in habits)
              if ('${h['id']}' == id)
                {
                  ...h,
                  if (body.containsKey('target_time'))
                    'target_time': body['target_time'],
                  if (body.containsKey('color')) 'color': body['color'],
                }
              else
                h,
          ];
          return http.Response('{}', 200);
        }
        if (request.method == 'DELETE' && path.startsWith('/api/habits/')) {
          deletes.add(request);
          final id = path.split('/').last;
          habits = habits.where((h) => '${h['id']}' != id).toList();
          return http.Response('{}', 200);
        }
        if (request.method == 'GET' && path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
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
                {'id': 4, 'name': 'Goals & Habits'},
              ],
              'profile': {'medications': '[]', 'reminders': '[]'},
            }),
            200,
          );
        }
        if (request.method == 'POST' && path == '/api/sync/entries') {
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
        if (request.method == 'DELETE' &&
            path.startsWith('/api/sync/entries/')) {
          final id = path.split('/').last;
          entries.removeWhere((e) => '${e['id']}' == id);
          return http.Response('{"success":true}', 200);
        }
        if (request.method == 'POST' && path == '/api/habits/log') {
          logs.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final date = body['completed_date'] as String;
          habits = [
            for (final h in habits)
              if ('${h['id']}' == '${body['habit_id']}')
                {
                  ...h,
                  'logs': body['is_completed'] == true
                      ? [...(h['logs'] as List).cast<String>(), date]
                      : (h['logs'] as List)
                          .cast<String>()
                          .where((l) => l != date)
                          .toList(),
                }
              else
                h,
          ];
          return http.Response('{}', 200);
        }
        return http.Response('{}', 404);
      });
}

/// Bounded pump: a lit StreakFlame's flicker ticker repeats
/// forever by design (even under reduced motion), so
/// pumpAndSettle can never return while a streak is alive. All
/// settles in this file pump a bounded fake-time window instead —
/// long enough for mock writes and sheet animations (~250ms).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(WidgetTester tester, _Server server) async {
  await tester.pumpWidget(MaterialApp(
    home: HabitsScreen(backend: _backendWith(server.client(), token: 'tok')),
  ));
  await _settle(tester);
}

Finder _cardOf(String title) => find.ancestor(
      of: find.text(title),
      matching: find.byType(GestureDetector),
    );

/// The ring width on a color swatch (2.5 = selected, 1 = not).
double _swatchRingWidth(WidgetTester tester, String hex) {
  final container = tester.widget<Container>(find.descendant(
    of: find.byKey(ValueKey('habit_color_swatch_$hex')),
    matching: find.byType(Container),
  ));
  return ((container.decoration! as BoxDecoration).border! as Border)
      .top
      .width;
}

BoxDecoration _cardDecoration(WidgetTester tester, String title) {
  final container = tester.widgetList<Container>(find.descendant(
    of: _cardOf(title),
    matching: find.byType(Container),
  )).firstWhere((c) => c.decoration is BoxDecoration);
  return container.decoration! as BoxDecoration;
}

/// Consistency package: the consistency card now sits between the
/// grid and the add button, so on the 800x600 test viewport the
/// button can start below the fold. Scroll it in before tapping.
Future<void> _tapAddButton(WidgetTester tester) async {
  final finder = find.text('+ Add new routine habit...');
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 200,
        scrollable: find.byType(Scrollable).first);
  } else {
    await tester.ensureVisible(finder);
  }
  await tester.pump();
  await tester.tap(finder);
}

/// Consistency package: the add button can sit below the fold on
/// the test viewport now, so assert it is present by scrolling the
/// list to it.
Future<void> _expectAddButton(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.text('+ Add new routine habit...'),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  expect(find.text('+ Add new routine habit...'), findsOneWidget);
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  group('card (§2.3)', () {
    testWidgets('tint and border derive from the habit color', (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      await _pump(tester, server);
      final blue = habitColorFromHex('#4D96FF');
      final deco = _cardDecoration(tester, 'Drink water');
      expect(deco.color,
          Color.alphaBlend(blue.withValues(alpha: 0.14), NotelColors.surface));
      final border = deco.border! as Border;
      expect(border.top.color, blue.withValues(alpha: 0.45));
      expect(border.top.width, 1);
      expect(deco.borderRadius, BorderRadius.circular(20));
    });

    testWidgets('badge (StreakFlame + count) present in both states',
        (tester) async {
      final today = _todayStr();
      final server = _Server([
        {'id': 'h1', 'title': 'Done habit', 'logs': [today], 'color': '#FF6B6B'},
        {'id': 'h2', 'title': 'Open habit', 'logs': <String>[], 'color': '#6BCB77'},
      ]);
      await _pump(tester, server);

      final doneFlame = tester.widget<StreakFlame>(find.descendant(
        of: _cardOf('Done habit'),
        matching: find.byType(StreakFlame),
      ));
      expect(doneFlame.lit, isTrue);
      expect(doneFlame.size, 16);
      expect(
        find.descendant(of: _cardOf('Done habit'), matching: find.text('1')),
        findsOneWidget,
      );
      // The count renders in the habit color.
      final doneCount = tester.widget<Text>(find.descendant(
        of: _cardOf('Done habit'),
        matching: find.text('1'),
      ));
      expect(doneCount.style?.color, habitColorFromHex('#FF6B6B'));

      final openFlame = tester.widget<StreakFlame>(find.descendant(
        of: _cardOf('Open habit'),
        matching: find.byType(StreakFlame),
      ));
      expect(openFlame.lit, isFalse);
      expect(
        find.descendant(of: _cardOf('Open habit'), matching: find.text('0')),
        findsOneWidget,
      );
      // No delete button and no checked badge remain on the card.
      expect(find.byIcon(Icons.close), findsNothing);
      expect(find.text('✅'), findsNothing);
    });

    testWidgets('pill: filled + "✓ Done" when done, white + "Check in" '
        'when not', (tester) async {
      final today = _todayStr();
      final server = _Server([
        {'id': 'h1', 'title': 'Done habit', 'logs': [today], 'color': '#FFD93D'},
        {'id': 'h2', 'title': 'Open habit', 'logs': <String>[], 'color': '#6BCB77'},
      ]);
      await _pump(tester, server);

      final donePill = tester.widget<Material>(find.descendant(
        of: _cardOf('Done habit'),
        matching: find.byType(Material),
      ));
      expect(donePill.color, habitColorFromHex('#FFD93D'));
      expect(donePill.borderRadius, BorderRadius.circular(999));

      final openPill = tester.widget<Material>(find.descendant(
        of: _cardOf('Open habit'),
        matching: find.byType(Material),
      ));
      expect(openPill.color, Colors.white);
    });

    testWidgets('pill tap toggles exactly once; card tap toggles exactly '
        'once', (tester) async {
      final server = _Server([
        {'id': 'h1', 'title': 'Drink water', 'logs': <String>[]},
      ]);
      await _pump(tester, server);

      await tester.tap(find.text('Check in'));
      await _settle(tester);
      expect(server.logs, hasLength(1));
      expect(find.text('1/1 DONE'), findsOneWidget);

      // Card tap on the mosaic (not the pill, not the schedule row).
      await tester.tap(find.byKey(const ValueKey('habits_mosaic_v1')));
      await _settle(tester);
      expect(server.logs, hasLength(2));
      expect(find.text('0/1 DONE'), findsOneWidget);
    });

    testWidgets('toggle carries color/createdAt through the optimistic '
        'reconstruction (§2.1)', (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'logs': <String>[],
          'color': '#FF6B6B',
          'created_at': '2026-06-07T12:00:00.000Z',
        },
      ]);
      await _pump(tester, server);
      final red = habitColorFromHex('#FF6B6B');
      expect((_cardDecoration(tester, 'Drink water').border! as Border)
          .top
          .color, red.withValues(alpha: 0.45));

      await tester.tap(find.text('Drink water'));
      await _settle(tester);
      expect(server.logs, hasLength(1));
      // The optimistic DTO kept the stored color (the fallback for
      // 'h1' would be a different color entirely).
      expect((_cardDecoration(tester, 'Drink water').border! as Border)
          .top
          .color, red.withValues(alpha: 0.45));
    });

    testWidgets(
        'mosaic missed-cell alpha is per-theme (Vera C-1: light 0.38, '
        'dark 0.20)', (tester) async {
      addTearDown(() => NotelColors.setBrightness(Brightness.dark));
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Missed habit',
          'logs': <String>[],
          'color': '#FFD93D',
        },
      ]);
      final yellow = habitColorFromHex('#FFD93D');
      Color firstCellColor() {
        final cell = tester.widgetList<Container>(find.descendant(
          of: find.byKey(const ValueKey('habits_mosaic_v1')),
          matching: find.byType(Container),
        )).first;
        return (cell.decoration! as BoxDecoration).color!;
      }

      // No logs and no created_at: the oldest cell is missed.
      NotelColors.setBrightness(Brightness.dark);
      await _pump(tester, server);
      expect(firstCellColor(), yellow.withValues(alpha: 0.20));

      NotelColors.setBrightness(Brightness.light);
      await _pump(tester, server);
      expect(firstCellColor(), yellow.withValues(alpha: 0.38));
    });
  });

  group('edit sheet (§2.4)', () {
    testWidgets('long-press opens the sheet with time, color, delete',
        (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'target_time': '07:30',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      await _pump(tester, server);
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);

      expect(find.text('Pick a time'), findsOneWidget);
      expect(find.text('Delete habit'), findsOneWidget);
      for (final hex in kHabitPaletteHex) {
        expect(find.byKey(ValueKey('habit_color_swatch_$hex')),
            findsOneWidget);
      }
      expect(server.logs, isEmpty); // opening the sheet never toggles
    });

    testWidgets('swatch tap PATCHes the color and the card retints',
        (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      await _pump(tester, server);
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);
      await tester
          .tap(find.byKey(const ValueKey('habit_color_swatch_#FF6B6B')));
      await _settle(tester);

      expect(server.patches, hasLength(1));
      expect(server.patches.single.method, 'PATCH');
      expect(server.patches.single.url.path, '/api/habits/h1');
      expect(jsonDecode(server.patches.single.body), {'color': '#FF6B6B'});

      // Close the sheet; the refreshed card wears the new color.
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      final red = habitColorFromHex('#FF6B6B');
      expect((_cardDecoration(tester, 'Drink water').border! as Border)
          .top
          .color, red.withValues(alpha: 0.45));
    });

    testWidgets('tapping the ringed fallback color PATCHes it (legacy '
        'habit, Dex C9)', (tester) async {
      // 'h1' with color null displays its id fallback '#FFB347'
      // ringed; one tap on that swatch must persist it.
      final server = _Server([
        {'id': 'h1', 'title': 'Drink water', 'logs': <String>[]},
      ]);
      await _pump(tester, server);
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);
      expect(_swatchRingWidth(tester, '#FFB347'), 2.5);

      await tester
          .tap(find.byKey(const ValueKey('habit_color_swatch_#FFB347')));
      await _settle(tester);
      expect(server.patches, hasLength(1));
      expect(jsonDecode(server.patches.single.body), {'color': '#FFB347'});
    });

    testWidgets('color save applies locally: PATCH 200 + failed refresh '
        'keeps the NEW color on the card (Dex C5)', (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      await _pump(tester, server);
      server.failGets = true; // the post-PATCH refresh GET will fail
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);
      await tester
          .tap(find.byKey(const ValueKey('habit_color_swatch_#FF6B6B')));
      await _settle(tester);

      expect(server.patches, hasLength(1));
      // The refresh failure still surfaces per _refresh's behavior.
      expect(
        find.text('Saved, but the habit list could not be refreshed. '
            'Check your connection and try again.'),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      // ...but the card wears the NEW color, not the stale blue.
      final red = habitColorFromHex('#FF6B6B');
      expect((_cardDecoration(tester, 'Drink water').border! as Border)
          .top
          .color, red.withValues(alpha: 0.45));
    });

    testWidgets('failed color PATCH shows the error INLINE in the sheet '
        'and reverts the ring (Dex C8/C9)', (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      server.failPatches = true;
      await _pump(tester, server);
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);
      await tester
          .tap(find.byKey(const ValueKey('habit_color_swatch_#FF6B6B')));
      await _settle(tester);

      expect(server.patches, hasLength(1));
      // Exactly one rendering of the error: the inline sheet line
      // (a screen SnackBar would be a second, hidden one).
      expect(
        find.text('Could not save that color. Check your connection '
            'and try again.'),
        findsOneWidget,
      );
      expect(find.text('Delete habit'), findsOneWidget); // sheet open
      expect(_swatchRingWidth(tester, '#4D96FF'), 2.5); // ring reverted
      expect(_swatchRingWidth(tester, '#FF6B6B'), 1);
    });

    testWidgets('Delete tap during an in-flight color PATCH leaves the '
        'sheet open and sends no DELETE (Dex C9)', (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      final gate = Completer<void>();
      server.patchGate = gate;
      await _pump(tester, server);
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);
      await tester
          .tap(find.byKey(const ValueKey('habit_color_swatch_#FF6B6B')));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(server.patches, hasLength(1)); // PATCH in flight

      await tester.tap(find.text('Delete habit'));
      await tester.pump();
      expect(server.deletes, isEmpty);
      expect(find.text('Delete habit'), findsOneWidget); // still open

      gate.complete();
      server.patchGate = null;
      await _settle(tester);
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
    });

    testWidgets('edit sheet scrolls: Delete reachable at a 400px '
        'viewport height (Dex C8/C9)', (tester) async {
      final server = _Server([
        {
          'id': 'h1',
          'title': 'Drink water',
          'target_time': '07:30',
          'logs': <String>[],
          'color': '#4D96FF',
        },
      ]);
      await _pump(tester, server);
      // Shrink AFTER the load completes: the pre-existing loading
      // skeleton is a fixed-height column that overflows any 400px
      // viewport on its own — unrelated to the sheet, and not this
      // pin's subject.
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());
      await tester.pump();
      await tester.longPress(find.text('Drink water'));
      await _settle(tester);

      await tester.ensureVisible(find.text('Delete habit'));
      await tester.pump();
      expect(tester.getCenter(find.text('Delete habit')).dy,
          lessThan(400));
      // Reachable means tappable: the delete actually runs.
      await tester.tap(find.text('Delete habit'));
      await _settle(tester);
      expect(server.deletes, hasLength(1));
    });
  });

  group('creation sheet (§2.5)', () {
    testWidgets('field order: title, time chip, swatches, submit; purple '
        'default selected', (tester) async {
      final server = _Server([]);
      await _pump(tester, server);
      await _tapAddButton(tester);
      await _settle(tester);

      final titleDy = tester.getTopLeft(find.byType(TextField)).dy;
      final chipDy = tester
          .getTopLeft(find.byKey(const ValueKey('habit_add_time_chip')))
          .dy;
      final swatchDy = tester
          .getTopLeft(
              find.byKey(const ValueKey('habit_color_swatch_#FF6B6B')))
          .dy;
      final submitDy = tester.getTopLeft(find.text('Add habit')).dy;
      expect(titleDy < chipDy, isTrue);
      expect(chipDy < swatchDy, isTrue);
      expect(swatchDy < submitDy, isTrue);

      // Default selection: the purple swatch is the ringed one.
      BoxDecoration swatchDeco(String hex) => tester
          .widget<Container>(find.descendant(
            of: find.byKey(ValueKey('habit_color_swatch_$hex')),
            matching: find.byType(Container),
          ))
          .decoration! as BoxDecoration;
      final purple = swatchDeco('#A566FF').border! as Border;
      expect(purple.top.width, 2.5);
      final red = swatchDeco('#FF6B6B').border! as Border;
      expect(red.top.width, 1);
    });

    testWidgets('picked color round-trips: POST carries it and the new '
        'card renders it after reload', (tester) async {
      final server = _Server([]);
      await _pump(tester, server);
      await _tapAddButton(tester);
      await _settle(tester);
      await tester
          .tap(find.byKey(const ValueKey('habit_color_swatch_#6BCB77')));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Stretch');
      await tester.tap(find.text('Add habit'));
      await _settle(tester);

      expect(server.posts, hasLength(1));
      expect(jsonDecode(server.posts.single.body), {
        'title': 'Stretch',
        'target_time': 'Anytime',
        'color': '#6BCB77',
      });
      final green = habitColorFromHex('#6BCB77');
      expect((_cardDecoration(tester, 'Stretch').border! as Border)
          .top
          .color, green.withValues(alpha: 0.45));
    });

    testWidgets('IME Done submits; blank via IME Done is rejected',
        (tester) async {
      final server = _Server([]);
      await _pump(tester, server);
      await _tapAddButton(tester);
      await _settle(tester);

      await tester.enterText(find.byType(TextField), '   ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(server.posts, isEmpty);

      await tester.enterText(find.byType(TextField), 'Meditate');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(server.posts, hasLength(1));
      expect(find.text('Meditate'), findsOneWidget);
    });

    testWidgets('pending create shows the spinner + disabled submit '
        'INSIDE the sheet (Dex C8)', (tester) async {
      final server = _Server([]);
      final gate = Completer<void>();
      server.postGate = gate;
      await _pump(tester, server);
      await _tapAddButton(tester);
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Stretch');
      await tester.tap(find.text('Add habit'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(server.posts, hasLength(1)); // POST in flight
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);

      gate.complete();
      server.postGate = null;
      await _settle(tester);
      expect(find.text('Stretch'), findsOneWidget); // created + listed
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('dismissing the sheet mid-create does not pop the '
        'Habits screen (Dex C8)', (tester) async {
      final server = _Server([]);
      final gate = Completer<void>();
      server.postGate = gate;
      await _pump(tester, server);
      await _tapAddButton(tester);
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Stretch');
      await tester.tap(find.text('Add habit'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(server.posts, hasLength(1)); // POST in flight

      // Dismiss the sheet while the POST is in flight, then let the
      // create complete during the sheet's exit animation.
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      gate.complete();
      server.postGate = null;
      await _settle(tester);

      // No double pop: the Habits screen is still on screen, and
      // the created habit landed in its list.
      expect(find.text('Habits'), findsOneWidget);
      await _expectAddButton(tester);
      expect(find.text('Stretch'), findsOneWidget);
    });

    testWidgets('failed create shows the error INLINE in the sheet and '
        'the draft survives (Dex C8)', (tester) async {
      final server = _Server([]);
      server.failPosts = true;
      await _pump(tester, server);
      await _tapAddButton(tester);
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Stretch');
      await tester.tap(find.text('Add habit'));
      await _settle(tester);

      expect(server.posts, hasLength(1));
      // Exactly one rendering: the inline sheet line (a screen
      // SnackBar would be a second, hidden one).
      expect(
        find.text('Could not add that habit. Check your connection '
            'and try again.'),
        findsOneWidget,
      );
      expect(find.text('Add habit'), findsOneWidget); // sheet open
      expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Stretch'); // draft survives
      expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull); // submit re-enabled for the retry
    });

    testWidgets('creation sheet scrolls: submit reachable at a 400px '
        'viewport height (Dex C8/C9)', (tester) async {
      final server = _Server([]);
      await _pump(tester, server);
      // Shrink after the load (see the edit-sheet pin: the loading
      // skeleton overflows a 400px viewport by itself).
      tester.view.physicalSize = const Size(800, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());
      await tester.pump();
      await _tapAddButton(tester);
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'Stretch');

      await tester.ensureVisible(find.text('Add habit'));
      await tester.pump();
      expect(tester.getCenter(find.text('Add habit')).dy, lessThan(400));
      // Reachable means tappable: the submit actually runs.
      await tester.tap(find.text('Add habit'));
      await _settle(tester);
      expect(server.posts, hasLength(1));
      expect(find.text('Stretch'), findsOneWidget);
    });

    testWidgets('the dashed add outline paints in the FOREGROUND '
        '(Dex C8)', (tester) async {
      final server = _Server([]);
      await _pump(tester, server);
      // Several CustomPaints sit above the label (Material's shape
      // painter, the debug banner); the dashed outline is the one
      // whose painter is the dashed-rect painter.
      final dashed = tester
          .widgetList<CustomPaint>(find.ancestor(
            of: find.text('+ Add new routine habit...'),
            matching: find.byType(CustomPaint),
          ))
          .where((p) =>
              p.foregroundPainter != null &&
              p.foregroundPainter.runtimeType
                  .toString()
                  .contains('DashedRRect'))
          .toList();
      expect(dashed, hasLength(1));
      expect(dashed.single.painter, isNull);
    });
  });

  group('header / banner / empty state (§2.6)', () {
    testWidgets('banner is a surface card with a lit StreakFlame; no '
        'whatshot icon, no emoji anywhere', (tester) async {
      final today = _todayStr();
      final server = _Server([
        {'id': 'h1', 'title': 'Drink water', 'logs': [today]},
        {'id': 'h2', 'title': 'Walk', 'logs': [today]},
      ]);
      await _pump(tester, server);
      expect(find.text('Habits'), findsOneWidget);
      expect(find.text('1 day streak!'), findsOneWidget);
      expect(find.text('You completed every habit 1 day in a row'),
          findsOneWidget);
      expect(find.byIcon(Icons.whatshot), findsNothing);
      expect(find.textContaining('🔥'), findsNothing);
      final bannerFlame = tester
          .widgetList<StreakFlame>(find.byType(StreakFlame))
          .firstWhere((f) => f.size == 28);
      expect(bannerFlame.lit, isTrue);
    });

    testWidgets('empty state uses an unlit StreakFlame and points below',
        (tester) async {
      final server = _Server([]);
      await _pump(tester, server);
      expect(find.text('No habits yet'), findsOneWidget);
      expect(find.text('Add your first daily routine below!'),
          findsOneWidget);
      final flame = tester.widget<StreakFlame>(find.byType(StreakFlame));
      expect(flame.size, 48);
      expect(flame.lit, isFalse);
      await _expectAddButton(tester);
    });
  });
}
