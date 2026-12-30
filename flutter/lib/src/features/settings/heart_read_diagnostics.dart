import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Developer Terminal "Heart read diagnostics" card (R1,
/// Dec 3, 2026 — the intraday heart-read diagnosis package's
/// diagnostic build).
///
/// Placement fence — identical to the WorkoutSyncDiagnosticsCard's:
/// this card renders ONLY when the caller gates it on the
/// signed-in account's pulled `dev_access` flag (the Developer
/// Terminal's debug page).
///
/// Why it exists: the decisive evidence for the Dec 3 intraday
/// fault (empty spike data while aggregates land) is already
/// persisted on device — `HealthHistoryStore.lastCaptureDiagnostics`
/// (`heartRead` + `spikeSummary` entries) and
/// `HcCoverageStore.lastPass` — but no shipped UI rendered any of
/// it. This card surfaces those records, plus a one-tap A–D probe
/// that runs four bounded reads IN SEQUENCE and prints each
/// outcome on the card. COUNTS AND CODES ONLY — no health values,
/// no exception messages ever appear here (Juno §3.2): the probe
/// prints sample counts, error/partial codes, the exception
/// CLASS carried in the outcome's details, and elapsed ms. The
/// step-A aggregate control prints only ok/failed + code and
/// discards the aggregate values it read.
///
/// HOTFIX wear-push-spikes (Dec 10, 2026): the card also renders
/// the wear companion push's last recorded outcome (the
/// `wearPush` diagnostics entry — source phrase, spike count,
/// time; Juno-ruled lines in HOTFIX-JUNO-RULING), so the push's
/// formerly silent failure branches are convictable from this
/// card.
class HeartReadDiagnosticsCard extends StatefulWidget {
  final HealthHistoryStore? historyStore;
  final HcCoverageStore? coverageStore;
  final HealthConnectService? healthConnectService;

  /// Injectable clock for tests; production reads DateTime.now.
  final DateTime Function()? clock;

  const HeartReadDiagnosticsCard({
    super.key,
    this.historyStore,
    this.coverageStore,
    this.healthConnectService,
    this.clock,
  });

  /// Ship marker (AC-9): the executed literal the shipped-binary
  /// grep requires in both AABs.
  static const String buildMarker = 'heart_read_diagnostics_v1';

  HealthHistoryStore get _history =>
      historyStore ?? HealthHistoryStore.instance;
  HcCoverageStore get _coverage => coverageStore ?? HcCoverageStore.instance;
  HealthConnectService get _service =>
      healthConnectService ?? HealthConnectService();

  @override
  State<HeartReadDiagnosticsCard> createState() =>
      _HeartReadDiagnosticsCardState();
}

class _HeartReadDiagnosticsCardState
    extends State<HeartReadDiagnosticsCard> {
  bool _loading = false;
  bool _probing = false;
  List<String> _probeLines = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  /// Read-only surface: unbound warms just load the blobs as-is
  /// so the last recorded outcomes can render.
  ///
  /// HOTFIX wear-push-spikes-regression (Dec 11, 2026): the warm
  /// alone is not enough for the wear-push record — a warm is a
  /// no-op once the store stands warmed, so a push recorded by
  /// the BACKGROUND isolate after this process warmed never
  /// reached the card (FOUNDER-SPIKES-WATCHSIDE §1). The refresh
  /// therefore also adopts the on-disk wear-push outcome, so the
  /// card renders the true last push from any isolate.
  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      await widget._history.warmFromDisk();
      await widget._history.adoptWearPushOutcomeFromDisk();
      await widget._coverage.warmFromDisk();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  DateTime get _now => widget.clock?.call() ?? DateTime.now();

  List<Widget> _captureRunLines(CaptureDiagnostic? entry, TextStyle style) {
    if (entry == null) {
      return [Text('Last capture: no record yet', style: style)];
    }
    return [
      Text('Last capture at: ${_time(entry.atMs)}', style: style),
      const SizedBox(height: 4),
      Text(
        'Last capture: ${entry.errorCode ?? 'unknown'} '
        'at ${entry.partialCode ?? 'unknown'} '
        '(${entry.captureCode ?? '?'}, ${((entry.elapsedMs ?? 0) / 1000).round()}s)',
        style: style,
      ),
    ];
  }

  List<Widget> _serverSendLines(CaptureDiagnostic? entry, TextStyle style) {
    if (entry == null) {
      return [Text('Server send: no record yet', style: style)];
    }
    return [
      Text('Server send at: ${_time(entry.atMs)}', style: style),
      const SizedBox(height: 4),
      Text(
        'Server send result: ${entry.errorCode ?? 'unknown'} '
        '(${entry.sampleCount ?? 0} days)',
        style: style,
      ),
      if (entry.partialCode != null) ...[
        const SizedBox(height: 4),
        Text('Server refused: ${entry.partialCode}', style: style),
      ],
    ];
  }

  List<Widget> _watchRefreshLines(CaptureDiagnostic? entry, TextStyle style) {
    if (entry == null) {
      return [Text('Watch refresh: no record yet', style: style)];
    }
    return [
      Text('Watch refresh at: ${_time(entry.atMs)}', style: style),
      const SizedBox(height: 4),
      Text(
        'Watch refresh: ${entry.errorCode ?? 'unknown'} '
        'capture=${entry.captureCode ?? 'none'} '
        'post=${entry.postCode ?? 'none'}',
        style: style,
      ),
    ];
  }

  /// The Juno-ruled plain phrase for a recorded watch-push
  /// outcome code (HOTFIX-JUNO-RULING, Dec 10, 2026; the
  /// `none-regression` phrase from HOTFIX2-JUNO-RULING,
  /// Dec 11, 2026). An unrecognized code renders as itself —
  /// this card is a developer surface, and a future code must
  /// stay visible rather than collapse into a wrong phrase.
  static String _wearPushSourcePhrase(String? code) => switch (code) {
        wearPushOutcomeDetail => 'detail bundle',
        wearPushOutcomeSeries => 'day series',
        wearPushOutcomeCapture => 'capture walk',
        wearPushOutcomeNoneSession => 'none, no session',
        wearPushOutcomeNoneOwner => 'none, series owner mismatch',
        wearPushOutcomeNoneUnserved => 'none, series not served',
        wearPushOutcomeNonePartial => 'none, today not fully read',
        wearPushOutcomeNoData => 'none, no data',
        wearPushOutcomeNoneRegression => 'none, count already sent',
        wearPushOutcomePutFailed => 'send failed',
        _ => code ?? 'unknown',
      };

  static String _dateStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String _time(int? ms) {
    if (ms == null) return 'never';
    return '${DateTime.fromMillisecondsSinceEpoch(ms)}';
  }

  /// One probe step's line for the sample reads (B/C/D): counts
  /// and codes only (see the class doc).
  static String _sampleLine(
    String label,
    HcReadOutcome<List<HrSample>> outcome,
    int elapsedMs,
  ) =>
      '$label: samples=${outcome.value.length} '
      'errorCode=${outcome.errorCode ?? 'none'} '
      'partialCode=${outcome.partialCode ?? 'none'} '
      'details=${outcome.errorDetails ?? 'none'} '
      'elapsed=${elapsedMs}ms';

  /// The A–D probe, in sequence (never in parallel — the reads
  /// share one bridge, and contention is part of the fault being
  /// diagnosed).
  ///
  /// Step A note: there is NO Dart API exposing a standalone
  /// single-day BPM_AVG aggregate — the only existing
  /// Dart-exposed aggregate BPM_AVG path is
  /// [HealthConnectService.readRestingHrHistoryWithOutcome],
  /// whose native implementation falls back to the per-day
  /// BPM_AVG aggregate slice. Step A runs that read for the
  /// trailing day and discards its values, printing ONLY
  /// ok/failed + code.
  Future<void> _runProbe() async {
    if (_probing) return;
    setState(() {
      _probing = true;
      _probeLines = const [];
    });
    final lines = <String>[];
    final service = widget._service;
    final now = _now;
    try {
      // A — aggregate control (values discarded; see doc above).
      try {
        final a = await service.readRestingHrHistoryWithOutcome(1);
        lines.add('A control (resting/aggregate path): '
            '${a.failed ? 'failed' : 'ok'} '
            'code=${a.errorCode ?? 'none'}');
      } catch (_) {
        lines.add(
            'A control (resting/aggregate path): failed code=PROBE_EXCEPTION');
      }
      if (mounted) setState(() => _probeLines = List.of(lines));

      // B — the failing read itself: single-day samples for today.
      var sw = Stopwatch()..start();
      try {
        final b =
            await service.readHeartRateSamplesWithOutcome(_dateStr(now));
        sw.stop();
        lines.add(_sampleLine('B today samples', b, sw.elapsedMilliseconds));
      } catch (_) {
        sw.stop();
        lines.add('B today samples: samples=0 errorCode=PROBE_EXCEPTION '
            'partialCode=none details=none elapsed=${sw.elapsedMilliseconds}ms');
      }
      if (mounted) setState(() => _probeLines = List.of(lines));

      // C — range read over the last 6 hours (volume discriminator).
      sw = Stopwatch()..start();
      try {
        final c = await service.readHrSamplesRangeWithOutcome(
          startMs: now
              .subtract(const Duration(hours: 6))
              .millisecondsSinceEpoch,
          endMs: now.millisecondsSinceEpoch,
        );
        sw.stop();
        lines.add(_sampleLine('C last 6h range', c, sw.elapsedMilliseconds));
      } catch (_) {
        sw.stop();
        lines.add('C last 6h range: samples=0 errorCode=PROBE_EXCEPTION '
            'partialCode=none details=none elapsed=${sw.elapsedMilliseconds}ms');
      }
      if (mounted) setState(() => _probeLines = List.of(lines));

      // D — range read over yesterday's full day (recency
      // discriminator).
      final todayStart = DateTime(now.year, now.month, now.day);
      final yesterdayStart = DateTime(now.year, now.month, now.day - 1);
      sw = Stopwatch()..start();
      try {
        final d = await service.readHrSamplesRangeWithOutcome(
          startMs: yesterdayStart.millisecondsSinceEpoch,
          endMs: todayStart.millisecondsSinceEpoch,
        );
        sw.stop();
        lines.add(_sampleLine('D yesterday range', d, sw.elapsedMilliseconds));
      } catch (_) {
        sw.stop();
        lines.add('D yesterday range: samples=0 errorCode=PROBE_EXCEPTION '
            'partialCode=none details=none elapsed=${sw.elapsedMilliseconds}ms');
      }
    } finally {
      if (mounted) {
        setState(() {
          _probeLines = lines;
          _probing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final history = widget._history;
    final heartRead = history.lastCaptureDiagnostics['heartRead'];
    final spikeSummary = history.lastCaptureDiagnostics['spikeSummary'];
    final pass = widget._coverage.lastPass;
    final style = TextStyle(color: NotelColors.textSecondary, fontSize: 13);
    return Column(
      key: const ValueKey(HeartReadDiagnosticsCard.buildMarker),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Heart read diagnostics',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        if (heartRead == null)
          Text('Heart read: no record yet', style: style)
        else ...[
          Text('Heart read code: ${heartRead.errorCode ?? 'none'}',
              style: style),
          const SizedBox(height: 4),
          Text('Heart read partial code: ${heartRead.partialCode ?? 'none'}',
              style: style),
          const SizedBox(height: 4),
          Text('Heart read samples: ${heartRead.sampleCount ?? 'unknown'}',
              style: style),
          const SizedBox(height: 4),
          Text('Heart read at: ${_time(heartRead.atMs)}', style: style),
        ],
        const SizedBox(height: 8),
        if (spikeSummary == null)
          Text('Spike summary: no record yet', style: style)
        else ...[
          Text('Spike summary code: ${spikeSummary.errorCode ?? 'none'}',
              style: style),
          const SizedBox(height: 4),
          Text(
              'Spike summary partial code: '
              '${spikeSummary.partialCode ?? 'none'}',
              style: style),
          const SizedBox(height: 4),
          Text('Spike summary samples: ${spikeSummary.sampleCount ?? 'unknown'}',
              style: style),
          const SizedBox(height: 4),
          Text('Spike summary days: ${spikeSummary.dayCount ?? 'unknown'}',
              style: style),
          const SizedBox(height: 4),
          Text('Spike summary at: ${_time(spikeSummary.atMs)}', style: style),
        ],
        const SizedBox(height: 8),
        if (pass == null)
          Text('Last pass: no pass recorded yet', style: style)
        else ...[
          Text('Last pass at: ${_time(pass.atMs)}', style: style),
          for (final type in const ['spikeCounts', 'spikeSummary']) ...[
            const SizedBox(height: 4),
            Text(
              '$type: due=${pass.perType[type]?.due ?? 'unknown'} '
              'read=${pass.perType[type]?.read ?? 'unknown'} '
              'failed=${pass.perType[type]?.failed ?? 'unknown'} '
              'deferred=${pass.perType[type]?.deferred ?? 'unknown'}',
              style: style,
            ),
          ],
        ],
        const SizedBox(height: 8),
        // HEART RIDER 3 (F5): the Daily Score background
        // schedule's observed WorkManager state, recorded by the
        // scheduler's app-start verify into the capture
        // diagnostics (code only).
        if (history.lastCaptureDiagnostics['backgroundSchedule'] == null)
          Text('Background schedule: no record yet', style: style)
        else
          Text(
            'Background schedule: '
            '${history.lastCaptureDiagnostics['backgroundSchedule']?.errorCode ?? 'unknown'}',
            style: style,
          ),
        const SizedBox(height: 8),
        // HOTFIX wear-push-spikes (Dec 10, 2026): the wear
        // companion push's last recorded outcome — which source
        // supplied the spike count, or the exact branch that
        // yielded none (Juno-ruled lines, HOTFIX-JUNO-RULING:
        // codes and counts only, never an account identifier,
        // never exception text).
        if (history.lastCaptureDiagnostics['wearPush'] == null)
          Text('Watch push: no record yet', style: style)
        else ...[
          Text(
            'Watch push at: '
            '${_time(history.lastCaptureDiagnostics['wearPush']?.atMs)}',
            style: style,
          ),
          const SizedBox(height: 4),
          Text(
            'Watch push spikes: '
            '${history.lastCaptureDiagnostics['wearPush']?.sampleCount ?? 'none'}',
            style: style,
          ),
          const SizedBox(height: 4),
          Text(
            'Watch push source: '
            '${_wearPushSourcePhrase(history.lastCaptureDiagnostics['wearPush']?.errorCode)}',
            style: style,
          ),
        ],
        const SizedBox(height: 8),
        // Watch freeze diagnosis (Dec 19, 2026): the watch's spikes
        // and Daily Score come from the server's copy of today, so
        // the last biometrics send (and the server's reason when it
        // refused one) and the last watch-asked refresh are what
        // explain a frozen "Data as of" line.
        ..._captureRunLines(
          history.lastCaptureDiagnostics[captureRunDiagnosticsKey],
          style,
        ),
        const SizedBox(height: 8),
        ..._serverSendLines(
          history.lastCaptureDiagnostics[biometricsPostDiagnosticsKey],
          style,
        ),
        const SizedBox(height: 8),
        ..._watchRefreshLines(
          history.lastCaptureDiagnostics[watchRefreshDiagnosticsKey],
          style,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            TextButton(
              onPressed: _loading ? null : () => unawaited(_refresh()),
              child: Text(_loading ? 'Refreshing…' : 'Refresh'),
            ),
            TextButton(
              key: const ValueKey('heartReadProbeButton'),
              onPressed: _probing ? null : () => unawaited(_runProbe()),
              child: Text(_probing ? 'Probing…' : 'Run intraday probe'),
            ),
          ],
        ),
        for (final line in _probeLines) ...[
          const SizedBox(height: 4),
          Text(line, key: ValueKey('probeLine-$line'), style: style),
        ],
      ],
    );
  }
}
