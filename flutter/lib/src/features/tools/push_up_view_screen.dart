import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/push_up_counter.dart';
import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/push_up_view_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart'
    show workoutCategoryId;
import 'package:tabs_lab/src/features/tools/push_up_camera_source.dart';
import 'package:tabs_lab/src/features/tools/push_up_signal_source.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Push-Up View (Dec 7, 2026) — counts push-ups hands-free:
/// the phone lies face-up on the floor, the front camera
/// watches the face approach and recede, and each full
/// down-and-up round trip is one rep (ACCEPTANCE D1–D7).
///
/// Camera permission follows the Med Scan pattern exactly
/// (D2): an in-app rationale renders BEFORE the system prompt
/// can fire, shown once under a persisted seen-flag; denial
/// lands on a ruled fork to tap mode — never a dead end.
/// Counting is on-device only: frames are reduced to one
/// number in memory and dropped. The tool counts and assists
/// only — no coaching, no form judgments, no targets (D5).
///
/// Every user-visible string is Juno-ruled
/// (push_up_view_strings.dart; JUNO-STRING-PASS.md). The
/// timer carries no text label (Juno §6).

/// The save seam (the lean-test gateway shape): production
/// binds TabsBackend + the optimistic outbox; tests bind a
/// fake.
abstract class PushUpSessionGateway {
  Future<String> allocateEntryId();
  Future<String?> resolveCategoryId();
  Future<bool> stageEntry(QuickLogEntry entry);
}

/// Production gateway: the account's categories resolved
/// through the shared workout chain (Exercise → Workout →
/// default → first — never a hardcoded id in this feature),
/// ids and staging through the outbox's backend-bound
/// wrappers, exactly as the water mirror and lean test wire.
class BackendPushUpSessionGateway implements PushUpSessionGateway {
  final TabsBackend backend;
  final LogEntryOutbox outbox;

  BackendPushUpSessionGateway({
    TabsBackend? backend,
    LogEntryOutbox? outbox,
  })  : backend = backend ?? TabsBackend(),
        outbox = outbox ?? LogEntryOutbox.instance;

  @override
  Future<String> allocateEntryId() =>
      outbox.allocateEntryIdForBackend(backend: backend);

  @override
  Future<String?> resolveCategoryId() async {
    try {
      final categories = await backend.fetchLogCategories();
      return workoutCategoryId(categories);
    } catch (_) {
      return null;
    }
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
}

/// The keep-screen-on seam (D6): the MainActivity `app_info`
/// channel's setKeepScreenOn method. Never throws — a failure
/// reports false and the counting screen shows Juno's §14b
/// line (visible degradation, the team channel rule).
Future<bool> platformKeepAwake(bool on) async {
  try {
    final ok = await const MethodChannel('com.notel.notel/app_info')
        .invokeMethod<bool>('setKeepScreenOn', {'on': on});
    return ok ?? false;
  } catch (_) {
    return false;
  }
}

enum _Phase {
  loading,
  rationale,
  starting,
  setup,
  denied,
  cameraFailed,
  noFrontCamera,
  counting,
  done,
}

class PushUpViewScreen extends StatefulWidget {
  final PushUpViewStore? store;
  final PushUpSessionGateway? gateway;
  final PushUpSignalSource Function()? signalSourceFactory;
  final Future<bool> Function(bool on)? keepAwake;

  const PushUpViewScreen({
    super.key,
    this.store,
    this.gateway,
    this.signalSourceFactory,
    this.keepAwake,
  });

  @override
  State<PushUpViewScreen> createState() => _PushUpViewScreenState();
}

class _PushUpViewScreenState extends State<PushUpViewScreen> {
  late final PushUpViewStore _store;
  late final PushUpSessionGateway _gateway;
  late final PushUpSignalSource Function() _sourceFactory;
  late final Future<bool> Function(bool) _keepAwake;

  _Phase _phase = _Phase.loading;
  String _failureCode = '';

  PushUpSignalSource? _source;
  StreamSubscription<PushUpFrame>? _frameSub;
  PushUpRepCounter _counter = PushUpRepCounter();
  Timer? _ticker;

  // Setup state.
  bool _faceFoundNow = false;
  int _setupEnteredMs = 0;
  int? _lastFaceMs;

