import 'dart:async';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/features/tools/runs_dashboard.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';
import 'package:tabs_lab/src/data/run_file_picker.dart';
import 'package:tabs_lab/src/data/run_import_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/run_auto_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/run_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/run_heat_map_screen.dart';
import 'package:tabs_lab/src/features/tools/run_offline_map_dialog.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Runs dashboard: cached activity history, optional connected workout sync,
/// device-only file imports and explicitly retained GPS routes.

const String kRunPreviewTitle = 'Import this run?';

/// Import summary and privacy disclosure before the user confirms.
const String kRunPreviewBody =
    'Tabs reads the file on this device. The original file is not uploaded or stored.\n\n'
    'Runs keeps recorded distance, time, pace, elevation and available heart-rate readings on this device. '
    'The GPS route is discarded unless you choose to keep it privately below.\n\n'
    'A linked History entry includes activity metrics but never GPS coordinates. Your existing History sharing and connected AI settings apply to that entry.';

/// Juno §D2 — duplicate dialog copy (verbatim).
const String kRunDuplicateTitle = 'Already imported';
const String kRunDuplicateBody =
    'This run was already imported. No new run or History entry was added.';

/// Juno §E — empty state (verbatim).
const String kRunsEmptyState =
    'No activities yet. Connect workouts or import a run file to get started.';

/// Runs Auto — empty state when Health Connect exercise read is granted.
/// PROPOSED copy — Juno rules finally before the sign.
const String kRunsEmptyStateWithAuto =
    'No activities found yet. Connected runs and walks will appear after syncing.';

/// Juno §E — upload action label (verbatim).
const String kRunUploadLabel = 'Import run file';

class RunsToolScreen extends StatefulWidget {
  final RunStore? store;
  final RunBasemapProvider? basemapProvider;
  final RunImportService? service;
  final RunFilePicker? picker;
  final WorkoutSyncStore? syncStore;
  final Future<bool> Function()? exerciseGrantedProbe;
  final Future<WorkoutConnectionStatus> Function()? connectionProbe;
  final Future<WorkoutConnectionStatus> Function()? requestConnection;
  final Future<bool> Function()? refreshWorkouts;
  final DateTime Function()? now;
  final Future<RunParseResult> Function({required List<int> bytes, required String fileName})? parseFile;

  const RunsToolScreen({
    super.key,
    this.store,
    this.basemapProvider,
    this.service,
    this.picker,
    this.syncStore,
    this.exerciseGrantedProbe,
    this.connectionProbe,
    this.requestConnection,
    this.refreshWorkouts,
    this.now,
    this.parseFile,
  });

  @override
  State<RunsToolScreen> createState() => _RunsToolScreenState();
}

class _RunsToolScreenState extends State<RunsToolScreen> with WidgetsBindingObserver {
  late final RunStore _store;
  late final RunImportService _service;
  late final RunFilePicker _picker;
  late final WorkoutSyncStore _syncStore;
  List<RunsListRow> _rows = const [];
  WorkoutConnectionStatus _connection = WorkoutConnectionStatus.unknown;
  bool _loaded = false;
  bool _picking = false;
  bool _refreshing = false;
  Future<void>? _refreshFlight;
  int _loadRequest = 0;
  bool _refreshFailed = false;
  bool _filterWalks = false;
  String? _owner;
  PatternsCacheEpoch? _epoch;
  DateTime? _lastAttempt;

