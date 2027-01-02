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

class _AnchorChanges extends ChangeNotifier {
  void signal() => notifyListeners();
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
  static final _AnchorChanges _changes = _AnchorChanges();
  static bool _scheduled = false;

  static void addListener(VoidCallback listener) => _changes.addListener(listener);
  static void removeListener(VoidCallback listener) => _changes.removeListener(listener);

  static void changedAfterLayout() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      _changes.signal();
    });
  }

  static GlobalKey keyFor(WalkthroughSpot spot) =>
      _keys.putIfAbsent(spot, () => GlobalKey(debugLabel: 'walk_$spot'));

  /// The spot's rect in global (screen) coordinates, or null when
  /// it is not mounted or has no size yet.
  static Rect? rectOf(WalkthroughSpot spot) {
    final context = _keys[spot]?.currentContext;
    if (context == null) return null;
    final object = context.findRenderObject();
    if (object is! RenderBox || !object.hasSize) return null;
    if (!object.attached) return null;
    final size = object.size;
    if (size.isEmpty) return null;
    // The check-in lives in a FittedBox on narrower phones.
    // Transform BOTH corners so the spotlight matches the actual
    // visible controls rather than the unscaled layout size.
    final origin = object.localToGlobal(Offset.zero);
    final end = object.localToGlobal(Offset(size.width, size.height));
    final rect = Rect.fromPoints(origin, end);
    if (!rect.isFinite || rect.isEmpty) return null;
    final screen = MediaQuery.maybeSizeOf(context);
    if (screen == null) return rect;
    final visible = rect.intersect(Offset.zero & screen);
    return visible.isEmpty ? null : visible;
  }

  /// Test seam: forget every registered key.
  @visibleForTesting
  static void reset() => _keys.clear();
}

/// Marks its child as a tour spot. Layout-neutral: it only hangs a
/// [GlobalKey] on the subtree.
class WalkthroughAnchor extends StatefulWidget {
  final WalkthroughSpot spot;
  final Widget child;

  const WalkthroughAnchor({
    super.key,
    required this.spot,
    required this.child,
  });

  @override
  State<WalkthroughAnchor> createState() => _WalkthroughAnchorState();
}

class _WalkthroughAnchorState extends State<WalkthroughAnchor> {
  @override
  void dispose() {
    WalkthroughAnchors.changedAfterLayout();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    WalkthroughAnchors.changedAfterLayout();
    return KeyedSubtree(
      key: WalkthroughAnchors.keyFor(widget.spot),
      child: widget.child,
    );
  }
}
