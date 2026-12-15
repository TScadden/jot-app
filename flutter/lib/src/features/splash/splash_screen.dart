import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/theme/animations.dart';

/// Opening splash replacement (founder-directed Dec 1, 2026; trial
/// package #2, ending REVISED by the founder the same day). Port of
/// the approved stage render (tabs_splash_shift_anim_v9, scenes.shift,
/// D=4.5) into a 540×960 stage space, scaled to the real screen by
/// fraction. The stage pivots scale/rotation about the logo's own
/// center, so the logo center is exactly (118 + tx(t), 480) at all
/// times:
///
/// - Background fixed #080E1A (branded opening, both themes).
/// - The note logo (120 stage-px) blooms in at stage center
///   (270, 480): opacity seg(t, 0, 0.40) linear in, scale 0.70→1.00
///   easeOutBack over 0–0.55s; then glides left to the side position
///   (118, 480) over 0.55–1.05s (gl = easeInOutCubic).
/// - An ECG trace draws out of the logo's right edge across the
///   screen over 1.10–2.30s (easeInOutCubic along the path length),
///   then fades ALL the way out over 2.30–2.75s — gone.
/// - "Tabs" word (Dec 12, 2026 founder reversal of the Dec 1 "no
///   text on splash" rule, for this one word in this one place only):
///   a real [Text] widget ('Tabs', Nunito weight 800, #8B7FFF, ~57
///   stage-px scaled by stage width, TextScaler.noScaling, wrapped
///   in [ExcludeSemantics]) positioned at left x=198 (trace start
///   x=186 + 12) with its alphabetic baseline at y=474 (trace
///   baseline y=480 minus the 6 stage-px gap). Mounted from t=0 and
///   clipped via [ClipRect]: revealed left-to-right by
///   [openingTraceProgressAt] over 1.10–2.30s, then erased from the
///   left by the spin-return progress behind [openingLogoRotationAt]
///   over 2.60–3.20s (zero visible width before 1.10s and from
///   3.20s on).
/// - 2.60–3.20s the logo SPINS back to center: ret =
///   easeInOutCubic(seg(t, 2.60, 3.20)); center x = 118 + 152·ret,
///   rotation = 360°·ret about its own center (clockwise); y stays
///   480, scale stays 1.00.
/// - 3.30–3.80s the logo fades out at center (opacity ×=
///   1 − seg(t, 3.30, 3.80), linear) until it disappears.
/// - At 3.90s AppFlow slides the now-empty splash up and off (its
///   550ms exit sweep owns that part; see main.dart).
/// - Exactly ONE heartbeat (lub-dub) plays at t = 1.55s so the lub
///   lands as the QRS spike completes. No other sound.
///
/// tx(t) = 152·(1 − gl(t)) + 152·ret(t) composes the glide out and
/// the spin return into the single center-x formula below.
///
/// HARD NEGATIVES (founder-removed): no glow halo around the logo,
/// no tagline, no pulse ring, and no other text (the Dec 12, 2026
/// founder reversal permits only the single "Tabs" word above).
///
/// Reduced motion (Audit 6c convention, coordinator ruling for the
/// revised ending): the COMPLETE static composition renders without
/// the "Tabs" word — logo at center (270, 480) full opacity, trace
/// fully drawn at full opacity, no Text, no Opacity/Transform
/// animation wrappers, no controller, no sound — and AppFlow removes
/// it instantly at 3900ms.
///
/// Audio behavior (Dec 2, 2026): the heartbeat plays through
/// [openingHeartbeatAudioContext], which never requests Android
/// audio focus — it mixes over music playing in other apps instead
/// of stopping it (the plugin default took focus and paused the
/// user's music). The Opening sound setting (Settings → Customize,
/// default ON) suppresses the heartbeat entirely when OFF: no
/// player is invoked and the animation is unchanged.

// ── Stage geometry ─────────────────────────────────────────────────

/// Stage width the timeline math is authored in.
const double openingStageWidth = 540;

