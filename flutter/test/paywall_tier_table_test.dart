import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/billing/tier_compare_table.dart';
import 'package:tabs_lab/src/features/onboarding/membership_onboarding_screen.dart';

/// Paywall checkmark table (founder direction, Dec 9, 2026):
/// the Free vs Premium checkmark table replaces the
/// included-features tiles on both paywall surfaces — the two
/// feature rows on the onboarding paywall and the six-tile
/// access grid on Settings → Membership. The rows are the TRUE
/// entitlement split: the six Membership grid names, each mark
/// traced to the feature's own gate in code, plus the one
/// both-tiers row. Per-row evidence lives in the package
/// handoff (~/workspace/build-paywall-table/HANDOFF.md).
class _FakeBackend extends TabsBackend {
  @override
  Future<bool> fetchIsUnlimited() async => false;
}

const _expectedRows = <(String, bool, bool)>[
  ('Daily tracking, streaks & gems', true, true),
  ('AI Coach', false, true),
  ('AI suggestions', false, true),
  ('AI connections', false, true),
  ('Patterns', false, true),
  ('Medication timeline', false, true),
  ('Clinician report', false, true),
];

void main() {
  test('table rows are the verified entitlement split', () {
    expect(TierCompareTable.rows, _expectedRows);
  });

  testWidgets('table renders a check or a dash in every cell',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: TierCompareTable()),
      ),
    );
    for (final row in _expectedRows) {
      expect(find.text(row.$1), findsOneWidget, reason: row.$1);
      for (final tier in ['free', 'premium']) {
        final included = tier == 'free' ? row.$2 : row.$3;
        final cell = find.byKey(ValueKey('tier_cell_${row.$1}_$tier'));
        expect(cell, findsOneWidget, reason: '${row.$1} $tier cell');
        expect(
          find.descendant(of: cell, matching: find.byIcon(Icons.check)),
          included ? findsOneWidget : findsNothing,
          reason: '${row.$1} $tier mark',
        );
      }
    }
    // 8 checks total: the both-tiers row twice, plus one in the
    // Premium column of each of the six Premium rows.
    expect(find.byIcon(Icons.check), findsNWidgets(8));
  });

  testWidgets('onboarding paywall: table in, feature tiles out',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MembershipOnboardingScreen(
          onBack: () {},
          onSkip: () {},
          backend: _FakeBackend(),
        ),
      ),
    );
    await tester.pump();
    final table = find.byKey(const ValueKey('membership_compare_table'));
    expect(table, findsOneWidget);
    for (final row in _expectedRows) {
      expect(
        find.descendant(of: table, matching: find.text(row.$1)),
        findsOneWidget,
        reason: row.$1,
      );
    }
    // The old included-features tiles are gone, and so are the
    // old unverified table rows.
    expect(find.text('AI Clinical Advocate'), findsNothing);
    expect(find.text('Smart Tiles & Trends'), findsNothing);
    expect(find.text('Progress reports'), findsNothing);
    // The rest of the surface is untouched.
    expect(find.text('Unlock Tabs Premium'), findsOneWidget);
    expect(find.text('Use free account for now'), findsOneWidget);
  });
}
