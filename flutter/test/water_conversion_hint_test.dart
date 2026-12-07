// Water conversion hint — founder rider (Dec 5, 2026): a live
// counterpart-unit equivalent under the amount and goal fields,
// display only. Canonical storage stays integer ml (D8).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';

Future<WaterStore> _store({WaterUnit unit = WaterUnit.ml}) async {
  final disk = <String, String>{};
  final s = WaterStore.testInstance(
    clock: () => DateTime(2026, 12, 5, 10),
    dayKeyOf: tabsDayFormat,
    defaultUnit: unit,
  );
  s.debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
  await s.warmFromDisk(currentEmail: 'me@example.com');
  return s;
}

void main() {
  group('waterConversionHint (pure)', () {
    test('ml entry under a litre shows fl oz', () {
      expect(waterConversionHint(250, WaterUnit.ml), '≈ 8 fl oz');
      expect(waterConversionHint(500, WaterUnit.ml), '≈ 17 fl oz');
    });

    test('ml entry at litre scale shows litres and gallons', () {
      // Tyson's named case: typing in liters shows the gal underneath.
      expect(waterConversionHint(1000, WaterUnit.ml), '≈ 1.0 L · 0.26 gal');
      expect(waterConversionHint(1500, WaterUnit.ml), '≈ 1.5 L · 0.4 gal');
      expect(waterConversionHint(2000, WaterUnit.ml), '≈ 2.0 L · 0.53 gal');
    });

    test('fl oz entry shows ml, then litres, then gallons', () {
      expect(waterConversionHint(237, WaterUnit.oz), '≈ 237 ml');
      expect(waterConversionHint(1005, WaterUnit.oz), '≈ 1.0 L');
      expect(waterConversionHint(3785, WaterUnit.oz), '≈ 3.8 L · 1 gal');
    });

    test('nothing useful to show returns null', () {
      expect(waterConversionHint(0, WaterUnit.ml), isNull);
      expect(waterConversionHint(-5, WaterUnit.oz), isNull);
      // 10 ml rounds to 0 fl oz — no hint rather than a wrong one.
      expect(waterConversionHint(10, WaterUnit.ml), isNull);
    });
  });

  group('custom amount row hint', () {
    // Mock B composition (Dec 6, 2026): the custom amount is an
    // inline row in the Add card, not the amount dialog. The
    // hint behavior and the exact-storage assertion are the
    // shipped ones, moved with the control.
    testWidgets('typing 1500 in ml shows the gallon equivalent live', (
      tester,
    ) async {
      final s = await _store();
      await s.setGoal(2000); // tracking on, so the Add card renders
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-custom-field')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-custom-field')),
        '1500',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('water-custom-conversion')),
        findsOneWidget,
      );
      expect(find.text('≈ 1.5 L · 0.4 gal'), findsOneWidget);
      // Display only: adding still stores the typed ml exactly.
      await tester.ensureVisible(
        find.byKey(const ValueKey('water-custom-add')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('water-custom-add')));
      await tester.pumpAndSettle();
      expect(s.allEntries.single.amountMl, 1500);
    });

    testWidgets('typing 128 in fl oz shows litres and gallons', (
      tester,
    ) async {
      final s = await _store(unit: WaterUnit.oz);
      await s.setGoal(2000); // tracking on, so the Add card renders
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-custom-field')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-custom-field')),
        '128',
      );
      await tester.pump();
      expect(find.text('≈ 3.8 L · 1 gal'), findsOneWidget);
    });
  });

  group('goal field hint', () {
    testWidgets('typing 2000 in ml shows litres and gallons under the goal', (
      tester,
    ) async {
      final s = await _store();
      await tester.pumpWidget(MaterialApp(home: WaterScreen(store: s)));
      await tester.pumpAndSettle();
      // Mock B composition: the goal editor opens from the goal
      // card's select row; the field keeps its key.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('water-goal-select')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('water-goal-select')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('water-goal-field')),
        '2000',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('water-goal-conversion')), findsOneWidget);
      expect(find.text('≈ 2.0 L · 0.53 gal'), findsOneWidget);
    });
  });
}