/// Stage height the timeline math is authored in.
const double openingStageHeight = 960;

/// Trace and "Tabs" word color (#8B7FFF).
const Color _openingTraceColor = Color(0xFF8B7FFF);

/// Gap in stage px between the trace baseline (y=480) and the
/// alphabetic baseline of the "Tabs" word (y=474).
const double openingWordBaselineGapStagePx = 6.0;

/// Stage-X left edge of the "Tabs" word (trace start M186 480 + 12).
const double _openingWordLeftStageX = 186.0 + 12.0;

/// Stage-Y baseline of the ECG trace.
const double _openingTraceBaselineStageY = 480.0;

/// Stage-px font size for the "Tabs" word (scaled by stage width).
const double _openingWordFontSizeStagePx = 57.0;

/// Total internal opening duration: AppFlow dismisses the splash at
/// this point and runs its 550ms exit sweep (3.90–4.45s overall).
const int openingDurationMs = 3900;

/// When the single heartbeat fires (the clip's lub onset is 0.251s
/// in, so the lub lands at ~1.80s as the QRS spike completes).
const int openingHeartbeatAtMs = 1550;

double _seg(int ms, int startMs, int endMs) =>
    ((ms - startMs) / (endMs - startMs)).clamp(0.0, 1.0);

/// The stage source's easeInOutCubic, as the standard polynomial
/// (4t³ / 1 − (−2t+2)³/2): f(0.5) = 0.5 exactly, which the pinned
/// mid-spin values (t=2.90 → x=194, rotation=180°) require.
/// (Flutter's Curves.easeInOutCubic is a bézier approximation that
/// reads ≈0.517 at 0.5 and would miss those values.)
double _easeInOutCubic(double t) =>
    t < 0.5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3) / 2;

/// The stage source's easeOutBack polynomial:
/// 1 + 2.70158·(t−1)³ + 1.70158·(t−1)².
double _easeOutBack(double t) {
  final u = t - 1;
  return 1 + 2.70158 * u * u * u + 1.70158 * u * u;
}

/// The leftward glide factor: easeInOutCubic over 550–1050ms.
double _glideAt(int ms) => _easeInOutCubic(_seg(ms, 550, 1050));

/// The spin-return factor: easeInOutCubic over 2600–3200ms.
double _returnAt(int ms) => _easeInOutCubic(_seg(ms, 2600, 3200));

/// Logo opacity: linear in over 0–400ms, back out linearly over
/// 3300–3800ms (the two factors multiply).
double openingLogoOpacityAt(int ms) =>
    _seg(ms, 0, 400) * (1.0 - _seg(ms, 3300, 3800));

/// Logo scale: 0.70→1.00 with easeOutBack over 0–550ms, then 1.
double openingLogoScaleAt(int ms) => 0.70 + 0.30 * _easeOutBack(_seg(ms, 0, 550));

/// Logo center in stage coordinates: x = 118 + tx(t) with
/// tx(t) = 152·(1 − gl(t)) + 152·ret(t); y is 480 at all times (the
/// stage pivots about the logo's own center — no y drift).
Offset openingLogoCenterAt(int ms) =>
    Offset(118 + 152 * (1 - _glideAt(ms)) + 152 * _returnAt(ms), 480);

/// Logo rotation in degrees: one full clockwise turn driven by the
/// spin-return factor, 360·ret(t) — 0 before 2600ms, 360 from
/// 3200ms on.
double openingLogoRotationAt(int ms) => 360.0 * _returnAt(ms);

/// ECG trace draw progress: easeInOutCubic along the path length
/// over 1100–2300ms.
double openingTraceProgressAt(int ms) =>
    _easeInOutCubic(_seg(ms, 1100, 2300));

/// ECG trace opacity: 1.00 until 2300ms, fading linearly to 0.00 by
/// 2750ms — all the way into the background, gone.
double openingTraceOpacityAt(int ms) => 1.0 - _seg(ms, 2300, 2750);

