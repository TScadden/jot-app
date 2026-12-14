import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_file_picker.dart';
import 'package:tabs_lab/src/data/run_import_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/run_auto_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/run_detail_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Runs tool (Nov 29, 2026) — imported runs list + upload
/// (SPEC.md; copy is Juno JUNO-PRIVACY.md §D/§E VERBATIM).
///
/// Flow: pick (bytes) → parse → duplicate check → preview
/// (§D1) → confirm → import. Duplicate (§D2), malformed (§D3)
/// and unsupported (§D4) results are dialogs with Juno's exact
/// strings. No route/map surface exists anywhere in this tool
/// (Juno §F.1).

/// Juno §D1 — import preview title (verbatim).
const String kRunPreviewTitle = 'Import this run?';

/// Juno §D1 — import preview fixed body (verbatim; the file
/// name and summary lines render above it in the dialog).
const String kRunPreviewBody =
    'Tabs read this file on your device.\n'
    '\n'
    'Kept in Runs, on this device only:\n'
    '• Distance, duration, pace, and elevation gain calculated from the file\n'
    '• Average and maximum heart rate, when the file includes them\n'
    '• Heart rate over time, reduced to at most 512 points for the chart\n'
    '\n'
    'Not kept:\n'
    '• The GPS track and any latitude or longitude points. Tabs uses them only during import to calculate distance and elevation gain, then discards them.\n'
    '• The original file. Tabs does not upload or store the file.\n'
    '\n'
    'Tabs also adds a History entry for this run with its distance, duration, pace, and heart rate averages. That entry follows the same rules as your other log entries, including sharing and connected AI apps if you have turned those on for log entries.';

/// Juno §D2 — duplicate dialog copy (verbatim).
const String kRunDuplicateTitle = 'Already imported';
const String kRunDuplicateBody =
    'This run was already imported. No new run or History entry was added.';

/// Juno §E — empty state (verbatim).
const String kRunsEmptyState =
    'No runs imported yet. Upload a GPX or TCX file to see a run here.';

/// Runs Auto — empty state when Health Connect exercise read is granted.
/// PROPOSED copy — Juno rules finally before the sign.
const String kRunsEmptyStateWithAuto =
    'No runs yet. Upload a GPX or TCX file to see a run here. Runs and walks from Health Connect appear here on their own.';

/// Juno §E — upload action label (verbatim).
const String kRunUploadLabel = 'Upload run file';

class RunsToolScreen extends StatefulWidget {
  final RunStore? store;
  final RunImportService? service;
  final RunFilePicker? picker;
  final WorkoutSyncStore? syncStore;
  final Future<bool> Function()? exerciseGrantedProbe;

  const RunsToolScreen({
    super.key,
    this.store,
    this.service,
    this.picker,
    this.syncStore,
    this.exerciseGrantedProbe,
  });

  @override
  State<RunsToolScreen> createState() => _RunsToolScreenState();
}

Future<bool> _defaultExerciseGranted() async {
  try {
    final hc = HealthConnectService();
    final probe = await hc.probeAvailability();
    if (!probe.serviceAvailable || !probe.grantKnown) return false;
    return (await hc.getGrantedPermissions()).contains(kReadExercisePermission);
  } catch (_) {
    return false;
  }
}

