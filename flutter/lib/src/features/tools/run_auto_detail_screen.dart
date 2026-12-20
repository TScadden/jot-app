import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/features/tools/run_route_card.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_screen.dart';
import 'package:tabs_lab/src/features/tools/run_share_card.dart';
import 'package:tabs_lab/src/features/tools/run_health_context.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

String workoutDistanceUnavailableLabel(WorkoutDistanceStatus? status) => switch (status) {
  WorkoutDistanceStatus.notShared => 'Distance permission not granted',
  WorkoutDistanceStatus.pending => 'Distance not checked yet',
  WorkoutDistanceStatus.readFailed => 'Couldn’t load distance from Health Connect',
  WorkoutDistanceStatus.notRecorded || null => 'Distance unavailable from Health Connect',
};

/// Health Connect details with measured metrics and an individually requested route.
class RunAutoDetailScreen extends StatefulWidget {
  final WorkoutSessionSummary summary;
  final Future<bool> Function()? verifyOwner;
  final bool canRequestRoute;
  final String? healthOwner;
  const RunAutoDetailScreen({super.key, required this.summary, this.verifyOwner, this.canRequestRoute = true, this.healthOwner});

  @override
  State<RunAutoDetailScreen> createState() => _RunAutoDetailScreenState();
}

class _RunAutoDetailScreenState extends State<RunAutoDetailScreen> {
  List<List<RunRoutePoint>> _route = const [];
  bool _loadingRoute = false;
  bool _routeUnavailable = false;

  Future<void> _loadRoute() async {
    if (_loadingRoute) return;
    setState(() { _loadingRoute = true; _routeUnavailable = false; });
    try {
      if (widget.verifyOwner != null && !await widget.verifyOwner!()) return;
      final points = await WorkoutSyncService.instance.readRunRoute(widget.summary);
      if (widget.verifyOwner != null && !await widget.verifyOwner!()) return;
      if (!mounted) return;
      final segment = <RunRoutePoint>[
        for (final p in points ?? const <List<double>>[])
          if (p.length == 2 && p[0].isFinite && p[1].isFinite)
            RunRoutePoint(latitude: p[0], longitude: p[1]),
      ];
      setState(() {
        _route = segment.length > 1 ? [segment] : const [];
        _routeUnavailable = _route.isEmpty;
      });
    } catch (_) {
      if (mounted) setState(() => _routeUnavailable = true);
    } finally {
      if (mounted) setState(() => _loadingRoute = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = widget.summary;
    final durationSec = ((summary.endMs - summary.startMs) / 1000).round();
    final stats = <(String, String)>[
      ('Distance', summary.distanceMeters != null
          ? formatRunDistance(summary.distanceMeters!)
          : workoutDistanceUnavailableLabel(summary.distanceStatus)),
      ('Duration', formatRunDuration(durationSec)),
      if (summary.paceSecPerMile != null) ('Elapsed pace', formatRunPace(summary.paceSecPerMile!)),
      if (summary.elevationGainM != null) ('Elevation gain', '${(summary.elevationGainM! * 3.28084).round()} ft'),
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
        actions: [
          IconButton(
            onPressed: () => unawaited(showRunSharePreview(context, stats: stats,
              route: _route, verifyOwner: widget.verifyOwner)),
            tooltip: 'Share activity',
            icon: Icon(Icons.share, color: NotelColors.primary),
          ),
        ],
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
          if (_route.isNotEmpty) ...[
            RunRouteCard(segments: _route),
            RunFlyoverButton(route: _route, title: summary.title ?? 'Workout replay', stats: stats, verifyOwner: widget.verifyOwner),
            const SizedBox(height: 16),
          ] else if (widget.canRequestRoute) ...[
            OutlinedButton.icon(
              onPressed: _loadingRoute ? null : () => unawaited(_loadRoute()),
              icon: const Icon(Icons.route),
              label: Text(_loadingRoute ? 'Checking GPS route…' : 'View GPS route'),
            ),
            Text(_routeUnavailable ? 'No route available or permission was not granted.' :
              'Health Connect may ask you for this workout’s route. The path is shown only on this screen; it is never synced or stored.',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
            const SizedBox(height: 16),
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
          if (widget.healthOwner != null) RunHealthContext(startMs: summary.startMs, owner: widget.healthOwner!),
        ],
      ),
    );
  }
}
