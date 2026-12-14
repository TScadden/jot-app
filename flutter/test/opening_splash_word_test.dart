import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/splash/splash_screen.dart';

/// Fail-first pins for the "Tabs" word addition on the opening splash
/// (founder-approved Dec 12, 2026; SPEC-SPLASH.md items a–f).
///
/// Visibility is measured against the observable widget tree: locate
/// the real [Text] widget with data `'Tabs'`, walk to its nearest
/// [ClipRect] ancestor, intersect that [ClipRect]'s effective clip rect
/// (custom clipper rect when present, otherwise the [ClipRect]'s layout
/// bounds) with the unclipped [Text] rect in stage coordinates, and
/// compare the visible width to the unclipped [Text] width.

Widget _wrap(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: disableAnimations),
        child: child,
      ),
    ),
  );
}

Finder _wordFinder() => find.text('Tabs');

/// Measures the unclipped [Text] width and the [ClipRect]-clipped
/// visible width of the `'Tabs'` word in stage-X coordinates.
({double visibleStageWidth, double fullStageWidth, double fraction})
    _measureWordVisibility(WidgetTester tester) {
  final textFinder = _wordFinder();
  expect(textFinder, findsOneWidget);

  final clipFinder = find.ancestor(
    of: textFinder,
    matching: find.byType(ClipRect),
  );
  expect(
    clipFinder,
    findsAtLeastNWidgets(1),
    reason: 'The Tabs word must be wrapped in a ClipRect for reveal/erase.',
  );

  final scaffoldSize = tester.getSize(find.byType(Scaffold));
  final sx = scaffoldSize.width / openingStageWidth;

  final textRect = tester.getRect(textFinder);
  expect(
    textRect.width,
    greaterThan(0),
    reason: 'Unclipped Tabs Text must have positive layout width.',
  );

  final clipElement = tester.element(clipFinder.first);
  final clipWidget = clipElement.widget as ClipRect;
  final clipBox = clipElement.renderObject! as RenderBox;
  final clipOrigin = clipBox.localToGlobal(Offset.zero);
  final localClip = clipWidget.clipper?.getClip(clipBox.size) ??
      (Offset.zero & clipBox.size);
  final globalClip = localClip.shift(clipOrigin);

  final intersection = globalClip.intersect(textRect);
  final visiblePx = (intersection.width <= 0 || intersection.height <= 0)
      ? 0.0
      : intersection.width;

  final fullStageWidth = textRect.width / sx;
  final visibleStageWidth = visiblePx / sx;
  return (
    visibleStageWidth: visibleStageWidth,
    fullStageWidth: fullStageWidth,
    fraction: visibleStageWidth / fullStageWidth,
  );
}

void main() {
  group('Opening splash "Tabs" word (SPEC-SPLASH a–f)', () {
    testWidgets('(a) before 1100 ms the word visible width is 0',
        (tester) async {
      await tester.pumpWidget(_wrap(const SplashScreen()));
      await tester.pump();

      // Mounted from t=0, clipped to 0 width.
      expect(_measureWordVisibility(tester).visibleStageWidth, 0.0);

      await tester.pump(const Duration(milliseconds: 500));
      expect(_measureWordVisibility(tester).visibleStageWidth, 0.0);

      await tester.pump(const Duration(milliseconds: 599));
      expect(_measureWordVisibility(tester).visibleStageWidth, 0.0);
    });

    testWidgets(
        '(b) mid-draw (1700 ms) visible fraction equals '
        'openingTraceProgressAt and is strictly between 0 and 1',
        (tester) async {
      await tester.pumpWidget(_wrap(const SplashScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1700));

      final expected = openingTraceProgressAt(1700);
      expect(expected, greaterThan(0.0));
      expect(expected, lessThan(1.0));

      final measured = _measureWordVisibility(tester);
      expect(measured.fraction, greaterThan(0.0));
      expect(measured.fraction, lessThan(1.0));
      expect(measured.fraction, closeTo(expected, 0.001));
    });

    testWidgets('(c) at 2300 ms the full word is visible', (tester) async {
      await tester.pumpWidget(_wrap(const SplashScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2300));

      final measured = _measureWordVisibility(tester);
      expect(measured.visibleStageWidth, greaterThan(0.0));
      expect(measured.fraction, closeTo(1.0, 0.001));
    });

    testWidgets('(d) at 3200 ms visible width is 0 again, still 0 at 3900 ms',
        (tester) async {
      await tester.pumpWidget(_wrap(const SplashScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 3200));

      expect(_measureWordVisibility(tester).visibleStageWidth, 0.0);

      await tester.pump(const Duration(milliseconds: 700));
      expect(_measureWordVisibility(tester).visibleStageWidth, 0.0);
    });

    testWidgets(
        '(e) alphabetic baseline sits 6 stage px above trace baseline '
        '(474 vs 480, ±1 stage px)', (tester) async {
      await tester.pumpWidget(_wrap(const SplashScreen()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2300));

      final textFinder = _wordFinder();
      expect(textFinder, findsOneWidget);

      final scaffoldRect = tester.getRect(find.byType(Scaffold));
      final textRect = tester.getRect(textFinder);
      final renderBox = tester.renderObject<RenderBox>(textFinder);
      final baselineOffset = renderBox.getDryBaseline(
        renderBox.constraints,
        TextBaseline.alphabetic,
      );
      expect(baselineOffset, isNotNull);

      final baselineGlobalY = textRect.top + baselineOffset!;
      final baselineStageY = (baselineGlobalY - scaffoldRect.top) /
          scaffoldRect.height *
          openingStageHeight;

      const traceBaselineStageY = 480.0;
      const expectedGapStagePx = 6.0;
      const expectedBaselineStageY = traceBaselineStageY - expectedGapStagePx;
      expect(baselineStageY, closeTo(expectedBaselineStageY, 1.0));
    });

    testWidgets('(f) reduced motion: no Text exists in the composition',
        (tester) async {
      await tester.pumpWidget(_wrap(
        const SplashScreen(),
        disableAnimations: true,
      ));
      await tester.pump();

      expect(find.byType(Text), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tabs_opening_trace_v2')),
        findsOneWidget,
      );
    });
  });
}
