import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// A local rolling-seven-day snapshot. Unknown distance is not zero; when
/// any session is missing distance, mileage is explicitly a partial total.
/// Walks are visible in recent activities but excluded from running totals.
class RunsWeekSummary {
  final int count;
  final double? recordedDistance;
  final int elapsedSeconds;
  final double? elapsedPace;
  final bool partialDistance;

  const RunsWeekSummary({required this.count, required this.recordedDistance,
    required this.elapsedSeconds, required this.elapsedPace, required this.partialDistance});

  factory RunsWeekSummary.fromRows(List<RunsListRow> rows, DateTime now) {
    final first = DateTime(now.year, now.month, now.day - 6);
    final end = DateTime(now.year, now.month, now.day + 1);
    var count = 0;
    var distance = 0.0;
    var elapsed = 0;
    var paceSeconds = 0;
    var known = 0;
    for (final row in rows) {
      if (row.startMs < first.millisecondsSinceEpoch || row.startMs >= end.millisecondsSinceEpoch) continue;
      final (isWalk, meters, seconds) = switch (row) {
        FileRunsRow(:final record) => (
          !record.typeLabel.toLowerCase().contains('run'), record.distanceMeters, record.elapsedSec),
        AutoRunsRow(:final summary) => (
          summary.exerciseType == 79, summary.distanceMeters, ((summary.endMs - summary.startMs) / 1000).round()),
        _ => (true, null, 0),
      };
      if (isWalk || seconds <= 0) continue;
      count++;
      elapsed += seconds;
      if (meters != null && meters.isFinite && meters > 0) {
        distance += meters;
        paceSeconds += seconds;
        known++;
      }
    }
    return RunsWeekSummary(
      count: count,
      recordedDistance: known > 0 ? distance : null,
      elapsedSeconds: elapsed,
      elapsedPace: known > 0 ? paceSeconds / (distance / 1609.344) : null,
      partialDistance: known < count,
    );
  }
}

class RunsDashboard extends StatelessWidget {
  final RunsWeekSummary summary;
  final bool coverageIncomplete;
  const RunsDashboard({super.key, required this.summary, this.coverageIncomplete = false});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      gradient: LinearGradient(colors: [NotelColors.primary.withValues(alpha: .16), NotelColors.surface]),
      border: Border.all(color: NotelColors.cardBorder),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Expanded(child: Text(coverageIncomplete ? 'SAVED · LAST 7 DAYS' : 'LAST 7 DAYS', style: TextStyle(fontSize: 12,
            color: NotelColors.textSecondary, fontWeight: FontWeight.bold, letterSpacing: 1.4))),
          Icon(Icons.directions_run, color: NotelColors.primary, size: 22),
        ]),
        const SizedBox(height: 10),
        Text(summary.recordedDistance == null
          ? (coverageIncomplete ? 'Mileage not available yet' : 'No recorded mileage')
          : formatRunDistance(summary.recordedDistance!),
          style: TextStyle(color: NotelColors.textPrimary, fontSize: 29, fontWeight: FontWeight.w800)),
        Text(summary.partialDistance ? 'Recorded distance · some runs have no distance' : 'Recorded running distance',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _stat(coverageIncomplete ? 'Saved runs' : 'Runs',
              coverageIncomplete && summary.count == 0 ? '—' : '${summary.count}')),
            Expanded(child: _stat('Elapsed', summary.count == 0 ? '—' : formatRunDuration(summary.elapsedSeconds))),
            Expanded(child: _stat('Elapsed pace',
              summary.elapsedPace == null ? '—' : formatRunPace(summary.elapsedPace!))),
          ],
        ),
      ],
    ),
  );

  Widget _stat(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(value, style: TextStyle(color: NotelColors.textPrimary,
        fontWeight: FontWeight.bold, fontSize: 17)),
      Text(label, style: TextStyle(color: NotelColors.textSecondary, fontSize: 11)),
    ],
  );
}
