import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;
import 'package:tabs_lab/src/data/lean_test_metrics.dart';
import 'package:tabs_lab/src/data/lean_test_session.dart';
import 'package:tabs_lab/src/data/lean_test_strings.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Phase 1, item 6 — Guided Lean Test screen (spec
/// `phase1-item6-lean-test-spec.md`; strings from the founder-
/// override Juno re-ruling §8 + §9, disclaimer version 2).
///
/// Phases: (0) safety screen → (1) rest 10 min → (2) stand
/// transition → (3) standing minutes 0–10 → (4) result. Every phase
/// and elapsed value derives from the persisted session timestamps;
/// the periodic rebuild below is display-only. The standing phase
/// starts only from the S7 tap, never auto-resumes, and never
/// extends. Single-word button chrome (`Save`, `Confirm`, `Cancel`,
/// `Close`) is the app's existing generic control vocabulary, not
/// feature copy — every sentence is in `lean_test_strings.dart`.
class LeanTestScreen extends StatefulWidget {
  final LeanTestSessionStore? store;
  final LeanTestGateway? gateway;
  final DateTime Function()? clock;

  const LeanTestScreen({super.key, this.store, this.gateway, this.clock});

  @override
  State<LeanTestScreen> createState() => _LeanTestScreenState();
}

/// Production gateway: TabsBackend + the VC 100107 optimistic
/// outbox + Health Connect stored-sample reads.
class BackendLeanTestGateway implements LeanTestGateway {
  final TabsBackend backend;
  final LogEntryOutbox outbox;
  final HealthConnectService healthConnect;

  BackendLeanTestGateway({
    TabsBackend? backend,
    LogEntryOutbox? outbox,
    HealthConnectService? healthConnect,
  })  : backend = backend ?? TabsBackend(),
        outbox = outbox ?? LogEntryOutbox.instance,
        healthConnect = healthConnect ?? HealthConnectService();

