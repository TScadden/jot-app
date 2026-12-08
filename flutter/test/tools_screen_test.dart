import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/tool_placeholder_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

ToolOrderStore _memoryStore([Map<String, String>? backing]) {
  final store = ToolOrderStore();
  final map = backing ?? <String, String>{};
  store.debugSetIO(
    read: (key) async => map[key],
    write: (key, value) async => map[key] = value,
  );
  return store;
}

Future<void> _pumpTools(WidgetTester tester, ToolOrderStore store) async {
  await tester.pumpWidget(
    MaterialApp(home: ToolsScreen(orderStore: store)),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('default tile list (native DEFAULT_INFO_TILES)', () {
    // Heart/Sleep toggle (founder, Nov 23, 2026): Sleep left Tools
    // for the heart nav slot; Medications then left Tools for the
    // Home drawer (founder, Nov 23, 2026) — no 'sleep',
    // no 'medications'. Runs tool (Nov 29, 2026) appended 'runs'
    // — 14 tiles; 15 since the Water tool (Dec 5, 2026); 16 since
    // the Push-Up View tool (Dec 7, 2026).
    test('has all 16 tiles in native order', () {
      final ids = defaultToolTiles.map((t) => t.id).toList();
      expect(ids, [
        'habits',
        'reminders',
        'lists',
        'notes',
        'project_focus',
        'body_info',
        'tips_and_tricks',
        'health_coach',
        'key_metrics',
        'trends',
        'blood_pressure',
        'food',
        'research',
        'runs',
        // Water / Liquid Intake (Dec 5, 2026): all users, appended.
        'water',
        // Push-Up View (Dec 7, 2026): all users, appended.
        'push_up_view',
      ]);
    });

    // Added scope #7 (founder, Nov 20, 2026): Community moved out
    // of Tools into the Home drawer — no tile carries it here.
    test('carries no Community tile', () {
      expect(defaultToolTiles.any((t) => t.id == 'community'), isFalse);
      expect(defaultToolTiles.any((t) => t.title == 'Community'), isFalse);
    });

    test('titles and subtitles match native copy', () {
      final byId = {for (final t in defaultToolTiles) t.id: t};
      expect(byId['habits']!.description, 'Daily routine tracking');
      expect(byId['reminders']!.description, 'Scheduled alerts');
      expect(byId['lists']!.description, 'Checklists & Tasks');
      expect(byId['notes']!.description, 'Quick notes & thoughts');
      expect(byId['project_focus']!.description, 'Track experiments');
      expect(byId['body_info']!.description, 'Impact & Side Effects');
      expect(byId['blood_pressure']!.description, 'Systolic & Diastolic');
      expect(byId['food']!.description, 'Sensitivity Checker');
      expect(byId['research']!.description, 'Health research library');
      expect(byId['runs']!.description, 'Imported runs & heart rate');
      expect(byId['tips_and_tricks']!.description, 'Master your data');
      expect(byId['health_coach']!.description, 'Personalized Advice');
      expect(byId['key_metrics']!.description, 'Your Body Data');
      expect(byId['trends']!.description, 'Patterns over time');
      expect(
        byId['push_up_view']!.description,
        'Counts your push-ups hands-free',
      );
    });
  });

  group('applyTileOrder', () {
    test('saved order is respected', () {
      final ordered = applyTileOrder(defaultToolTiles, ['notes', 'habits']);
      expect(ordered.first.id, 'notes');
      expect(ordered[1].id, 'habits');
      expect(ordered.length, 16);
    });

    test('unknown ids are dropped', () {
      final ordered = applyTileOrder(defaultToolTiles, ['nope', 'habits']);
      expect(ordered.length, 16);
      expect(ordered.first.id, 'habits');
      expect(ordered.any((t) => t.id == 'nope'), isFalse);
    });

    // Added scope #7: a stale saved order from before the move can
    // still carry 'community'; it is dropped like any unknown id.
    test('a stale saved community id is dropped', () {
      final ordered =
          applyTileOrder(defaultToolTiles, ['community', 'habits']);
      expect(ordered.length, 16);
      expect(ordered.any((t) => t.id == 'community'), isFalse);
      expect(ordered.first.id, 'habits');
    });

    // Heart/Sleep toggle (Nov 23, 2026): a stale saved order from
    // before the move can still carry 'sleep'; it is dropped like
    // any unknown id and can never resurrect the tile.
    test('a stale saved sleep id is dropped', () {
      final ordered =
          applyTileOrder(defaultToolTiles, ['sleep', 'habits']);
      expect(ordered.length, 16);
      expect(ordered.any((t) => t.id == 'sleep'), isFalse);
      expect(ordered.first.id, 'habits');
    });

    // Medications to the drawer (Nov 23, 2026): a stale saved
    // order from before the move can still carry 'medications'; it
    // is dropped like any unknown id and can never resurrect the
    // tile.
    test('a stale saved medications id is dropped', () {
      final ordered =
          applyTileOrder(defaultToolTiles, ['medications', 'habits']);
      expect(ordered.length, 16);
      expect(ordered.any((t) => t.id == 'medications'), isFalse);
      expect(ordered.first.id, 'habits');
    });

    test('tiles missing from saved order are appended in default order', () {
      final ordered = applyTileOrder(defaultToolTiles, ['notes']);
      expect(ordered.first.id, 'notes');
      // 'habits' was the native default first; it should follow 'notes'.
      expect(ordered[1].id, 'habits');
    });
  });

  group('moveTile', () {
    test('moves a tile forward', () {
      final next = moveTile(defaultToolTiles, 'habits', 'notes');
      expect(next.map((t) => t.id).take(4).toList(),
          ['reminders', 'lists', 'notes', 'habits']);
    });

    test('moves a tile backward', () {
      final next = moveTile(defaultToolTiles, 'notes', 'habits');
      expect(next.first.id, 'notes');
      expect(next[1].id, 'habits');
    });

    test('same position is a no-op returning the same instance', () {
      final next = moveTile(defaultToolTiles, 'habits', 'habits');
      expect(identical(next, defaultToolTiles), isTrue);
    });

    test('unknown ids are a no-op', () {
      expect(
          identical(
              moveTile(defaultToolTiles, 'nope', 'habits'), defaultToolTiles),
          isTrue);
      expect(
          identical(
              moveTile(defaultToolTiles, 'habits', 'nope'), defaultToolTiles),
          isTrue);
    });
  });

  group('ToolOrderStore', () {
    test('save/load round trip', () async {
      final store = _memoryStore();
      await store.saveOrder(['notes', 'habits']);
      expect(await store.loadOrder(), ['notes', 'habits']);
    });

    test('empty store returns null', () async {
      expect(await _memoryStore().loadOrder(), isNull);
    });

    test('corrupt JSON returns null instead of throwing', () async {
      final store = _memoryStore({ToolOrderStore.storageKey: 'not-json{'});
      expect(await store.loadOrder(), isNull);
    });

    test('non-list JSON returns null', () async {
      final store = _memoryStore({ToolOrderStore.storageKey: '{"a":1}'});
      expect(await store.loadOrder(), isNull);
    });
  });

  group('ToolsScreen widget', () {
    testWidgets('renders header, banner, and all tiles', (tester) async {
      await _pumpTools(tester, _memoryStore());
      expect(find.text('Tools'), findsOneWidget);
      expect(
          find.text('Explore your health resources. Long-press to reorder.'),
          findsOneWidget);
      // The grid is lazy: scroll each tile into view before asserting.
      final scrollable = find.descendant(
        of: find.byType(GridView),
        matching: find.byType(Scrollable),
      );
      for (final tile in defaultToolTiles) {
        await tester.scrollUntilVisible(
          find.text(tile.title),
          300,
          scrollable: scrollable,
        );
        expect(find.text(tile.title), findsWidgets);
        expect(find.text(tile.description), findsWidgets);
      }
    });

    // Added scope #7 (founder, Nov 20, 2026): the Tools grid
    // renders NO Community entry anywhere — the whole lazy grid is
    // visited before the absence is asserted.
    testWidgets('renders no Community entry anywhere in the grid',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      final scrollable = find.descendant(
        of: find.byType(GridView),
        matching: find.byType(Scrollable),
      );
      for (final tile in defaultToolTiles) {
        await tester.scrollUntilVisible(
          find.text(tile.title),
          300,
          scrollable: scrollable,
        );
      }
      expect(find.text('Community'), findsNothing);
      expect(find.text('Friends & Leaderboard'), findsNothing);
      expect(find.byIcon(Icons.people), findsNothing);
    });

    // Heart/Sleep toggle (founder, Nov 23, 2026): the Tools grid
    // renders NO Sleep entry anywhere — Sleep lives in the heart
    // nav slot now. The whole lazy grid is visited first.
    testWidgets('renders no Sleep entry anywhere in the grid',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      final scrollable = find.descendant(
        of: find.byType(GridView),
        matching: find.byType(Scrollable),
      );
      for (final tile in defaultToolTiles) {
        await tester.scrollUntilVisible(
          find.text(tile.title),
          300,
          scrollable: scrollable,
        );
      }
      expect(find.text('Sleep'), findsNothing);
      expect(find.text('Analysis & Debt'), findsNothing);
      expect(find.byIcon(Icons.bedtime), findsNothing);
    });

    // A saved order written before the move still carries 'sleep';
    // on load it is dropped and the surviving order is honored.
    testWidgets('a saved order carrying sleep drops it on load',
        (tester) async {
      final store = _memoryStore();
      await store.saveOrder(['sleep', 'habits']);
      await _pumpTools(tester, store);
      final grid = find.byType(GridView);
      final firstCell = tester
          .widgetList<DragTarget<ToolTile>>(
              find.descendant(of: grid, matching: find.byType(DragTarget<ToolTile>)))
          .first;
      final draggable = find.descendant(
          of: find.byWidget(firstCell),
          matching: find.byType(LongPressDraggable<ToolTile>));
      final data = tester
          .widget<LongPressDraggable<ToolTile>>(draggable)
          .data;
      expect(data?.id, 'habits');
      expect(find.text('Sleep'), findsNothing);
    });

    // Medications to the drawer (founder, Nov 23, 2026): the Tools
    // grid renders NO Medications entry anywhere — Medications
    // lives in the Home drawer now. The whole lazy grid is visited
    // before the absence is asserted.
    testWidgets('renders no Medications entry anywhere in the grid',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      final scrollable = find.descendant(
        of: find.byType(GridView),
        matching: find.byType(Scrollable),
      );
      for (final tile in defaultToolTiles) {
        await tester.scrollUntilVisible(
          find.text(tile.title),
          300,
          scrollable: scrollable,
        );
      }
      expect(find.text('Medications'), findsNothing);
      expect(find.text('Prescriptions & Doses'), findsNothing);
      expect(find.byIcon(Icons.medication), findsNothing);
    });

    // A saved order written before the move still carries
    // 'medications'; on load it is dropped and the surviving
    // order is honored — the tile cannot resurrect.
    testWidgets('a saved order carrying medications drops it on load',
        (tester) async {
      final store = _memoryStore();
      await store.saveOrder(['medications', 'habits']);
      await _pumpTools(tester, store);
      final grid = find.byType(GridView);
      final firstCell = tester
          .widgetList<DragTarget<ToolTile>>(
              find.descendant(of: grid, matching: find.byType(DragTarget<ToolTile>)))
          .first;
      final draggable = find.descendant(
          of: find.byWidget(firstCell),
          matching: find.byType(LongPressDraggable<ToolTile>));
      final data = tester
          .widget<LongPressDraggable<ToolTile>>(draggable)
          .data;
      expect(data?.id, 'habits');
      expect(find.text('Medications'), findsNothing);
    });

    testWidgets('applies a saved order on load', (tester) async {
      final store = _memoryStore();
      await store.saveOrder(['notes', 'habits']);
      await _pumpTools(tester, store);
      final grid = find.byType(GridView);
      final firstCell = tester
          .widgetList<DragTarget<ToolTile>>(
              find.descendant(of: grid, matching: find.byType(DragTarget<ToolTile>)))
          .first;
      // The first cell's draggable carries the first tile's data.
      final draggable = find.descendant(
          of: find.byWidget(firstCell),
          matching: find.byType(LongPressDraggable<ToolTile>));
      final data = tester
          .widget<LongPressDraggable<ToolTile>>(draggable)
          .data;
      expect(data?.id, 'notes');
    });

    testWidgets('tapping a card opens its real screen', (tester) async {
      await _pumpTools(tester, _memoryStore());
      await tester.tap(find.text('Habits').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(HabitsScreen), findsOneWidget);
    });

    testWidgets('back pops the tool screen', (tester) async {
      await _pumpTools(tester, _memoryStore());
      await tester.tap(find.text('Habits').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(HabitsScreen), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(HabitsScreen), findsNothing);
      expect(find.text('Tools'), findsOneWidget);
    });

    testWidgets('reorder button enters edit mode with Done pill',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      expect(find.text('Done'), findsNothing);
      await tester.tap(find.byIcon(Icons.swap_vert));
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsOneWidget);
      expect(find.text("Drag tiles to reorder. Tap 'Done' to save."),
          findsOneWidget);
      // Tapping a card in edit mode does not navigate.
      await tester.tap(find.text('Habits').first);
      await tester.pumpAndSettle();
      expect(find.byType(ToolPlaceholderScreen), findsNothing);
      // Done exits edit mode.
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('long-press drag enters edit mode', (tester) async {
      await _pumpTools(tester, _memoryStore());
      expect(find.text('Done'), findsNothing);
      final gesture =
          await tester.startGesture(tester.getCenter(find.text('Habits').first));
      await tester.pump(const Duration(milliseconds: 500));
      await gesture.up();
      await tester.pump();
      expect(find.text('Done'), findsOneWidget);
    });
  });
}