/// The heartbeat's audio context (founder fix, Dec 2, 2026: "the
/// opening screen stops my music"). Every field sits at the
/// audioplayers default EXCEPT the Android audio focus, which is
/// [AndroidAudioFocus.none]: the player never requests audio
/// focus, so Android never delivers AUDIOFOCUS_LOSS to whatever
/// else is playing (Spotify, Scadify, …) — the heartbeat mixes
/// over the user's music at full volume, no pause, no duck. With
/// the plugin default (`AndroidAudioFocus.gain`) the heartbeat's
/// play request took focus for itself and stopped the music.
final AudioContext openingHeartbeatAudioContext = AudioContext(
  android: const AudioContextAndroid(
    audioFocus: AndroidAudioFocus.none,
  ),
);

/// Injectable heartbeat playback for tests. The default (null) is
/// the real audioplayers implementation.
typedef OpeningHeartbeatPlayer = Future<void> Function();

/// Injectable read of the Opening sound setting for tests. The
/// default (null) reads [SettingsStore.getOpeningSoundEnabled].
typedef OpeningSoundSettingReader = Future<bool> Function();

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key, this.heartbeatPlayer, this.openingSoundEnabled});

  /// Test seam for the one-shot heartbeat at t = 1550ms. When null,
  /// the bundled `assets/audio/heartbeat.wav` plays via audioplayers.
  final OpeningHeartbeatPlayer? heartbeatPlayer;

  /// Test seam for the Opening sound setting (Settings →
  /// Customize, default ON). When the resolved value is false,
  /// the heartbeat is never played at all — no player is invoked;
  /// the animation is identical. A read failure resolves to ON:
  /// the sound is the shipped default and a broken store must
  /// never silence it.
  final OpeningSoundSettingReader? openingSoundEnabled;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Timer? _heartbeatTimer;
  AudioPlayer? _audioPlayer;
  bool _started = false;
  bool _reducedMotion = false;
  bool _heartbeatFired = false;

  /// The Opening sound setting, resolved once when the opening
  /// starts so the read overlaps the 1550ms runway instead of
  /// delaying the heartbeat at fire time.
  Future<bool>? _openingSoundFuture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Runs once, before the first build (inherited widgets — the
    // reduced-motion flag — can't be read in initState).
    if (_started) return;
    _started = true;
    _reducedMotion = animationsDisabled(context);
    if (_reducedMotion) {
      // Static complete composition: no controller, no sound timer.
      return;
    }
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: openingDurationMs),
    )..forward();
    _openingSoundFuture = _resolveOpeningSound();
    _heartbeatTimer = Timer(
      const Duration(milliseconds: openingHeartbeatAtMs),
      _fireHeartbeat,
    );
  }

  /// The Opening sound setting through the injected seam or the
  /// store. Never throws: any failure resolves to ON (see
  /// [SplashScreen.openingSoundEnabled]).
  Future<bool> _resolveOpeningSound() async {
    try {
      final reader = widget.openingSoundEnabled;
      if (reader != null) return await reader();
      return await SettingsStore().getOpeningSoundEnabled();
    } catch (_) {
      return true;
    }
  }

  void _fireHeartbeat() {
    if (!mounted || _heartbeatFired) return;
    _heartbeatFired = true;
    unawaited(_fireHeartbeatGated());
  }

  Future<void> _fireHeartbeatGated() async {
    // Opening sound OFF: the heartbeat is never played — no
    // player is constructed or invoked at all. The animation
    // above is untouched either way.
    final enabled = await (_openingSoundFuture ?? _resolveOpeningSound());
    if (!enabled || !mounted) return;
    final player = widget.heartbeatPlayer;
    try {
      if (player != null) {
        await player();
      } else {
        await _playRealHeartbeat();
      }
    } catch (_) {
      // Audio failure can never break app start.
    }
  }

  Future<void> _playRealHeartbeat() async {
    try {
      // Capability probe BEFORE constructing any AudioPlayer.
      // Constructing one starts audioplayers' global scope, whose
      // event-channel subscription surfaces a MissingPluginException
      // through the services layer — uncatchable from app code —
      // in environments where the plugin is not registered (widget
      // tests). Probing the plugin's own global channel with its
      // 'init' call fails as an ordinary catchable future error
      // instead; where the plugin IS present, 'init' is the same
      // call the plugin makes itself (idempotent) and playback
      // proceeds. Audio failure can never break app start.
      await const MethodChannel('xyz.luan/audioplayers.global')
          .invokeMethod<void>('init');
      final player = _audioPlayer ??= AudioPlayer();
      // No audio focus, ever (see openingHeartbeatAudioContext):
      // the heartbeat mixes over the user's other audio instead
      // of stopping it.
      await player.setAudioContext(openingHeartbeatAudioContext);
      await player.play(AssetSource('audio/heartbeat.wav'));
    } catch (_) {
      // Plugin absent or audio failure: never break app start.
    }
  }

  /// Returns a future that completes with null if [future] errors,
  /// so plugin teardown failures never surface as unhandled async
  /// errors.
  static Future<void> _swallowErrors(Future<void> future) async {
    try {
      await future;
    } catch (_) {}
  }

  @override
  void dispose() {
    _heartbeatTimer?.cancel();
    _controller?.dispose();
    final player = _audioPlayer;
    if (player != null) {
      // Error-swallowing: a failing dispose must not surface as an
      // unhandled async error (see _fireHeartbeat).
      unawaited(_swallowErrors(player.dispose()));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF080E1A),
      body: _reducedMotion
          ? const _OpeningFrame(
              logoCenterStage: Offset(270, 480),
              logoOpacity: 1.0,
              logoScale: 1.0,
              logoRotationDeg: 0.0,
              traceProgress: 1.0,
              traceOpacity: 1.0,
              animated: false,
            )
          : AnimatedBuilder(
              animation: _controller!,
              builder: (context, _) {
                final ms = (_controller!.value * openingDurationMs).round();
                return _OpeningFrame(
                  logoCenterStage: openingLogoCenterAt(ms),
                  logoOpacity: openingLogoOpacityAt(ms),
                  logoScale: openingLogoScaleAt(ms),
                  logoRotationDeg: openingLogoRotationAt(ms),
                  traceProgress: openingTraceProgressAt(ms),
                  traceOpacity: openingTraceOpacityAt(ms),
                  animated: true,
                );
              },
            ),
    );
  }
}

