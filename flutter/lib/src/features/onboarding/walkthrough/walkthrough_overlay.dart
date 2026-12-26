import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/features/onboarding/walkthrough/walkthrough_anchors.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// One stop on the tour.
@immutable
class WalkthroughStep {
  final WalkthroughSpot spot;
  final String title;
  final String body;

  const WalkthroughStep(this.spot, this.title, this.body);
}

/// The founder-approved script (Dec 24, 2026 mock, option A). Copy
/// is deliberately about WHY a thing matters, not what it is
/// called; the tour never claims a tap does something it doesn't.
const List<WalkthroughStep> kWalkthroughSteps = [
  WalkthroughStep(
    WalkthroughSpot.feeling,
    'How are you feeling?',
    "Tap a number every morning. It takes a second and it's what "
        'most of your trends are built on.',
  ),
  WalkthroughStep(
    WalkthroughSpot.rings,
    'Your day at a glance',
    'Your selected health readings come from connected data. '
        'Tap a ring to choose which metric appears here.',
  ),
  WalkthroughStep(
    WalkthroughSpot.dailyScore,
    'Your Daily Score',
    'One number for how the day is going. Tap it to see what '
        'pushed it up or down.',
  ),
  WalkthroughStep(
    WalkthroughSpot.logs,
    'Everything you log',
    'Meals, symptoms, water, meds. This counts today\u2019s entries '
        '— tap to open the full log.',
  ),
  WalkthroughStep(
    WalkthroughSpot.dock,
    'Getting around',
    'Home, your tools, quick log and heart. The pencil is the '
        'fastest way to log anything.',
  ),
  WalkthroughStep(
    WalkthroughSpot.menu,
    'You, and your settings',
    'Profile, gems and streak live behind the menu. The gear is '
        'reminders, units and connections.',
  ),
];

/// Shows the first-run spotlight tour over whatever is on screen
/// (Home, in practice) and completes when the user finishes or
/// skips it.
///
/// It runs in the root [Overlay] rather than as a route, so the
/// floating nav dock — which lives above Home's own content — is
/// inside the dimmed area and can be spotlighted like anything
/// else. Nothing underneath is interactive while it is up: every
/// tap lands on the overlay, so a user cannot half-navigate away
/// mid-tour and leave the spotlight pointing at a rect that is no
/// longer there.
Future<void> showFirstRunWalkthrough(BuildContext context) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return Future<void>.value();
  final done = Completer<void>();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _WalkthroughLayer(
      onClose: () {
        if (done.isCompleted) return;
        entry.remove();
        done.complete();
      },
    ),
  );
  overlay.insert(entry);
  return done.future;
}

/// The existing tour, opened explicitly from the dev Settings action.
/// A transparent route keeps Home and the dock painted underneath
/// and gives system Back a real route to dismiss. The ordinary
/// first-run overlay and its one-shot flag path are unchanged.
class WalkthroughReplayRoute extends PageRouteBuilder<void> {
  WalkthroughReplayRoute()
      : super(
          opaque: false,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, _, _) => _WalkthroughLayer(
            onClose: () {
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop();
              }
            },
          ),
        );
}

class _WalkthroughLayer extends StatefulWidget {
  final VoidCallback onClose;

  const _WalkthroughLayer({required this.onClose});

  @override
  State<_WalkthroughLayer> createState() => _WalkthroughLayerState();
}

/// -1 is the opening card, [kWalkthroughSteps.length] the closing
/// one; everything between is a spotlight stop.
class _WalkthroughLayerState extends State<_WalkthroughLayer> {
  int _index = -1;

  /// Only the stops whose anchors are actually on screen. Resolved
  /// once per run (right as the tour starts) so the dot count and
  /// the steps agree, and so a layout that has no dock or no
  /// feeling strip simply has a shorter tour.
  List<WalkthroughStep> _steps = kWalkthroughSteps;

  void _start() {
    final live = [
      for (final step in kWalkthroughSteps)
        if (WalkthroughAnchors.rectOf(step.spot) != null) step,
    ];
    setState(() {
      _steps = live;
      _index = live.isEmpty ? live.length : 0;
    });
  }

  void _next() {
    if (_index >= _steps.length - 1) {
      setState(() => _index = _steps.length);
    } else {
      setState(() => _index += 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    if (_index < 0 || _index >= _steps.length) {
      return _WalkthroughCurtain(
        finished: _index >= _steps.length,
        onPrimary: _index >= _steps.length ? widget.onClose : _start,
        onSkip: widget.onClose,
      );
    }
    final step = _steps[_index];
    // The rect is re-read on every build: a scroll or a rebuild
    // underneath moves the spot, and a stale rect would spotlight
    // empty background.
    final rect = WalkthroughAnchors.rectOf(step.spot);
    if (rect == null) {
      // The spot vanished under us (an async load dropped a
      // banner, say). Don't point at nothing — move on.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _next();
      });
      return const SizedBox.shrink();
    }
    final hole = rect.inflate(6);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          // Swallows every tap: the screen underneath is frozen
          // for the length of the tour.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _next,
              child: AnimatedSpotlight(hole: hole),
            ),
          ),
          _CoachCard(
            key: const ValueKey('walkthrough_coach_card'),
            step: step,
            index: _index,
            count: _steps.length,
            hole: hole,
            screen: media.size,
            safeBottom: media.padding.bottom,
            onNext: _next,
            onSkip: widget.onClose,
          ),
        ],
      ),
    );
  }
}

