import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_import_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/features/tools/run_hr_chart.dart';
import 'package:tabs_lab/src/features/tools/run_route_backdrop.dart';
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

/// Shown in place of the splits list when the file had no timed track.
const String kRunNoSplits =
    'No mile splits in this file — it has no timed track to measure them from.';

/// How much of the route backdrop stays uncovered before the sheet begins.
const double kRunMapWindow = 300.0;

class RunDetailScreen extends StatefulWidget {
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

  @override
  State<RunDetailScreen> createState() => _RunDetailScreenState();
}

class _RunDetailScreenState extends State<RunDetailScreen> {
  /// The split the sheet opens expanded: the fastest full one, else the first.
  int? _expanded;

  /// The fastest full split, when there is one — the only row labelled so.
  int? _fastest;

  RunRecord get run => widget.run;

  @override
  void initState() {
    super.initState();
    _fastest = _fastestIndex();
    _expanded =
        _fastest ?? (run.splits.isEmpty ? null : run.splits.first.index);
  }

  int? _fastestIndex() {
    final splits = run.splits;
    if (splits.isEmpty) return null;
    RunSplit? best;
    for (final split in splits) {
      if (split.isPartial()) continue;
      final pace = split.paceSecPerMile;
      if (pace == null) continue;
      final bestPace = best?.paceSecPerMile;
      if (bestPace == null || pace < bestPace) best = split;
    }
    return best?.index;
  }

