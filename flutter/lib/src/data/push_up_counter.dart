/// Push-Up View — the rep counter (ACCEPTANCE D1).
///
/// Pure Dart, no Flutter imports: the counting core is a
/// two-threshold state machine over face scale (bounding-box
/// width ÷ frame width — the distance proxy; the face grows as
/// it nears the phone). A rep is a full round trip: scale rises
/// past the DOWN threshold (bottom of the push-up), then falls
/// back past the UP threshold — the rep counts on the way up.
/// The thresholds are separated (hysteresis) so hovering near
/// one line can never rattle the count.
///
/// Frames are reduced to one number by the caller and dropped;
/// this class only ever sees numbers and timestamps. Nothing
/// here stores, writes, or transmits an image.
///
/// Thresholds are calibrated from the user, never hardcoded to
/// centimetres: during setup the counter observes the resting
/// (arms-extended) face scale, DOWN = resting × [approachFactor],
/// UP = resting × [releaseFactor]; the first completed rep's
/// peak refines DOWN toward the user's real range.
///
/// Face lost: when no face has been seen for [faceLostAfter],
/// the counter pauses, any half-finished rep is discarded
/// (never counted), and counting resumes cleanly when the face
/// returns — the resume sample itself is never evaluated, so a
/// face reappearing at the bottom cannot complete the rep that
/// was discarded.
library;

enum PushUpEvent {
  /// Nothing changed on this sample.
  none,

  /// A full round trip completed; the count went up by one.
  repCounted,

  /// The face has been missing for the sustained beat; the
  /// counter auto-paused and discarded any half-finished rep.
  faceLost,

  /// The face returned after a loss; counting has resumed.
  faceResumed,
}

enum _Phase { armed, atBottom }

class PushUpRepCounter {
  /// DOWN = resting × this (the face must grow this much past
  /// resting to register the bottom of a rep).
  final double approachFactor;

  /// UP = resting × this (the face must shrink back to this to
  /// complete the rep). Always below [approachFactor].
  final double releaseFactor;

  /// How long the face may be missing before the counter
  /// declares the loss, pauses, and discards a half rep.
  final Duration faceLostAfter;

  PushUpRepCounter({
    this.approachFactor = 1.35,
    this.releaseFactor = 1.12,
    this.faceLostAfter = const Duration(milliseconds: 1500),
  });

  final List<double> _restingSamples = [];
  double? _restingScale;
  double? _downThreshold;
  double? _upThreshold;

  _Phase _phase = _Phase.armed;
  double _peak = 0;
  bool _refined = false;
  bool _awaitRelease = false;

  int _currentSetReps = 0;
  final List<int> _completedSets = [];
  int _setNumber = 1;

  int? _lastFaceMs;
  bool _faceVisible = false;
  bool _faceLost = false;

  bool get isCalibrated => _restingScale != null;

  /// Resting samples observed so far (setup gates Start on
  /// having enough to calibrate from).
  int get restingSampleCount => _restingSamples.length;
  double? get restingScale => _restingScale;
  double? get downThreshold => _downThreshold;
  double? get upThreshold => _upThreshold;

  /// The current set's counted reps.
  int get currentSetReps => _currentSetReps;

  /// 1-based number of the set in progress.
  int get setNumber => _setNumber;

  /// Sets closed with [endSet], in order (only sets that held
  /// at least one rep are recorded).
  List<int> get completedSets => List.unmodifiable(_completedSets);

  /// Every set in the session so far: the closed sets plus the
  /// set in progress when it holds reps. This is the list the
  /// saved payload stores.
  List<int> get sessionSets => [
    ..._completedSets,
    if (_currentSetReps > 0) _currentSetReps,
  ];

  int get totalReps =>
      sessionSets.fold(0, (sum, n) => sum + n);

  /// Whether the most recent sample carried a face.
  bool get faceVisible => _faceVisible;

  /// Whether the counter is in the sustained-loss pause.
  bool get faceLost => _faceLost;

