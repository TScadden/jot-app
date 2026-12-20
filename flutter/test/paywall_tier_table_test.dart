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
/// entitlement split per the Dec 9, 2026 free-tier audit
/// (FREE-TIER.md): six headline free pillars (both tiers) and
/// ten Premium-only rows. Juno removed the 'Clinician report'
/// row on Dec 11, 2026 (no tier can reach the artifact).
class _FakeBackend extends TabsBackend {
  @override
  Future<bool> fetchIsUnlimited() async => false;
}

const _expectedRows = <(String, bool, bool)>[
  ('Daily logging', true, true),
  ('Daily Score', true, true),
  ('Health Tracking', true, true),
  ('Labs records', true, true),
  ('Medications & Med Scan', true, true),
  ('Wrapped', true, true),
  ('AI Coach', false, true),
  ('AI suggestions', false, true),
  ('AI connections', false, true),
  ('Patterns', false, true),
  ('Medication timeline', false, true),
  ('Tips and Tricks', false, true),
  ('Progress reports', false, true),
  ('Weekly report automation', false, true),
  ('Appointment Prep automation', false, true),
  ('Share data with friends', false, true),
];

void main() {
  test('table rows are the verified entitlement split', () {
    expect(TierCompareTable.rows, _expectedRows);
  });

  testWidgets('table renders a check or a dash in every cell',
      (tester) async {
    // Test harness only: 16 rows outgrow the default 800x600
    // surface, so the table sits in a scroll view here (the real
    // paywall surfaces scroll).
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: TierCompareTable()),
        ),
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
    // 22 checks total: each of the six both-tiers rows twice,
    // plus one in the Premium column of each of the ten Premium
    // rows (6 x 2 + 10 x 1).
    expect(find.byIcon(Icons.check), findsNWidgets(22));
    expect(find.text('Daily tracking'), findsNothing);
    expect(find.text('Heart tracking'), findsNothing);
    expect(find.text('Sleep tracking'), findsNothing);
    expect(find.text('Streaks, gems & Badges'), findsNothing);
    // Juno, Dec 11, 2026: the 'Clinician report' row is out.
    expect(find.text('Clinician report'), findsNothing);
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
    expect(tester.getTopLeft(find.text('Monthly Plan')).dy,
        lessThan(tester.getTopLeft(table).dy));
    expect(tester.getTopLeft(find.text('Yearly Plan')).dy,
        lessThan(tester.getTopLeft(table).dy));
    for (final row in _expectedRows) {
      expect(
        find.descendant(of: table, matching: find.text(row.$1)),
        findsOneWidget,
        reason: row.$1,
      );
    }
    // Juno, Dec 11, 2026: the 'Clinician report' row is out.
    expect(
      find.descendant(of: table, matching: find.text('Clinician report')),
      findsNothing,
    );
    // The old included-features tiles are gone, and so is the
    // old combined both-tiers row. 'Progress reports' is now a
    // real (Premium-only) row, covered by the loop above.
    expect(find.text('AI Clinical Advocate'), findsNothing);
    expect(find.text('Smart Tiles & Trends'), findsNothing);
    expect(find.text('Daily tracking, streaks & gems'), findsNothing);
    // The rest of the surface is untouched.
    expect(find.text('Unlock Tabs Premium'), findsOneWidget);
    expect(find.text('Use free account for now'), findsOneWidget);
  });
}
