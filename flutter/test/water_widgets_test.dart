// Water / Liquid Intake — widget tests (SPEC test plan: summary row
// renders progress + quick-add lands an entry + Undo removes it;
// water screen fill fraction + text).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/home/water_summary_row.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';
import 'package:tabs_lab/src/features/tools/water_bottle.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';

Future<WaterStore> _store() async {
  final disk = <String, String>{};
  final s = WaterStore.testInstance(
    clock: () => DateTime(2026, 12, 5, 10),
    dayKeyOf: tabsDayFormat,
  );
  s.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await s.warmFromDisk(currentEmail: 'me@example.com');
  return s;
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  group('Daily Summary water row', () {
    testWidgets('hidden until a goal is set or a drink is logged (D7)', (
      tester,
    ) async {
      final s = await _store();
      await tester.pumpWidget(_host(WaterSummaryRow(store: s)));
      expect(find.byKey(const ValueKey('water-summary-row')), findsNothing);
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pump();
      expect(find.byKey(const ValueKey('water-summary-row')), findsOneWidget);
      expect(find.text('Nothing logged yet'), findsOneWidget);
    });

    testWidgets('renders progress; quick-add lands an entry; Undo removes', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(_host(WaterSummaryRow(store: s)));
      // Buttons carry their amounts (D2).
      expect(find.text('Sip'), findsOneWidget);
      expect(find.text('60 ml'), findsOneWidget);
      expect(find.text('250 ml'), findsOneWidget);
      expect(find.text('500 ml'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Glass'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(s.today.totalMl, 250);
      expect(s.allEntries.single.sourceRoute, RouteSource.summaryRow);
      expect(s.allEntries.single.amountSource, AmountSource.serving);
      expect(find.text('250 ml of 2.0 L · 13%'), findsOneWidget);
      expect(find.text(WaterStrings.drinkAdded), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 750)); // snackbar in

      await tester.runAsync(() async {
        await tester.tap(find.text(WaterStrings.undo));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      expect(s.allEntries, isEmpty);
      expect(find.text('Nothing logged yet'), findsOneWidget);
    });

    testWidgets('the goal is the switch for the row (Dec 6, 2026)', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(
        () => s.addEntry(
          amountMl: 750,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        ),
      );
      await tester.pumpWidget(_host(WaterSummaryRow(store: s)));
      // A drink with NO goal: tracking is off, the row hides —
      // the logged water itself is kept.
      expect(find.byKey(const ValueKey('water-summary-row')), findsNothing);
      expect(s.today.totalMl, 750);
      // Setting a goal turns the row on immediately.
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pump();
      expect(find.byKey(const ValueKey('water-summary-row')), findsOneWidget);
      expect(find.text('750 ml of 2.0 L · 38%'), findsOneWidget);
      // Clearing the goal turns it back off.
      await tester.runAsync(() => s.setGoal(null));
      await tester.pump();
      expect(find.byKey(const ValueKey('water-summary-row')), findsNothing);
    });
  });

  group('Water screen bottle', () {
    testWidgets('fill fraction = min(total/goal, 1) and text carries it', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() async {
        await s.setGoal(2000);
        await s.addEntry(
          amountMl: 1200,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        );
      });
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      final bottle = tester.widget<WaterBottle>(find.byType(WaterBottle));
      expect(bottle.targetFill, closeTo(0.6, 1e-9));
      expect(find.text('1.2 L of 2.0 L · 60%'), findsOneWidget);
      // Semantics label is the text (fill is never the only carrier).
      expect(find.bySemanticsLabel('1.2 L of 2.0 L · 60%'), findsOneWidget);
      // The painter received the settled fill.
      final paint = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('water-bottle-paint')),
      );
      expect((paint.painter! as WaterBottlePainter).fill, closeTo(0.6, 1e-9));
      expect((paint.painter! as WaterBottlePainter).check, isNull);
    });

    testWidgets('over goal: fill capped at 1, "Goal reached" + check', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() async {
        await s.setGoal(2000);
        await s.addEntry(
          amountMl: 2300,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        );
      });
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<WaterBottle>(find.byType(WaterBottle)).targetFill,
        1.0,
      );
      expect(find.text('2.3 L of 2.0 L · Goal reached'), findsOneWidget);
      final paint = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('water-bottle-paint')),
      );
      expect((paint.painter! as WaterBottlePainter).check, isNotNull);
    });

    testWidgets('at goal exactly: label joins the percent (Juno b)', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() async {
        await s.setGoal(2000);
        await s.addEntry(
          amountMl: 2000,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        );
      });
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<WaterBottle>(find.byType(WaterBottle)).targetFill,
        1.0,
      );
      expect(
        find.text('2.0 L of 2.0 L · 100% · Goal reached'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('2.0 L of 2.0 L · 100% · Goal reached'),
        findsOneWidget,
      );
    });

    testWidgets('no goal: the screen is off, the goal card is the way in', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(
        () => s.addEntry(
          amountMl: 1200,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        ),
      );
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      // Founder amendment (Dec 6, 2026): no goal = tracking off.
      // No bottle, no Add card, no percent — the off note and the
      // goal card only. The logged water is kept (total intact).
      expect(find.byType(WaterBottle), findsNothing);
      expect(find.text(WaterStrings.trackingOff), findsOneWidget);
      expect(find.text(WaterStrings.addHeading), findsNothing);
      expect(find.textContaining('%'), findsNothing);
      expect(find.text(WaterStrings.goalHelper), findsOneWidget);
      expect(
        find.byKey(const ValueKey('water-goal-select')),
        findsOneWidget,
      );
      expect(s.today.totalMl, 1200);
    });

    testWidgets('reduced motion: the fill lands without animating', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() async {
        await s.setGoal(1000);
        await s.addEntry(
          amountMl: 500,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        );
      });
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: MaterialApp(home: WaterScreen(store: s)),
        ),
      );
      await tester.pump();
      final paint = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('water-bottle-paint')),
      );
      expect((paint.painter! as WaterBottlePainter).fill, closeTo(0.5, 1e-9));
    });

    testWidgets('assumed and IV rows carry their labels', (tester) async {
      final s = await _store();
      await tester.runAsync(() async {
        // A goal turns tracking on (Dec 6, 2026) so the screen
        // renders its rows; the labels are what this test pins.
        await s.setGoal(2000);
        await s.addEntry(
          amountMl: 250,
          drinkType: DrinkType.water,
          amountSource: AmountSource.assumed,
          route: RouteSource.logParse,
        );
        await s.addEntry(
          amountMl: 1000,
          drinkType: DrinkType.ivFluids,
          amountSource: AmountSource.stated,
          route: RouteSource.logParse,
        );
      });
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text(WaterStrings.ivRow),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(WaterStrings.assumedChip), findsOneWidget);
      expect(find.text(WaterStrings.assumedEdit), findsOneWidget);
      expect(find.text(WaterStrings.ivRow), findsOneWidget);
      // IV excluded from the total (D6).
      expect(find.text('250 ml of 2.0 L · 13%'), findsOneWidget);
    });
  });

  group('M16: fl oz round-trip never corrupts an unchanged amount', () {
    Future<WaterStore> ozStore() async {
      final disk = <String, String>{};
      final s = WaterStore.testInstance(
        clock: () => DateTime(2026, 12, 5, 10),
        dayKeyOf: tabsDayFormat,
        defaultUnit: WaterUnit.oz,
      );
      s.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      await s.warmFromDisk(currentEmail: 'me@example.com');
      return s;
    }

    testWidgets('edit dialog: saving 250 ml unchanged (shown as 8 fl oz) '
        'keeps 250 ml and the assumed flag', (tester) async {
      final s = await ozStore();
      await tester.runAsync(() => s.setGoal(2000)); // tracking on
      await tester.runAsync(
        () => s.addEntry(
          amountMl: 250,
          drinkType: DrinkType.water,
          amountSource: AmountSource.assumed,
          route: RouteSource.logParse,
        ),
      );
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      final entry = s.allEntries.single;
      await tester.scrollUntilVisible(
        find.byKey(ValueKey('water-entry-${entry.id}')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(ValueKey('water-entry-${entry.id}')));
      await tester.pumpAndSettle();
      // The field preloads the rounded display value.
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('water-amount-field')),
      );
      expect(field.controller!.text, '8');
      await tester.tap(find.byKey(const ValueKey('water-amount-confirm')));
      await tester.pumpAndSettle();
      expect(s.allEntries.single.amountMl, 250);
      expect(s.allEntries.single.amountSource, AmountSource.assumed);
    });

    testWidgets('edit dialog: a CHANGED amount converts and re-sources', (
      tester,
    ) async {
      final s = await ozStore();
      await tester.runAsync(() => s.setGoal(2000)); // tracking on
      await tester.runAsync(
        () => s.addEntry(
          amountMl: 250,
          drinkType: DrinkType.water,
          amountSource: AmountSource.assumed,
          route: RouteSource.logParse,
        ),
      );
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      final entry = s.allEntries.single;
      await tester.scrollUntilVisible(
        find.byKey(ValueKey('water-entry-${entry.id}')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(ValueKey('water-entry-${entry.id}')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-amount-field')),
        '9',
      );
      await tester.tap(find.byKey(const ValueKey('water-amount-confirm')));
      await tester.pumpAndSettle();
      expect(s.allEntries.single.amountMl, 266); // 9 fl oz in ml
      expect(s.allEntries.single.amountSource, AmountSource.stated);
    });

    testWidgets('goal field: saving unchanged keeps the exact goal ml', (
      tester,
    ) async {
      final s = await ozStore();
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      // Mock B composition: the goal card's select row opens the
      // goal editor dialog; the field and Save keep their keys.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-goal-select')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('water-goal-field')),
      );
      expect(field.controller!.text, '68'); // 2000 ml ≈ 68 fl oz
      await tester.tap(find.byKey(const ValueKey('water-goal-save')));
      await tester.pumpAndSettle();
      expect(s.todayGoal, 2000); // not 68 fl oz = 2011 ml
    });

    testWidgets('serving field: committing unchanged keeps the serving ml', (
      tester,
    ) async {
      final s = await ozStore();
      // A goal turns tracking on (Dec 6, 2026) so the settings
      // section renders at all.
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      final fieldFinder = find.byKey(const ValueKey('water-serving-Glass-oz'));
      await tester.scrollUntilVisible(
        fieldFinder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final field = tester.widget<TextField>(
        find.descendant(of: fieldFinder, matching: find.byType(TextField)),
      );
      expect(field.controller!.text, '8'); // 250 ml ≈ 8 fl oz
      // Focus the field, then leave it without changing the text:
      // the focus-loss commit must be a no-op.
      await tester.tap(fieldFinder);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('water-serving-Sip-oz')));
      await tester.pumpAndSettle();
      expect(s.servings.glassMl, 250); // not 8 fl oz = 237 ml
    });
  });

  group('Tools tile', () {
    test('Water tile is in the default set for all users', () {
      final tile = defaultToolTiles.singleWhere((t) => t.id == 'water');
      expect(tile.title, WaterStrings.tileTitle);
      expect(tile.description, WaterStrings.tileDescription);
    });
  });
}
