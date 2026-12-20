import 'package:flutter/material.dart';

import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Entry point for an authenticated account verified to be on the free tier.
/// Real store pricing, verification and purchase stay in Settings/Membership.
class BanditPremiumGate extends StatelessWidget {
  const BanditPremiumGate({
    super.key,
    required this.onPlans,
    required this.onStayFree,
  });

  final VoidCallback? onPlans;
  final VoidCallback onStayFree;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 26, 24, 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 450),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: NotelColors.primary.withValues(alpha: .16),
                      borderRadius: BorderRadius.circular(40),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Text('TABS PREMIUM',
                        style: TextStyle(letterSpacing: 1, fontSize: 11,
                          color: NotelColors.primaryText, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
                const SizedBox(height: 15),
                Center(child: Image.asset(kCoachAvatarAsset,
                  width: 120, height: 120, fit: BoxFit.contain,
                  semanticLabel: 'Bandit, your Tabs health coach')),
                const SizedBox(height: 16),
                Text('Meet your health coach.',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800, color: NotelColors.textPrimary),
                  textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text('Ask Bandit what your logs and health data show, in plain language.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15, height: 1.45,
                    color: NotelColors.textSecondary)),
                const SizedBox(height: 20),
                const _Benefit(Icons.forum_outlined, 'Ask about your data',
                    'Use the logs and health data you share.'),
                const SizedBox(height: 8),
                const _Benefit(Icons.insights, 'Spot changes over time',
                    'Compare your sleep, habits, and how you felt.'),
                const SizedBox(height: 8),
                const _Benefit(Icons.check_circle_outline, 'Get suggestions you control',
                    'You decide whether to save a suggested change.'),
                const SizedBox(height: 20),
                FilledButton(
                  key: const ValueKey('bandit_view_premium_plans'),
                  onPressed: onPlans,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                  child: const Text('View Premium plans'),
                ),
                const SizedBox(height: 6),
                TextButton(onPressed: onStayFree, child: const Text('Keep using Tabs free')),
                Text('Your logs and tools are still here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: NotelColors.textSecondary)),
              ],
            ),
          ),
        ),
      );
}

class _Benefit extends StatelessWidget {
  const _Benefit(this.icon, this.title, this.subtitle);

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: NotelColors.cardBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(icon, size: 22, color: NotelColors.primaryText),
              const SizedBox(width: 12),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 15,
                    color: NotelColors.textPrimary, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 3),
                  Text(subtitle, style: TextStyle(fontSize: 13,
                    color: NotelColors.textSecondary)),
                ],
              )),
            ],
          ),
        ),
      );
}