/// The dim sheet with a rounded hole punched in it, animating from
/// one stop to the next.
class AnimatedSpotlight extends StatelessWidget {
  final Rect hole;

  const AnimatedSpotlight({super.key, required this.hole});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Rect?>(
      tween: RectTween(end: hole),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => CustomPaint(
        painter: _SpotlightPainter(value ?? hole),
        size: Size.infinite,
      ),
    );
  }
}

class _SpotlightPainter extends CustomPainter {
  final Rect hole;

  _SpotlightPainter(this.hole);

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(hole, const Radius.circular(18));
    final sheet = Path()..addRect(Offset.zero & size);
    final cut = Path()..addRRect(rrect);
    canvas.drawPath(
      Path.combine(PathOperation.difference, sheet, cut),
      Paint()..color = const Color(0xD1050409),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = NotelColors.primary.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(_SpotlightPainter old) => old.hole != hole;
}

/// The tip card. It sits under the spotlit rect when there is room
/// below it, and above it otherwise, so the card never covers the
/// thing it is describing.
class _CoachCard extends StatelessWidget {
  final WalkthroughStep step;
  final int index;
  final int count;
  final Rect hole;
  final Size screen;
  final double safeBottom;
  final VoidCallback onNext;
  final VoidCallback onSkip;

  const _CoachCard({
    super.key,
    required this.step,
    required this.index,
    required this.count,
    required this.hole,
    required this.screen,
    required this.safeBottom,
    required this.onNext,
    required this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    // A generous estimate: the card is 3 short lines of body plus
    // its footer, and it grows with the text scale.
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final estimate = (190 * scale).clamp(190.0, 420.0);
    final below = hole.bottom + 18;
    final fitsBelow = below + estimate + safeBottom + 12 <= screen.height;
    final top = fitsBelow
        ? below
        : (hole.top - estimate - 18).clamp(16.0, screen.height - estimate);
    return Positioned(
      left: 14,
      right: 14,
      top: top,
      child: Container(
        decoration: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: NotelColors.cardBorder),
          boxShadow: const [
            BoxShadow(
              color: Color(0x8C000000),
              blurRadius: 30,
              offset: Offset(0, 14),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Image.asset(
                  kCoachFullAsset,
                  width: 48,
                  excludeFromSemantics: true,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        step.title,
                        style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        step.body,
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 13.5,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Semantics(
                  label: 'Step ${index + 1} of $count',
                  child: Row(
                    children: [
                      for (var i = 0; i < count; i++)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Container(
                            width: i == index ? 18 : 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: i == index
                                  ? NotelColors.primary
                                  : NotelColors.cardBorder,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const Spacer(),
                TextButton(
                  key: const ValueKey('walkthrough_skip'),
                  onPressed: onSkip,
                  child: Text(
                    'Skip',
                    style: TextStyle(color: NotelColors.textSecondary),
                  ),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  key: const ValueKey('walkthrough_next'),
                  onPressed: onNext,
                  style: FilledButton.styleFrom(
                    backgroundColor: NotelColors.primary,
                    foregroundColor: NotelColors.primaryText,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 12),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(index == count - 1 ? 'Done' : 'Next'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The opening and closing full-screen cards.
class _WalkthroughCurtain extends StatelessWidget {
  final bool finished;
  final VoidCallback onPrimary;
  final VoidCallback onSkip;

  const _WalkthroughCurtain({
    required this.finished,
    required this.onPrimary,
    required this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('walkthrough_curtain'),
      color: const Color(0xE6070610),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(30),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset(
                  kCoachFullAsset,
                  width: 150,
                  excludeFromSemantics: true,
                ),
                const SizedBox(height: 16),
                Text(
                  finished ? "That's the tour" : "You're all set up",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  finished
                      ? 'Log one thing today and your first chest '
                          "opens. I'll be on the home screen if you "
                          'need me.'
                      : "I'm $kCoachName. Give me 30 seconds and I'll "
                          'show you where everything lives.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 22),
                FilledButton(
                  key: const ValueKey('walkthrough_start'),
                  onPressed: onPrimary,
                  style: FilledButton.styleFrom(
                    backgroundColor: NotelColors.primary,
                    foregroundColor: NotelColors.primaryText,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 28, vertical: 14),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(finished ? 'Got it' : 'Show me around'),
                ),
                if (!finished)
                  TextButton(
                    key: const ValueKey('walkthrough_decline'),
                    onPressed: onSkip,
                    child: Text(
                      "I'll poke around myself",
                      style: TextStyle(color: NotelColors.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