/// One frame of the opening, laid out in stage fractions of the real
/// size. Scale and rotation pivot about the logo's own center
/// (Transform defaults), so the visual center never drifts. When
/// [animated] is false (reduced motion) the logo renders bare — no
/// Opacity/Transform wrappers at all (Audit 6c).
class _OpeningFrame extends StatelessWidget {
  const _OpeningFrame({
    required this.logoCenterStage,
    required this.logoOpacity,
    required this.logoScale,
    required this.logoRotationDeg,
    required this.traceProgress,
    required this.traceOpacity,
    required this.animated,
  });

  final Offset logoCenterStage;
  final double logoOpacity;
  final double logoScale;
  final double logoRotationDeg;
  final double traceProgress;
  final double traceOpacity;
  final bool animated;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final sx = w / openingStageWidth;
        final sy = h / openingStageHeight;
        final logoSize = 120 * sx;
        final center = Offset(
          logoCenterStage.dx * sx,
          logoCenterStage.dy * sy,
        );
        final wordBaselineY =
            (_openingTraceBaselineStageY - openingWordBaselineGapStagePx) * sy;
        Widget logo = Image.asset(
          'assets/images/ic_tabs_note.png',
          width: logoSize,
          height: logoSize,
        );
        if (animated) {
          logo = Opacity(
            opacity: logoOpacity,
            child: Transform.rotate(
              angle: logoRotationDeg * math.pi / 180,
              child: Transform.scale(scale: logoScale, child: logo),
            ),
          );
        }
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                // Ship marker (ACCEPTANCE R8): keep this literal exact.
                key: const ValueKey('tabs_opening_trace_v2'),
                painter: _OpeningTracePainter(
                  progress: traceProgress,
                  opacity: traceOpacity,
                ),
              ),
            ),
            if (animated)
              Positioned(
                left: _openingWordLeftStageX * sx,
                top: 0,
                child: Baseline(
                  baseline: wordBaselineY,
                  baselineType: TextBaseline.alphabetic,
                  child: ExcludeSemantics(
                    child: ClipRect(
                      clipper: _OpeningWordClipper(
                        revealProgress: traceProgress,
                        eraseProgress: logoRotationDeg / 360.0,
                      ),
                      child: Text(
                        'Tabs',
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontFamily: 'Nunito',
                          fontSize: _openingWordFontSizeStagePx * sx,
                          fontWeight: FontWeight.w800,
                          fontVariations: const [FontVariation('wght', 800)],
                          color: _openingTraceColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: center.dx - logoSize / 2,
              top: center.dy - logoSize / 2,
              width: logoSize,
              height: logoSize,
              child: logo,
            ),
          ],
        );
      },
    );
  }
}

