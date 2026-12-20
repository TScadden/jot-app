import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_import_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/features/tools/run_hr_chart.dart';
import 'package:tabs_lab/src/features/tools/run_route_card.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:tabs_lab/src/features/tools/run_share_card.dart';
import 'package:tabs_lab/src/features/tools/run_health_context.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Imported activity details. GPS is local and only retained with permission.

/// Juno §D5 — delete confirmation copy (verbatim).
const String kRunDeleteTitle = 'Delete this run?';
const String kRunDeleteBody =
    'This removes this run from Runs and deletes its linked History entry.';

/// Juno §E — HR chart empty state (verbatim).
const String kRunNoHeartRate = 'No heart rate in this file.';

class RunDetailScreen extends StatelessWidget {
  final RunRecord run;
  final RunStore? store;
  final RunImportService? service;
  final Future<bool> Function()? verifyOwner;
  final String? healthOwner;
  final RunBasemapProvider? routeMapProvider;

  const RunDetailScreen({
    super.key,
    required this.run,
    this.store,
    this.service,
    this.verifyOwner,
    this.healthOwner,
    this.routeMapProvider,
  });

  Future<void> _onDelete(BuildContext context) async {
    if (verifyOwner != null && !await verifyOwner!()) return;
    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          kRunDeleteTitle,
          style: TextStyle(color: NotelColors.textPrimary),
        ),
        content: Text(
          kRunDeleteBody,
          style: TextStyle(color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    if (verifyOwner != null && !await verifyOwner!()) return;
    if (!context.mounted) return;
    final svc = service ?? RunImportService.instance;
    final snapshot = await svc.deleteRun(run.id);
    if (!context.mounted) return;
    if (snapshot == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't delete that run — try again.")),
      );
      return;
    }
    // The list screen owns the post-delete snackbar (Juno §D5):
    // it survives the pop and its Undo restores both surfaces.
    Navigator.of(context).pop(snapshot);
  }

  Future<void> _removeRoute(BuildContext context) async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Remove GPS route?'),
      content: const Text('The saved location points will be removed from this device. The activity and its History entry will remain.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove'))],
    ));
    if (confirmed != true || !context.mounted) return;
    if (verifyOwner != null && !await verifyOwner!()) return;
    if (!context.mounted) return;
    final ok = await (store ?? RunStore.instance).removeRoute(run.id);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (ok) Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(content: Text(ok ? 'GPS route removed' : 'Could not remove the route. Try again.')));
  }

  @override
  Widget build(BuildContext context) {
    final stats = <(String, String)>[
      ('Distance', formatRunDistance(run.distanceMeters)),
      (run.elapsedEstimated ? 'Estimated elapsed' : 'Duration', formatRunDuration(run.elapsedSec)),
      if (run.timerSec != null) ('Device timer', formatRunDuration(run.timerSec!)),
      if (run.movingSec != null)
        ('Moving time', formatRunDuration(run.movingSec!)),
      if (run.paceSecPerMile != null)
        ('Avg pace', formatRunPace(run.paceSecPerMile!)),
      if (run.avgHrBpm != null) ('Avg HR', '${run.avgHrBpm} bpm'),
      if (run.maxHrBpm != null) ('Max HR', '${run.maxHrBpm} bpm'),
      if (run.elevationGainM != null)
        ('Elevation gain', '${(run.elevationGainM! * 3.28084).round()} ft'),
      if (run.calories != null) ('Calories', '${run.calories} kcal'),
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
        actions: [
          IconButton(
            onPressed: () => unawaited(showRunSharePreview(context,
              stats: stats, route: run.routeSegments, verifyOwner: verifyOwner)),
            icon: Icon(Icons.share, color: NotelColors.primary),
            tooltip: 'Share activity',
          ),
          IconButton(
            onPressed: () => unawaited(_onDelete(context)),
            icon: Icon(Icons.delete, color: NotelColors.textSecondary),
            tooltip: 'Delete run',
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text(
            formatRunDate(run.startMs),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          if (run.title != null) ...[
            const SizedBox(height: 4),
            Text(
              run.title!,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (run.routeSegments.any((segment) => segment.length > 1)) ...[
            RunRouteCard(
              segments: run.routeSegments,
              provider: routeMapProvider,
              verifyOwner: verifyOwner == null ? null : () async {
                if (!await verifyOwner!()) return false;
                return (store ?? RunStore.instance).runById(run.id)
                    ?.routeSegments.isNotEmpty ?? false;
              },
            ),
            Align(alignment: Alignment.centerRight, child: TextButton(
              onPressed: () => unawaited(_removeRoute(context)), child: const Text('Remove GPS route'))),
            const SizedBox(height: 8),
          ],
          Container(
            decoration: BoxDecoration(
              color: NotelColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: NotelColors.cardBorder),
            ),
            child: Column(
              children: [
                for (var i = 0; i < stats.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, color: NotelColors.divider),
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
          const SizedBox(height: 24),
          if (run.hrSeries.isEmpty)
            Text(
              kRunNoHeartRate,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            )
          else
            RunHrChart(
              samples: run.hrSeries,
              startMs: run.startMs,
              endMs: run.endMs,
            ),
          if (healthOwner != null) RunHealthContext(startMs: run.startMs, owner: healthOwner!),
        ],
      ),
    );
  }
}
