import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/correlation_copy.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart';
import 'package:tabs_lab/src/features/home/patterns_screen.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';

/// Wave D — D5 (SCORECARD-11 §4 item 5; Juno's condition in
/// JUNO-WAVE-D-COPY): Bandit on ONE additional surface — the
/// Patterns screen's genuine no-data-yet state (insight store
/// loaded, zero records: the new-user placeholder state).
/// Existing CoachMascotFigure + its motion gates only, visual
/// only, and the surface's existing copy is pinned byte-for-byte
/// unchanged. The figure must NOT appear once any record exists,
/// and never on the Slot 1 error state.

InsightRecord _numbersRecord() => InsightRecord(
      familyId: 'F1',
      splitId: 'F1a',
      windowKey: 'last90',
      state: InsightState.numbers,
      groups: [
        InsightGroup(
            label: 'nights under 6 hours of sleep', n: 7, mean: 71.4),
        InsightGroup(
            label: 'nights with 6 or more hours of sleep', n: 9, mean: 80.2),
      ],
      componentOutcomes: const [],
      headerLabel: null,
      subjectName: null,
      computedAtMs: 0,
      throughDate: '2026-10-20',
      inputFingerprint: 'fixture',
    );

void main() {
  testWidgets('no-data-yet state: Bandit is present and the '
      'existing copy is unchanged', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: PatternsScreen(records: const [], isUnlimited: true, initialTab: PatternsScreenTab.dailyScore),
    ));
    await tester.pump();

    // The surface's existing copy, byte-for-byte as before D5
    // (asserted at the top of the list, before scrolling).
    expect(find.text(correlationTitle), findsOneWidget);
    expect(find.text(correlationIntro), findsOneWidget);
    expect(find.text(correlationSurfaceDisclaimer), findsOneWidget);
    expect(find.byType(ListView), findsOneWidget);

    // He sits below the placeholder cards in the lazy list —
    // scroll him into the built range.
    // patterns-surface: the tab host adds the TabBar/TabBarView
    // scrollables, so name the Daily Score list's own Scrollable.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('patterns_empty_bandit')),
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('patterns_empty_bandit')),
      findsOneWidget,
    );
    expect(find.byType(CoachMascotFigure), findsOneWidget);
  });

  testWidgets('with any record present, Bandit does not appear',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: PatternsScreen(records: [_numbersRecord()], isUnlimited: true, initialTab: PatternsScreenTab.dailyScore),
    ));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('patterns_empty_bandit')),
      findsNothing,
    );
    expect(find.byType(CoachMascotFigure), findsNothing);
  });

  testWidgets('the Slot 1 error state never shows Bandit',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: PatternsScreen(
        recordsLoader: () async => throw StateError('read failed'),
        isUnlimited: true,
        initialTab: PatternsScreenTab.dailyScore,
      ),
    ));
    await tester.pump();
    await tester.pump();

    expect(find.text(correlationLoadError), findsOneWidget);
    expect(
      find.byKey(const ValueKey('patterns_empty_bandit')),
      findsNothing,
    );
    expect(find.byType(CoachMascotFigure), findsNothing);
  });
}
