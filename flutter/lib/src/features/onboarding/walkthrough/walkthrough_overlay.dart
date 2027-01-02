import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';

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
    'Calories, sleep and resting heart rate come straight from '
        'your watch — nothing to type in.',
  ),
  WalkthroughStep(
    WalkthroughSpot.dailyScore,
    'Today Summary',
    'See today’s medications and habits when available. Tap the '
        'Daily Score for what contributed to your score.',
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
  Rect? _lastRect;
  @override
  void initState() {
    super.initState();
    WalkthroughAnchors.addListener(_anchorChanged);
  }

  void _anchorChanged() {
    if (!mounted || _index < 0 || _index >= _steps.length) return;
    final rect = WalkthroughAnchors.rectOf(_steps[_index].spot);
    if (rect != _lastRect) setState(() {});
  }

  @override
  void dispose() {
    WalkthroughAnchors.removeListener(_anchorChanged);
    super.dispose();
  }

  void _start() {
    final live = [
      for (final step in kWalkthroughSteps)
        if (WalkthroughAnchors.rectOf(step.spot) != null) step,
    ];
    setState(() {
      _steps = live;
      _index = live.isEmpty ? live.length : 0;
    });
    // Anchor mount/unmount notifications re-resolve this step after
    // asynchronous account lookup; never spotlight the replacement AI.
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
    _lastRect = rect;
    final padding = media.viewPadding;
    final safe = Rect.fromLTRB(
      padding.left + 2, padding.top + 2,
      media.size.width - padding.right - 2,
      media.size.height - padding.bottom - 2,
    );
    final isDock = step.spot == WalkthroughSpot.dock;
    final candidate = rect?.inflate(isDock ? 3 : 5).intersect(safe);
    if (candidate == null || candidate.isEmpty) {
      // The spot vanished under us (an async load dropped a
      // banner, say). Don't point at nothing — move on.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _next();
      });
      // Keep the screen dimmed and untappable through this transition.
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: const ColoredBox(color: Color(0xD1050409)),
      );
    }
    final hole = candidate;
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
              child: AnimatedSpotlight(hole: hole, pill: isDock),
            ),
          ),
          _CoachCard(
            key: const ValueKey('walkthrough_coach_card'),
            step: step,
            index: _index,
            count: _steps.length,
            hole: hole,
            screen: media.size,
            safePadding: media.viewPadding,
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
  final bool pill;

  const AnimatedSpotlight({super.key, required this.hole, this.pill = false});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Rect?>(
      tween: RectTween(end: hole),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => CustomPaint(
        painter: _SpotlightPainter(value ?? hole, pill),
        size: Size.infinite,
      ),
    );
  }
}

class _SpotlightPainter extends CustomPainter {
  final Rect hole;
  final bool pill;

  _SpotlightPainter(this.hole, this.pill);

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
        hole, Radius.circular(pill ? hole.height / 2 : 18));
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
  bool shouldRepaint(_SpotlightPainter old) => old.hole != hole || old.pill != pill;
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
  final EdgeInsets safePadding;
  final VoidCallback onNext;
  final VoidCallback onSkip;

  const _CoachCard({
    super.key,
    required this.step,
    required this.index,
    required this.count,
    required this.hole,
    required this.screen,
    required this.safePadding,
    required this.onNext,
    required this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    // Allocate an actual bounded region on the side with room. A
    // long/large-text tip scrolls within that region, never across
    // the spotlight or under the system insets.
    final safeTop = safePadding.top + 10;
    final safeEnd = screen.height - safePadding.bottom - 10;
    final belowTop = math.max(safeTop, hole.bottom + 12);
    final aboveEnd = math.min(safeEnd, hole.top - 12);
    final belowSpace = math.max(0.0, safeEnd - belowTop);
    final aboveSpace = math.max(0.0, aboveEnd - safeTop);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final below = belowSpace >= 210 * scale || belowSpace >= aboveSpace;
    final top = below ? belowTop : safeTop;
    final end = below ? safeEnd : aboveEnd;
    return Positioned(
      left: safePadding.left + 14,
      right: safePadding.right + 14,
      top: top,
      height: math.max(0.0, end - top),
      child: ClipRect(
        child: Align(
          alignment: below ? Alignment.topCenter : Alignment.bottomCenter,
          child: Container(
            key: const ValueKey('walkthrough_tip_surface'),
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
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const BanditOnboardingAccent(height: 56),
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
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              runSpacing: 4,
              children: [
                Semantics(
                  label: 'Step ${index + 1} of $count',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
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
                TextButton(
                  key: const ValueKey('walkthrough_skip'),
                  onPressed: onSkip,
                  child: Text(
                    'Skip',
                    style: TextStyle(color: NotelColors.textSecondary),
                  ),
                ),
                FilledButton(
                  key: const ValueKey('walkthrough_next'),
                  onPressed: onNext,
                  style: FilledButton.styleFrom(
                    backgroundColor: NotelColors.primary,
                    foregroundColor: NotelColors.onPrimary,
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
          ),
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
    final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
    final artHeight = scale >= 1.4 ? 104.0 : 176.0;
    return Material(
      key: const ValueKey('walkthrough_curtain'),
      color: const Color(0xED120B24),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: BanditOnboardingAccent(height: artHeight)),
                  const SizedBox(height: 16),
                  Text(
                    finished ? "That's the tour" : "You're all set up",
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFF6F1FF),
                      fontSize: 26,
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
                    style: const TextStyle(
                      color: Color(0xFFCCC0E4),
                      fontSize: 15,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    key: const ValueKey('walkthrough_start'),
                    onPressed: onPrimary,
                    style: FilledButton.styleFrom(
                      backgroundColor: NotelColors.primary,
                      foregroundColor: NotelColors.onPrimary,
                      minimumSize: const Size(0, 52),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 14),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(finished ? 'Got it' : 'Show me around'),
                  ),
                  if (!finished)
                    TextButton(
                      key: const ValueKey('walkthrough_decline'),
                      onPressed: onSkip,
                      child: const Text(
                        "I'll poke around myself",
                        style: TextStyle(color: Color(0xFFCCC0E4)),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
