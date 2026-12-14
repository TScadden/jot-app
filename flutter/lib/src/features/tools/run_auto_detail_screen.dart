import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Reduced detail screen for a Health Connect auto-surfaced run or walk.
///
/// Renders only truthful session-level fields from [WorkoutSessionSummary]:
/// date, exercise type label, optional title, Health Connect source chip,
/// and stat rows for values that actually exist. Never renders delete,
/// HR chart, or file-only metrics.
class RunAutoDetailScreen extends StatelessWidget {
  final WorkoutSessionSummary summary;

  const RunAutoDetailScreen({super.key, required this.summary});

  @override
  Widget build(BuildContext context) {
    final durationSec = ((summary.endMs - summary.startMs) / 1000).round();
    final stats = <(String, String)>[
      ('Duration', formatRunDuration(durationSec)),
      if (summary.hrAvg != null) ('Avg HR', '${summary.hrAvg} bpm'),
      if (summary.hrMax != null) ('Max HR', '${summary.hrMax} bpm'),
      if (summary.kcalActive != null)
        ('Calories', '${summary.kcalActive} kcal')
      else if (summary.kcalTotal != null)
        ('Calories', 'Total ${summary.kcalTotal} kcal (incl. rest)'),
    ];

    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          'Run details',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text(
            formatRunDate(summary.startMs),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            workoutExerciseTypeLabel(summary.exerciseType),
            style: TextStyle(
              fontSize: 14,
              color: NotelColors.textSecondary,
            ),
          ),
          if (summary.title != null && summary.title!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              summary.title!,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: NotelColors.cardBorder),
                ),
                child: Text(
                  kRunSourceHealthConnectChip,
                  style: TextStyle(
                    fontSize: 10,
                    color: NotelColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(
              color: NotelColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: NotelColors.cardBorder),
            ),
            child: Column(
              children: [
                for (var i = 0; i < stats.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: NotelColors.divider),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          stats[i].$1,
                          style: TextStyle(
                            fontSize: 14,
                            color: NotelColors.textSecondary,
                          ),
                        ),
                        Text(
                          stats[i].$2,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: NotelColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