/// Horizontal reveal/erase clipper for the "Tabs" word:
/// - Reveal (1100–2300ms): right edge tracks [revealProgress] * width.
/// - Erase (2600–3200ms): left edge tracks [eraseProgress] * width.
class _OpeningWordClipper extends CustomClipper<Rect> {
  const _OpeningWordClipper({
    required this.revealProgress,
    required this.eraseProgress,
  });

  final double revealProgress;
  final double eraseProgress;

  @override
  Rect getClip(Size size) {
    final left = (eraseProgress * size.width).clamp(0.0, size.width);
    final right = (revealProgress * size.width).clamp(left, size.width);
    return Rect.fromLTRB(left, 0, right, size.height);
  }

  @override
  bool shouldReclip(covariant _OpeningWordClipper oldClipper) =>
      oldClipper.revealProgress != revealProgress ||
      oldClipper.eraseProgress != eraseProgress;
}

/// The ECG trace, authored in stage coordinates:
/// M186 480 H385 l10 −14 l9 26 l12 −88 l12 108 l9 −22 H556 —
/// flat, a small P-wave, ONE tall QRS spike ~62% across, flat out.
/// Drawn up to [progress] of the total path length, stroked in
/// 0xFF8B7FFF at 5 stage-px with round caps/joins over a soft
/// blurred under-stroke (the stage's drop-shadow equivalent).
class _OpeningTracePainter extends CustomPainter {
  _OpeningTracePainter({required this.progress, required this.opacity});

  final double progress;
  final double opacity;

  static const _points = <Offset>[
    Offset(186, 480),
    Offset(385, 480),
    Offset(395, 466),
    Offset(404, 492),
    Offset(416, 404),
    Offset(428, 512),
    Offset(437, 490),
    Offset(556, 490),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0 || opacity <= 0) return;
    final sx = size.width / openingStageWidth;
    final sy = size.height / openingStageHeight;
    final full = Path()..moveTo(_points.first.dx * sx, _points.first.dy * sy);
    for (final p in _points.skip(1)) {
      full.lineTo(p.dx * sx, p.dy * sy);
    }
    final metric = full.computeMetrics().first;
    final drawn = metric.extractPath(0, metric.length * progress);
    // Soft under-stroke glow (drop-shadow equivalent).
    canvas.drawPath(
      drawn,
      Paint()
        ..color = _openingTraceColor.withValues(alpha: 0.35 * opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 13 * sx
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 4 * sx),
    );
    canvas.drawPath(
      drawn,
      Paint()
        ..color = _openingTraceColor.withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5 * sx
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _OpeningTracePainter old) =>
      old.progress != progress || old.opacity != opacity;
}
