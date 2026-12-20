import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Read only already-warmed, owner-verified local daily records. This is not
/// an additional Health Connect query or a recovery/medical recommendation.
class RunHealthContext extends StatelessWidget {
  final int startMs;
  final String owner;
  final HealthHistoryStore? store;
  const RunHealthContext({super.key, required this.startMs, required this.owner, this.store});

  @override
  Widget build(BuildContext context) {
    final history = store ?? HealthHistoryStore.instance;
    if (history.ownerEmail != owner || owner.isEmpty) return const SizedBox.shrink();
    final day = history.peekDay(tabsDayFormat(DateTime.fromMillisecondsSinceEpoch(startMs)));
    if (day == null) return const SizedBox.shrink();
    final sleep = day.sleepMinutes;
    final stats = <(String, String)>[
      if (sleep != null && sleep > 0)
        ('Sleep', '${sleep ~/ 60}h ${sleep % 60}m'),
      if (day.hasMinimumScore) ('Daily Score', '${day.dailyScore}'),
      if (day.restingHrBpm != null && day.restingHrBpm! > 0)
        ('Resting HR', '${day.restingHrBpm} bpm'),
    ];
    if (stats.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Container(
        decoration: BoxDecoration(color: NotelColors.surface,
          borderRadius: BorderRadius.circular(16), border: Border.all(color: NotelColors.cardBorder)),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Health that day', style: TextStyle(color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          for (final stat in stats)
            Padding(padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(children: [
                Expanded(child: Text(stat.$1, style: TextStyle(color: NotelColors.textSecondary))),
                Text(stat.$2, style: TextStyle(color: NotelColors.textPrimary, fontWeight: FontWeight.bold)),
              ])),
          const SizedBox(height: 8),
          Text('Daily records for context, not a measure of what caused your performance.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        ]),
      ),
    );
  }
}
