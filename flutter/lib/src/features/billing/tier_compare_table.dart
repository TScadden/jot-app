import 'package:flutter/material.dart';

import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Free vs Premium checkmark table — the shared included-features
/// presentation on both paywall surfaces (the onboarding paywall
/// and Settings → Membership). Founder direction, Dec 9, 2026:
/// the checkmark table replaces the tiles that showed what is
/// included (the onboarding feature rows and the Membership
/// access grid).
///
/// [rows] is the TRUE entitlement split, never copy-invented:
/// the six Membership grid names, each Premium-only mark traced
/// to the feature's own gate in code (the Health Coach's
/// isUnlimited check, Quick Log's Premium explainer for AI
/// suggestions, Connect AI's Premium gate, Patterns' numbers
/// gate, the Medication Timeline's membership lock, and the
/// clinician one-pager's premium check), plus the one
/// both-tiers row (daily tracking, streaks & gems — no gate
/// exists on them anywhere). Included = a drawn check icon;
/// not included = a drawn dash (a short line), never
/// emoji/text glyphs.
///
/// Display only: the table compares the two tiers. It never
/// reads the viewer's own entitlement and never claims the
/// viewer holds either tier.
class TierCompareTable extends StatelessWidget {
  const TierCompareTable({super.key});

  /// (label, included in Free, included in Premium), in the
  /// Membership grid's order after the both-tiers row.
  static const rows = <(String, bool, bool)>[
    ('Daily tracking, streaks & gems', true, true),
    ('AI Coach', false, true),
    ('AI suggestions', false, true),
    ('AI connections', false, true),
    ('Patterns', false, true),
    ('Medication timeline', false, true),
    ('Clinician report', false, true),
  ];

  Widget _mark(bool included) {
    if (included) {
      return Icon(Icons.check, color: NotelColors.success, size: 20);
    }
    return Container(
      width: 14,
      height: 2,
      color: NotelColors.textSecondary,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('membership_compare_table'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: NotelColors.primary.withValues(alpha: 0.15),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Compare',
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              SizedBox(
                width: 56,
                child: Text(
                  'Free',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              const SizedBox(
                width: 72,
                child: Text(
                  'Premium',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: NotelColors.primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      row.$1,
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 56,
                    child: Center(
                      key: ValueKey('tier_cell_${row.$1}_free'),
                      child: _mark(row.$2),
                    ),
                  ),
                  SizedBox(
                    width: 72,
                    child: Center(
                      key: ValueKey('tier_cell_${row.$1}_premium'),
                      child: _mark(row.$3),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
