import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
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
  Future<bool> bindOwner();
  Future<bool> isCurrent();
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

  ({String owner, int generation})? _owner;

  @override
  Future<bool> bindOwner() async {
    try {
      _owner ??= await backend.captureCoachActionSession();
      return await isCurrent();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> isCurrent() async {
    final owner = _owner;
    if (owner == null) return false;
    try {
      return await backend.captureCoachActionSession() == owner;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> allocateEntryId() async {
    final owner = _owner;
    if (owner == null || !await isCurrent()) {
      throw StateError('Push-Up session owner changed');
    }
    return outbox.allocateEntryId(
      ownerEmail: owner.owner, requireOwnerMatch: true,
    );
  }

  @override
  Future<String?> resolveCategoryId() async {
    final owner = _owner;
    if (owner == null || !await isCurrent()) return null;
    try {
      final categories = await TabsBackend.forSession(
        owner.generation, backend.fetchLogCategoriesOrNull,
      );
      if (categories == null || !await isCurrent()) return null;
      return workoutCategoryId(categories);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> stageEntry(QuickLogEntry entry) async {
    final owner = _owner;
    if (owner == null || !await isCurrent()) return false;
    var staged = false;
    final current = await PatternsCacheSession.runIfCurrent(owner, () async {
      staged = await outbox.stage(
        entry, serverKnown: false, ownerEmail: owner.owner,
        requireOwnerMatch: true,
      );
    });
    if (current && staged && await isCurrent()) {
      unawaited(TabsBackend.forSession(owner.generation, () => outbox.flush(backend)));
    }
    return current && staged;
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
  ownerChanged,
}

class PushUpViewScreen extends StatefulWidget {
  final PushUpViewStore? store;
  final PushUpSessionGateway? gateway;
  final PushUpSignalSource Function()? signalSourceFactory;
  final Future<bool> Function(bool on)? keepAwake;
  final int Function()? clockMs;

  const PushUpViewScreen({
    super.key,
    this.store,
    this.gateway,
    this.signalSourceFactory,
    this.keepAwake,
    this.clockMs,
  });

  @override
  State<PushUpViewScreen> createState() => _PushUpViewScreenState();
}

class _PushUpViewScreenState extends State<PushUpViewScreen>
    with WidgetsBindingObserver {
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
  int _sourceEpoch = 0;
  bool _foreground = true;
  bool _cameraActive = false;
  bool _tapTransition = false;
  bool _cameraRestarting = false;
  bool _faceAutoPaused = false;
  bool _ownerCheckBusy = false;
  int _ownerCheckTicks = 0;
  int _lastSignalReceivedMs = 0;
  int get _nowMs => widget.clockMs?.call() ?? DateTime.now().millisecondsSinceEpoch;
  bool _finishing = false;
  bool _allowPop = false;
  String? _saveEntryId;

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
    WidgetsBinding.instance.addObserver(this);
    _store = widget.store ?? PushUpViewStore();
    _gateway = widget.gateway ?? BackendPushUpSessionGateway();
    _sourceFactory =
        widget.signalSourceFactory ?? () => CameraPushUpSignalSource();
    _keepAwake = widget.keepAwake ?? platformKeepAwake;
    unawaited(_resolveEntry());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _stopwatch.stop();
    unawaited(_stopSource());
    unawaited(_releaseAwake());
    super.dispose();
  }

  Future<void> _releaseAwake() async {
    if (!_keepAwakeOn) return;
    _keepAwakeOn = false;
    await _keepAwake(false);
  }

  Future<void> _stopSource() async {
    ++_sourceEpoch;
    final source = _source;
    _source = null;
    _cameraActive = false;
    _cameraRestarting = false;
    final sub = _frameSub;
    _frameSub = null;
    if (sub != null) unawaited(sub.cancel());
    if (source != null) {
      try { await source.dispose(); } catch (_) {}
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      return;
    }
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.detached) {
      return;
    }
    _foreground = false;
    if (_phase == _Phase.starting) {
      if (mounted) setState(() => _phase = _Phase.setup);
      unawaited(_stopSource());
      return;
    }
    if (_phase == _Phase.counting || _phase == _Phase.setup) {
      _stopwatch.stop();
      _counter.pause();
      if (mounted) {
        setState(() {
          _paused = true;
          _faceFoundNow = false;
          _faceAutoPaused = _mode == PushUpSessionMode.camera;
          _cameraActive = false;
        });
      }
      unawaited(_stopSource());
      unawaited(_releaseAwake());
    }
  }

  Future<bool> _verifyOwner() async {
    var current = false;
    try { current = await _gateway.isCurrent(); } catch (_) {}
    if (!mounted) return false;
    if (!current) {
      _ticker?.cancel();
      _stopwatch.stop();
      _counter = PushUpRepCounter();
      _tapCurrent = 0;
      _tapSets.clear();
      _doneSets = const [];
      _adjustedTotal = 0;
      _saveEntryId = null;
      setState(() {
        _saving = false;
        _phase = _Phase.ownerChanged;
      });
      unawaited(_stopSource());
      unawaited(_releaseAwake());
    }
    return current;
  }

  Future<void> _resolveEntry() async {
    if (!await _gateway.bindOwner()) {
      if (mounted) setState(() => _phase = _Phase.ownerChanged);
      return;
    }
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

  Future<void> _startCamera({bool recoverSession = false}) async {
    if (_cameraRestarting || !_foreground) return;
    _cameraRestarting = true;
    if (!await _verifyOwner() || !mounted || !_foreground) {
      _cameraRestarting = false;
      return;
    }
    final epoch = ++_sourceEpoch;
    if (!recoverSession) setState(() => _phase = _Phase.starting);
    final source = _sourceFactory();
    _source = source;
    if (!recoverSession) _counter = PushUpRepCounter();
    _faceFoundNow = false;
    _lastFaceMs = null;
    try {
      await source.start();
      if (!mounted || !_foreground || epoch != _sourceEpoch || !await _verifyOwner() || !mounted || !_foreground || epoch != _sourceEpoch) {
        await source.dispose();
        return;
      }
      _cameraActive = true;
      _frameSub = source.frames.listen(_onFrame, onError: (_) {
        if (!mounted || epoch != _sourceEpoch) return;
        _autoPauseForFace();
        unawaited(_stopSource());
      });
      _setupEnteredMs = _nowMs;
      _lastSignalReceivedMs = _setupEnteredMs;
      _startTicker();
      if (!mounted) return;
      setState(() {
        _cameraRestarting = false;
        _phase = recoverSession ? _Phase.counting : _Phase.setup;
        if (recoverSession) {
          _paused = true;
          _faceAutoPaused = true;
        }
      });
    } catch (error) {
      if (!mounted || epoch != _sourceEpoch) return;
      final f = error is PushUpSignalFailure
          ? error
          : const PushUpSignalFailure(PushUpSignalFailureKind.failed, 'CAMERA_START_FAILED');
      await _stopSource();
      if (!mounted) return;
      setState(() {
        _failureCode = f.code;
        if (recoverSession) {
          _paused = true;
          _faceAutoPaused = true;
        } else {
          _phase = switch (f.kind) {
            PushUpSignalFailureKind.permissionDenied => _Phase.denied,
            PushUpSignalFailureKind.noFrontCamera => _Phase.noFrontCamera,
            PushUpSignalFailureKind.failed => _Phase.cameraFailed,
          };
        }
      });
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      if (_phase == _Phase.setup || _phase == _Phase.counting) {
        if (++_ownerCheckTicks >= 4 && !_ownerCheckBusy) {
          _ownerCheckTicks = 0;
          _ownerCheckBusy = true;
          unawaited(_verifyOwner().whenComplete(() => _ownerCheckBusy = false));
        }
        if (_phase == _Phase.counting && _mode == PushUpSessionMode.camera &&
            !_paused && _nowMs - _lastSignalReceivedMs >= 1500) {
          _autoPauseForFace();
          // A silent provider has no frames to establish recovery.
          // Release it so the explicit Resume path can reconnect.
          unawaited(_stopSource());
        }
        setState(() {});
      }
    });
  }

  void _autoPauseForFace() {
    if (_phase != _Phase.counting || _mode != PushUpSessionMode.camera) return;
    _stopwatch.stop();
    _counter.pause();
    if (mounted) {
      setState(() {
        _paused = true;
        _faceAutoPaused = true;
        _faceFoundNow = false;
      });
    }
  }

  void _onFrame(PushUpFrame frame) {
    if (!mounted || !_cameraActive) return;
    _lastSignalReceivedMs = _nowMs;
    final scale = frame.faceScale;
    final found = scale != null && scale.isFinite && scale > 0;
    switch (_phase) {
      case _Phase.setup:
        if (found) {
          _counter.observeResting(scale);
          _lastFaceMs = _nowMs;
        }
        if (found != _faceFoundNow) setState(() => _faceFoundNow = found);
      case _Phase.counting:
        if (_mode != PushUpSessionMode.camera) return;
        if (found != _faceFoundNow) setState(() => _faceFoundNow = found);
        if (found) _lastFaceMs = _nowMs;
        if (_paused) return;
        final event = _counter.addSample(found ? scale : null, frame.timestampMs);
        if (event == PushUpEvent.repCounted) {
          unawaited(_hapticTick());
          setState(() {});
        } else if (event == PushUpEvent.faceLost) {
          _autoPauseForFace();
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
    return _nowMs - since > 4000;
  }

  Future<void> _beginSession(PushUpSessionMode mode) async {
    if (_phase == _Phase.counting || _finishing || !_foreground || !await _verifyOwner() || !mounted || !_foreground || _phase == _Phase.counting) return;
    _mode = mode;
    _paused = false;
    _faceAutoPaused = false;
    _sessionStartMs = _nowMs;
    _lastSignalReceivedMs = _sessionStartMs;
    _stopwatch..reset()..start();
    _startTicker();
    setState(() => _phase = _Phase.counting);
    await _enableAwake();
  }

  Future<void> _enableAwake() async {
    final ok = await _keepAwake(true);
    if (!mounted || !_foreground || _phase != _Phase.counting || _finishing || _paused) {
      if (ok) await _keepAwake(false);
      return;
    }
    _keepAwakeOn = ok;
    setState(() => _keepAwakeFailed = !ok);
  }

  Future<void> _startCounting() async {
    if (!_counter.calibrate()) return;
    await _beginSession(PushUpSessionMode.camera);
  }

  Future<void> _useTapMode() async {
    if (_phase == _Phase.counting || _finishing || _tapTransition || !_foreground) return;
    _tapTransition = true;
    try {
      await _stopSource();
      if (!mounted || !_foreground || _phase == _Phase.counting) return;
      _tapCurrent = 0;
      _tapSets.clear();
      _tapSetNumber = 1;
      await _beginSession(PushUpSessionMode.tap);
    } finally {
      _tapTransition = false;
    }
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

  Future<void> _togglePause() async {
    if (_finishing || !await _verifyOwner() || !mounted) return;
    if (!_paused) {
      _stopwatch.stop();
      _counter.pause();
      setState(() => _paused = true);
      return;
    }
    if (_mode == PushUpSessionMode.camera && !_cameraActive) {
      await _startCamera(recoverSession: true);
      return;
    }
    if (_mode == PushUpSessionMode.camera && !_faceFoundNow) return;
    _counter.pause();
    if (_mode == PushUpSessionMode.camera) {
      // Re-acquire a clean arms-extended position before the next rep.
      _counter.requireReleaseBeforeRep();
    }
    _lastSignalReceivedMs = _nowMs;
    _stopwatch.start();
    setState(() {
      _paused = false;
      _faceAutoPaused = false;
    });
    if (!_keepAwakeOn) await _enableAwake();
  }

  void _nextSet() {
    if (_finishing || _currentSetReps == 0) return;
    setState(() {
      if (_mode == PushUpSessionMode.camera) {
        _counter.endSet();
      } else {
        _tapSets.add(_tapCurrent);
        _tapCurrent = 0;
        _tapSetNumber++;
      }
    });
  }

  Future<void> _endSession() async {
    if (_finishing || _phase != _Phase.counting) return;
    _finishing = true;
    _stopwatch.stop();
    _ticker?.cancel();
    _doneSets = List.unmodifiable(_sessionSets);
    _adjustedTotal = _totalReps;
    _doneSeconds = _stopwatch.elapsed.inSeconds;
    // Freeze counters and enter the review immediately; disposal is
    // started first and no camera frames can affect committed totals.
    setState(() {
      _saveFailed = false;
      _phase = _Phase.done;
    });
    unawaited(_stopSource());
    unawaited(_releaseAwake());
  }

  Future<void> _save() async {
    if (_saving || _adjustedTotal <= 0 || _doneSets.isEmpty) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    if (!await _verifyOwner() || !mounted) return;
    try {
      final categoryId = await _gateway.resolveCategoryId();
      if (categoryId == null) throw StateError('no category');
      if (!mounted || !await _verifyOwner()) return;
      final id = _saveEntryId ??= await _gateway.allocateEntryId();
      if (!mounted || !await _verifyOwner()) return;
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
      if (!mounted || !await _verifyOwner()) return;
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
    if (!await _verifyOwner() || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _allowPop = true;
    Navigator.of(context).pop();
    messenger.showSnackBar(
      const SnackBar(
        duration: kAppSnackBarDuration,
        content: Text(PushUpViewStrings.savedSnackbarLine),
      ),
    );
  }

  Future<void> _discard() async {
    if (_saving) return;
    if (_phase == _Phase.counting && !_paused) {
      _stopwatch.stop();
      _counter.pause();
      setState(() => _paused = true);
    }
    if (_adjustedTotal >= 1 || _totalReps >= 1) {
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
    _allowPop = true;
    Navigator.of(context).pop();
  }

  bool get _hasSession => _phase == _Phase.counting || _phase == _Phase.done;
  static const _bg = Color(0xFF0C0C0E);
  static const _violet = Color(0xFF8268FF);
  static const _surface = Color(0xFF17171F);
  static const _muted = Color(0xFFB8B6C8);
  static const _edge = Color(0xFF3D394B);

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _allowPop || (!_hasSession && !_saving),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) unawaited(_discard());
      },
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _bg,
          foregroundColor: Colors.white,
          elevation: 0,
          title: Text(
            _phase == _Phase.done ? PushUpViewStrings.doneTitle : 'Push-Up View',
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          leading: BackButton(onPressed: _saving ? null : () => unawaited(_discard())),
          actions: [
            if (_phase == _Phase.counting)
              Padding(padding: const EdgeInsets.only(right: 14), child: _trackingBadge()),
          ],
        ),
        body: SafeArea(child: _buildBody()),
      ),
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
      _Phase.ownerChanged => _buildProblem(lines: const [
        'Your account changed. This session was not saved.',
      ], allowTapMode: false),
    };
  }

  Widget _buildRationale() {
    return ListView(
      padding: const EdgeInsets.all(24),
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
          OutlinedButton(
            onPressed: () => unawaited(_useTapMode()),
            child: const Text(PushUpViewStrings.useTapModeLabel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(PushUpViewStrings.notNowLabel),
          ),
      ],
    );
  }

  Widget _buildProblem({required List<String> lines, bool allowTapMode = true}) {
    return ListView(
      padding: const EdgeInsets.all(24),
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
          if (allowTapMode) FilledButton(
            onPressed: () => unawaited(_useTapMode()),
            child: const Text(PushUpViewStrings.useTapModeLabel),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(PushUpViewStrings.notNowLabel),
          ),
      ],
    );
  }

  Widget _buildSetup() {
    final source = _source;
    return ListView(
      padding: const EdgeInsets.all(24),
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
          SizedBox(
            height: 260,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ColoredBox(
                color: Colors.black,
                child: source == null
                    ? const Center(child: Icon(Icons.videocam_off_outlined, color: Colors.white54))
                    : Center(child: source.buildPreview(context)),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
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
          if (!_cameraActive) ...[
            OutlinedButton(onPressed: () => unawaited(_startCamera()), child: const Text('Restart camera')),
          ],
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
          if (!_showCantSee) OutlinedButton(
            onPressed: () => unawaited(_useTapMode()),
            child: const Text(PushUpViewStrings.useTapModeLabel),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _cameraActive && _canStart ? () => unawaited(_startCounting()) : null,
            child: const Text(PushUpViewStrings.startLabel),
          ),
      ],
    );
  }

  Widget _trackingBadge() {
    final tap = _mode == PushUpSessionMode.tap;
    final tracking = !tap && _cameraActive && !_paused && _faceFoundNow;
    final label = tap
        ? (_paused ? 'Paused' : 'Tap mode')
        : tracking ? 'Tracking' : (_paused ? 'Paused' : 'Searching');
    return Semantics(
      label: 'Tracking status: $label',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: _surface,
          border: Border.all(color: _edge),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(
            color: tracking ? const Color(0xFF61D867) : _muted,
            shape: BoxShape.circle,
          )),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(color: _muted, fontSize: 12, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  String _displayDuration(int seconds) {
    final saved = PushUpViewStrings.formatDuration(seconds);
    return seconds < 600 ? '0$saved' : saved;
  }

  Widget _statCard(String title, String value, {String? keyName}) {
    return Container(
      key: keyName == null ? null : ValueKey(keyName),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 10),
      decoration: BoxDecoration(
        color: _surface,
        border: Border.all(color: _edge),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(title, textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 14)),
        const SizedBox(height: 6),
        FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: const TextStyle(
          color: Colors.white, fontSize: 34, height: 1.05, fontWeight: FontWeight.w800,
        ))),
      ]),
    );
  }

  Widget _primaryButton(String text, VoidCallback? onPressed) => FilledButton(
    onPressed: onPressed,
    style: FilledButton.styleFrom(
      backgroundColor: _violet, foregroundColor: Colors.white,
      minimumSize: const Size.fromHeight(56),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
  );

  Widget _secondaryButton(String text, VoidCallback? onPressed) => OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      foregroundColor: Colors.white, side: const BorderSide(color: _edge),
      minimumSize: const Size.fromHeight(56),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    child: Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
  );

  Widget _repRing(double size) {
    final body = Container(
      key: const ValueKey('push_up_rep_ring'),
      width: size, height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: _violet, width: math.max(8.0, size * .042)),
        boxShadow: [BoxShadow(color: _violet.withValues(alpha: .14), blurRadius: 24)],
      ),
      child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('$_currentSetReps', style: TextStyle(
          color: Colors.white, fontSize: size * .38, fontWeight: FontWeight.w900, height: 1,
          fontFeatures: const [FontFeature.tabularFigures()],
        )),
        const Text('REPS', style: TextStyle(color: _muted, fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: 1.4)),
      ]))),
    );
    final animated = MediaQuery.disableAnimationsOf(context)
        ? body
        : TweenAnimationBuilder<double>(
          key: ValueKey('rep-pulse-$_currentSetReps'),
          tween: Tween(begin: _currentSetReps == 0 ? 1 : 1.035, end: 1),
          duration: const Duration(milliseconds: 240), curve: Curves.easeOut,
          builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
          child: body,
        );
    if (_mode != PushUpSessionMode.tap) return animated;
    return Semantics(
      button: true, label: 'Add one rep', enabled: !_paused,
      child: InkWell(
        key: const ValueKey('push_up_add_rep'),
        borderRadius: BorderRadius.circular(size),
        onTap: _paused || _finishing ? null : () {
          setState(() => _tapCurrent++);
          unawaited(_hapticTick());
        },
        child: animated,
      ),
    );
  }

  Widget _buildCounting() {
    final isTap = _mode == PushUpSessionMode.tap;
    final canResume = isTap || !_cameraActive || _faceFoundNow;
    return LayoutBuilder(builder: (context, constraints) {
      final size = math.min(320.0, math.min(constraints.maxWidth - 56, constraints.maxHeight * .45)).clamp(170.0, 320.0);
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        children: [
          Center(child: _repRing(size.toDouble())),
          const SizedBox(height: 22),
          if (_faceAutoPaused) ...[
            Text(_cameraActive
              ? (_faceFoundNow ? 'Face found. Resume from the top position.' : PushUpViewStrings.faceLostLine)
              : 'Camera paused. Tap Resume to reconnect.',
              textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 14)),
            if (_failureCode.isNotEmpty && !_cameraActive)
              Text(PushUpViewStrings.cameraFailedLine(_failureCode), textAlign: TextAlign.center, style: const TextStyle(color: _muted)),
            const SizedBox(height: 12),
          ],
          if (isTap) ...[
            const Text('Tap the counter to add 1 rep', textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 13)),
            const SizedBox(height: 10),
          ],
          Row(children: [
            Expanded(child: _statCard('Set', '$_setNumber', keyName: 'push_up_set')),
            const SizedBox(width: 12),
            Expanded(child: _statCard('Session total', '$_totalReps', keyName: 'push_up_total')),
          ]),
          const SizedBox(height: 18),
          Text(_displayDuration(_stopwatch.elapsed.inSeconds), key: const ValueKey('push_up_timer'),
            textAlign: TextAlign.center, style: const TextStyle(
              color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            )),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(isTap || !_cameraActive ? Icons.videocam_off_outlined : Icons.videocam_outlined,
              size: 18, color: _muted),
            const SizedBox(width: 7),
            Flexible(child: Text(isTap ? 'Manual tap counting' :
              _cameraActive ? 'Camera on · On-device' : 'Camera off · On-device',
              textAlign: TextAlign.center, style: const TextStyle(color: _muted, fontSize: 14))),
          ]),
          if (_keepAwakeFailed) ...[
            const SizedBox(height: 8),
            const Text(PushUpViewStrings.keepAwakeFailedLine,
              textAlign: TextAlign.center, style: TextStyle(color: _muted, fontSize: 13)),
          ],
          const SizedBox(height: 20),
          Row(children: [
            Expanded(child: _secondaryButton(_paused ? PushUpViewStrings.resumeLabel : PushUpViewStrings.pauseLabel,
              _finishing || (_paused && !canResume) || _cameraRestarting ? null : () => unawaited(_togglePause()))),
            const SizedBox(width: 12),
            Expanded(child: _primaryButton(PushUpViewStrings.endLabel,
              _finishing ? null : () => unawaited(_endSession()))),
          ]),
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: _currentSetReps > 0 && !_finishing ? _nextSet : null,
            icon: const Icon(Icons.skip_next, size: 18),
            label: const Text(PushUpViewStrings.nextSetLabel),
            style: TextButton.styleFrom(foregroundColor: _muted),
          ),
        ],
      );
    });
  }

  Widget _buildDone() {
    final zeroState = _adjustedTotal == 0;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
      children: [
        Center(child: Container(
          width: 72, height: 72,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: _violet, width: 4)),
          child: const Icon(Icons.check_rounded, color: _violet, size: 42),
        )),
        const SizedBox(height: 12),
        Text('$_adjustedTotal', textAlign: TextAlign.center, key: const ValueKey('push_up_done_total'),
          style: const TextStyle(color: Colors.white, fontSize: 86, height: 1.05, fontWeight: FontWeight.w900)),
        const Text('TOTAL REPS', textAlign: TextAlign.center, style: TextStyle(
          color: _muted, fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(child: _statCard('Sets', '${_doneSets.length}', keyName: 'push_up_done_sets')),
          const SizedBox(width: 12),
          Expanded(child: _statCard('Duration', _displayDuration(_doneSeconds), keyName: 'push_up_done_duration')),
        ]),
        const SizedBox(height: 18),
        if (_mode == PushUpSessionMode.tap)
          const Text(PushUpViewStrings.tapModeLabel, textAlign: TextAlign.center, style: TextStyle(color: _muted)),
        if (zeroState && _doneSets.isEmpty)
          const Text(PushUpViewStrings.zeroRepsDoneLine, textAlign: TextAlign.center,
            style: TextStyle(color: _muted, fontSize: 15)),
        for (var i = 0; i < _doneSets.length; i++) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            child: Row(children: [
              Expanded(child: Text('Set ${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 16))),
              Text('${_doneSets[i]} ${_doneSets[i] == 1 ? 'rep' : 'reps'}',
                style: const TextStyle(color: Colors.white, fontSize: 16)),
            ]),
          ),
          const Divider(height: 1, color: _edge),
        ],
        if (_doneSets.isNotEmpty) Row(
          children: [
            const Expanded(child: Text(PushUpViewStrings.adjustLabel, style: TextStyle(color: _muted, fontSize: 13))),
            IconButton(
              onPressed: _saving || _adjustedTotal <= 0 ? null : () => setState(() => _adjustedTotal--),
              icon: const Icon(Icons.remove_circle_outline, color: _muted),
              tooltip: PushUpViewStrings.stepperDecreaseLabel,
            ),
            IconButton(
              onPressed: _saving ? null : () => setState(() => _adjustedTotal++),
              icon: const Icon(Icons.add_circle_outline, color: _violet),
              tooltip: PushUpViewStrings.stepperIncreaseLabel,
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_saveFailed) ...[
          const Text(PushUpViewStrings.saveFailedLine, textAlign: TextAlign.center,
            style: TextStyle(color: _muted)),
          const SizedBox(height: 8),
        ],
        if (!zeroState && _doneSets.isNotEmpty)
          _primaryButton(_saving ? 'Saving…' : _saveFailed ? PushUpViewStrings.saveRetryLabel : PushUpViewStrings.saveLabel,
            _saving ? null : () => unawaited(_save())),
        TextButton(
          onPressed: _saving ? null : () => unawaited(_discard()),
          style: TextButton.styleFrom(foregroundColor: _muted, minimumSize: const Size.fromHeight(48)),
          child: const Text(PushUpViewStrings.discardLabel, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }
}
