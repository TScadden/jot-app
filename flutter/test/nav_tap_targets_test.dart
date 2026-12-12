import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/shell/nav_dock.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_glass_light.dart';
import 'package:tabs_lab/src/features/shell/nav_dock_solid.dart';

/// Bottom Nav Tap Targets package (Dec 6, 2026) — founder: tab
/// switching required tapping directly on the icon; he wants an
/// expanded tap radius so a near tap still switches.
///
/// The contract pinned here, for every mounted dock style (Solid,
/// Dark Glass, Light Glass) and for labels shown or hidden: each
/// destination's hit rect is the FULL segment (slot) width x the
/// FULL bar height (58dp Solid / 62dp glass), so a tap landing
/// near the bar's top or bottom edge inside the slot — well
/// outside the glyph — still selects that destination.
///
/// Base-tree geometry this fails against (probe, package
/// STAGE-LOG): Solid wells were 37.5dp tall (labels on) / 20dp
/// (labels off) of the 58dp bar; glass wells were 54dp of 62dp.
/// The vertical edge taps below land in those dead bands.
void main() {
  const tabs = [DockTab.home, DockTab.tools, DockTab.quickLog, DockTab.heart];
  const icons = [Icons.home, Icons.assignment, Icons.edit, Icons.favorite];

  Widget harness(Widget child) => MaterialApp(
        home: Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: child),
        ),
      );

  /// Runs the tap + geometry contract against one pumped dock.
  /// [pillKey] locates the selection capsule (slot 0 = Home is
  /// selected), from which the bar rect is derived via the
  /// shipped geometry constants (the capsule is one slot wide
  /// and vertically centered in the bar by construction).
  Future<void> checkDock(
    WidgetTester tester, {
    required Finder dockFinder,
    required String pillKey,
    required double barHeight,
    required double capsuleHeight,
    required double innerPadding,
  }) async {
    final pill = tester.getRect(find.byKey(ValueKey(pillKey)));
    final slotWidth = pill.width;
    final barTop = pill.top - (barHeight - capsuleHeight) / 2;
    final barLeft = pill.left - innerPadding;

    // A2 — hit-area geometry: every destination's InkWell rect is
    // exactly its slot x the full bar height, >= 48dp both ways.
    final wells = find.descendant(of: dockFinder, matching: find.byType(InkWell));
    expect(wells, findsNWidgets(4));
    for (var i = 0; i < 4; i++) {
      final rect = tester.getRect(wells.at(i));
      final expected = Rect.fromLTWH(
        barLeft + innerPadding + i * slotWidth,
        barTop,
        slotWidth,
        barHeight,
      );
      expect(rect, expected, reason: 'hit rect for ${tabs[i]}');
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.height, greaterThanOrEqualTo(48));
    }
  }

  Future<void> tapAndExpect(
    WidgetTester tester,
    List<DockTab> selected,
    Offset point,
    DockTab expected,
    String reason,
  ) async {
    selected.clear();
    await tester.tapAt(point);
    await tester.pump();
    expect(selected, [expected], reason: reason);
  }

  Future<void> checkTaps(
    WidgetTester tester, {
    required Finder dockFinder,
    required String pillKey,
    required double barHeight,
    required double capsuleHeight,
    required double innerPadding,
    required List<DockTab> selected,
  }) async {
    final pill = tester.getRect(find.byKey(ValueKey(pillKey)));
    final slotWidth = pill.width;
    final barTop = pill.top - (barHeight - capsuleHeight) / 2;
    final barBottom = barTop + barHeight;
    final barLeft = pill.left - innerPadding;
    final centerY = (barTop + barBottom) / 2;

    for (var i = 0; i < 4; i++) {
      final slotLeft = barLeft + innerPadding + i * slotWidth;
      final slotCenterX = slotLeft + slotWidth / 2;
      // Near the bar's TOP edge inside the slot: outside the
      // glyph, inside the enlarged area (dead band on the base).
      await tapAndExpect(tester, selected, Offset(slotCenterX, barTop + 2),
          tabs[i], 'top-edge tap selects ${tabs[i]}');
      // Near the bar's BOTTOM edge inside the slot.
      await tapAndExpect(tester, selected, Offset(slotCenterX, barBottom - 2),
          tabs[i], 'bottom-edge tap selects ${tabs[i]}');
      // Near the slot's side edges at bar-center height: these
      // already worked on the base (widths were full-slot) and
      // must keep selecting THIS slot, not the neighbor.
      await tapAndExpect(tester, selected, Offset(slotLeft + 2, centerY),
          tabs[i], 'left-edge tap selects ${tabs[i]}');
      await tapAndExpect(
          tester,
          selected,
          Offset(slotLeft + slotWidth - 2, centerY),
          tabs[i],
          'right-edge tap selects ${tabs[i]}');
      // The glyph itself still works (the original path).
      final iconCenter = tester.getCenter(find.descendant(
          of: dockFinder, matching: find.byIcon(icons[i])));
      await tapAndExpect(
          tester, selected, iconCenter, tabs[i], 'glyph tap selects ${tabs[i]}');
    }
  }

  group('Solid dock', () {
    for (final labels in [true, false]) {
      testWidgets('full-slot hit area, labels ${labels ? 'on' : 'off'}',
          (tester) async {
        final selected = <DockTab>[];
        await tester.pumpWidget(harness(NavDockSolid(
          selected: DockTab.home,
          onSelect: selected.add,
          showLabels: labels,
        )));
        await tester.pumpAndSettle();
        await checkDock(
          tester,
          dockFinder: find.byType(NavDockSolid),
          pillKey: 'solid_dock_selection_pill',
          barHeight: kNavDockSolidHeight,
          capsuleHeight: kNavDockSolidCapsuleHeight,
          innerPadding: kNavDockSolidInnerPadding,
        );
        await checkTaps(
          tester,
          dockFinder: find.byType(NavDockSolid),
          pillKey: 'solid_dock_selection_pill',
          barHeight: kNavDockSolidHeight,
          capsuleHeight: kNavDockSolidCapsuleHeight,
          innerPadding: kNavDockSolidInnerPadding,
          selected: selected,
        );
      });
    }
  });

  group('Glass dock (dark)', () {
    for (final labels in [false, true]) {
      testWidgets('full-slot hit area, labels ${labels ? 'on' : 'off'}',
          (tester) async {
        final selected = <DockTab>[];
        await tester.pumpWidget(harness(NavDock(
          selected: DockTab.home,
          onSelect: selected.add,
          showLabels: labels,
        )));
        await tester.pumpAndSettle();
        await checkDock(
          tester,
          dockFinder: find.byType(NavDock),
          pillKey: 'dock_selection_pill',
          barHeight: kNavDockHeight,
          capsuleHeight: kNavDockCapsuleHeight,
          innerPadding: kNavDockInnerPadding,
        );
        await checkTaps(
          tester,
          dockFinder: find.byType(NavDock),
          pillKey: 'dock_selection_pill',
          barHeight: kNavDockHeight,
          capsuleHeight: kNavDockCapsuleHeight,
          innerPadding: kNavDockInnerPadding,
          selected: selected,
        );
      });
    }
  });

  testWidgets('Light glass dock: full-slot hit area', (tester) async {
    final selected = <DockTab>[];
    await tester.pumpWidget(harness(NavDockLightGlass(
      selected: DockTab.home,
      onSelect: selected.add,
    )));
    await tester.pumpAndSettle();
    await checkDock(
      tester,
      dockFinder: find.byType(NavDockLightGlass),
      pillKey: 'dock_selection_pill',
      barHeight: kNavDockHeight,
      capsuleHeight: kNavDockCapsuleHeight,
      innerPadding: kNavDockInnerPadding,
    );
    await checkTaps(
      tester,
      dockFinder: find.byType(NavDockLightGlass),
      pillKey: 'dock_selection_pill',
      barHeight: kNavDockHeight,
      capsuleHeight: kNavDockCapsuleHeight,
      innerPadding: kNavDockInnerPadding,
      selected: selected,
    );
  });

  testWidgets('phone width (360dp): targets still >= 48dp both ways',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final selected = <DockTab>[];
    await tester.pumpWidget(harness(NavDockSolid(
      selected: DockTab.home,
      onSelect: selected.add,
      showLabels: false,
    )));
    await tester.pumpAndSettle();
    await checkDock(
      tester,
      dockFinder: find.byType(NavDockSolid),
      pillKey: 'solid_dock_selection_pill',
      barHeight: kNavDockSolidHeight,
      capsuleHeight: kNavDockSolidCapsuleHeight,
      innerPadding: kNavDockSolidInnerPadding,
    );
    await checkTaps(
      tester,
      dockFinder: find.byType(NavDockSolid),
      pillKey: 'solid_dock_selection_pill',
      barHeight: kNavDockSolidHeight,
      capsuleHeight: kNavDockSolidCapsuleHeight,
      innerPadding: kNavDockSolidInnerPadding,
      selected: selected,
    );
  });
}
