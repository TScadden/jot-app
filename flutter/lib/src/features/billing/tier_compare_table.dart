import 'package:flutter/material.dart';

import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Free vs Premium checkmark table — the shared included-features
/// presentation on both paywall surfaces (the onboarding paywall
/// and Settings → Membership). Founder direction, Dec 9, 2026:
/// the checkmark table replaces the tiles that showed what is
/// included (the onboarding feature rows and the Membership
/// access grid).
///
/// [rows] is the TRUE entitlement split, never copy-invented,
/// per the Dec 9, 2026 free-tier audit (FREE-TIER.md): nine
/// headline free pillars, included in both tiers (the Free
/// column carries these and only these — small free items stay
/// out of this headline-only table), then ten Premium-only
/// rows: the six Membership grid names (the Health Coach's
/// isUnlimited check, Quick Log's Premium explainer for AI
/// suggestions, Connect AI's Premium gate, Patterns' numbers
/// gate, the Medication Timeline's membership lock, and the
/// clinician report), then the audit's four new Premium finds
/// (Tips and Tricks' membership-gated screen, the fail-closed
/// weekly report entitlement, automatic Appointment Prep
/// generation, and creating a data share). Where a feature is
/// free but its automation or act is Premium, the free part is
/// its own both-tiers row (Progress reports) or stays free
/// without a row, and the Premium label names the automation
/// or act. Included = a drawn check icon; not included = a
/// drawn dash (a short line), never emoji/text glyphs.
///
/// OPEN FLAG (audit section 5, flag 1) — 'Clinician report':
/// on the current head, progress_reports_page.dart's
/// clinicianPremiumCheck is declared and accepted but never
/// invoked anywhere in lib/, and the clinician one-pager
/// appears retired as a user-facing artifact. Whether this row
/// stays is a founder/Juno ruling that has not been made; the
/// row is kept exactly as shipped until then.
///
/// Display only: the table compares the two tiers. It never
/// reads the viewer's own entitlement and never claims the
/// viewer holds either tier.
class TierCompareTable extends StatelessWidget {
  const TierCompareTable({super.key});

  /// (label, included in Free, included in Premium): the nine
  /// both-tiers pillars, then the six Membership grid rows in
  /// the grid's order, then the audit's four new Premium finds
  /// in audit order.
  static const rows = <(String, bool, bool)>[
    ('Daily tracking', true, true),
    ('Daily Score', true, true),
    ('Heart tracking', true, true),
    ('Sleep tracking', true, true),
    ('Labs records', true, true),
    ('Streaks, gems & Badges', true, true),
    ('Medications & Med Scan', true, true),
    ('Progress reports', true, true),
    ('Wrapped', true, true),
    ('AI Coach', false, true),
    ('AI suggestions', false, true),
    ('AI connections', false, true),
    ('Patterns', false, true),
    ('Medication timeline', false, true),
    ('Clinician report', false, true),
    ('Tips and Tricks', false, true),
    ('Weekly report automation', false, true),
    ('Appointment Prep automation', false, true),
    ('Share data with friends', false, true),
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
