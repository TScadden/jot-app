// Water screen — Mock B composition tests (Dec 6, 2026).
//
// Two halves:
// 1. Wiring read-back audit: every control on the recomposed
//    screen proven against the live store (quick-add writes and
//    the total re-reads, the in-card Undo removes, the inline
//    custom add stores exactly, the goal select row opens the
//    editor and a save lands, the header gear scrolls the
//    settings section into view, an assumed entry's Edit opens
//    the shipped dialog).
// 2. Captures: the screen rendered with the mock's own sample
//    data at 390x844 and 360x800, written out via the golden
//    mechanism for the package's pixel comparison against
//    water_mock_b (run with --update-goldens).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';

Future<WaterStore> _store() async {
  final disk = <String, String>{};
  final s = WaterStore.testInstance(
    clock: () => DateTime(2026, 12, 5, 14, 30),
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

DateTime _at(int h, int m) => DateTime(2026, 12, 5, h, m);

/// The mock's sample day: goal 2,500; five drinks totaling
/// 1,420 ml (57%), the last one an assumed glass from a log.
Future<WaterStore> _mockStore() async {
  final s = await _store();
  await s.setGoal(2500);
  await s.addEntry(
    amountMl: 60,
    drinkType: DrinkType.water,
    amountSource: AmountSource.serving,
    route: RouteSource.waterScreen,
    at: _at(7, 58),
  );
  await s.addEntry(
    amountMl: 250,
    drinkType: DrinkType.water,
    amountSource: AmountSource.serving,
    route: RouteSource.waterScreen,
    at: _at(9, 24),
  );
  await s.addEntry(
    amountMl: 360,
    drinkType: DrinkType.electrolyte,
    amountSource: AmountSource.stated,
    route: RouteSource.logParse,
    at: _at(12, 12),
    logEntryId: 'log-elec',
  );
  await s.addEntry(
    amountMl: 500,
    drinkType: DrinkType.water,
    amountSource: AmountSource.serving,
    route: RouteSource.waterScreen,
    at: _at(13, 40),
  );
  await s.addEntry(
    amountMl: 250,
    drinkType: DrinkType.water,
    amountSource: AmountSource.assumed,
    route: RouteSource.logParse,
    at: _at(14, 5),
    logEntryId: 'log-assumed',
  );
  return s;
}

void main() {
  group('Mock B wiring', () {
    testWidgets('composition: header, summary track, tiles, rows', (
      tester,
    ) async {
      final s = await _mockStore();
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      // Summary: percent at the title end, the mock's total in
      // the app's ruled format, the full progress string.
      expect(find.text('57%'), findsOneWidget);
      expect(find.text('1.4 L'), findsOneWidget);
      expect(find.text('1.4 L of 2.5 L · 57%'), findsOneWidget);
      // Today rows in the mock's shapes (the card's head and
      // its first rows are on screen; the rest after a scroll).
      expect(find.text('5 drinks'), findsOneWidget);
      expect(find.text(WaterStrings.assumedChip), findsOneWidget);
      expect(find.text('From a log entry · '), findsOneWidget);
      expect(find.text('Water · Bottle'), findsOneWidget);
      expect(find.text('Electrolyte'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Water · Sip'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Water · Sip'), findsOneWidget);
      // Goal select row carries the goal in the ruled format.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-goal-select')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('water-goal-select')),
          matching: find.text('2.5 L'),
        ),
        findsOneWidget,
      );
      expect(find.text(WaterStrings.goalHelper), findsOneWidget);
    });

    testWidgets('quick-add writes, the total re-reads, Undo removes', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Glass'));
      await tester.pumpAndSettle();
      expect(s.today.totalMl, 250);
      expect(find.text('250 ml of 2.0 L · 13%'), findsOneWidget);
      // The in-card Undo row (Mock B) replaces the add snackbar.
      expect(find.text(WaterStrings.drinkAdded), findsOneWidget);
      expect(find.text(' · Glass · 250 ml'), findsOneWidget);
      await tester.tap(find.text(WaterStrings.undo));
      await tester.pumpAndSettle();
      expect(s.allEntries, isEmpty);
      expect(find.text(WaterStrings.drinkAdded), findsNothing);
    });

    testWidgets('inline custom add stores the typed ml exactly', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-custom-field')),
        '750',
      );
      await tester.tap(find.byKey(const ValueKey('water-custom-add')));
      await tester.pumpAndSettle();
      expect(s.allEntries.single.amountMl, 750);
      expect(s.allEntries.single.amountSource, AmountSource.stated);
      expect(find.text(' · 750 ml'), findsOneWidget);
    });

    testWidgets('goal select opens the editor; a save lands', (tester) async {
      final s = await _store();
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-goal-select')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-goal-field')),
        '3000',
      );
      await tester.tap(find.byKey(const ValueKey('water-goal-save')));
      await tester.pumpAndSettle();
      expect(s.todayGoal, 3000);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('water-goal-select')),
          matching: find.text('3.0 L'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('header gear scrolls the settings section into view', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() => s.setGoal(2000));
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      // The switch starts below the fold (or not yet built —
      // the list is lazy); the gear brings it into view.
      final switchFinder = find.byKey(
        const ValueKey('water-reminder-switch'),
      );
      if (switchFinder.evaluate().isNotEmpty) {
        expect(tester.getTopLeft(switchFinder).dy, greaterThan(500));
      }
      await tester.tap(find.byIcon(Icons.settings));
      await tester.pumpAndSettle();
      expect(switchFinder, findsOneWidget);
      expect(tester.getTopLeft(switchFinder).dy, lessThan(600));
    });

    testWidgets('assumed Edit opens the shipped amount dialog', (
      tester,
    ) async {
      final s = await _mockStore();
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(WaterStrings.assumedEdit));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('water-amount-field')),
        findsOneWidget,
      );
      expect(find.text(WaterStrings.editDrinkTitle), findsOneWidget);
    });

    testWidgets('goal reached: title end and progress carry it', (
      tester,
    ) async {
      final s = await _store();
      await tester.runAsync(() async {
        await s.setGoal(1000);
        await s.addEntry(
          amountMl: 1000,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        );
      });
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      expect(find.text('1.0 L of 1.0 L · 100% · Goal reached'),
          findsOneWidget);
      // And once more as its own text at the summary title end.
      expect(find.text(WaterStrings.goalReached), findsOneWidget);
    });
  });

  group('Goal is the switch (founder amendment, Dec 6, 2026)', () {
    testWidgets('no goal: off state; setting a goal turns the screen on', (
      tester,
    ) async {
      final s = await _store();
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      // Off state: no toggle anywhere, no tracking surfaces —
      // the off note and the goal card only.
      expect(
        find.byKey(const ValueKey('water-feature-switch')),
        findsNothing,
      );
      expect(find.text(WaterStrings.trackingOff), findsOneWidget);
      expect(find.text(WaterStrings.addHeading), findsNothing);
      // Set the goal from the off state's own goal card.
      await tester.tap(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-goal-field')),
        '2000',
      );
      await tester.tap(find.byKey(const ValueKey('water-goal-save')));
      await tester.pumpAndSettle();
      expect(s.featureEnabled, isTrue);
      expect(find.text(WaterStrings.trackingOff), findsNothing);
      expect(find.text(WaterStrings.addHeading), findsOneWidget);
    });

    testWidgets('clearing the goal turns surfaces off; data survives', (
      tester,
    ) async {
      final s = await _mockStore();
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      expect(find.text(WaterStrings.addHeading), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-goal-select')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      // Empty the field and save: that is a clear.
      await tester.enterText(
        find.byKey(const ValueKey('water-goal-field')),
        '',
      );
      await tester.tap(find.byKey(const ValueKey('water-goal-save')));
      await tester.pumpAndSettle();
      expect(s.todayGoal, isNull);
      expect(s.featureEnabled, isFalse);
      expect(find.text(WaterStrings.trackingOff), findsOneWidget);
      expect(find.text(WaterStrings.addHeading), findsNothing);
      // Nothing logged was deleted by the clear.
      expect(s.allEntries, hasLength(5));
      expect(s.today.totalMl, 1420);
      // Setting a goal again brings the same day straight back.
      await tester.tap(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-goal-field')),
        '2500',
      );
      await tester.tap(find.byKey(const ValueKey('water-goal-save')));
      await tester.pumpAndSettle();
      expect(find.text('1.4 L of 2.5 L · 57%'), findsOneWidget);
    });
  });

  group('Mock B captures', () {
    for (final (name, size) in [
      ('390', const Size(390, 844)),
      ('360', const Size(360, 800)),
    ]) {
      testWidgets('capture $name', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final s = await _mockStore();
        await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(WaterScreen),
          matchesGoldenFile('water_screen_b_capture_$name.png'),
        );
      });
    }
  });
}