  @override
  Future<String?> resolveCategoryId() async {
    try {
      final categories = await backend.fetchLogCategories();
      return resolveLeanCategoryId(categories);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> allocateEntryId() async {
    // GAP-18: the outbox allocator hands out random v4 UUIDs;
    // no entry list feeds the allocation anymore.
    return outbox.allocateEntryIdForBackend(backend: backend);
  }

  @override
  Future<bool> stageEntry(QuickLogEntry entry) async {
    final ok = await outbox.stageForBackend(
      entry,
      backend: backend,
      serverKnown: false,
    );
    if (ok) unawaited(outbox.flush(backend));
    return ok;
  }

  @override
  Future<List<QuickLogEntry>> loadEntries() async {
    try {
      final entries = await backend.fetchLogEntryDtos();
      return outbox.merge(entries);
    } catch (_) {
      return outbox.merge(const []);
    }
  }

  @override
  Future<List<HrSample>> readHrSamples(String dateStr) =>
      healthConnect.readHeartRateSamples(dateStr);
}

class _LeanTestScreenState extends State<LeanTestScreen> {
  late final LeanTestSessionStore _store;
  late final LeanTestGateway _gateway;
  late final LeanTestCloser _closer;

  bool _loading = true;
  LeanTestSession? _session;
  bool _interrupted = false;
  bool _confirmed = false;
  LeanTestResult? _result;

  /// True when [_result]'s close left its entry PENDING (durably
  /// stored on this device, not yet uploaded). Drives the N6 line
  /// on the result screen in place of the History hint (Juno
  /// ruling 2026-10-29 §2.2).
  bool _resultPending = false;
  String? _stopLine;
  bool _noEntryClosed = false;
  List<LeanTestResult> _pastResults = const [];
  Timer? _ticker;
  final _tick = ValueNotifier<int>(0);
  (LeanPhase, int?, int?)? _renderedPhase;

  // Only capture slots, phase changes and the early-end minute affect
  // the layout. The clock and sample freshness listen separately.
  (LeanPhase, int?, int?) _phaseState(LeanTestSession session, int now) => (
    session.phaseAt(now),
    session.standingStartedAtMs == null
        ? session.dueBaselineMinute(now)
        : session.currentStandingMinute(now),
    session.canEndBaselineEarly(now) ? session.restElapsedMinutes(now) : null,
  );

  // Capture form state (one form is live at a time).
  final _hrController = TextEditingController();
  final _sysController = TextEditingController();
  final _diaController = TextEditingController();
  final _noteController = TextEditingController();
  final _offerController = TextEditingController();
  LeanAssistOffer? _offer;
  String _assistSource = 'manual';
  int? _assistSampleTMs;

  /// The sampling loop that reads the existing Health Connect
  /// pipeline while a test runs. It only READS — the same stored
  /// samples the assist offer has always used — and writes captures
  /// at the due slots from what it finds.
  Timer? _sampler;

  /// The chips tapped at the standing minute currently on screen.
  /// They are written onto that minute's capture as they are
  /// tapped, so a stop between tap and minute end keeps them.
  final Set<String> _selectedSymptoms = <String>{};

  /// The capture slot the live form belongs to (F8): when the
  /// derived slot rolls over, unsubmitted form text is cleared so
  /// a value typed at minute N never appears pre-filled — and
  /// never saves — at minute N+1.
  String? _formSlotKey;

  DateTime _now() => widget.clock?.call() ?? DateTime.now();
  int get _nowMs => _now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    _store = widget.store ?? LeanTestSessionStore();
    _gateway = widget.gateway ?? BackendLeanTestGateway();
    _closer = LeanTestCloser(store: _store, gateway: _gateway);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final session = _session;
      // F8: a capture-slot rollover clears unsubmitted form text.
      final slotKey = session == null ? null : _slotKeyFor(session);
      if (slotKey != _formSlotKey) {
        _formSlotKey = slotKey;
        if (slotKey != null) _clearForm();
      }
      if (session == null || _interrupted) return;
      if (session.standingStartedAtMs != null &&
          session.standingExpired(_nowMs)) {
        // Uniform in-app expiry (F4): a zero-value session past its
        // phase end takes the interrupted path too — it never stays
        // in the standing view to submit into a completion stamped
        // on an expired phase.
        setState(() => _interrupted = true);
      } else if (_phaseState(session, _nowMs) != _renderedPhase) {
        setState(() {});
      } else {
        _tick.value++;
      }
    });
    _sampler = Timer.periodic(leanSampleInterval, (_) {
      unawaited(_sampleTick());
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _tick.dispose();
    _sampler?.cancel();
    _hrController.dispose();
    _sysController.dispose();
    _diaController.dispose();
    _noteController.dispose();
    _offerController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // Pending-retry first (migraine pattern): a result built by a
    // killed session stages with its persisted id before anything
    // else renders.
    await retryPendingLeanTestEntry(
      store: _store,
      stage: (entry) => _gateway.stageEntry(entry),
    );
    var session = await _store.load();
    var interrupted = false;
    if (session != null) {
      switch (session.relaunchAt(_nowMs)) {
        case LeanRelaunch.interrupted:
          interrupted = true;
        case LeanRelaunch.resume:
        case LeanRelaunch.transition:
          break;
      }
    }
    _formSlotKey = session == null ? null : _slotKeyFor(session);
    var past = const <LeanTestResult>[];
    try {
      past = leanPastResults(await _gateway.loadEntries());
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _session = session;
      _interrupted = interrupted;
      _pastResults = past;
      _loading = false;
    });
  }

  // ── Session actions ────────────────────────────────────────────

  Future<void> _start() async {
    if (!_confirmed) return;
    final now = _nowMs;
    final session = LeanTestSession(startedAtMs: now, restStartedAtMs: now);
    await _store.save(session);
    if (!mounted) return;
    setState(() {
      _session = session;
      _result = null;
      _stopLine = null;
      _noEntryClosed = false;
    });
  }

  Future<void> _saveSession(LeanTestSession session) async {
    await _store.save(session);
    if (!mounted) return;
    setState(() => _session = session);
  }

  void _clearForm() {
    _hrController.clear();
    _sysController.clear();
    _diaController.clear();
    _noteController.clear();
    _selectedSymptoms.clear();
    _offer = null;
    _assistSource = 'manual';
    _assistSampleTMs = null;
  }

  /// The slot the live capture form belongs to at this instant:
  /// the current standing minute, the due resting slot, or the
  /// transition (no form). Null when no capture form is live.
  String? _slotKeyFor(LeanTestSession session) {
    if (session.standingStartedAtMs != null) {
      return 'standing:${session.currentStandingMinute(_nowMs)}';
    }
    final due = session.dueBaselineMinute(_nowMs);
    if (due != null) return 'rest:$due';
    return null;
  }

