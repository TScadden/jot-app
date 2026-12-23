
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

/// Opening paint cost (Dec 23, 2026) — the trace used to be stroked
/// to `extractPath(0, length × progress)` on every frame of the
/// 1.10–2.30s draw, each frame re-blurring a full-width 13px stroke
/// through a MaskFilter. It is now painted once, whole, inside a
/// RepaintBoundary and drawn on by an animated ClipRect over that
/// cached layer.
///
/// What has to stay true: the clip must reveal exactly as much trace
/// as the old extracted path did, the cached picture must not change
/// during the draw, and the whole thing must still be gone after the
/// fade.
void main() {
  /// The stage-x where `extractPath(0, length × progress)` ends,
  /// computed the old way — from a real [Path]'s metrics — so the
  /// clip is checked against the geometry it replaced rather than
  /// against itself.
  double extractedEndStageX(double progress) {
    const points = <Offset>[
      Offset(186, 480),
      Offset(385, 480),
      Offset(395, 466),
      Offset(404, 492),
      Offset(416, 404),
      Offset(428, 512),
      Offset(437, 490),
      Offset(556, 490),
    ];
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    final metric = path.computeMetrics().first;
    final drawn = metric.extractPath(0, metric.length * progress);
    return drawn.getBounds().right;
  }

  test('the clip edge lands where the extracted path used to end', () {
    for (final progress in <double>[0.05, 0.2, 0.35, 0.56942, 0.7, 0.9]) {
      expect(
        openingTraceStageXAt(progress),
        closeTo(extractedEndStageX(progress), 0.01),
        reason: 'progress $progress',
      );
    }
    // The ends are exact: nothing drawn, and the whole trace.
    expect(openingTraceStageXAt(0), 186);
    expect(openingTraceStageXAt(1), 556);
  });

  test('the spike peak sits where the haptic expects it', () {
    // openingSpikePeakPathFraction is the QRS peak (stage x 416); the
    // pulse fires when the draw reaches it, so the mapping must put
    // the clip edge there too.
    expect(openingTraceStageXAt(openingSpikePeakPathFraction),
        closeTo(416, 0.05));
  });

  testWidgets('the trace is one cached layer, revealed by a clip',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SplashScreen()));
    await tester.pump();

    final trace = find.byKey(const ValueKey('tabs_opening_trace_v2'));
    expect(trace, findsOneWidget);
    // Painted once: the painter carries no animated input, so it can
    // never ask for a repaint.
    final painter = tester.widget<CustomPaint>(trace).painter!;
    expect(painter.shouldRepaint(painter), isFalse);
    // And it sits behind a boundary, so the logo's per-frame
    // transform cannot drag it into a repaint.
    expect(
      find.ancestor(of: trace, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );

    Rect clipAt(int ms) {
      final clipper = tester
          .widget<ClipRect>(find
              .ancestor(of: trace, matching: find.byType(ClipRect))
              .first)
          .clipper as CustomClipper<Rect>;
      return clipper.getClip(const Size(540, 960));
    }

    // Before the draw starts nothing shows; mid-draw the edge has
    // moved; by 2300ms the whole trace is out.
    await tester.pump(const Duration(milliseconds: 1000));
    expect(clipAt(1000).width, 0);
    await tester.pump(const Duration(milliseconds: 700));
    final mid = clipAt(1700).right;
    expect(mid, greaterThan(186));
    expect(mid, lessThan(556));
    await tester.pump(const Duration(milliseconds: 600));
    expect(clipAt(2300).right, closeTo(556, 0.01));

    // Faded all the way out by 2750ms: the trace leaves the tree
    // rather than sitting there as a transparent full-screen layer.
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('tabs_opening_trace_v2')), findsNothing);
    await tester.pump(const Duration(milliseconds: 1200));
  });

  testWidgets('reduced motion still renders the whole trace, unclipped',
      (tester) async {
    await tester.pumpWidget(const MediaQuery(
      data: MediaQueryData(disableAnimations: true),
      child: MaterialApp(home: SplashScreen()),
    ));
    await tester.pump();
    final trace = find.byKey(const ValueKey('tabs_opening_trace_v2'));
    expect(trace, findsOneWidget);
    final clipper = tester
        .widget<ClipRect>(
            find.ancestor(of: trace, matching: find.byType(ClipRect)).first)
        .clipper as CustomClipper<Rect>;
    expect(clipper.getClip(const Size(540, 960)).right, closeTo(556, 0.01));
    // No Opacity wrapper over it: full opacity needs no layer.
    expect(
      find.ancestor(of: trace, matching: find.byType(Opacity)),
      findsNothing,
    );
  });
}
