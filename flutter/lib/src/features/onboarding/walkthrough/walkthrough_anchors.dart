import 'package:flutter/widgets.dart';

/// The spots the first-run spotlight tour stops at (Dec 24, 2026 —
/// founder picked "A — Spotlight tour"). The order here IS the tour
/// order.
enum WalkthroughSpot {
  /// The header's 1–5 "how are you feeling?" strip.
  feeling,

  /// The calories / sleep / RHR ring band.
  rings,

  /// Today Summary, with the Daily Score face in its corner.
  dailyScore,

  /// The LOGS mini tile.
  logs,

  /// The floating nav dock.
  dock,

  /// The header's drawer (hamburger) button.
  menu,
}

/// A registry of the on-screen rectangles the tour spotlights.
///
/// Widgets opt in by wrapping themselves in a [WalkthroughAnchor];
/// the overlay asks for each spot's rect at the moment it steps to
/// it. Nothing here holds state between runs, and an unregistered
/// or off-screen spot simply has no rect — the overlay skips it,
/// so a tour never breaks when a spot is conditionally absent (the
/// feeling strip is gone once the check-in is answered, and the
/// dock is absent on tablet layouts).
class WalkthroughAnchors {
  WalkthroughAnchors._();

  static final Map<WalkthroughSpot, GlobalKey> _keys = {};

  static GlobalKey keyFor(WalkthroughSpot spot) =>
      _keys.putIfAbsent(spot, () => GlobalKey(debugLabel: 'walk_$spot'));

  /// The spot's rect in global (screen) coordinates, or null when
  /// it is not mounted or has no size yet.
  static Rect? rectOf(WalkthroughSpot spot) {
    final context = _keys[spot]?.currentContext;
    if (context == null ||
        context.findAncestorWidgetOfExactType<WalkthroughAnchor>()?.visible ==
            false) {
      return null;
    }
    final object = context.findRenderObject();
    if (object is! RenderBox || !object.hasSize) return null;
    if (!object.attached) return null;
    final origin = object.localToGlobal(Offset.zero);
    final size = object.size;
    if (size.isEmpty) return null;
    final rect = origin & size;
    final media = MediaQuery.maybeOf(context);
    if (media == null) return rect;
    // On short or scrolled Home, off-screen anchors still have
    // layout. Never spotlight a rectangle outside the visible view.
    final visibleRect = rect.intersect(Offset.zero & media.size);
    return visibleRect.isEmpty ? null : visibleRect;
  }

  /// Test seam: forget every registered key.
  @visibleForTesting
  static void reset() => _keys.clear();
}

/// Marks its child as a tour spot. Layout-neutral: it only hangs a
/// [GlobalKey] on the subtree.
class WalkthroughAnchor extends StatelessWidget {
  final WalkthroughSpot spot;
  final Widget child;
  final bool visible;

  const WalkthroughAnchor({
    super.key,
    required this.spot,
    required this.child,
    this.visible = true,
  });

  @override
  Widget build(BuildContext context) => KeyedSubtree(
        key: WalkthroughAnchors.keyFor(spot),
        child: child,
      );
}
