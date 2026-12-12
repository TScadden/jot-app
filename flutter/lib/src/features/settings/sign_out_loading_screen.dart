import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:tabs_lab/src/theme/animations.dart';

/// Sign-out loading screen (founder design, Dec 11, 2026).
///
/// PLACEHOLDER COPY — pending Juno's byte-exact ruling. This is the
/// ONLY copy in the sign-out loading feature (the loading screen
/// itself carries no text at all); a follow-up package swaps the
/// ruled wording in here. Tests reference this constant rather than
/// pinning its literal.
const String signOutFailureMessage =
    '[PLACEHOLDER pending Juno ruling] Sign-out failed.';

/// Mock of record (mock-still.webp / mock-pulse-a.png /
/// mock-pulse-b.png / mock-motion.mp4): a blank deep-navy screen,
/// empty except for one coral-red ECG line running the full width,
/// vertically centered, with a soft neon glow that gently pulses.
/// No spinner, no logo, no text.
const Color signOutLoadingBackground = Color(0xFF07101F);

/// The line's coral-red at the pulse's low point (mock-pulse-b /
/// mock-still core color).
const Color signOutLineCoral = Color(0xFFFF4F5E);

/// The line's core at the pulse's peak, where the mock's neon core
/// runs hot toward a pale peach (mock-pulse-a).
const Color signOutLineHot = Color(0xFFFFB9A3);

/// One full swell-and-ease of the glow (slow, calm loop): 1.6 s up,
/// 1.6 s down.
const Duration signOutPulseHalfPeriod = Duration(milliseconds: 1600);

/// Full-screen, non-dismissible route that hosts [SignOutLoadingScreen]
/// while the sign-out chain is in flight. It appears instantly (no
/// transition, so the first frame after the tap already shows it) and
/// has no barrier to tap away.
class SignOutLoadingRoute extends PageRouteBuilder<void> {
  SignOutLoadingRoute({required ValueListenable<String?> failure})
      : super(
          opaque: true,
          barrierDismissible: false,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          settings: const RouteSettings(name: 'sign_out_loading'),
          pageBuilder: (_, _, _) =>
              SignOutLoadingScreen(failure: failure),
        );
}

/// The loading screen. [failure] stays null while the chain is in
/// flight; when the chain fails the owner sets it to
/// [signOutFailureMessage] and the screen surfaces it beneath the line
/// (the screen stays up — no silent return).
///
/// Dismissal: while [failure] is null the screen cannot be popped by
/// system back or any maybePop (PopScope canPop: false), so the user
/// can never back out into a half-signed-out Settings. Once the chain
/// has failed it is no longer in flight, and back is allowed again.
class SignOutLoadingScreen extends StatefulWidget {
  const SignOutLoadingScreen({super.key, required this.failure});

  final ValueListenable<String?> failure;

  @override
  State<SignOutLoadingScreen> createState() => _SignOutLoadingScreenState();
}

class _SignOutLoadingScreenState extends State<SignOutLoadingScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: signOutPulseHalfPeriod,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion (Audit 6c convention): the glow holds still at
    // mid-swell instead of pulsing.
    if (animationsDisabled(context)) {
      if (_pulse.isAnimating) _pulse.stop();
      _pulse.value = 0.5;
      _started = false;
    } else if (!_started) {
      _started = true;
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: widget.failure,
      builder: (context, failure, _) => PopScope(
        canPop: failure != null,
        child: Scaffold(
          key: const ValueKey('signout_loading_screen'),
          backgroundColor: signOutLoadingBackground,
          body: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedBuilder(
                animation: _pulse,
                builder: (_, _) => CustomPaint(
                  key: const ValueKey('signout_heartbeat_line'),
                  painter: SignOutHeartbeatPainter(
                    glow: Curves.easeInOut.transform(_pulse.value),
                  ),
                  size: Size.infinite,
                ),
              ),
              if (failure != null)
                Align(
                  alignment: const Alignment(0, 0.55),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      failure,
                      key: const ValueKey('signout_failure_message'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white, fontSize: 16, height: 1.4),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The heartbeat line, traced from mock-still.webp: two beats across
/// the full width, each a flat run, a small P bump, a Q dip, one tall
/// R spike, a deep S trough, back to baseline. Points are (x as a
/// fraction of width, y offset from the vertical center as a fraction
/// of width), so the shape keeps the mock's proportions on any screen.
///
/// [glow] (0..1) is the animated parameter: it swells the halo's blur,
/// width and opacity and warms the core toward [signOutLineHot].
class SignOutHeartbeatPainter extends CustomPainter {
  SignOutHeartbeatPainter({required this.glow});

  final double glow;

  static const List<Offset> beatPoints = <Offset>[
    Offset(0.000, 0.000),
    Offset(0.147, 0.000),
    Offset(0.188, -0.040),
    Offset(0.232, 0.052),
    Offset(0.270, -0.243),
    Offset(0.311, 0.230),
    Offset(0.340, 0.000),
    Offset(0.580, 0.000),
    Offset(0.623, -0.040),
    Offset(0.667, 0.052),
    Offset(0.705, -0.243),
    Offset(0.744, 0.230),
    Offset(0.776, 0.000),
    Offset(1.000, 0.000),
  ];

  Path _path(Size size) {
    final w = size.width;
    final cy = size.height / 2;
    final path = Path();
    for (var i = 0; i < beatPoints.length; i++) {
      final p = beatPoints[i];
      final x = p.dx * w;
      final y = cy + p.dy * w;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final g = glow.clamp(0.0, 1.0);
    final path = _path(size);
    final core = math.max(2.5, math.min(6.0, size.width * 0.008));

    Paint stroke(Color color, double width, double blur) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..maskFilter =
          blur > 0 ? MaskFilter.blur(BlurStyle.normal, blur) : null;

    // Broad bloom — the soft neon haze that swells out around the
    // line at the pulse's peak (mock-pulse-a) and all but fades at
    // its low point (mock-pulse-b).
    canvas.drawPath(
      path,
      stroke(
        signOutLineCoral.withValues(alpha: 0.05 + 0.30 * g),
        core * (6 + 14 * g),
        core * (4 + 10 * g),
      ),
    );
    // Outer halo.
    canvas.drawPath(
      path,
      stroke(
        signOutLineCoral.withValues(alpha: 0.18 + 0.37 * g),
        core * (4 + 4 * g),
        core * (2.5 + 3.5 * g),
      ),
    );
    // Tight inner glow hugging the line.
    canvas.drawPath(
      path,
      stroke(
        signOutLineCoral.withValues(alpha: 0.45 + 0.35 * g),
        core * 2,
        core * (0.8 + 0.8 * g),
      ),
    );
    // The line itself.
    canvas.drawPath(
      path,
      stroke(
        Color.lerp(signOutLineCoral, signOutLineHot, 0.7 * g)!,
        core,
        0,
      ),
    );
  }

  @override
  bool shouldRepaint(covariant SignOutHeartbeatPainter old) =>
      old.glow != glow;
}