  // Injected stores are deterministic widget fixtures; production always
  // verifies the signed-in owner before warming or displaying private data.
  bool get _fixture => widget.store != null || widget.syncStore != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _store = widget.store ?? RunStore.instance;
    _service = widget.service ?? RunImportService.instance;
    _picker = widget.picker ?? RunFilePicker();
    _syncStore = widget.syncStore ?? WorkoutSyncStore.instance;
    if (!_fixture) WorkoutSyncService.instance.changes.addListener(_workoutsChanged);
    unawaited(_start());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!_fixture) WorkoutSyncService.instance.changes.removeListener(_workoutsChanged);
    super.dispose();
  }

  void _workoutsChanged() {
    if (mounted && !_refreshing) unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_fixture && !_picking) {
      unawaited(_start());
    }
  }

  Future<PatternsCacheEpoch?> _currentEpoch() async {
    if (_fixture) {
      final owner = _store.ownerEmail ?? _syncStore.ownerEmail;
      return owner == null ? null : (owner: owner, generation: 0);
    }
    try {
      return await PatternsCacheSession.capture();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _isCurrentOwner([PatternsCacheEpoch? expected]) async {
    final epoch = await _currentEpoch();
    return mounted && epoch != null && epoch == (expected ?? _epoch);
  }

  Future<void> _start() async {
    final epoch = await _currentEpoch();
    if (!mounted) return;
    if (epoch != _epoch) {
      setState(() {
        _epoch = epoch;
        _owner = epoch?.owner;
        _rows = const [];
        _loaded = false;
        _connection = WorkoutConnectionStatus.unknown;
        _lastAttempt = null;
      });
    }
    await _load();
    if (!mounted) return;
    await _refresh();
  }

  Future<void> _load() async {
    final request = ++_loadRequest;
    final owner = _owner;
    final epoch = _epoch;
    if (owner == null) {
      if (mounted) setState(() { _rows = const []; _loaded = true; });
      return;
    }
    await _store.warmFromDisk(currentEmail: owner);
    if (!await _isCurrentOwner(epoch) || request != _loadRequest) return;
    if (_store.ownerEmail == owner && !_loaded && mounted) {
      setState(() {
        _rows = mergeRunsList(records: _runsWithoutGps(_store.runs), links: const {}, summaries: const {});
        _loaded = true;
      });
    }
    await _syncStore.warmFromDisk(currentEmail: owner);
    if (!await _isCurrentOwner(epoch) || request != _loadRequest) return;
    if (_store.ownerEmail != owner) {
      if (mounted) setState(() { _rows = const []; _loaded = true; });
      return;
    }
    final syncRevision = _syncStore.snapshotRevision;
    final snapshot = (
      records: _runsWithoutGps(_store.runs),
      links: _syncStore.ownerEmail == owner ? _syncStore.links : const <String, WorkoutLink>{},
      summaries: _syncStore.ownerEmail == owner ? _syncStore.summaries
          : const <String, WorkoutSessionSummary>{},
    );
    final rows = snapshot.records.length + snapshot.links.length >= 64
        ? await compute(_mergeCachedRuns, snapshot)
        : _mergeCachedRuns(snapshot);
    if (!await _isCurrentOwner(epoch) || request != _loadRequest) return;
    if (syncRevision != _syncStore.snapshotRevision ||
        rows.any((row) => row is FileRunsRow && _store.runById(row.record.id) == null)) {
      // Do not paint an isolate's old snapshot over a committed deletion.
      unawaited(_load());
      return;
    }
    setState(() { _rows = rows; _loaded = true; });
  }

  Future<WorkoutConnectionStatus> _probe() async {
    if (widget.connectionProbe != null) return widget.connectionProbe!();
    if (widget.exerciseGrantedProbe != null) {
      return await widget.exerciseGrantedProbe!()
          ? WorkoutConnectionStatus.connected : WorkoutConnectionStatus.permissionNeeded;
    }
    if (_fixture) return WorkoutConnectionStatus.unavailable;
    return WorkoutSyncService.instance.connectionStatus();
  }

  Future<void> _refresh({bool force = false, bool request = false}) {
    final existing = _refreshFlight;
    if (existing != null) return existing;
    late final Future<void> flight;
    flight = _performRefresh(force: force, request: request).whenComplete(() {
      if (identical(_refreshFlight, flight)) _refreshFlight = null;
    });
    _refreshFlight = flight;
    return flight;
  }

  Future<void> _performRefresh({required bool force, required bool request}) async {
    if (!await _isCurrentOwner() || !mounted) return;
    final epoch = _epoch;
    if (request) {
      final consent = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: const Text('Connect workout data?'),
        content: const Text('Tabs can read exercise sessions, recorded distance and elevation when you allow access in Health Connect. Activity summaries may appear in synced History logs; GPS routes are separate and only opened when you choose a workout. You can revoke access at any time.'),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue'))],
      ));
      if (consent != true || !await _isCurrentOwner(epoch) || !mounted) return;
    }
    final now = widget.now?.call() ?? DateTime.now();
    // Reopening the screen paints the saved data and refreshes only when due.
    if (!force && !request && _lastAttempt != null &&
        now.difference(_lastAttempt!) < const Duration(minutes: 2)) {
      return;
    }
    if (_refreshing || !mounted) return;
    setState(() { _refreshing = true; _refreshFailed = false; });
    _lastAttempt = now;
    try {
      final status = request
          ? await (widget.requestConnection?.call() ?? WorkoutSyncService.instance.requestWorkoutPermissions())
          : await _probe();
      if (!await _isCurrentOwner(epoch)) return;
      setState(() => _connection = status);
      if (status == WorkoutConnectionStatus.connected) {
        final last = _syncStore.lastSyncMs;
        final age = last == null ? null : now.millisecondsSinceEpoch - last;
        if (!_fixture && !force && !request && age != null && age >= 0 &&
            age < const Duration(minutes: 2).inMilliseconds) {
          return; // Cache-first reopen; manual Refresh can still ask now.
        }
        final ok = widget.refreshWorkouts != null
          ? await widget.refreshWorkouts!()
          : _fixture ? true : await WorkoutSyncService.instance.refreshRuns();
        if (!await _isCurrentOwner(epoch)) return;
        await _load();
        if (mounted) setState(() => _refreshFailed = !ok);
      }
    } catch (_) {
      if (mounted) setState(() => _refreshFailed = true);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _onUpload() async {
    if (_picking || !await _isCurrentOwner() || !mounted) return;
    final epoch = _epoch;
    setState(() => _picking = true);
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
      final result = await (widget.parseFile ?? parseRunFileInBackground)(bytes: picked.bytes, fileName: picked.name);
      if (!mounted) return;
      switch (result) {
        case RunParseFailure(:final title, :final body):
          await _showInfoDialog(title: title, body: body);
        case RunParseSuccess(:final run):
          if (await _isCurrentOwner(epoch)) {
            await _previewAndImport(run, epoch);
          }
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _previewAndImport(ParsedRun run, PatternsCacheEpoch? epoch) async {
    if (_service.findDuplicate(run) != null) {
      await _showInfoDialog(
          title: kRunDuplicateTitle, body: kRunDuplicateBody);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => RunImportPreviewDialog(run: run),
    );
    // null = cancel, false = import without GPS, true = explicitly retain GPS.
    if (confirmed == null || !await _isCurrentOwner(epoch)) return;
    final outcome = await _service.importParsed(run, keepRoute: confirmed);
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

  Future<void> _openHeatMap() async {
    final epoch = _epoch;
    final owner = epoch?.owner;
    if (owner == null || !await _isCurrentOwner(epoch) || !mounted) return;
    if (_store.ownerEmail != owner || !_store.canAccessRoutes) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => RunHeatMapScreen(
        store: _store,
        owner: owner,
        verifyOwner: () => _isCurrentOwner(epoch),
        now: widget.now ?? DateTime.now,
        basemapProvider: widget.basemapProvider ?? LocalRunBasemapProvider.instance,
        manageBasemap: widget.basemapProvider == null ? manageOfflineRunMap : null,
      )),
    );
  }

  Future<void> _openDetail(RunRecord record) async {
    final epoch = _epoch;
    if (!await _isCurrentOwner(epoch) || !mounted) return;
    final currentRun = _store.runById(record.id);
    if (currentRun == null) return;
    final snapshot = await Navigator.of(context).push<RunDeleteSnapshot>(
      MaterialPageRoute(
        builder: (_) => RunDetailScreen(
          run: currentRun,
          store: _store,
          service: _service,
          verifyOwner: () => _isCurrentOwner(epoch),
          healthOwner: _fixture ? null : epoch?.owner,
        ),
      ),
    );
    if (!await _isCurrentOwner(epoch)) return;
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
          onPressed: () => unawaited(_undoDelete(snapshot, epoch)),
        ),
      ),
    );
  }

  Future<void> _openAutoDetail(WorkoutSessionSummary summary) async {
    final epoch = _epoch;
    if (!await _isCurrentOwner(epoch) || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RunAutoDetailScreen(summary: summary,
          verifyOwner: () => _isCurrentOwner(epoch),
          healthOwner: _fixture ? null : epoch?.owner,
          canRequestRoute: _connection == WorkoutConnectionStatus.connected && !_fixture),
      ),
    );
    if (!mounted) return;
    await _load();
  }

  Future<void> _undoDelete(RunDeleteSnapshot snapshot, PatternsCacheEpoch? epoch) async {
    if (!await _isCurrentOwner(epoch)) return;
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

  bool _walk(RunsListRow row) => switch (row) {
    FileRunsRow(:final record) => !record.typeLabel.toLowerCase().contains('run'),
    AutoRunsRow(:final summary) => summary.exerciseType == 79,
    _ => false,
  };

  bool get _coverageIncomplete {
    if (_refreshing || _refreshFailed) return true;
    if (_connection != WorkoutConnectionStatus.connected) return false;
    final run = _syncStore.lastRun;
    if (run == null && _fixture) return false;
    return run == null || run.stage != 'done' || run.historyAccess != true ||
        run.recentFallback || run.readPartial;
  }

  String get _workoutConnectionDescription {
    if (_refreshFailed) return 'Couldn’t refresh. Showing saved activities.';
    if (_refreshing) return 'Syncing workouts. You can still open saved activities.';
    final run = _syncStore.lastRun;
    if (run?.historyAccess == false || run?.recentFallback == true) {
      return 'Showing runs and walks shared with Tabs. Health Connect may limit older activity.';
    }
    if (run?.readPartial == true) return 'Some workout details couldn’t be loaded.';
    return 'Runs and walks from Health Connect';
  }

  Widget _connectionCard() {
    final (icon, title, subtitle, action) = switch (_connection) {
      WorkoutConnectionStatus.connected => (
        Icons.check_circle_outline, 'Workouts connected',
        _workoutConnectionDescription,
        'Refresh'),
      WorkoutConnectionStatus.permissionNeeded => (
        Icons.link, 'Connect workouts', 'Allow exercise access to sync runs and walks.', 'Connect'),
      WorkoutConnectionStatus.unavailable => (
        Icons.link_off, 'Workout connection unavailable', 'You can still import run files.', 'Retry'),
      WorkoutConnectionStatus.unknown => (
        Icons.sync, 'Workout connection', _refreshing ? 'Checking connection…' : 'Check connection status.', 'Retry'),
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16), border: Border.all(color: NotelColors.cardBorder)),
      child: Row(children: [
        Icon(icon, size: 22, color: NotelColors.primary),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(color: NotelColors.textPrimary, fontWeight: FontWeight.bold)),
          Text(subtitle, style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        ])),
        if (_refreshing)
          const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
        else TextButton(onPressed: () => unawaited(_refresh(force: true,
          request: _connection == WorkoutConnectionStatus.permissionNeeded)), child: Text(action)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filterWalks ? _rows.where((row) => !_walk(row)).toList() : _rows;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text('Runs', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: NotelColors.textPrimary)),
        actions: [
          if (_connection == WorkoutConnectionStatus.connected)
            IconButton(onPressed: _refreshing ? null : () => unawaited(_refresh(force: true, request: true)),
              tooltip: 'Manage workout permissions', icon: const Icon(Icons.settings_outlined)),
          IconButton(onPressed: _refreshing ? null : () => unawaited(_refresh(force: true)),
            tooltip: 'Refresh workouts', icon: const Icon(Icons.refresh)),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _refresh(force: true),
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: visible.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _connectionCard(),
                const SizedBox(height: 12),
                if (_loaded && _rows.isNotEmpty) ...[
                  RunsDashboard(
                    summary: RunsWeekSummary.fromRows(_rows, widget.now?.call() ?? DateTime.now()),
                    coverageIncomplete: _coverageIncomplete,
                  ),
                  const SizedBox(height: 12),
                ],
                OutlinedButton.icon(
                  onPressed: _picking ? null : () => unawaited(_onUpload()),
                  icon: const Icon(Icons.upload_file),
                  label: Text(_picking ? 'Reading run file…' : kRunUploadLabel),
                ),
                Padding(padding: const EdgeInsets.only(top: 4), child: Text('GPX · TCX · FIT', textAlign: TextAlign.center,
                  style: TextStyle(color: NotelColors.textSecondary, fontSize: 11))),
                if (_loaded && _owner != null && _store.canAccessRoutes)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: OutlinedButton.icon(
                      key: const ValueKey('runs_personal_heat_map'),
                      onPressed: () => unawaited(_openHeatMap()),
                      icon: const Icon(Icons.map_outlined),
                      label: const Text('Personal heat map'),
                    ),
                  ),
                const SizedBox(height: 16),
                if (_loaded && _rows.isNotEmpty)
                  Row(children: [
                    Expanded(child: Text('Recent activities', style: TextStyle(color: NotelColors.textPrimary,
                      fontSize: 17, fontWeight: FontWeight.bold))),
                    FilterChip(label: const Text('Runs only'), selected: _filterWalks,
                      onSelected: (value) => setState(() => _filterWalks = value)),
                  ]),
                if (!_loaded)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                else if (visible.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
                    child: Column(children: [
                      Icon(Icons.directions_run, size: 40, color: NotelColors.textSecondary),
                      const SizedBox(height: 12),
                      Text(_coverageIncomplete
                        ? (_rows.isNotEmpty ? 'No saved runs in this filter.' : 'No saved runs or walks to show yet.')
                        : _rows.isNotEmpty ? 'No running activities within this filter.'
                        : _connection == WorkoutConnectionStatus.connected ? kRunsEmptyStateWithAuto : kRunsEmptyState,
                        textAlign: TextAlign.center, style: TextStyle(color: NotelColors.textSecondary, fontSize: 14)),
                    ]),
                  ),
                const SizedBox(height: 8),
              ],
              );
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: switch (visible[i - 1]) {
                FileRunsRow(:final record) => _RunRow(record: record, onTap: _openDetail),
                AutoRunsRow(:final format, :final dedupKey, :final summary) =>
                  _AutoRunRow(key: ValueKey((format, dedupKey)), summary: summary, onTap: _openAutoDetail),
                _ => const SizedBox.shrink(),
              },
            );
          },
        ),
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
      record.elapsedEstimated ? 'Est. ${formatRunDuration(record.elapsedSec)}' : formatRunDuration(record.elapsedSec),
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

  const _AutoRunRow({super.key, required this.summary, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final durationSec = ((summary.endMs - summary.startMs) / 1000).round();
    final parts = <String>[
      formatRunDate(summary.startMs),
      formatRunDuration(durationSec),
      if (summary.distanceMeters != null) workoutExerciseTypeLabel(summary.exerciseType),
      if (summary.paceSecPerMile != null) '${formatRunPace(summary.paceSecPerMile!)} elapsed',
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
                      summary.distanceMeters != null ? formatRunDistance(summary.distanceMeters!) : workoutExerciseTypeLabel(summary.exerciseType),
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
                    if (summary.distanceMeters == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(workoutDistanceUnavailableLabel(summary.distanceStatus),
                          style: TextStyle(fontSize: 11, color: NotelColors.textSecondary)),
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

/// Private route retention is opt-in for each file.
class RunImportPreviewDialog extends StatefulWidget {
  final ParsedRun run;
  const RunImportPreviewDialog({super.key, required this.run});

  @override
  State<RunImportPreviewDialog> createState() => _RunImportPreviewDialogState();
}

class _RunImportPreviewDialogState extends State<RunImportPreviewDialog> {
  bool _keepRoute = false;
  @override
  Widget build(BuildContext context) {
    final run = widget.run;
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
            if (run.routeSegments.any((segment) => segment.length > 1))
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _keepRoute,
                title: const Text('Keep GPS route on this device'),
                subtitle: const Text('Location is never synced or automatically shared.'),
                onChanged: (value) => setState(() => _keepRoute = value == true),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_keepRoute),
          child: const Text('Import run'),
        ),
      ],
    );
  }
}

List<RunsListRow> _mergeCachedRuns(({
  List<RunRecord> records,
  Map<String, WorkoutLink> links,
  Map<String, WorkoutSessionSummary> summaries,
}) input) =>
    mergeRunsList(records: input.records, links: input.links, summaries: input.summaries);

List<RunRecord> _runsWithoutGps(List<RunRecord> records) => [
  for (final record in records)
    record.routeSegments.isEmpty ? record : record.copyWith(routeSegments: const []),
];
