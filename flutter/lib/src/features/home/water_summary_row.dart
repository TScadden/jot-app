/// Water / Liquid Intake — the slim Daily Summary row (ACCEPTANCE D2,
/// D7; SPEC water_summary_row).
///
/// Mounted directly under the Today Summary card. Shows the day's
/// progress as text and three quick-add buttons (Sip / Glass / Bottle,
/// each labeled with its amount from the user's servings). Every tap
/// lands an entry and offers Undo; a long-press opens a custom amount.
/// Hidden when the feature is off (D12), and until a goal is set or a
/// drink is logged (D7). Quick adds are not streak logs (D11): they
/// write only to the WaterStore.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

class WaterSummaryRow extends StatelessWidget {
  final WaterStore? store;

  const WaterSummaryRow({super.key, this.store});

  WaterStore get _store => store ?? WaterStore.instance;

  /// Visibility rule. Founder amendment (Dec 6, 2026):
  /// [WaterStore.featureEnabled] IS "a goal is in effect", so
  /// the goal alone decides — the old drink-logged clause is
  /// subsumed (no drink can be logged while tracking is off).
  static bool visibleFor(WaterStore s) => s.featureEnabled;

  @override
  Widget build(BuildContext context) {
    final s = _store;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        if (!visibleFor(s)) return const SizedBox.shrink();
        final unit = s.displayUnit;
        final day = s.today;
        final servings = s.servings;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Container(
            key: const ValueKey('water-summary-row'),
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            decoration: BoxDecoration(
              color: NotelColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: NotelColors.cardBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _openScreen(context, s),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Icon(
                          Icons.water_drop,
                          size: 18,
                          color: NotelColors.info,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          WaterStrings.rowLabel,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: NotelColors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            WaterStrings.rowProgress(day, unit),
                            key: const ValueKey('water-row-progress'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                        ),
                        if (day.goalHit)
                          Icon(
                            Icons.check_circle,
                            size: 18,
                            color: NotelColors.success,
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    for (final (label, ml) in [
                      (WaterStrings.sip, servings.sipMl),
                      (WaterStrings.glass, servings.glassMl),
                      (WaterStrings.bottle, servings.bottleMl),
                    ]) ...[
                      Expanded(
                        child: _QuickButton(
                          label: label,
                          amount: formatServing(ml, unit),
                          onTap: () => unawaited(_quickAdd(context, s, ml)),
                          onLongPress: () => unawaited(_customAdd(context, s)),
                        ),
                      ),
                      if (label != WaterStrings.bottle)
                        const SizedBox(width: 8),
                    ],
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openScreen(BuildContext context, WaterStore s) {
    Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => WaterScreen(store: s),
      ),
    );
  }

  Future<void> _quickAdd(BuildContext context, WaterStore s, int ml) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final entry = await s.addEntry(
      amountMl: ml,
      drinkType: DrinkType.water,
      amountSource: AmountSource.serving,
      route: RouteSource.summaryRow,
    );
    showWaterUndoSnackBar(
      messenger,
      WaterStrings.drinkAdded,
      () => unawaited(s.deleteEntry(entry.id)),
    );
  }

  Future<void> _customAdd(BuildContext context, WaterStore s) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final draft = await showWaterAmountDialog(
      context,
      unit: s.displayUnit,
      title: WaterStrings.customAmount,
      confirmLabel: WaterStrings.add,
    );
    if (draft == null) return;
    final entry = await s.addEntry(
      amountMl: draft.amountMl,
      drinkType: draft.drinkType,
      amountSource: AmountSource.stated,
      route: RouteSource.summaryRow,
    );
    showWaterUndoSnackBar(
      messenger,
      WaterStrings.drinkAdded,
      () => unawaited(s.deleteEntry(entry.id)),
    );
  }
}

class _QuickButton extends StatelessWidget {
  final String label;
  final String amount;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _QuickButton({
    required this.label,
    required this.amount,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: NotelColors.surfaceHigh,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Column(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.textPrimary,
                ),
              ),
              Text(
                amount,
                style: TextStyle(
                  fontSize: 12,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