  /// Observes one resting (arms-extended) face scale during
  /// setup. Samples land only before calibration.
  void observeResting(double scale) {
    if (isCalibrated) return;
    if (!scale.isFinite || scale <= 0) return;
    _restingSamples.add(scale);
    if (_restingSamples.length > 60) _restingSamples.removeAt(0);
  }

  /// Sets the thresholds from the observed resting scale (the
  /// median — one glancing sample cannot move it). Returns
  /// false, and calibrates nothing, when too few samples were
  /// observed: the tool must say it cannot measure rather than
  /// guess (ACCEPTANCE D1).
  bool calibrate() {
    if (_restingSamples.length < 3) return false;
    final sorted = [..._restingSamples]..sort();
    final median = sorted[sorted.length ~/ 2];
    _restingScale = median;
    _downThreshold = median * approachFactor;
    _upThreshold = median * releaseFactor;
    return true;
  }

  /// Feeds one frame's face scale (null = no face in frame) at
  /// [timestampMs]. Returns what the sample changed.
  PushUpEvent addSample(double? scale, int timestampMs) {
    if (scale == null || !scale.isFinite || scale <= 0) {
      _faceVisible = false;
      if (!isCalibrated || _faceLost) return PushUpEvent.none;
      final last = _lastFaceMs;
      if (last != null &&
          timestampMs - last >= faceLostAfter.inMilliseconds) {
        _faceLost = true;
        _discardHalfRep();
        _awaitRelease = true;
        return PushUpEvent.faceLost;
      }
      return PushUpEvent.none;
    }

    _faceVisible = true;
    _lastFaceMs = timestampMs;

    if (_faceLost) {
      // The resume sample is never evaluated: a face that
      // reappears at the bottom must not complete the rep the
      // loss already discarded.
      _faceLost = false;
      _phase = _Phase.armed;
      _awaitRelease = !isCalibrated || scale > _upThreshold!;
      return PushUpEvent.faceResumed;
    }

    if (!isCalibrated) return PushUpEvent.none;
    if (_awaitRelease) {
      if (scale <= _upThreshold!) _awaitRelease = false;
      return PushUpEvent.none;
    }

    switch (_phase) {
      case _Phase.armed:
        if (scale >= _downThreshold!) {
          _phase = _Phase.atBottom;
          _peak = scale;
        }
        return PushUpEvent.none;
      case _Phase.atBottom:
        if (scale > _peak) _peak = scale;
        if (scale <= _upThreshold!) {
          _phase = _Phase.armed;
          _currentSetReps++;
          _refineAfterFirstRep();
          return PushUpEvent.repCounted;
        }
        return PushUpEvent.none;
    }
  }

  /// After the first completed rep, DOWN moves toward the
  /// user's real range: 93% of that rep's peak, never above the
  /// calibrated line and never below a floor that keeps it
  /// meaningfully clear of UP.
  void _refineAfterFirstRep() {
    if (_refined) return;
    _refined = true;
    final resting = _restingScale!;
    final refined = _peak * 0.93;
    final floor = resting * 1.20;
    var next = refined < _downThreshold! ? refined : _downThreshold!;
    if (next < floor) next = floor;
    _downThreshold = next;
  }

  void _discardHalfRep() {
    _phase = _Phase.armed;
    _peak = 0;
  }

  /// Manual pause: a half-finished rep is discarded, exactly as
  /// on a face loss — the count only ever holds completed reps.
  void pause() => _discardHalfRep();

  void requireReleaseBeforeRep() {
    _discardHalfRep();
    _awaitRelease = true;
  }

  /// Closes the set in progress and starts the next. A set with
  /// no reps is not recorded, but the set number still advances
  /// (the user did start a new set).
  void endSet() {
    if (_currentSetReps > 0) {
      _completedSets.add(_currentSetReps);
      _currentSetReps = 0;
    }
    _discardHalfRep();
    _setNumber++;
  }
}