  Future<void> _onDelete(BuildContext context) async {
    final verifyOwner = widget.verifyOwner;
    if (verifyOwner != null && !await verifyOwner()) return;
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
    if (verifyOwner != null && !await verifyOwner()) return;
    if (!context.mounted) return;
    final svc = widget.service ?? RunImportService.instance;
    final snapshot = await svc.deleteRun(run.id);
    if (!context.mounted) return;
    if (snapshot == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: kAppSnackBarDuration,
          content: Text("Couldn't delete that run — try again."),
        ),
      );
      return;
    }
    // The list screen owns the post-delete snackbar (Juno §D5):
    // it survives the pop and its Undo restores both surfaces.
    Navigator.of(context).pop(snapshot);
  }

  Future<void> _removeRoute(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove GPS route?'),
        content: const Text(
            'The saved location points will be removed from this device. The activity and its History entry will remain.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final verifyOwner = widget.verifyOwner;
    if (verifyOwner != null && !await verifyOwner()) return;
    if (!context.mounted) return;
    final ok = await (widget.store ?? RunStore.instance).removeRoute(run.id);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (ok) Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(
        content: Text(
            ok ? 'GPS route removed' : 'Could not remove the route. Try again.')));
  }

  /// Every stat, in the order the old table listed them.
  List<(String, String)> _allStats() => <(String, String)>[
        ('Distance', formatRunDistance(run.distanceMeters)),
        (
          run.elapsedEstimated ? 'Estimated elapsed' : 'Duration',
          formatRunDuration(run.elapsedSec)
        ),
        if (run.timerSec != null)
          ('Device timer', formatRunDuration(run.timerSec!)),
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

  bool get _hasRoute => run.routeSegments.any((segment) => segment.length > 1);

  Future<bool> _verifyRouteOwner() async {
    final verifyOwner = widget.verifyOwner;
    if (verifyOwner != null && !await verifyOwner()) return false;
    if (verifyOwner == null) return true;
    return (widget.store ?? RunStore.instance)
            .runById(run.id)
            ?.routeSegments
            .isNotEmpty ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final stats = _allStats();
    // The three pills already carry these, so the table below leaves them out.
    const inPills = {'Distance', 'Duration', 'Estimated elapsed', 'Avg pace'};
    final rest = [for (final s in stats) if (!inPills.contains(s.$1)) s];
    final background = NotelColors.palette.background;

    return Scaffold(
      backgroundColor: background,
      body: Stack(
        children: [
          if (_hasRoute)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: kRunMapWindow + MediaQuery.paddingOf(context).top + 72,
              child: RunRouteBackdrop(
                segments: run.routeSegments,
                provider: widget.routeMapProvider,
                verifyOwner: widget.verifyOwner == null ? null : _verifyRouteOwner,
              ),
            ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      background.withValues(alpha: 0.78),
                      background.withValues(alpha: 0.28),
                      background.withValues(alpha: 0.82),
                    ],
                    stops: const [0.0, 0.22, 0.52],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                // Opaque enough that the sheet scrolls away cleanly behind it.
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: background.withValues(alpha: 0.92),
                  ),
                  child: _topBar(context),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                    children: [
                      SizedBox(height: _hasRoute ? kRunMapWindow : 12),
                      _pills(),
                      const SizedBox(height: 14),
                      _splitsSection(),
                      if (rest.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        _statsTable(rest),
                      ],
                      const SizedBox(height: 22),
                      if (run.hrSeries.isEmpty)
                        Text(
                          kRunNoHeartRate,
                          style: TextStyle(
                              fontSize: 14, color: NotelColors.textSecondary),
                        )
                      else
                        RunHrChart(
                          samples: run.hrSeries,
                          startMs: run.startMs,
                          endMs: run.endMs,
                        ),
                      if (widget.healthOwner != null)
                        RunHealthContext(
                            startMs: run.startMs, owner: widget.healthOwner!),
                      if (_hasRoute)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () => unawaited(_removeRoute(context)),
                            child: const Text('Remove GPS route'),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    final subtitle = [
      run.title ?? run.typeLabel,
      formatRunDistance(run.distanceMeters),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Row(
        children: [
          // A real BackButton, in the round surface the rest of the bar uses.
          _roundSurface(
            child: BackButton(color: NotelColors.textPrimary),
          ),
          Expanded(
            child: Column(
              children: [
                Text(
                  formatRunDate(run.startMs),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5, color: NotelColors.textSecondary),
                ),
              ],
            ),
          ),
          _roundButton(
            icon: Icons.share,
            tooltip: 'Share activity',
            onPressed: () => unawaited(showRunSharePreview(
              context,
              stats: _allStats(),
              route: run.routeSegments,
              verifyOwner: widget.verifyOwner,
            )),
          ),
          const SizedBox(width: 6),
          _roundButton(
            icon: Icons.delete_outline,
            tooltip: 'Delete run',
            onPressed: () => unawaited(_onDelete(context)),
          ),
        ],
      ),
    );
  }

  Widget _roundSurface({required Widget child}) => Material(
        color: NotelColors.surface.withValues(alpha: 0.82),
        shape: CircleBorder(side: BorderSide(color: NotelColors.cardBorder)),
        clipBehavior: Clip.antiAlias,
        child: child,
      );

  Widget _roundButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) =>
      Tooltip(
        message: tooltip,
        child: Material(
          color: NotelColors.surface.withValues(alpha: 0.82),
          shape: CircleBorder(
            side: BorderSide(color: NotelColors.cardBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: IconButton(
            onPressed: onPressed,
            icon: Icon(icon, size: 20, color: NotelColors.textPrimary),
            tooltip: tooltip,
          ),
        ),
      );

  Widget _pills() {
    final pills = <(String, String)>[
      ('Distance', formatRunDistance(run.distanceMeters)),
      (
        run.elapsedEstimated ? 'Elapsed' : 'Time',
        formatRunDuration(run.elapsedSec)
      ),
      if (run.paceSecPerMile != null)
        ('Avg pace', formatRunPace(run.paceSecPerMile!)),
    ];
    return Row(
      children: [
        for (var i = 0; i < pills.length; i++) ...[
          if (i > 0) const SizedBox(width: 9),
          Expanded(
            child: _glass(
              radius: 20,
              padding: const EdgeInsets.fromLTRB(13, 11, 13, 13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pills[i].$1,
                    style: TextStyle(
                        fontSize: 11.5, color: NotelColors.textSecondary),
                  ),
                  const SizedBox(height: 5),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      pills[i].$2,
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _glass({
    required Widget child,
    double radius = 20,
    EdgeInsets padding = const EdgeInsets.all(14),
    bool accent = false,
  }) =>
      Container(
        padding: padding,
        decoration: BoxDecoration(
          color: NotelColors.surface.withValues(alpha: accent ? 0.95 : 0.84),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: accent
                ? NotelColors.primary.withValues(alpha: 0.45)
                : NotelColors.cardBorder,
          ),
        ),
        child: child,
      );

  Widget _splitsSection() {
    final splits = run.splits;
    if (splits.isEmpty) {
      return _glass(
        child: Text(
          kRunNoSplits,
          style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Row(
            children: [
              Text(
                'Splits',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                'per mile',
                style: TextStyle(
                    fontSize: 12, color: NotelColors.textSecondary),
              ),
            ],
          ),
        ),
        for (final split in splits) ...[
          _splitCard(split),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  String _splitLabel(RunSplit split) => split.isPartial()
      ? 'Last ${(split.distanceMeters / kRunSplitMeters).toStringAsFixed(2)} mi'
      : 'Mile ${split.index}';

  Widget _splitCard(RunSplit split) {
    final open = split.index == _expanded;
    final pace = split.paceSecPerMile;
    final paceText = pace == null ? '—' : formatRunPace(pace);
    return Semantics(
      button: true,
      label: '${_splitLabel(split)}, $paceText',
      child: InkWell(
        key: ValueKey('run-split-${split.index}'),
        borderRadius: BorderRadius.circular(open ? 24 : 20),
        onTap: () => setState(() => _expanded = open ? null : split.index),
        child: _glass(
          accent: open,
          radius: open ? 24 : 20,
          padding: EdgeInsets.fromLTRB(16, open ? 14 : 12, 16, open ? 15 : 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (open && split.index == _fastest) ...[
                          Text(
                            'Fastest mile',
                            style: TextStyle(
                                fontSize: 11.5,
                                color: NotelColors.textSecondary),
                          ),
                          const SizedBox(height: 2),
                        ],
                        Text(
                          _splitLabel(split),
                          style: TextStyle(
                            fontSize: open ? 19 : 15.5,
                            fontWeight: FontWeight.w600,
                            color: NotelColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    paceText,
                    style: TextStyle(
                      fontSize: open ? 26 : 16,
                      fontWeight: FontWeight.bold,
                      color: open
                          ? NotelColors.primaryText
                          : NotelColors.textPrimary,
                    ),
                  ),
                ],
              ),
              if (open) ...[
                const SizedBox(height: 14),
                Row(
                  children: [
                    _splitStat('Time', formatRunDuration(split.durationSec)),
                    _splitStat('Avg HR',
                        split.avgHrBpm == null ? '—' : '${split.avgHrBpm} bpm'),
                    _splitStat(
                      'Elev gain',
                      split.elevationGainM == null
                          ? '—'
                          : '${(split.elevationGainM! * 3.28084).round()} ft',
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _splitStat(String label, String value) => Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11, color: NotelColors.textSecondary),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: NotelColors.textPrimary,
              ),
            ),
          ],
        ),
      );


  Widget _statsTable(List<(String, String)> stats) => Container(
        decoration: BoxDecoration(
          color: NotelColors.surface.withValues(alpha: 0.84),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: NotelColors.cardBorder),
        ),
        child: Column(
          children: [
            for (var i = 0; i < stats.length; i++) ...[
              if (i > 0) Divider(height: 1, color: NotelColors.divider),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      stats[i].$1,
                      style: TextStyle(
                          fontSize: 14, color: NotelColors.textSecondary),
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
      );
}