  LeanCapture _captureFromForm({required int minute, bool standing = false}) {
    final hr = leanEnteredValue(_hrController.text);
    return LeanCapture(
      minute: minute,
      tMs: _nowMs,
      hr: hr,
      sys: leanEnteredValue(_sysController.text),
      dia: leanEnteredValue(_diaController.text),
      // Per-value source (F6): the Health Connect assist stamps
      // ONLY the HR value it supplied (with its sample timestamp);
      // hand-typed BP in the same capture stays manual.
      hrSource: hr != null ? _assistSource : 'manual',
      hrSampleTMs: hr != null ? _assistSampleTMs : null,
      bpSource: 'manual',
      symptomNote: standing && _noteController.text.trim().isNotEmpty
          ? _noteController.text.trim()
          : null,
    );
  }

  Future<void> _submitRestCapture(int minute) async {
    final session = _session;
    if (session == null) return;
    final capture = _captureFromForm(minute: minute);
    _clearForm();
    await _saveSession(session.copyWith(
      baselineCaptures: [...session.baselineCaptures, capture],
    ));
  }

  Future<void> _submitStandingCapture(int minute) async {
    final session = _session;
    if (session == null) return;
    final capture = _captureFromForm(minute: minute, standing: true);
    _clearForm();
    final updated =
        session.copyWith(checkpoints: [...session.checkpoints, capture]);
    await _saveSession(updated);
    if (minute >= leanStandingMinutes) {
      final close = await _closer.closeCompleted(updated);
      if (!mounted) return;
      _applyClose(close, stopLine: null);
    }
  }

  /// F5: the S12 completion presentation (completion line +
  /// "Tap to view in History") renders ONLY for a close that
  /// staged its entry or left it genuinely pending retry. A close
  /// that staged nothing and holds no pending entry (the category
  /// double-miss at close — which the production gateway also
  /// reaches on any fetch exception, i.e. closing offline) keeps
  /// the session visibly live: no result is presented, the session
  /// is not discarded, and it does not "resurrect" later — it
  /// simply remains the live session it still is.
  void _applyClose(LeanCloseResult close, {required String? stopLine}) {
    if (close.result != null && !close.staged && !close.isPending) {
      setState(() {
        _result = null;
        _resultPending = false;
        _stopLine = null;
        // _session and _interrupted stay exactly as they are: the
        // live session remains on screen.
      });
      return;
    }
    setState(() {
      _session = null;
      _interrupted = false;
      _result = close.result;
      _resultPending = close.isPending;
      _stopLine = stopLine;
    });
  }

  Future<void> _standNow() async {
    final session = _session;
    if (session == null || session.standingStartedAtMs != null) return;
    // The standing clock starts from THIS tap's timestamp only.
    await _saveSession(session.copyWith(standingStartedAtMs: _nowMs));
  }

  Future<void> _stopRest() async {
    final session = _session;
    if (session == null) return;
    final close = await _closer.closeRestStop(session, _nowMs);
    if (!mounted) return;
    if (close.result == null) {
      // §9 Q2: no recorded values — no entry, no completion line.
      setState(() {
        _session = null;
        _stopLine = leanN5;
        _result = null;
        _noEntryClosed = true;
      });
      return;
    }
    if (!close.staged && !close.isPending) {
      // F5: nothing staged, nothing pending — the session stays
      // visibly live and the rest-stop response is not presented
      // as a completed close.
      _applyClose(close, stopLine: null);
      return;
    }
    setState(() {
      _session = null;
      _stopLine = leanN5;
      _result = close.result;
      _resultPending = close.isPending;
      _noEntryClosed = false;
    });
  }

  Future<void> _closeInterrupted() async {
    final session = _session;
    if (session == null) return;
    final close = await _closer.closeInterrupted(session);
    if (!mounted) return;
    _applyClose(close, stopLine: null);
  }

  Future<void> _discardAndRestart() async {
    await _store.clear();
    if (!mounted) return;
    setState(() {
      _session = null;
      _interrupted = false;
      _confirmed = false;
      _result = null;
      _stopLine = null;
      _noEntryClosed = false;
    });
  }

  // ── Automatic heart-rate capture ───────────────────────────────

