// patterns-surface package — widget tests for the outcome tabs, the
// hard-days lead card, empty states and the Premium gate.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/correlation_copy.dart';
import 'package:tabs_lab/src/data/pattern_surface.dart';
import 'package:tabs_lab/src/data/pattern_surface_copy.dart';
import 'package:tabs_lab/src/features/home/patterns_screen.dart';

const _feelingRow = PatternRow(
  factorId: 'sleep_short',
  kind: PatternFactorKind.sleepShort,
  name: '',
  nWith: 11,
  nWithout: 31,
  meanWith: 3.1,
  meanWithout: 3.8,
);

const _sleepRow = PatternRow(
  factorId: 'habit:h1',
  kind: PatternFactorKind.habit,
  name: 'Salt tabs',
  nWith: 20,
  nWithout: 22,
  meanWith: 450,
  meanWithout: 400,
);

const _hardFactor = HardDayFactor(
  factorId: 'sleep_short',
  kind: PatternFactorKind.sleepShort,
  name: '',
  hardWith: 9,
  hardAssessable: 11,
  otherWith: 12,
  otherAssessable: 50,
);

PatternSurfaceSnapshot _snapshot({
  HardDaysCard hardDays = const HardDaysCard(
    meetsFloor: true,
    hardDays: 11,
    otherDays: 50,
    factors: [_hardFactor],
  ),
}) => PatternSurfaceSnapshot(
  windowStart: '2026-09-08',
  throughDate: '2026-12-06',
  computedAtMs: 1,
  rows: const {
    PatternOutcome.feeling: [_feelingRow],
    PatternOutcome.sleep: [_sleepRow],
    PatternOutcome.spikes: [],
    PatternOutcome.symptoms: [],
  },
  hardDays: hardDays,
);

Widget _app(PatternsScreen screen) => MaterialApp(home: screen);

void main() {
  testWidgets('Feeling tab (default): marker, lead card, row + counts', (
    tester,
  ) async {
    var computeCalls = 0;
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceSnapshot: _snapshot(),
          computeCallback: () => computeCalls++,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('patterns_surface_v1')), findsOneWidget);
    expect(find.text(patternHardDaysTitle), findsOneWidget);
    expect(
      find.text('9 of 11 hard days came after under 6 hours of sleep'),
      findsOneWidget,
    );
    // Re-pinned to Juno's Dec 11, 2026 ruled text.
    expect(find.text('compared with 12 of 50 other days'), findsOneWidget);
    expect(find.text(patternHardDaysListNote), findsOneWidget);
    expect(
      find.text(
        'After nights under 6 hours of sleep, your feeling rating averaged '
        '3.1 out of 5, compared with 3.8 on other days.',
      ),
      findsOneWidget,
    );
    expect(find.text('42 days compared · 11 with, 31 without'), findsOneWidget);
    expect(find.text(correlationSurfaceDisclaimer), findsOneWidget);
    expect(computeCalls, 0);
  });

  testWidgets('Sleep tab rows; Symptoms tab empty state; no lead card', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceSnapshot: _snapshot(),
        ),
      ),
    );
    await tester.tap(find.text(patternTabSleep));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'On days you checked off "Salt tabs", your sleep the night after '
        'averaged 7h30m, compared with 6h40m after other days.',
      ),
      findsOneWidget,
    );
    expect(find.text(patternHardDaysTitle), findsNothing);
    // Juno S2: exactly one disclaimer per visible tab view.
    expect(find.text(correlationSurfaceDisclaimer), findsOneWidget);

    await tester.tap(find.text(patternTabSymptoms));
    await tester.pumpAndSettle();
    expect(find.text(patternTabEmpty), findsOneWidget);
  });

  testWidgets('Daily Score tab keeps the existing ruled surface', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceSnapshot: _snapshot(),
        ),
      ),
    );
    await tester.tap(find.text(patternTabDailyScore));
    await tester.pumpAndSettle();
    expect(find.text(correlationIntro), findsOneWidget);
    expect(find.text(correlationSurfaceDisclaimer), findsOneWidget);
  });

  testWidgets('lead card below the floor shows its empty copy', (tester) async {
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceSnapshot: _snapshot(
            hardDays: const HardDaysCard(
              meetsFloor: false,
              hardDays: 3,
              otherDays: 20,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.text(
        'Hard days are days you rated your feeling 1 or 2 out of 5. This '
        'card needs at least 5 hard days and 5 other rated days in the last '
        '90 days, and 14 rated days in total. Hard days so far: 3. Other '
        'rated days so far: 20.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('hard days came after'), findsNothing);
    expect(find.text(patternHardDaysListNote), findsNothing);
  });

  testWidgets('lead card at the floor with nothing listed: none-shared line, '
      'no list note', (tester) async {
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceSnapshot: _snapshot(
            hardDays: const HardDaysCard(
              meetsFloor: true,
              hardDays: 7,
              otherDays: 40,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(patternHardDaysNoneShared), findsOneWidget);
    expect(find.text(patternHardDaysListNote), findsNothing);
    expect(find.text(patternHardDaysSubtitle(7, 47)), findsOneWidget);
  });

  testWidgets('no snapshot yet: the not-enough-data state', (tester) async {
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceLoader: () async => null,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text(patternNoSnapshotYet), findsOneWidget);
    expect(find.text(patternHardDaysTitle), findsNothing);
  });

  testWidgets('Premium gate: non-member sees the locked note, no numbers', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: false,
          surfaceSnapshot: _snapshot(),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(patternPremiumLocked), findsOneWidget);
    expect(find.text(patternHardDaysTitle), findsNothing);
    expect(find.textContaining('averaged'), findsNothing);
    expect(find.text(patternNoSnapshotYet), findsNothing);
  });

  testWidgets('unknown membership holds numbers in the pending state', (
    tester,
  ) async {
    final membership = Completer<bool?>();
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          surfaceSnapshot: _snapshot(),
          membershipLoader: () => membership.future,
        ),
      ),
    );
    await tester.pump();
    expect(find.text(correlationMembershipPendingLabel), findsOneWidget);
    expect(find.textContaining('averaged'), findsNothing);

    membership.complete(true);
    await tester.pump();
    await tester.pump();
    expect(find.text(correlationMembershipPendingLabel), findsNothing);
    expect(find.text(patternHardDaysTitle), findsOneWidget);
  });

  testWidgets('unknown membership + failed records read: pending, never '
      'the lock note (pre-check finding 3)', (tester) async {
    final membership = Completer<bool?>();
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          recordsLoader: () async => throw StateError('records failed'),
          surfaceSnapshot: _snapshot(),
          membershipLoader: () => membership.future,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text(patternPremiumLocked), findsNothing);
    expect(find.text(correlationMembershipPendingLabel), findsOneWidget);
    membership.complete(true);
    await tester.pump();
  });

  testWidgets('failed snapshot read: Slot 1 error, Try again recovers', (
    tester,
  ) async {
    var fail = true;
    await tester.pumpWidget(
      _app(
        PatternsScreen(
          records: const [],
          isUnlimited: true,
          surfaceLoader: () async {
            if (fail) throw StateError('read failed');
            return _snapshot();
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text(correlationLoadError), findsOneWidget);
    expect(find.text(patternNoSnapshotYet), findsNothing);

    fail = false;
    await tester.tap(find.text(correlationLoadRetryLabel));
    await tester.pump();
    await tester.pump();
    expect(find.text(correlationLoadError), findsNothing);
    expect(find.text(patternHardDaysTitle), findsOneWidget);
  });
}
