import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/tool_placeholder_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_tile_layout.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';

import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

class _FixtureWrapped extends WrappedService {
  _FixtureWrapped(this.payload) : super(now: () => DateTime.utc(2027, 1, 9));
  final WrappedPayload? payload;
  int reads = 0;

  @override
  Future<WrappedPayload?> fetchAvailable() async {
    reads++;
    return payload;
  }
}


const _readyWrapped = WrappedPayload(
      userId: 'u1',
      year: 2026,
      tier: 2,
      generatedAtMs: 1798761600000,
      partial: false,
      windowStart: '2026-01-01',
      windowEnd: '2026-12-31',
      cards: [
        WrappedCard(
          cardId: 'framing',
          streamId: 'framing',
          fieldId: 'g1',
          kicker: 'TABS PRESENTS',
          heroValue: '2026',
          heroLabel: 'your year in review',
          body: 'It happened.',
          shareable: true,
        ),
      ],
    );

ToolOrderStore _memoryStore([Map<String, String>? backing]) {
  final store = ToolOrderStore();
  final map = backing ?? <String, String>{};
  store.debugSetIO(
    read: (key) async => map[key],
    write: (key, value) async => map[key] = value,
  );
  return store;
}

Future<void> _pumpTools(WidgetTester tester, ToolOrderStore store,
    {Map<String, ToolLive> live = const {}, WrappedService? wrapped,
    Future<Map<String, dynamic>?> Function()? membershipReader}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ToolsScreen(
        orderStore: store,
        liveLoader: () async => live,
        wrappedService: wrapped,
        membershipReader: membershipReader ?? (() async => null),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _toolsScroll => find.descendant(
      of: find.byKey(const ValueKey('tools_scroll')),
      matching: find.byType(Scrollable),
    ).first;

/// The tool id held by the first drag source (featured slot 0).
String? _firstToolId(WidgetTester tester) => tester
    .widgetList<LongPressDraggable<ToolTile>>(
        find.byType(LongPressDraggable<ToolTile>))
    .first
    .data
    ?.id;

void main() {
  group('default tile list (native DEFAULT_INFO_TILES)', () {
    // Heart/Sleep toggle (founder, Nov 23, 2026): Sleep left Tools
    // for the heart nav slot; Medications then left Tools for the
    // Home drawer (founder, Nov 23, 2026) — no 'sleep',
    // no 'medications'. Runs tool (Nov 29, 2026) appended 'runs'
    // — 14 tiles; 15 since the Water tool (Dec 5, 2026); 16 since
    // the guided stand test's tile was restored (founder,
    // Dec 27, 2026), appended at the end.
    // Bento redesign (Dec 18, 2026): the tools with a live glance
    // lead so they fill the featured cards; the rest keep the
    // native order.
    test('has all 15 tiles in bento order', () {
      final ids = defaultToolTiles.map((t) => t.id).toList();
      expect(ids, [
        'habits',
        'water',
        'blood_pressure',
        'runs',
        'reminders',
        'lists',
        'notes',
        'project_focus',
        'body_info',
        'tips_and_tricks',
        'key_metrics',
        'trends',
        'food',
        'research',
        'lean_test',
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
      expect(byId['key_metrics']!.description, 'Your Body Data');
      expect(byId['trends']!.description, 'Patterns over time');
    });
  });

  group('applyTileOrder', () {
    test('saved order is respected', () {
      final ordered = applyTileOrder(defaultToolTiles, ['notes', 'habits']);
      expect(ordered.first.id, 'notes');
      expect(ordered[1].id, 'habits');
      expect(ordered.length, 15);
    });

    test('unknown ids are dropped', () {
      final ordered = applyTileOrder(defaultToolTiles, ['nope', 'habits']);
      expect(ordered.length, 15);
      expect(ordered.first.id, 'habits');
      expect(ordered.any((t) => t.id == 'nope'), isFalse);
    });

    // Added scope #7: a stale saved order from before the move can
    // still carry 'community'; it is dropped like any unknown id.
    test('a stale saved community id is dropped', () {
      final ordered =
          applyTileOrder(defaultToolTiles, ['community', 'habits']);
      expect(ordered.length, 15);
      expect(ordered.any((t) => t.id == 'community'), isFalse);
      expect(ordered.first.id, 'habits');
    });

    // Heart/Sleep toggle (Nov 23, 2026): a stale saved order from
    // before the move can still carry 'sleep'; it is dropped like
    // any unknown id and can never resurrect the tile.
    test('a stale saved sleep id is dropped', () {
      final ordered =
          applyTileOrder(defaultToolTiles, ['sleep', 'habits']);
      expect(ordered.length, 15);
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
      expect(ordered.length, 15);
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

  group('swapTiles', () {
    test('two tools trade places, the rest stay put', () {
      final next = swapTiles(defaultToolTiles, 'water', 'notes');
      final ids = next.map((t) => t.id).toList();
      expect(ids[1], 'notes');
      expect(ids[6], 'water');
      expect(ids.length, 15);
      expect(ids.where((id) => id != 'water' && id != 'notes').toList(),
          defaultToolTiles
              .map((t) => t.id)
              .where((id) => id != 'water' && id != 'notes')
              .toList());
    });

    test('same or unknown ids are a no-op returning the same instance', () {
      expect(identical(swapTiles(defaultToolTiles, 'water', 'water'),
          defaultToolTiles), isTrue);
      expect(identical(swapTiles(defaultToolTiles, 'nope', 'water'),
          defaultToolTiles), isTrue);
    });
  });

  group('moveTile', () {
    test('moves a tile forward', () {
      final next = moveTile(defaultToolTiles, 'habits', 'runs');
      expect(next.map((t) => t.id).take(4).toList(),
          ['water', 'blood_pressure', 'runs', 'habits']);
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
    test('only core Premium AI tools are eligible for golden outlines', () {
      expect(defaultToolTiles.where((t) => t.hasPremiumActions).map((t) => t.id),
          ['project_focus', 'tips_and_tricks', 'food']);
      expect(labsToolTile.hasPremiumActions, isFalse);
    });

    testWidgets('Premium outline follows the tile in featured, grid and search',
        (tester) async {
      final store = _memoryStore();
      await store.saveOrder(['tips_and_tricks', 'habits']);
      await _pumpTools(tester, store, membershipReader: () async => {'isUnlimited':false});
      bool hasGold(String title) {
        final boxes = tester.widgetList<Container>(find.ancestor(
            of: find.text(title), matching: find.byType(Container)));
        return boxes.any((box) {
          final d = box.decoration;
          return d is BoxDecoration && d.border is Border &&
              (d.border as Border).top.color == premiumToolBorderColor &&
              (d.border as Border).top.width == 1;
        });
      }
      expect(hasGold('Tips and Tricks'), isTrue);
      expect(hasGold('Habits'), isFalse);
      await tester.scrollUntilVisible(find.text('Project Focus'), 300,
          scrollable: _toolsScroll);
      expect(hasGold('Project Focus'), isTrue);
      await tester.scrollUntilVisible(find.text('Notes'), -200, scrollable: _toolsScroll);
      expect(hasGold('Notes'), isFalse);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('tools_search')),
          -400, scrollable: _toolsScroll);
      await tester.enterText(find.byKey(const ValueKey('tools_search')), 'tips');
      await tester.pumpAndSettle();
      expect(hasGold('Tips and Tricks'), isTrue);
    });

    test('membership requires an explicit free verdict and no admin flag', () {
      expect(isConfirmedFreeToolsMembership({'isUnlimited': false}), isTrue);
      expect(isConfirmedFreeToolsMembership({'isUnlimited': false, 'isAdmin': false}), isTrue);
      for (final response in <Map<String,dynamic>?>[
        null, {}, {'isUnlimited': 'false'}, {'isUnlimited': true},
        {'isUnlimited': false, 'isAdmin': true},
        {'isUnlimited': false, 'isAdmin': 'true'},
      ]) {
        expect(isConfirmedFreeToolsMembership(response), isFalse);
      }
    });

    testWidgets('no gold while checking, after upgrade, or on offline error', (tester) async {
      final store = _memoryStore();
      await store.saveOrder(['tips_and_tricks', 'habits']);
      final pending = Completer<Map<String,dynamic>?>();
      var reads = 0;
      await _pumpTools(tester, store, membershipReader: () {
        reads++;
        if (reads == 1) return pending.future;
        if (reads == 2) return Future.value({'isUnlimited': true});
        return Future.error(StateError('offline'));
      });
      bool hasGold() => tester.widgetList<Container>(find.ancestor(
        of: find.text('Tips and Tricks'), matching: find.byType(Container),
      )).any((box) {
        final decoration = box.decoration;
        return decoration is BoxDecoration && decoration.border is Border &&
            (decoration.border as Border).top.color == premiumToolBorderColor;
      });
      expect(hasGold(), isFalse);
      pending.complete({'isUnlimited': false});
      await tester.pumpAndSettle();
      expect(hasGold(), isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(hasGold(), isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(hasGold(), isFalse);
      expect(reads, 3);
    });

    for (final response in <Map<String,dynamic>?>[
      {'isUnlimited': true}, {'isUnlimited': false, 'isAdmin': true}, null
    ]) {
      testWidgets('no gold in featured, grid or search for $response', (tester) async {
        final store = _memoryStore();
        await store.saveOrder(['tips_and_tricks', 'habits']);
        await _pumpTools(tester, store, membershipReader: () async => response);
        bool hasGold(String title) => tester.widgetList<Container>(find.ancestor(
          of: find.text(title), matching: find.byType(Container),
        )).any((box) {
          final d = box.decoration;
          return d is BoxDecoration && d.border is Border &&
              (d.border as Border).top.color == premiumToolBorderColor;
        });
        expect(hasGold('Tips and Tricks'), isFalse);
        await tester.scrollUntilVisible(find.text('Project Focus'), 300, scrollable: _toolsScroll);
        expect(hasGold('Project Focus'), isFalse);
        await tester.scrollUntilVisible(find.byKey(const ValueKey('tools_search')),
            -400, scrollable: _toolsScroll);
        await tester.enterText(find.byKey(const ValueKey('tools_search')), 'tips');
        await tester.pumpAndSettle();
        expect(hasGold('Tips and Tricks'), isFalse);
      });
    }

    testWidgets('dark Tools buttons keep glass decoration without top rim', (tester) async {
      final old = NotelColors.brightness;
      NotelColors.setBrightness(Brightness.dark);
      addTearDown(() => NotelColors.setBrightness(old));
      await _pumpTools(tester, _memoryStore());
      final tools = find.byType(ToolsScreen);
      void noRim() {
        final paints = tester.widgetList<CustomPaint>(find.descendant(
          of: tools, matching: find.byType(CustomPaint),
        ));
        expect(paints.where((p) =>
          p.foregroundPainter?.runtimeType.toString().contains('GlassRimPainter') ?? false,
        ), isEmpty);
      }
      noRim();
      final decorated = tester.widgetList<DecoratedBox>(find.descendant(
        of: tools, matching: find.byType(DecoratedBox),
      ));
      expect(decorated.any((d) => d.decoration is BoxDecoration &&
          (d.decoration as BoxDecoration).gradient is LinearGradient &&
          ((d.decoration as BoxDecoration).gradient! as LinearGradient).colors.first ==
            NotelGlass.fillTop), isTrue);
      await tester.scrollUntilVisible(find.text('Notes'), 200, scrollable: _toolsScroll);
      noRim();
    });

    testWidgets('renders header, search, and all tiles', (tester) async {
      await _pumpTools(tester, _memoryStore());
      expect(find.text('Tools'), findsOneWidget);
      expect(find.text('Search tools'), findsOneWidget);
      for (final tile in defaultToolTiles) {
        await tester.scrollUntilVisible(
          find.text(tile.title),
          300,
          scrollable: _toolsScroll,
        );
        expect(find.text(tile.title), findsWidgets);
      }
    });

    testWidgets('featured cards without live data show the description',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      for (final tile in defaultToolTiles.take(kFeaturedToolSlots)) {
        await tester.scrollUntilVisible(find.text(tile.description), 300,
            scrollable: _toolsScroll);
        expect(find.text(tile.description), findsOneWidget);
      }
    });

    testWidgets('featured cards show their live glance', (tester) async {
      await _pumpTools(tester, _memoryStore(), live: {
        'habits': const ToolLive(
          value: '3',
          unit: '/5',
          caption: 'done today',
          items: [ToolLiveItem('Walk 20 min', true)],
        ),
        'water': const ToolLive(value: '40', unit: ' / 64 fl oz'),
        'blood_pressure': const ToolLive(value: '118/76', caption: '7:40 AM'),
      });
      expect(find.text('done today'), findsOneWidget);
      expect(find.text('Walk 20 min'), findsOneWidget);
      expect(find.textContaining('118/76', findRichText: true), findsOneWidget);
      expect(find.text('7:40 AM'), findsOneWidget);
      // A live glance replaces the tool's description.
      expect(find.text('Daily routine tracking'), findsNothing);
    });

    testWidgets('More tools boxes carry the tool name inside the box',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      await tester.scrollUntilVisible(find.text('MORE TOOLS'), 300,
          scrollable: _toolsScroll);
      final grid = find.byKey(const ValueKey('tools_more_grid'));
      for (final tile in defaultToolTiles.skip(kFeaturedToolSlots)) {
        await tester.scrollUntilVisible(
            find.descendant(of: grid, matching: find.text(tile.title)), 200,
            scrollable: _toolsScroll);
        final box = find.ancestor(
          of: find.descendant(of: grid, matching: find.text(tile.title)),
          matching: find.byType(LongPressDraggable<ToolTile>),
        );
        expect(box, findsOneWidget);
        final boxRect = tester.getRect(box);
        final textRect = tester.getRect(
            find.descendant(of: grid, matching: find.text(tile.title)));
        expect(boxRect.contains(textRect.topLeft), isTrue);
        expect(boxRect.contains(textRect.bottomRight), isTrue);
      }
    });

    testWidgets('Tools Wrapped checks readiness only when tapped',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(const {});
      final wrapped = _FixtureWrapped(null);
      await _pumpTools(tester, _memoryStore(), wrapped: wrapped);
      expect(wrapped.reads, 0);
      await tester.tap(find.byKey(const ValueKey('tools_wrapped_entry')));
      await tester.pumpAndSettle();
      expect(wrapped.reads, 1);
      expect(find.byKey(const ValueKey('wrappedNotReady')), findsOneWidget);
      expect(find.byType(WrappedViewerScreen), findsNothing);
    });

    testWidgets('Tools Wrapped opens the saved deck when available',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(const {});
      final wrapped = _FixtureWrapped(_readyWrapped);
      await _pumpTools(tester, _memoryStore(), wrapped: wrapped);
      await tester.tap(find.byKey(const ValueKey('tools_wrapped_entry')));
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.byType(WrappedViewerScreen).evaluate().isNotEmpty) break;
      }
      expect(wrapped.reads, 1);
      expect(find.byType(WrappedViewerScreen), findsOneWidget);
    });

    testWidgets('search filters the tools', (tester) async {
      await _pumpTools(tester, _memoryStore());
      await tester.enterText(find.byKey(const ValueKey('tools_search')), 'pres');
      await tester.pumpAndSettle();
      expect(find.text('Blood Pressure'), findsOneWidget);
      expect(find.text('Habits'), findsNothing);
      expect(find.byKey(const ValueKey('tools_wrapped_entry')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('tools_search')), 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('No tools match "zzz".'), findsOneWidget);
    });

    testWidgets('dragging a featured tool onto a More tool swaps them',
        (tester) async {
      // A tall phone so the featured cards and More tools share the
      // screen without scrolling.
      tester.view.physicalSize = const Size(1170, 4200);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final backing = <String, String>{};
      await _pumpTools(tester, _memoryStore(backing));
      final from = tester.getCenter(find.text('Water').first);
      final grid = find.byKey(const ValueKey('tools_more_grid'));
      final to = tester.getCenter(
          find.descendant(of: grid, matching: find.text('Lists')));
      final g = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 500));
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(Offset.lerp(from, to, i / 10)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pumpAndSettle();
      // Lists now fills Water's featured card; Water is a More box.
      expect(find.descendant(of: grid, matching: find.text('Water')),
          findsOneWidget);
      expect(find.descendant(of: grid, matching: find.text('Lists')),
          findsNothing);
      expect(backing.values.single, contains('"lists","blood_pressure"'));
    });

    // Added scope #7 (founder, Nov 20, 2026): the Tools grid
    // renders NO Community entry anywhere — the whole lazy grid is
    // visited before the absence is asserted.
    testWidgets('renders no Community entry anywhere in the grid',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      final scrollable = _toolsScroll;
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
      final scrollable = _toolsScroll;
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
      expect(_firstToolId(tester), 'habits');
      expect(find.text('Sleep'), findsNothing);
    });

    // Medications to the drawer (founder, Nov 23, 2026): the Tools
    // grid renders NO Medications entry anywhere — Medications
    // lives in the Home drawer now. The whole lazy grid is visited
    // before the absence is asserted.
    testWidgets('renders no Medications entry anywhere in the grid',
        (tester) async {
      await _pumpTools(tester, _memoryStore());
      final scrollable = _toolsScroll;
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
      expect(_firstToolId(tester), 'habits');
      expect(find.text('Medications'), findsNothing);
    });

    testWidgets('applies a saved order on load', (tester) async {
      final store = _memoryStore();
      await store.saveOrder(['notes', 'habits']);
      await _pumpTools(tester, store);
      expect(_firstToolId(tester), 'notes');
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
      expect(
          find.text('Drag to swap. Slide edges to resize. Tap Done to save.'),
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
  test('tile dimensions persist independently of the existing order', () async {
    final store = _memoryStore();
    await store.saveOrder(['notes', 'habits']);
    await store.saveSizes({'habits': const ToolTileSpan(2, 1)});
    expect(await store.loadOrder(), ['notes', 'habits']);
    expect(await store.loadSizes(), {'habits': const ToolTileSpan(2, 1)});
    final broken = _memoryStore({
      ToolOrderStore.sizesStorageKey:
          '{"habits":[3,1],"water":[1,2],"notes":"invalid"}',
    });
    expect(await broken.loadSizes(), {'water': const ToolTileSpan(1, 2)});
  });

  testWidgets('edit edge drags resize, reflow neighbors, and persist on Done',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _memoryStore();
    await _pumpTools(tester, store);
    final habits = find.byKey(const ValueKey('tools_cell_habits'));
    final water = find.byKey(const ValueKey('tools_cell_water'));
    final widthGrip = find.byKey(const ValueKey('tools_resize_width_habits'));
    final heightGrip = find.byKey(const ValueKey('tools_resize_height_habits'));
    final original = tester.getRect(habits);
    expect(widthGrip, findsNothing);
    expect(heightGrip, findsNothing);
    await tester.tap(find.byIcon(Icons.swap_vert));
    await tester.pumpAndSettle();
    expect(widthGrip, findsOneWidget);
    await tester.drag(widthGrip, const Offset(80, 0));
    await tester.pumpAndSettle();
    final expanded = tester.getRect(habits);
    expect(expanded.width, greaterThan(original.width * 1.8));
    expect(tester.getRect(water).top, greaterThanOrEqualTo(expanded.bottom));
    expect(tester.getRect(water).overlaps(expanded), isFalse);
    await tester.drag(heightGrip, const Offset(0, -75));
    await tester.pumpAndSettle();
    final adjusted = tester.getRect(habits);
    expect(adjusted.height, lessThan(expanded.height * 0.65));
    expect(tester.getRect(water).overlaps(adjusted), isFalse);
    expect(await store.loadSizes(), isEmpty, reason: 'Save only on Done');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(widthGrip, findsNothing);
    expect((await store.loadSizes())['habits'], const ToolTileSpan(2, 1));
    expect(tester.getRect(habits).size, adjusted.size);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpTools(tester, store);
    expect(tester.getRect(habits).size, adjusted.size);
    expect(tester.takeException(), isNull);
  });

  testWidgets('held edge follows pointer, reflows live, and cancellation restores',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _memoryStore();
    await _pumpTools(tester, store);
    await tester.tap(find.byIcon(Icons.swap_vert));
    await tester.pumpAndSettle();
    final habits = find.byKey(const ValueKey('tools_cell_habits'));
    final water = find.byKey(const ValueKey('tools_cell_water'));
    final grip = find.byKey(const ValueKey('tools_resize_width_habits'));
    final before = tester.getRect(habits);
    final neighbor = tester.getRect(water);
    final origin = tester.getCenter(grip);
    final gesture = await tester.startGesture(origin);
    await gesture.moveTo(origin + const Offset(45, 0));
    await tester.pump();
    final preview = tester.getRect(habits);
    expect(preview.width, closeTo(before.width + 45, 1));
    expect(preview.left, closeTo(before.left, 1));
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getRect(water).top, greaterThan(neighbor.top));
    expect(tester.getRect(habits), preview, reason: 'Held pointer is stable');
    await gesture.moveTo(origin + const Offset(80, 0));
    await tester.pump();
    expect(tester.getRect(habits).width, closeTo(before.width + 80, 1));
    await gesture.moveTo(origin + const Offset(40, 0));
    await tester.pump();
    expect(tester.getRect(habits).width, closeTo(before.width + 40, 1));
    expect(await store.loadSizes(), isEmpty);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(habits), before);
    expect(tester.getRect(water), neighbor);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(await store.loadSizes(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('height follows a held edge and settles to a saved grid only on Done',
      (tester) async {
    final oldHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      debugPrint(details.toString());
      oldHandler?.call(details);
    };
    try {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _memoryStore();
    await _pumpTools(tester, store, live: {
      'habits': const ToolLive(value: '2', unit: '/2', caption: 'done today',
          items: [ToolLiveItem('Physical therapy', true),
            ToolLiveItem('Massage gun', true)]),
    });
    expect(tester.takeException(), isNull, reason: 'Initial live card');
    await tester.tap(find.byIcon(Icons.swap_vert));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Edit mode');
    final habits = find.byKey(const ValueKey('tools_cell_habits'));
    final grip = find.byKey(const ValueKey('tools_resize_height_habits'));
    final before = tester.getRect(habits);
    final origin = tester.getCenter(grip);
    final gesture = await tester.startGesture(origin);
    await gesture.moveTo(origin + const Offset(0, -45));
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'Held height');
    final preview = tester.getRect(habits);
    expect(preview.height, closeTo(before.height - 45, 1));
    expect(preview.top, closeTo(before.top, 1));
    expect(await store.loadSizes(), isEmpty);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull, reason: 'Snap animation');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Settled compact tile');
    expect(tester.getRect(habits).height, lessThan(preview.height));
    expect(await store.loadSizes(), isEmpty);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect((await store.loadSizes())['habits'], const ToolTileSpan(1, 1));
    expect(tester.takeException(), isNull, reason: 'After Done');
    } finally {
      FlutterError.onError = oldHandler;
    }
  });

  testWidgets('More tools can widen without affecting the featured cards',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _memoryStore();
    await _pumpTools(tester, store);
    final habits = find.byKey(const ValueKey('tools_cell_habits'));
    final featuredSize = tester.getSize(habits);
    await tester.tap(find.byIcon(Icons.swap_vert));
    await tester.pumpAndSettle();
    final notes = find.byKey(const ValueKey('tools_cell_notes'));
    await tester.scrollUntilVisible(notes, 250, scrollable: _toolsScroll);
    await tester.pumpAndSettle();
    final before = tester.getRect(notes);
    final rightGrip = find.byKey(const ValueKey('tools_resize_width_notes'));
    final leftGrip = find.byKey(const ValueKey('tools_resize_width_left_notes'));
    if (tester.getCenter(rightGrip).dx < 320) {
      await tester.drag(rightGrip, const Offset(75, 0));
    } else {
      await tester.drag(leftGrip, const Offset(-75, 0));
    }
    await tester.pumpAndSettle();
    expect(tester.getRect(notes).width, greaterThan(before.width * 1.8));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect((await store.loadSizes())['notes'], const ToolTileSpan(2, 1));
    await tester.scrollUntilVisible(habits, -300, scrollable: _toolsScroll);
    await tester.pumpAndSettle();
    expect(tester.getSize(habits), featuredSize);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Health Coach is Home-only; stale Tools order and search cannot restore it',
      (tester) async {
    final store = _memoryStore();
    await store.saveOrder(['health_coach', 'notes', 'habits']);
    await _pumpTools(tester, store);
    expect(_firstToolId(tester), 'notes');
    await tester.enterText(
        find.byKey(const ValueKey('tools_search')), 'Health Coach');
    await tester.pumpAndSettle();
    expect(find.text('No tools match "Health Coach".'), findsOneWidget);
    expect(defaultToolTiles.any((tile) => tile.id == 'health_coach'), isFalse);
  });

  testWidgets('Push-Up View leaves the main grid and stale saved order',
      (tester) async {
    final store = _memoryStore();
    await store.saveOrder(['push_up_view', 'notes', 'habits']);
    await _pumpTools(tester, store);
    expect(_firstToolId(tester), 'notes');
    for (var i = 0; i < 12; i++) {
      final tileIds = tester
          .widgetList<LongPressDraggable<ToolTile>>(
              find.byType(LongPressDraggable<ToolTile>))
          .map((tile) => tile.data?.id);
      expect(tileIds, isNot(contains('push_up_view')));
      expect(find.text('Push-Up View'), findsNothing);
      await tester.drag(find.byKey(const ValueKey('tools_scroll')),
          const Offset(0, -350));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('Push-Up View remains discoverable in search; explicit off and on work', (tester) async {
    expect(pushUpViewEnabled, isTrue);
    await _pumpTools(tester, _memoryStore());
    await tester.enterText(find.byKey(const ValueKey('tools_search')), 'Push-Up');
    await tester.pumpAndSettle();
    expect(find.text('Push-Up View'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: ToolsScreen(
      orderStore: _memoryStore(),
      liveLoader: () async => const {},
      membershipReader: () async => null,
      pushUpEnabledOverride: false,
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('tools_search')), 'Push-Up');
    await tester.pumpAndSettle();
    expect(find.text('Push-Up View'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: ToolsScreen(
      orderStore: _memoryStore(),
      liveLoader: () async => const {},
      membershipReader: () async => null,
      pushUpEnabledOverride: true,
      pushUpScreenBuilder: () => const Scaffold(body: Text('Enabled push-up route')),
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('tools_search')), 'Push-Up');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Push-Up View'));
    await tester.pumpAndSettle();
    expect(find.text('Enabled push-up route'), findsOneWidget);
  });

}