  /// One pass of the sampling loop: read the day's stored samples
  /// through the EXISTING pipeline, merge them into the session,
  /// and fill a due capture slot when a fresh sample stands for it.
  ///
  /// Nothing here invents a reading. A slot with no fresh sample is
  /// left for the user to fill by hand exactly as before, and a
  /// slot the user already submitted is never overwritten.
  Future<void> _sampleTick() async {
    final session = _session;
    if (session == null || !mounted) return;
    final now = _now();
    final dateStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    List<HrSample> samples = const [];
    try {
      samples = await _gateway.readHrSamples(dateStr);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final merged = leanMergeSamples(session.hrSamples, samples);
    var updated = session.copyWith(hrSamples: merged);
    final nowMs = _nowMs;
    final fresh = leanFreshSample(merged, nowMs: nowMs);
    if (fresh != null) {
      updated = _autoCapture(updated, fresh, nowMs) ?? updated;
    }
    await _saveSession(updated);
    await _closeIfStandingFinished(updated);
  }

  /// Writes the due capture from [sample], or null when no slot is
  /// due or the due slot already has a capture.
  LeanTestSession? _autoCapture(
    LeanTestSession session,
    HrSample sample,
    int nowMs,
  ) {
    if (session.standingStartedAtMs != null) {
      final minute = session.currentStandingMinute(nowMs);
      if (session.checkpoints.any((c) => c.minute == minute)) return null;
      return session.copyWith(checkpoints: [
        ...session.checkpoints,
        LeanCapture(
          minute: minute,
          tMs: nowMs,
          hr: sample.bpm,
          hrSource: 'health_connect',
          hrSampleTMs: sample.timeMs,
          symptoms: _selectedSymptoms.toList(),
        ),
      ]);
    }
    final due = session.dueBaselineMinute(nowMs);
    if (due == null) return null;
    return session.copyWith(baselineCaptures: [
      ...session.baselineCaptures,
      LeanCapture(
        minute: due,
        tMs: nowMs,
        hr: sample.bpm,
        hrSource: 'health_connect',
        hrSampleTMs: sample.timeMs,
      ),
    ]);
  }

  /// The standing phase closes on its own once the last minute has
  /// a capture — the same close the manual Save has always taken.
  Future<void> _closeIfStandingFinished(LeanTestSession session) async {
    if (session.standingStartedAtMs == null) return;
    if (!session.minute10Submitted) return;
    final close = await _closer.closeCompleted(session);
    if (!mounted) return;
    _applyClose(close, stopLine: null);
  }

  /// Toggles a symptom chip for the standing minute on screen, and
  /// writes it onto that minute's capture when one exists already.
  Future<void> _toggleSymptom(String chip, int minute) async {
    setState(() {
      if (!_selectedSymptoms.remove(chip)) _selectedSymptoms.add(chip);
    });
    final session = _session;
    if (session == null) return;
    final index = session.checkpoints.indexWhere((c) => c.minute == minute);
    if (index < 0) return;
    final updated = [...session.checkpoints];
    updated[index] = updated[index].withSymptoms(_selectedSymptoms.toList());
    await _saveSession(session.copyWith(checkpoints: updated));
  }

  /// Ends the baseline early. The record keeps the shorter length.
  Future<void> _endBaselineEarly() async {
    final session = _session;
    if (session == null || !session.canEndBaselineEarly(_nowMs)) return;
    await _saveSession(session.endBaselineEarly(_nowMs));
  }

  /// The standing stop: asks why, then closes as a partial test.
  /// Dismissing the sheet still stops the test — the reason is
  /// optional, the stop is not conditional on giving one.
  Future<void> _stopStandingWithReason() async {
    final session = _session;
    if (session == null) return;
    final minute = session.currentStandingMinute(_nowMs);
    final reason = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: NotelColors.palette.surface,
      isScrollControlled: true,
      builder: (ctx) => _stopReasonSheet(ctx, minute),
    );
    if (!mounted) return;
    final close = await _closer.closeStandingStop(
      _session ?? session,
      _nowMs,
      stopReason: reason,
    );
    if (!mounted) return;
    _applyClose(close, stopLine: leanS11Response);
  }