  // Session state.
  PushUpSessionMode _mode = PushUpSessionMode.camera;
  bool _paused = false;
  final Stopwatch _stopwatch = Stopwatch();
  int _sessionStartMs = 0;
  bool _keepAwakeFailed = false;
  bool _keepAwakeOn = false;

  // Tap-mode bookkeeping (mirrors the counter's set semantics:
  // a set is recorded only when it holds reps; the set number
  // always advances).
  int _tapCurrent = 0;
  final List<int> _tapSets = [];
  int _tapSetNumber = 1;

  // Done state: the recorded sets and total, the user's
  // corrected total, and the save outcome.
  List<int> _doneSets = const [];
  int _adjustedTotal = 0;
  int _doneSeconds = 0;
  bool _saving = false;
  bool _saveFailed = false;

  @override
  void initState() {
    super.initState();
    _store = widget.store ?? PushUpViewStore();
    _gateway = widget.gateway ?? BackendPushUpSessionGateway();
    _sourceFactory =
        widget.signalSourceFactory ?? () => CameraPushUpSignalSource();
    _keepAwake = widget.keepAwake ?? platformKeepAwake;
    unawaited(_resolveEntry());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    unawaited(_frameSub?.cancel());
    final source = _source;
    _source = null;
    if (source != null) unawaited(source.dispose());
    if (_keepAwakeOn) {
      _keepAwakeOn = false;
      unawaited(_keepAwake(false));
    }
    super.dispose();
  }

  Future<void> _resolveEntry() async {
    final seen = await _store.rationaleSeen();
    if (!mounted) return;
    if (seen) {
      await _startCamera();
    } else {
      setState(() => _phase = _Phase.rationale);
    }
  }

  Future<void> _onRationaleContinue() async {
    await _store.markRationaleSeen();
    if (!mounted) return;
    await _startCamera();
  }

