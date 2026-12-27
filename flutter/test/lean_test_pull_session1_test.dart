import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/lean_test_session.dart';
import 'package:tabs_lab/src/data/lean_test_strings.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/tools/lean_test_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

import 'test_helpers.dart';

/// Guided stand test entry point.
///
/// The Session #1 safety pull (2026-11-09) removed this entry
/// point; the founder restored it on 2026-12-27, so the Tools grid
/// carries the tile again. What the pull suite asserted as absence
/// this suite asserts as a SINGLE, gated entry:
///  1. The Tools surface exposes exactly one entry to the guided
///     flow, it carries the ruled S1 copy, and it opens on the
///     safety screen — never into a running test. A saved order
///     places it like any other tile.
///  2. A fixture past lean-test result still renders in History
///     (lean results are ordinary log entries filed under
///     Symptoms, body built from the payload at close).
/// Decision records:
/// team/memory/decisions/2026-11-09-lean-test-guided-flow-pulled.md
/// (reversed by the founder's decision of 2026-12-27)

ToolOrderStore _memoryOrderStore([Map<String, String>? backing]) {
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

/// Scrolls every default tile into view (the grid builds lazily),
/// so an absence assertion afterwards has actually visited the
/// whole grid.
Future<void> _visitWholeGrid(WidgetTester tester) async {
  final scrollable = find.descendant(
    of: find.byKey(const ValueKey('tools_scroll')),
    matching: find.byType(Scrollable),
  ).first;
  for (final tile in defaultToolTiles) {
    await tester.scrollUntilVisible(
      find.text(tile.title),
      300,
      scrollable: scrollable,
    );
  }
}

/// Collects every tile id the grid can present by dragging it
/// end to end. Works regardless of tile order (a saved order
/// reshuffles the grid, which directional scroll-until-visible
/// traversal cannot assume).
Future<Set<String>> _collectAllTileIds(WidgetTester tester) async {
  final ids = <String>{};
  for (var i = 0; i < 10; i++) {
    for (final d in tester.widgetList<LongPressDraggable<ToolTile>>(
        find.byType(LongPressDraggable<ToolTile>))) {
      if (d.data != null) ids.add(d.data!.id);
    }
    await tester.drag(find.byKey(const ValueKey('tools_scroll')), const Offset(0, -400));
    await tester.pumpAndSettle();
  }
  return ids;
}

LeanTestResult _fixtureResult() => LeanTestResult(
      startedAtMs: DateTime(2026, 10, 27, 9).millisecondsSinceEpoch,
      outcome: 'completed',
      baselineReadings: [
        LeanCapture(
          minute: 9,
          tMs: DateTime(2026, 10, 27, 9, 9).millisecondsSinceEpoch,
          hr: 70,
          sys: 118,
          dia: 76,
        ),
      ],
      checkpoints: [
        LeanCapture(
          minute: 0,
          tMs: DateTime(2026, 10, 27, 9, 11).millisecondsSinceEpoch,
          hr: 92,
        ),
      ],
    );

void main() {
  group('Tools surface exposes one gated guided stand test entry', () {
    test('the default tile list carries exactly one lean-test tile, '
        'with the ruled S1 copy', () {
      final leanTiles =
          defaultToolTiles.where((t) => t.id == 'lean_test').toList();
      expect(leanTiles, hasLength(1));
      expect(leanTiles.single.title, leanS1Label);
      expect(leanTiles.single.description, leanS1Subtitle);
      // 16 since the guided stand test was restored (Dec 27, 2026);
      // 15 between the Nov 9 pull and that, and since the Water
      // tool was added (Dec 5, 2026); 14 since the Runs tool was
      // added (Nov 29, 2026); 13 before that since Medications
      // moved out of Tools into the Home drawer (Nov 23, 2026); 14
      // before that since the Heart/Sleep toggle (Nov 23, 2026)
      // moved Sleep out of Tools into the heart nav slot; 15 before
      // that since added scope #7 (Nov 20, 2026) moved Community
      // out of Tools into the Home drawer (was 16).
      expect(defaultToolTiles.length, 16);
    });

    test('a saved order places the tile like any other, and adds no '
        'second copy', () {
      final ordered =
          applyTileOrder(defaultToolTiles, ['lean_test', 'habits']);
      expect(ordered.length, 16);
      expect(ordered.first.id, 'lean_test');
      expect(ordered.where((t) => t.id == 'lean_test'), hasLength(1));
    });

    testWidgets('the grid shows the tile once, and tapping it opens '
        'the safety screen — never a running test', (tester) async {
      await _pumpTools(tester, _memoryOrderStore());
      await _visitWholeGrid(tester);
      expect(find.text(leanS1Label), findsOneWidget);
      // The bento grid's small tiles render the name only, so the
      // S1 subtitle is the tile's description field, checked above,
      // not on-screen text here.
      // Before the tap, no guided screen exists anywhere.
      expect(find.byType(LeanTestScreen), findsNothing);

      await tester.tap(find.text(leanS1Label));
      // The guided screen runs a one-second display ticker, so it
      // never settles; pump the route transition by hand.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(LeanTestScreen), findsOneWidget);
      // The route hands the screen its own default production
      // gateway, so it opens at Phase 0 and loads; in the test
      // environment that load never resolves (no backend, no
      // platform channels), which is itself the guarantee that
      // matters here: opening the tile starts NOTHING. No session
      // is constructed, no timer runs, and the phases themselves
      // are covered against a fake gateway in
      // lean_test_widget_test.dart.
      final screen = tester.widget<LeanTestScreen>(
          find.byType(LeanTestScreen));
      expect(screen.store, isNull,
          reason: 'the route passes no test doubles');
      expect(screen.gateway, isNull);
      expect(find.text(leanS6), findsNothing,
          reason: 'the rest phase has not begun');
      expect(find.text(leanS8), findsNothing,
          reason: 'the standing phase has not begun');
    });

    testWidgets('a saved order that names the tile places it first and '
        'still constructs no screen from the grid', (tester) async {
      final store = _memoryOrderStore();
      await store.saveOrder(['lean_test', 'notes', 'habits']);
      await _pumpTools(tester, store);
      // The saved order is honored (checked before any scrolling
      // moves the lazy grid's built window).
      final grid = find.byKey(const ValueKey('tools_scroll'));
      final firstCell = tester
          .widgetList<DragTarget<ToolTile>>(find.descendant(
              of: grid, matching: find.byType(DragTarget<ToolTile>)))
          .first;
      final draggable = find.descendant(
          of: find.byWidget(firstCell),
          matching: find.byType(LongPressDraggable<ToolTile>));
      expect(tester.widget<LongPressDraggable<ToolTile>>(draggable).data?.id,
          'lean_test');
      final ids = await _collectAllTileIds(tester);
      expect(ids, {
        ...defaultToolTiles.map((t) => t.id),
        if (pushUpViewEnabled) pushUpToolTile.id,
      });
      expect(ids.contains('lean_test'), isTrue);
      expect(find.byType(LeanTestScreen), findsNothing,
          reason: 'the grid alone never constructs the guided screen');
    });

    test('only the Tools route constructs the screen, and the retired '
        'gateway plumbing stays gone', () {
      // The entry point is a single route in tools_screen.dart. Any
      // other lib file constructing the screen would be a second,
      // unreviewed way in.
      final constructors = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        if (source.contains('LeanTestScreen(')) {
          constructors.add(entity.path.replaceAll('\\', '/'));
        }
        if (entity.path.endsWith('lean_test_screen.dart')) continue;
        expect(source.contains('leanGateway'), isFalse,
            reason: '${entity.path} still wires the lean gateway');
      }
      expect(
        constructors..sort(),
        [
          'lib/src/features/tools/lean_test_screen.dart',
          'lib/src/features/tools/tools_screen.dart',
        ],
      );
    });
  });

  group('past lean-test history stays viewable', () {
    setUp(() => TabsBackend.debugResetSharedCaches());

    test('payload derivation round-trips a fixture past result', () {
      final result = _fixtureResult();
      final entry = buildLeanTestEntry(id: '3', categoryId: '3', result: result);
      // Filed under Symptoms with the reserved chip, body built
      // from the payload — the shape History renders.
      expect(entry.categoryId, '3');
      expect(leanEntryHasChip(entry), isTrue);
      expect(entry.body, result.bodyText());
      expect(entry.body, contains('Guided lean test recorded'));
      expect(entry.body, contains('Completed all 10 minutes'));
      expect(entry.body, contains('92 bpm'));

      final past = leanPastResults([entry]);
      expect(past, hasLength(1));
      expect(past.single.completionLine, result.completionLine);
      expect(past.single.valueLines().join('\n'), contains('92 bpm'));
      expect(past.single.valueLines().join('\n'), contains('70 bpm'));
      expect(past.single.valueLines().join('\n'), contains('118/76 mmHg'));
    });

    testWidgets('History renders the fixture past result, '
        'with no way to start a new test from it', (tester) async {
      final result = _fixtureResult();
      final entry = buildLeanTestEntry(id: '3', categoryId: '3', result: result);
      final serverEntry = <String, dynamic>{
        'id': entry.id,
        'categoryId': entry.categoryId,
        'body': entry.body,
        'chips': entry.chips,
        'manualText': entry.manualText,
        'timestamp': entry.timestamp,
      };
      const categories = <Map<String, dynamic>>[
        {
          'id': 3,
          'name': 'Symptoms',
          'icon': 'circle',
          'colorHex': '#4ECDC4',
          'isDefault': true,
          'sortOrder': 1,
        },
      ];
      final sessionStore = FakeSessionStore()..token = 'test-token';
      final client = MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': [serverEntry],
              'categories': categories,
              'profile': <String, dynamic>{},
              'isUnlimited': true,
              'isAdmin': false,
            }),
            200,
            // The lean body carries an em dash; without a UTF-8
            // charset the http package decodes as latin1 and the
            // payload string fails JSON decoding. The real API
            // serves JSON as UTF-8.
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('not found', 404);
      });
      final backend = TabsBackend(client: client, sessionStore: sessionStore);

      final disk = <String, String>{};
      final outbox = LogEntryOutbox.instance;
      outbox.debugReset();
      outbox.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );

      await tester.pumpWidget(
        MaterialApp(home: HistoryScreen(backend: backend, outbox: outbox)),
      );
      await tester.pumpAndSettle();

      // The recorded result renders: completion line + values.
      expect(find.textContaining('Guided lean test recorded'),
          findsOneWidget);
      expect(find.textContaining('Completed all 10 minutes'),
          findsOneWidget);
      expect(find.textContaining('92 bpm'), findsWidgets);
      // Display only: no start/retake affordance, no guided screen.
      expect(find.text(leanS5), findsNothing);
      expect(find.text(leanN3Discard), findsNothing);
      expect(find.byType(LeanTestScreen), findsNothing);
    });
  });
}