class _RunsToolScreenState extends State<RunsToolScreen> {
  late RunStore _store;
  late RunImportService _service;
  late RunFilePicker _picker;
  late WorkoutSyncStore _syncStore;
  List<RunsListRow> _rows = const [];
  bool _autoPossible = false;
  bool _loaded = false;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _store = widget.store ?? RunStore.instance;
    _service = widget.service ?? RunImportService.instance;
    _picker = widget.picker ?? RunFilePicker();
    _syncStore = widget.syncStore ?? WorkoutSyncStore.instance;
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant RunsToolScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final storesChanged =
        widget.store != oldWidget.store || widget.syncStore != oldWidget.syncStore;
    if (storesChanged ||
        widget.service != oldWidget.service ||
        widget.picker != oldWidget.picker ||
        widget.exerciseGrantedProbe != oldWidget.exerciseGrantedProbe) {
      _store = widget.store ?? RunStore.instance;
      _service = widget.service ?? RunImportService.instance;
      _picker = widget.picker ?? RunFilePicker();
      _syncStore = widget.syncStore ?? WorkoutSyncStore.instance;
      unawaited(_load());
      if (storesChanged) {
        final route = ModalRoute.of(context);
        if (route != null && !route.isCurrent) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Navigator.of(context).popUntil((r) => r == route);
          });
        }
      }
    }
  }

  Future<void> _load() async {
    await _store.warmFromDisk();
    if (_syncStore.isWarmed) {
      await _syncStore.warmFromDisk();
    } else {
      unawaited(_warmSyncStoreAndRefresh());
    }
    final rows = mergeRunsList(
      records: _store.runs,
      links: _syncStore.links,
      summaries: _syncStore.summaries,
    );
    var autoPossible = false;
    if (rows.isEmpty) {
      if (widget.exerciseGrantedProbe != null) {
        try {
          autoPossible = await widget.exerciseGrantedProbe!();
        } catch (_) {
          autoPossible = false;
        }
      } else {
        unawaited(_probeExerciseGrantedAndRefresh());
      }
    }
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _autoPossible = autoPossible;
      _loaded = true;
    });
  }

  Future<void> _warmSyncStoreAndRefresh() async {
    await _syncStore.warmFromDisk();
    if (!mounted) return;
    final rows = mergeRunsList(
      records: _store.runs,
      links: _syncStore.links,
      summaries: _syncStore.summaries,
    );
    setState(() {
      _rows = rows;
      _loaded = true;
    });
    if (rows.isEmpty) {
      unawaited(_probeExerciseGrantedAndRefresh());
    }
  }

  Future<void> _probeExerciseGrantedAndRefresh() async {
    final granted = await _defaultExerciseGranted();
    if (!mounted || _rows.isNotEmpty || _autoPossible == granted) return;
    setState(() {
      _autoPossible = granted;
    });
  }

  Future<void> _onUpload() async {
    if (_picking) return;
    _picking = true;
    try {
      final PickedRunFile? picked;
      try {
        picked = await _picker.pickRunFile();
      } on RunPickException catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              duration: kAppSnackBarDuration,
              content:
                  Text(e.message ?? "Couldn't read this file. Please try a different file.")),
        );
        return;
      }
      if (picked == null || !mounted) return;
      final result = parseRunFile(bytes: picked.bytes, fileName: picked.name);
      if (!mounted) return;
      switch (result) {
        case RunParseFailure(:final title, :final body):
          await _showInfoDialog(title: title, body: body);
        case RunParseSuccess(:final run):
          await _previewAndImport(run);
      }
    } finally {
      _picking = false;
    }
  }

  Future<void> _previewAndImport(ParsedRun run) async {
    if (_service.findDuplicate(run) != null) {
      await _showInfoDialog(
          title: kRunDuplicateTitle, body: kRunDuplicateBody);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => RunImportPreviewDialog(run: run),
    );
    if (confirmed != true || !mounted) return;
    final outcome = await _service.importParsed(run);
    if (!mounted) return;
    switch (outcome) {
      case RunImportDuplicate():
        await _showInfoDialog(
            title: kRunDuplicateTitle, body: kRunDuplicateBody);
      case RunImportFailure():
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't import this run — try again.")),
        );
      case RunImportCreated() || RunImportAdopted():
        await _load();
    }
  }

  Future<void> _showInfoDialog({
    required String title,
    required String body,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          title,
          style: TextStyle(color: NotelColors.textPrimary),
        ),
        content: Text(
          body,
          style: TextStyle(color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _openDetail(RunRecord record) async {
    final snapshot = await Navigator.of(context).push<RunDeleteSnapshot>(
      MaterialPageRoute(
        builder: (_) => RunDetailScreen(
          run: record,
          store: _store,
          service: _service,
        ),
      ),
    );
    if (!mounted) return;
    await _load();
    if (!mounted || snapshot == null) return;
    // Juno §D5 — post-delete snackbar; Undo restores BOTH the
    // run record and the linked History entry.
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: kAppSnackBarDuration,
        persist: false,
        content: const Text('Run deleted'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => unawaited(_undoDelete(snapshot)),
        ),
      ),
    );
  }

  Future<void> _openAutoDetail(WorkoutSessionSummary summary) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RunAutoDetailScreen(summary: summary),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _undoDelete(RunDeleteSnapshot snapshot) async {
    final ok = await _service.undoDelete(snapshot);
    if (!mounted) return;
    if (ok) {
      await _load();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't undo that delete — try again.")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          'Runs',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _picking ? null : () => unawaited(_onUpload()),
                style: ElevatedButton.styleFrom(
                  backgroundColor: NotelColors.primary,
                  foregroundColor: NotelColors.onPrimary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                icon: const Icon(Icons.upload_file, size: 20),
                label: const Text(
                  kRunUploadLabel,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ),
          Expanded(
            child: !_loaded
                ? const SizedBox.shrink()
                : _rows.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(
                            _autoPossible
                                ? kRunsEmptyStateWithAuto
                                : kRunsEmptyState,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                        itemCount: _rows.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: 10),
                        itemBuilder: (context, i) => switch (_rows[i]) {
                          FileRunsRow(:final record) =>
                            _RunRow(record: record, onTap: _openDetail),
                          AutoRunsRow(:final summary) => _AutoRunRow(
                              summary: summary,
                              onTap: _openAutoDetail,
                            ),
                          _ => const SizedBox.shrink(),
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

/// One list row: distance steps up to the primary line (15sp
/// bold); the date drops to the secondary line with duration,
/// pace, avg HR when present — factual fields only, in Juno §E
/// order. (UXPeak fix, Nov 29, 2026: the row promotes what the
/// run was over when it happened. Rows only — the detail screen
/// is unchanged.)
class _RunRow extends StatelessWidget {
  final RunRecord record;
  final void Function(RunRecord record) onTap;

  const _RunRow({required this.record, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      formatRunDate(record.startMs),
      formatRunDuration(record.elapsedSec),
      if (record.paceSecPerMile != null)
        formatRunPace(record.paceSecPerMile!),
      if (record.avgHrBpm != null) 'avg HR ${record.avgHrBpm}',
    ];
    return Material(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => onTap(record),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: NotelColors.cardBorder),
          ),
          child: Row(
            children: [
              Icon(Icons.directions_run,
                  size: 22, color: NotelColors.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatRunDistance(record.distanceMeters),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      parts.join(' · '),
                      style: TextStyle(
                        fontSize: 12,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: _SourceChip(kRunSourceFileChip),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right,
                  size: 20, color: NotelColors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _AutoRunRow extends StatelessWidget {
  final WorkoutSessionSummary summary;
  final void Function(WorkoutSessionSummary summary) onTap;

  const _AutoRunRow({required this.summary, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final durationSec = ((summary.endMs - summary.startMs) / 1000).round();
    final parts = <String>[
      formatRunDate(summary.startMs),
      formatRunDuration(durationSec),
      if (summary.hrAvg != null) 'avg HR ${summary.hrAvg}',
    ];
    return Material(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => onTap(summary),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: NotelColors.cardBorder),
          ),
          child: Row(
            children: [
              Icon(
                summary.exerciseType == 79
                    ? Icons.directions_walk
                    : Icons.directions_run,
                size: 22,
                color: NotelColors.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      workoutExerciseTypeLabel(summary.exerciseType),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      parts.join(' · '),
                      style: TextStyle(
                        fontSize: 12,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: _SourceChip(kRunSourceHealthConnectChip),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right,
                  size: 20, color: NotelColors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceChip extends StatelessWidget {
  final String label;

  const _SourceChip(this.label);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          color: NotelColors.textSecondary,
        ),
      ),
    );
  }
}

/// Juno §D1 — the import preview dialog (verbatim copy; the
/// summary line is built from the parsed run).
class RunImportPreviewDialog extends StatelessWidget {
  final ParsedRun run;

  const RunImportPreviewDialog({super.key, required this.run});

  @override
  Widget build(BuildContext context) {
    final summary =
        '${formatRunDate(run.startMs)} · ${formatRunDistance(run.distanceMeters)} · ${formatRunDuration(run.elapsedSec)}';
    return AlertDialog(
      backgroundColor: NotelColors.surface,
      title: Text(
        kRunPreviewTitle,
        style: TextStyle(color: NotelColors.textPrimary),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              run.fileName,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              summary,
              style: TextStyle(
                fontSize: 13,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              kRunPreviewBody,
              style: TextStyle(
                fontSize: 13,
                color: NotelColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Import run'),
        ),
      ],
    );
  }
}