  Future<void> _startCamera() async {
    setState(() => _phase = _Phase.starting);
    final source = _sourceFactory();
    _source = source;
    _counter = PushUpRepCounter();
    _faceFoundNow = false;
    _lastFaceMs = null;
    try {
      await source.start();
    } on PushUpSignalFailure catch (f) {
      if (!mounted) return;
      setState(() {
        _failureCode = f.code;
        _phase = switch (f.kind) {
          PushUpSignalFailureKind.permissionDenied => _Phase.denied,
          PushUpSignalFailureKind.noFrontCamera => _Phase.noFrontCamera,
          PushUpSignalFailureKind.failed => _Phase.cameraFailed,
        };
      });
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failureCode = 'CAMERA_START_FAILED';
        _phase = _Phase.cameraFailed;
      });
      return;
    }
    if (!mounted) return;
    _frameSub = source.frames.listen(_onFrame);
    _setupEnteredMs = DateTime.now().millisecondsSinceEpoch;
    _startTicker();
    setState(() => _phase = _Phase.setup);
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      if (_phase == _Phase.setup || _phase == _Phase.counting) {
        setState(() {});
      }
    });
  }

  void _onFrame(PushUpFrame frame) {
    if (!mounted) return;
    switch (_phase) {
      case _Phase.setup:
        final found = frame.faceScale != null;
        if (found) {
          _counter.observeResting(frame.faceScale!);
          _lastFaceMs = frame.timestampMs;
        }
        if (found != _faceFoundNow) {
          setState(() => _faceFoundNow = found);
        }
      case _Phase.counting:
        if (_mode != PushUpSessionMode.camera || _paused) return;
        final event = _counter.addSample(frame.faceScale, frame.timestampMs);
        if (event == PushUpEvent.repCounted) {
          unawaited(_hapticTick());
          setState(() {});
        } else if (event == PushUpEvent.faceLost ||
            event == PushUpEvent.faceResumed) {
          setState(() {});
        }
      default:
        return;
    }
  }

  Future<void> _hapticTick() async {
    try {
      await HapticFeedback.mediumImpact();
    } catch (_) {
      // Haptics are a nicety; a channel failure never surfaces.
    }
  }

  bool get _canStart =>
      _faceFoundNow && _counter.restingSampleCount >= 3;

  bool get _showCantSee {
    if (_phase != _Phase.setup || _faceFoundNow) return false;
    final since = _lastFaceMs ?? _setupEnteredMs;
    return DateTime.now().millisecondsSinceEpoch - since > 4000;
  }

  Future<void> _beginSession(PushUpSessionMode mode) async {
    _mode = mode;
    _paused = false;
    _sessionStartMs = DateTime.now().millisecondsSinceEpoch;
    _stopwatch
      ..reset()
      ..start();
    _startTicker();
    final ok = await _keepAwake(true);
    _keepAwakeOn = ok;
    if (!mounted) return;
    setState(() {
      _keepAwakeFailed = !ok;
      _phase = _Phase.counting;
    });
  }

  Future<void> _startCounting() async {
    if (!_counter.calibrate()) return;
    await _beginSession(PushUpSessionMode.camera);
  }

  Future<void> _useTapMode() async {
    final source = _source;
    _source = null;
    // The cancel is not awaited: delivery stops the moment
    // cancel() is called, and a broadcast subscription's cancel
    // future does not complete under the widget-test fake-async
    // zone, which would hang this flow in tests while completing
    // normally on device.
    final sub = _frameSub;
    if (sub != null) unawaited(sub.cancel());
    _frameSub = null;
    if (source != null) await source.dispose();
    _tapCurrent = 0;
    _tapSets.clear();
    _tapSetNumber = 1;
    await _beginSession(PushUpSessionMode.tap);
  }

  int get _currentSetReps =>
      _mode == PushUpSessionMode.camera
          ? _counter.currentSetReps
          : _tapCurrent;

  int get _setNumber =>
      _mode == PushUpSessionMode.camera
          ? _counter.setNumber
          : _tapSetNumber;

  int get _totalReps => _mode == PushUpSessionMode.camera
      ? _counter.totalReps
      : _tapSets.fold(0, (a, b) => a + b) + _tapCurrent;

  List<int> get _sessionSets => _mode == PushUpSessionMode.camera
      ? _counter.sessionSets
      : [..._tapSets, if (_tapCurrent > 0) _tapCurrent];

  void _togglePause() {
    setState(() {
      _paused = !_paused;
      if (_paused) {
        _stopwatch.stop();
        if (_mode == PushUpSessionMode.camera) _counter.pause();
      } else {
        _stopwatch.start();
      }
    });
  }

  void _nextSet() {
    setState(() {
      if (_mode == PushUpSessionMode.camera) {
        _counter.endSet();
      } else {
        if (_tapCurrent > 0) {
          _tapSets.add(_tapCurrent);
          _tapCurrent = 0;
        }
        _tapSetNumber++;
      }
    });
  }

  Future<void> _endSession() async {
    _stopwatch.stop();
    _ticker?.cancel();
    _doneSets = _sessionSets;
    _adjustedTotal = _totalReps;
    _doneSeconds = _stopwatch.elapsed.inSeconds;
    final source = _source;
    _source = null;
    // Not awaited, same as _useTapMode: delivery stops at the
    // cancel() call itself.
    final sub = _frameSub;
    if (sub != null) unawaited(sub.cancel());
    _frameSub = null;
    if (source != null) await source.dispose();
    if (_keepAwakeOn) {
      _keepAwakeOn = false;
      await _keepAwake(false);
    }
    if (!mounted) return;
    setState(() {
      _saveFailed = false;
      _phase = _Phase.done;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      final categoryId = await _gateway.resolveCategoryId();
      if (categoryId == null) throw StateError('no category');
      final id = await _gateway.allocateEntryId();
      final payload = PushUpSessionPayload(
        reps: _adjustedTotal,
        sets: _doneSets,
        seconds: _doneSeconds,
        mode: _mode,
      );
      final entry = buildPushUpSessionEntry(
        id: id,
        categoryId: categoryId,
        payload: payload,
        timestampMs: _sessionStartMs,
      );
      final ok = await _gateway.stageEntry(entry);
      if (!ok) throw StateError('stage failed');
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
      return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(
      const SnackBar(
        duration: kAppSnackBarDuration,
        content: Text(PushUpViewStrings.savedSnackbarLine),
      ),
    );
  }

  Future<void> _discard() async {
    if (_adjustedTotal >= 1) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text(PushUpViewStrings.discardConfirmTitle),
          content: const Text(PushUpViewStrings.discardConfirmBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text(PushUpViewStrings.discardCancelLabel),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text(PushUpViewStrings.discardLabel),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          'Push-Up View',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    return switch (_phase) {
      _Phase.loading || _Phase.starting => const Center(
        child: CircularProgressIndicator(),
      ),
      _Phase.rationale => _buildRationale(),
      _Phase.setup => _buildSetup(),
      _Phase.denied => _buildProblem(
        lines: const [
          PushUpViewStrings.permissionDeniedLine,
          PushUpViewStrings.tapModeOfferLine,
        ],
      ),
      _Phase.cameraFailed => _buildProblem(
        lines: [
          PushUpViewStrings.cameraFailedLine(_failureCode),
          PushUpViewStrings.cameraFailedTapOfferLine,
        ],
      ),
      _Phase.noFrontCamera => _buildProblem(
        lines: const [
          PushUpViewStrings.noFrontCameraLine,
          PushUpViewStrings.cameraFailedTapOfferLine,
        ],
      ),
      _Phase.counting => _buildCounting(),
      _Phase.done => _buildDone(),
    };
  }

  Widget _buildRationale() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(
            Icons.photo_camera,
            size: 48,
            color: NotelColors.primary,
          ),
          const SizedBox(height: 24),
          Text(
            PushUpViewStrings.rationaleTitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            PushUpViewStrings.rationaleBody,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              color: NotelColors.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          // Juno condition 3: the safety line renders with the
          // body, at readable size, never behind a tap.
          Text(
            PushUpViewStrings.rationaleSafetyLine,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 32),
          FilledButton(
            onPressed: () => unawaited(_onRationaleContinue()),
            child: const Text(PushUpViewStrings.continueLabel),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(PushUpViewStrings.notNowLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildProblem({required List<String> lines}) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final line in lines) ...[
            Text(
              line,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: NotelColors.textPrimary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => unawaited(_useTapMode()),
            child: const Text(PushUpViewStrings.useTapModeLabel),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(PushUpViewStrings.notNowLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildSetup() {
    final source = _source;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            PushUpViewStrings.setupGuidanceLine,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ColoredBox(
                color: Colors.black,
                child: source == null
                    ? const SizedBox.shrink()
                    : source.buildPreview(context),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _faceFoundNow ? Icons.face : Icons.search,
                size: 18,
                color: _faceFoundNow
                    ? NotelColors.primary
                    : NotelColors.textSecondary,
              ),
              const SizedBox(width: 8),
              Text(
                _faceFoundNow
                    ? PushUpViewStrings.faceFoundLabel
                    : PushUpViewStrings.faceSearchingLabel,
                style: TextStyle(
                  fontSize: 15,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ),
          if (_showCantSee) ...[
            const SizedBox(height: 16),
            Text(
              PushUpViewStrings.cantSeeFaceLine,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              PushUpViewStrings.cantSeeGuidanceLine,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              PushUpViewStrings.cantSeeTapOfferLine,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => unawaited(_useTapMode()),
              child: const Text(PushUpViewStrings.useTapModeLabel),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _canStart ? () => unawaited(_startCounting()) : null,
            child: const Text(PushUpViewStrings.startLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildCounting() {
    final isTap = _mode == PushUpSessionMode.tap;
    final faceLost =
        !isTap && !_paused && _counter.faceLost;
    final furniture = Column(
      children: [
        const SizedBox(height: 12),
        Text(
          PushUpViewStrings.setLabel(_setNumber),
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
            color: NotelColors.textSecondary,
          ),
        ),
        if (isTap) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 4,
            ),
            decoration: BoxDecoration(
              color: NotelColors.primary.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              PushUpViewStrings.tapModeLabel,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
        ],
        const Spacer(),
        Text(
          '$_currentSetReps',
          style: TextStyle(
            fontSize: 120,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
            height: 1.0,
          ),
        ),
        // Juno §7: the face-lost line renders on the counter
        // itself, only while the loss state is true.
        SizedBox(
          height: 24,
          child: faceLost
              ? Text(
                  PushUpViewStrings.faceLostLine,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: NotelColors.textPrimary,
                  ),
                )
              : null,
        ),
        if (isTap) ...[
          const SizedBox(height: 4),
          Text(
            PushUpViewStrings.tapHintLine,
            style: TextStyle(
              fontSize: 14,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              PushUpViewStrings.totalLabel(_totalReps),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(width: 20),
            // The timer carries no text label (Juno §6).
            Text(
              PushUpViewStrings.formatDuration(
                _stopwatch.elapsed.inSeconds,
              ),
              style: TextStyle(
                fontSize: 16,
                color: NotelColors.textSecondary,
              ),
            ),
            if (_paused) ...[
              const SizedBox(width: 20),
              Text(
                PushUpViewStrings.pausedStatusLabel,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.textPrimary,
                ),
              ),
            ],
          ],
        ),
        if (_keepAwakeFailed) ...[
          const SizedBox(height: 8),
          Text(
            PushUpViewStrings.keepAwakeFailedLine,
            style: TextStyle(
              fontSize: 13,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            OutlinedButton(
              onPressed: _togglePause,
              child: Text(
                _paused
                    ? PushUpViewStrings.resumeLabel
                    : PushUpViewStrings.pauseLabel,
              ),
            ),
            OutlinedButton(
              onPressed: _paused ? null : _nextSet,
              child: const Text(PushUpViewStrings.nextSetLabel),
            ),
            FilledButton(
              onPressed: () => unawaited(_endSession()),
              child: const Text(PushUpViewStrings.endLabel),
            ),
          ],
        ),
        const SizedBox(height: 24),
      ],
    );
    if (!isTap) return furniture;
    // Tap mode: the whole screen is the tap target (D4). The
    // detector wraps the furniture as its ancestor: stacked
    // BELOW the furniture it would never see taps that land on
    // the furniture's own widgets (the stack stops hit-testing
    // at the first child that claims the point). As an ancestor
    // it receives every tap the furniture's controls do not
    // claim for themselves.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _paused ? null : () => setState(() => _tapCurrent++),
      child: furniture,
    );
  }

  Widget _buildDone() {
    final zeroState = _adjustedTotal == 0;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          Text(
            PushUpViewStrings.doneTitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          if (_mode == PushUpSessionMode.tap) ...[
            const SizedBox(height: 8),
            Center(
              child: Text(
                PushUpViewStrings.tapModeLabel,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.textSecondary,
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          if (zeroState) ...[
            // Juno §15b: the zero-rep Done state — title, the
            // ruled line, Discard only. Save is never offered:
            // D3 saves nothing for a zero-rep session.
            Text(
              PushUpViewStrings.zeroRepsDoneLine,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: NotelColors.textPrimary,
              ),
            ),
          ] else ...[
            for (var i = 0; i < _doneSets.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  PushUpViewStrings.perSetLine(i + 1, _doneSets[i]),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    color: NotelColors.textSecondary,
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Text(
              PushUpViewStrings.doneTotalLine(_adjustedTotal),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              PushUpViewStrings.doneDurationLine(
                PushUpViewStrings.formatDuration(_doneSeconds),
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 20),
            // Juno condition 6: the adjust label and steppers
            // sit with the total line and govern the total
            // only; per-set lines never change under them.
            Text(
              PushUpViewStrings.adjustLabel,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  onPressed: _saving || _adjustedTotal <= 0
                      ? null
                      : () => setState(() => _adjustedTotal--),
                  icon: const Icon(Icons.remove_circle_outline),
                  tooltip: PushUpViewStrings.stepperDecreaseLabel,
                ),
                const SizedBox(width: 12),
                IconButton(
                  onPressed: _saving
                      ? null
                      : () => setState(() => _adjustedTotal++),
                  icon: const Icon(Icons.add_circle_outline),
                  tooltip: PushUpViewStrings.stepperIncreaseLabel,
                ),
              ],
            ),
            if (_saveFailed) ...[
              const SizedBox(height: 8),
              Text(
                PushUpViewStrings.saveFailedLine,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  color: NotelColors.textPrimary,
                ),
              ),
            ],
          ],
          const Spacer(),
          if (!zeroState)
            FilledButton(
              onPressed: _saving ? null : () => unawaited(_save()),
              child: Text(
                _saveFailed
                    ? PushUpViewStrings.saveRetryLabel
                    : PushUpViewStrings.saveLabel,
              ),
            ),
          if (!zeroState) const SizedBox(height: 8),
          TextButton(
            onPressed: _saving ? null : () => unawaited(_discard()),
            child: const Text(PushUpViewStrings.discardLabel),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}