  Widget _stopReasonSheet(BuildContext ctx, int minute) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              leanStopHeading(minute),
              key: const ValueKey('lean_stop_heading'),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(leanS11Response, style: _bodyStyle),
            const SizedBox(height: 16),
            Text(leanStopWhy, style: _secondaryStyle),
            const SizedBox(height: 8),
            for (final reason in leanStopReasons)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton(
                  onPressed: () => Navigator.of(ctx).pop(reason),
                  child: Text(leanStopReasonLabel(reason) ?? leanStopReasonOther),
                ),
              ),
            const SizedBox(height: 4),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text(leanStopSave),
            ),
          ],
        ),
      ),
    );
  }

  // ── Health Connect assist ──────────────────────────────────────

  Future<void> _requestAssist({required int checkpointTMs}) async {
    final now = _now();
    final dateStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    List<HrSample> samples = const [];
    try {
      samples = await _gateway.readHrSamples(dateStr);
    } catch (_) {}
    final offer = leanAssistOffer(
      samples,
      nowMs: _nowMs,
      checkpointTMs: checkpointTMs,
    );
    if (!mounted || offer == null) return;
    // The offer writes NOTHING until the user confirms it.
    setState(() {
      _offer = offer;
      _offerController.text = '${offer.sample.bpm}';
    });
  }

  void _confirmOffer() {
    final offer = _offer;
    if (offer == null) return;
    final edited = leanEnteredValue(_offerController.text);
    setState(() {
      _offer = null;
      if (edited != null) {
        _hrController.text = '$edited';
        _assistSource = 'health_connect';
        _assistSampleTMs = offer.sample.timeMs;
      }
    });
  }

  // ── Build ──────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          leanS1Label,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_noEntryClosed) return _noEntryView();
    if (_result != null) return _resultView(_result!);
    if (_interrupted && _session != null) return _interruptedView();
    final session = _session;
    if (session == null) return _safetyView();
    _renderedPhase = _phaseState(session, _nowMs);
    if (session.standingStartedAtMs != null) return _standingView(session);
    if (session.phaseAt(_nowMs) == LeanPhase.transition) {
      return _transitionView(session);
    }
    return _restView(session);
  }

  Widget _safetyView() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Text(leanE1, style: _bodyStyle),
        const SizedBox(height: 12),
        Text(leanE2, style: _bodyStyle),
        const SizedBox(height: 12),
        // D1: its own block, no less prominent than S2.
        Container(
          key: const ValueKey('lean_d1_block'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: NotelColors.primary, width: 1.5),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            leanD1,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: NotelColors.textPrimary,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(leanS2, style: _bodyStyle),
        const SizedBox(height: 12),
        Text(leanS3, style: _bodyStyle),
        const SizedBox(height: 12),
        Text(leanS4a, style: _bodyStyle),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _confirmed,
          onChanged: (v) => setState(() => _confirmed = v ?? false),
          title: Text(leanS4Confirmation, style: _bodyStyle),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        Text(leanS4b, style: _bodyStyle),
        const SizedBox(height: 8),
        Text(leanS4c, style: _bodyStyle),
        const SizedBox(height: 20),
        ElevatedButton(
          onPressed: _confirmed ? () => unawaited(_start()) : null,
          child: const Text(leanS5),
        ),
        if (_pastResults.isNotEmpty) ...[
          const SizedBox(height: 28),
          Text(
            leanN4,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          for (final past in _pastResults) _pastResultCard(past),
        ],
      ],
    );
  }

  Widget _pastResultCard(LeanTestResult past) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(past.completionLine, style: _bodyStyle),
          for (final line in past.valueLines())
            Text(line, style: _secondaryStyle),
        ],
      ),
    );
  }

  Widget _restView(LeanTestSession session) {
    final nowMs = _nowMs;
    final due = session.dueBaselineMinute(nowMs);
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(leanS6, style: _bodyStyle),
              const SizedBox(height: 12),
              _clockLabel(session),
              const SizedBox(height: 8),
              _liveReadingLine(session),
              if (session.canEndBaselineEarly(nowMs)) ...[
                const SizedBox(height: 16),
                OutlinedButton(
                  key: const ValueKey('lean_end_baseline_early'),
                  onPressed: () => unawaited(_endBaselineEarly()),
                  child: const Text(leanBaselineEndEarly),
                ),
                const SizedBox(height: 4),
                Text(
                  leanBaselineEndEarlyAt(
                      session.restElapsedMinutes(nowMs)),
                  style: _secondaryStyle,
                ),
              ],
              if (session.baselineShortened) ...[
                const SizedBox(height: 8),
                Text(
                  leanBaselineShortLabel(session.baselineTargetMinutes),
                  style: _secondaryStyle,
                ),
              ],
              if (due != null) ...[
                const SizedBox(height: 20),
                _captureForm(
                  prompt: leanN1,
                  standing: false,
                  checkpointTMs: session.restStartedAtMs + due * 60000,
                  onSave: () => unawaited(_submitRestCapture(due)),
                ),
              ],
            ],
          ),
        ),
        _stopBar(onStop: () => unawaited(_stopRest())),
      ],
    );
  }

  Widget _transitionView(LeanTestSession session) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(leanS8, style: _bodyStyle),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => unawaited(_standNow()),
                child: const Text(leanS7),
              ),
            ],
          ),
        ),
        // The transition stop follows the rest-stop rules (§9),
        // with elapsed rest minute 10.
        _stopBar(onStop: () => unawaited(_stopRest())),
      ],
    );
  }

  Widget _standingView(LeanTestSession session) {
    final nowMs = _nowMs;
    final current = session.currentStandingMinute(nowMs);
    final submitted =
        session.checkpoints.any((c) => c.minute == current);
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              _clockLabel(session),
              const SizedBox(height: 8),
              _liveReadingLine(session),
              const SizedBox(height: 16),
              Text(leanS8, style: _bodyStyle),
              const SizedBox(height: 16),
              _symptomChips(current),
              const SizedBox(height: 16),
              if (!submitted)
                _captureForm(
                  prompt: leanS9(current),
                  standing: true,
                  checkpointTMs:
                      (session.standingStartedAtMs ?? nowMs) + current * 60000,
                  onSave: () => unawaited(_submitStandingCapture(current)),
                ),
            ],
          ),
        ),
        // S11: present on every standing screen, without scrolling.
        _stopBar(onStop: () => unawaited(_stopStandingWithReason())),
      ],
    );
  }

  Widget _interruptedView() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Text(leanN3Line, style: _bodyStyle),
        const SizedBox(height: 20),
        ElevatedButton(
          onPressed: () => unawaited(_closeInterrupted()),
          child: const Text(leanN3Close),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: () => unawaited(_discardAndRestart()),
          child: const Text(leanN3Discard),
        ),
      ],
    );
  }

  Widget _noEntryView() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Text(_stopLine ?? leanN5, style: _bodyStyle),
        const SizedBox(height: 20),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _resultView(LeanTestResult result) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Text(
          leanS12Heading,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        Text(result.completionLine, style: _bodyStyle),
        const SizedBox(height: 4),
        // Juno ruling 2026-10-29 §2.2 (N6): a PENDING close renders
        // N6 IN PLACE OF the History hint — the two never appear
        // together. A staged close renders the hint exactly as
        // before, and N6 never renders.
        if (_resultPending)
          Text(leanN6, style: _secondaryStyle)
        else
          Text(leanHistoryHint, style: _secondaryStyle),
        if (_stopLine != null) ...[
          const SizedBox(height: 12),
          Text(_stopLine!, style: _bodyStyle),
        ],
        const SizedBox(height: 16),
        _sustainedRiseCard(result),
        const SizedBox(height: 16),
        _curveCard(result),
        const SizedBox(height: 16),
        Text(leanByMinuteHeading, style: _secondaryStyle),
        const SizedBox(height: 4),
        for (final line in result.valueLines())
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(line, style: _bodyStyle),
          ),
        const SizedBox(height: 16),
        // S2 again, in full, on the result screen.
        Text(leanS2, style: _bodyStyle),
      ],
    );
  }

  // ── Shared pieces ──────────────────────────────────────────────

  /// The sustained rise, the figure the result leads with. A test
  /// that recorded too little for one says so rather than showing a
  /// number it cannot stand behind. Nothing here judges the figure.
  Widget _sustainedRiseCard(LeanTestResult result) {
    final sustained = result.sustainedRise;
    final peak = result.peak;
    return Container(
      key: const ValueKey('lean_sustained_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: Border.all(color: NotelColors.cardBorder),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(leanSustainedHeading, style: _secondaryStyle),
              Text(
                result.isComplete ? leanStatusComplete : leanStatusPartial,
                key: const ValueKey('lean_status_pill'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: result.isComplete
                      ? NotelColors.palette.success
                      : NotelColors.palette.warning,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (sustained == null)
            Text(leanSustainedUnavailable, style: _bodyStyle)
          else ...[
            Text(
              leanSustainedValue(sustained.rise),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              leanSustainedHeld(sustained.fromMinute, sustained.toMinute),
              style: _secondaryStyle,
            ),
          ],
          if (peak != null) ...[
            const SizedBox(height: 4),
            Text(leanPeakLine(peak.hr, peak.minute), style: _secondaryStyle),
          ],
          if (result.baselineShortened) ...[
            const SizedBox(height: 4),
            Text(
              leanBaselineShortLabel(result.baselineMinutes!),
              style: _secondaryStyle,
            ),
          ],
          if (leanStopReasonLabel(result.stopReason) != null) ...[
            const SizedBox(height: 4),
            Text(
              leanStopReasonLabel(result.stopReason)!,
              key: const ValueKey('lean_stop_reason'),
              style: _secondaryStyle,
            ),
          ],
        ],
      ),
    );
  }

  /// The curve, with the baseline and the reference rise drawn
  /// beside it. The reference is labeled as a reference; the chart
  /// draws no verdict and colors nothing by whether it is crossed.
  Widget _curveCard(LeanTestResult result) {
    final curve = result.curve;
    if (curve.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('lean_curve_card'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(leanCurveHeading, style: _secondaryStyle),
        const SizedBox(height: 8),
        SizedBox(
          height: 160,
          child: CustomPaint(
            size: const Size(double.infinity, 160),
            painter: LeanCurvePainter(
              curve: curve,
              baselineHr: result.baselineHr,
              lineColor: NotelColors.palette.heartRateRed,
              baselineColor: NotelColors.textSecondary,
              referenceColor: NotelColors.primary,
              gridColor: NotelColors.palette.chartGrid,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(leanReferenceCaption, style: _secondaryStyle),
      ],
    );
  }

  /// The automatically read heart rate, or the line that says the
  /// pipeline has given nothing recent. It never shows a stale
  /// sample as if it were current.
  Widget _liveReadingLine(LeanTestSession session) => ListenableBuilder(
    listenable: _tick,
    builder: (_, _) => _readingText(session),
  );

  Widget _readingText(LeanTestSession session) {
    final fresh = leanFreshSample(session.hrSamples, nowMs: _nowMs);
    return Text(
      fresh == null ? leanAutoHrWaiting : leanAutoHrLine(fresh.bpm),
      key: const ValueKey('lean_live_hr'),
      style: fresh == null ? _secondaryStyle : _bodyStyle,
    );
  }

  /// One-tap symptom chips for the standing minute on screen. The
  /// flow asks at [leanSymptomCheckInMinutes]; the chips stay
  /// tappable at every standing minute.
  Widget _symptomChips(int minute) {
    return Column(
      key: const ValueKey('lean_symptom_chips'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(leanSymptomPrompt, style: _bodyStyle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final chip in leanSymptomChips)
              FilterChip(
                label: Text(chip),
                selected: _selectedSymptoms.contains(chip),
                onSelected: (_) => unawaited(_toggleSymptom(chip, minute)),
              ),
          ],
        ),
      ],
    );
  }

  Widget _stopBar({required VoidCallback onStop}) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            onPressed: onStop,
            child: const Text(leanS11Action),
          ),
        ),
      ),
    );
  }

  Widget _captureForm({
    required String prompt,
    required bool standing,
    required int checkpointTMs,
    required VoidCallback onSave,
  }) {
    final offer = _offer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(prompt, style: _bodyStyle),
        const SizedBox(height: 12),
        TextField(
          controller: _hrController,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: 'bpm'),
        ),
        const SizedBox(height: 12),
        Text(leanBpLabel, style: _bodyStyle),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _sysController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(hintText: 'Systolic'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _diaController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(hintText: 'Diastolic'),
              ),
            ),
          ],
        ),
        if (standing) ...[
          const SizedBox(height: 12),
          Text(leanS10, style: _bodyStyle),
          TextField(controller: _noteController),
        ],
        const SizedBox(height: 12),
        TextButton(
          onPressed: () =>
              unawaited(_requestAssist(checkpointTMs: checkpointTMs)),
          child: const Text(leanN2),
        ),
        if (offer != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              border: Border.all(color: NotelColors.cardBorder),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(offer.displayLine, style: _bodyStyle),
                const SizedBox(height: 8),
                TextField(
                  controller: _offerController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(suffixText: 'bpm'),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => setState(() => _offer = null),
                      child: const Text('Cancel'),
                    ),
                    ElevatedButton(
                      onPressed: _confirmOffer,
                      child: const Text('Confirm'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        ElevatedButton(onPressed: onSave, child: const Text('Save')),
      ],
    );
  }

  Widget _clockLabel(LeanTestSession session) => ListenableBuilder(
    listenable: _tick,
    builder: (_, _) {
      final standing = session.standingStartedAtMs;
      final elapsed = (_nowMs - (standing ?? session.restStartedAtMs)) ~/ 1000;
      final seconds = standing == null
          ? (leanRestMinutes * 60 - elapsed).clamp(0, leanRestMinutes * 60)
          : elapsed;
      return Text(
        _timerText(seconds),
        style: TextStyle(
          fontSize: 32,
          fontWeight: FontWeight.bold,
          color: NotelColors.textPrimary,
        ),
      );
    },
  );

  String _timerText(int totalSeconds) {
    final m = totalSeconds ~/ 60;
    final s = totalSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

TextStyle _bodyStyle = TextStyle(
  fontSize: 15,
  height: 1.4,
  color: NotelColors.textPrimary,
);

TextStyle _secondaryStyle = TextStyle(
  fontSize: 13,
  height: 1.4,
  color: NotelColors.textSecondary,
);

/// Paints the standing curve with the baseline and the reference
/// rise. Deliberately plain: a line, two guides, and nothing that
/// reads as a verdict. A minute with no reading is simply not a
/// point — the line never drops to zero across a gap.
class LeanCurvePainter extends CustomPainter {
  final List<LeanCurvePoint> curve;
  final int? baselineHr;
  final Color lineColor;
  final Color baselineColor;
  final Color referenceColor;
  final Color gridColor;

  const LeanCurvePainter({
    required this.curve,
    required this.baselineHr,
    required this.lineColor,
    required this.baselineColor,
    required this.referenceColor,
    required this.gridColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (curve.isEmpty) return;
    final base = baselineHr;
    final values = <int>[
      for (final pt in curve) pt.hr,
      ?base,
      if (base != null) base + leanReferenceRiseBpm,
    ];
    var lo = values.reduce((a, b) => a < b ? a : b).toDouble();
    var hi = values.reduce((a, b) => a > b ? a : b).toDouble();
    if (hi - lo < 10) {
      hi += 5;
      lo -= 5;
    }
    final pad = (hi - lo) * 0.1;
    lo -= pad;
    hi += pad;

    final minMinute = curve.first.minute;
    final maxMinute = curve.last.minute;
    final span = (maxMinute - minMinute) == 0 ? 1 : (maxMinute - minMinute);

    double x(int minute) =>
        size.width * ((minute - minMinute) / span) * 0.96 + size.width * 0.02;
    double y(num bpm) =>
        size.height - ((bpm - lo) / (hi - lo)) * (size.height - 8) - 4;

    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final gy = 4 + (size.height - 8) * i / 3;
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), grid);
    }

    if (base != null) {
      final basePaint = Paint()
        ..color = baselineColor
        ..strokeWidth = 1.5;
      canvas.drawLine(
          Offset(0, y(base)), Offset(size.width, y(base)), basePaint);

      // The reference rise, dashed so it never reads as measured
      // data. It is drawn at baseline + the reference figure and
      // carries its explanation in the caption beneath the chart.
      final refPaint = Paint()
        ..color = referenceColor
        ..strokeWidth = 1.5;
      final refY = y(base + leanReferenceRiseBpm);
      for (var dx = 0.0; dx < size.width; dx += 10) {
        canvas.drawLine(
            Offset(dx, refY), Offset(dx + 5, refY), refPaint);
      }
    }

    final linePaint = Paint()
      ..color = lineColor
      ..strokeWidth = 2.4
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final path = Path();
    for (var i = 0; i < curve.length; i++) {
      final pt = curve[i];
      final px = x(pt.minute);
      final py = y(pt.hr);
      if (i == 0) {
        path.moveTo(px, py);
      } else {
        path.lineTo(px, py);
      }
    }
    canvas.drawPath(path, linePaint);

    final dot = Paint()..color = lineColor;
    for (final pt in curve) {
      canvas.drawCircle(Offset(x(pt.minute), y(pt.hr)), 2.6, dot);
    }
  }

  @override
  bool shouldRepaint(covariant LeanCurvePainter old) =>
      old.curve != curve || old.baselineHr != baselineHr;
}
