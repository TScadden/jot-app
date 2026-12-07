import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';

/// Home finish package (Dec 3, 2026) — the finish's own pins:
/// the shared glass construction resolves per the D-1 ruling
/// (Dark = the R8 mock's glass; Light = the caller's flat
/// construction, untouched), the two Home pills are built on
/// ONE decoration (the single-source fix), the Weekly bars
/// icon paints the mock's three colors, and the Bandit glow
/// paints in Dark and is suppressed in Light.

BoxDecoration _flatFallback() => BoxDecoration(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: NotelColors.legacyDarkDivider, width: 1),
    );

Future<ByteData> _renderRgba(
  WidgetTester tester,
  Widget widget, {
  required Size size,
  Color background = const Color(0xFF0A0A0B),
}) async {
  // Pin the test view to the stage size — otherwise the root
  // boundary inherits the default 800x600 view and every
  // coordinate below is wrong.
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final key = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: ColoredBox(color: background, child: widget),
    ),
  );
  await tester.pump();
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  late ByteData data;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  });
  return data;
}

Color _px(ByteData data, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return Color.fromARGB(
    data.getUint8(i + 3),
    data.getUint8(i),
    data.getUint8(i + 1),
    data.getUint8(i + 2),
  );
}

bool _near(Color a, Color b, {int tol = 12}) {
  return (a.r * 255 - b.r * 255).abs() <= tol &&
      (a.g * 255 - b.g * 255).abs() <= tol &&
      (a.b * 255 - b.b * 255).abs() <= tol;
}

void main() {
  setUp(() => NotelColors.setBrightness(Brightness.dark));
  tearDown(() => NotelColors.setBrightness(Brightness.dark));

  group('NotelGlass resolution (D-1)', () {
    test('dark: the mock glass values', () {
      final d = NotelGlass.decoration(radius: 18, lightFallback: _flatFallback());
      final gradient = d.gradient as LinearGradient;
      expect(gradient.colors, [NotelGlass.fillTop, NotelGlass.fillBottom]);
      expect(NotelGlass.fillTop, const Color(0xFF1D1C25));
      expect(NotelGlass.fillBottom, const Color(0xFF111016));
      final border = d.border as Border;
      expect(border.top.color, NotelGlass.borderColor);
      expect(NotelGlass.borderColor, const Color(0xFF2A2833));
      expect(NotelGlass.litEdgeColor, const Color(0xFF464353));
      expect(d.boxShadow, isNotNull);
      expect(d.boxShadow!.single.blurRadius, 20);
      expect(d.boxShadow!.single.offset, const Offset(0, 8));
      expect(NotelGlass.rimPainter(18), isNotNull);
    });

    test('light: the fallback comes back untouched, no rim', () {
      NotelColors.setBrightness(Brightness.light);
      final fallback = _flatFallback();
      final d = NotelGlass.decoration(radius: 18, lightFallback: fallback);
      expect(identical(d, fallback), isTrue);
      expect(NotelGlass.rimPainter(18), isNull);
      final c = NotelGlass.circleDecoration(lightFallback: fallback);
      expect(identical(c, fallback), isTrue);
    });
  });

  group('Home pills single-source', () {
    Future<(BoxDecoration, BoxDecoration)> pillDecorations(
        WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                HomeStreakStack(
                  currentStreak: 41,
                  animateCountUps: false,
                  gemBalance: 2175,
                  streakTodayComplete: true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      // The streak pill's Container hangs under the keyed
      // GestureDetector; the gem pill's key sits ON its
      // Container.
      final streakContainer = tester.widget<Container>(
        find
            .descendant(
                of: find.byKey(const Key('homeStreakPills')),
                matching: find.byType(Container))
            .first,
      );
      final gemContainer =
          tester.widget<Container>(find.byKey(const Key('homeGemPill')));
      return (
        streakContainer.decoration! as BoxDecoration,
        gemContainer.decoration! as BoxDecoration,
      );
    }

    testWidgets('dark: streak and gem pills carry the SAME glass',
        (tester) async {
      final (streak, gem) = await pillDecorations(tester);
      expect(streak, gem);
      expect(streak.gradient, isNotNull);
    });

    testWidgets('light: both pills keep the flat construction',
        (tester) async {
      NotelColors.setBrightness(Brightness.light);
      final (streak, gem) = await pillDecorations(tester);
      expect(streak, gem);
      expect(streak.gradient, isNull);
      expect(streak.color,
          NotelColors.surfaceHigh.withValues(alpha: 0.15));
    });
  });

  group('WeeklySnapshotBarsIcon (A5 pin)', () {
    testWidgets('bar centers paint the mock colors', (tester) async {
      // Render at 96dp (4x the 24-unit viewBox) for clean
      // sampling: bar centers land at (24,58), (48,48), (72,66).
      final data = await _renderRgba(
        tester,
        const Center(child: WeeklySnapshotBarsIcon(size: 96)),
        size: const Size(96, 96),
      );
      expect(_near(_px(data, 96, 24, 58), WeeklySnapshotBarsIcon.barBlue),
          isTrue,
          reason: 'bar 1 center: ${_px(data, 96, 24, 58)}');
      expect(
          _near(_px(data, 96, 48, 48), WeeklySnapshotBarsIcon.barLavender),
          isTrue,
          reason: 'bar 2 center: ${_px(data, 96, 48, 48)}');
      expect(_near(_px(data, 96, 72, 66), WeeklySnapshotBarsIcon.barPink),
          isTrue,
          reason: 'bar 3 center: ${_px(data, 96, 72, 66)}');
    });

    testWidgets('renders at the 20dp title slot size', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Center(child: WeeklySnapshotBarsIcon())),
        ),
      );
      await tester.pump();
      expect(tester.getSize(find.byType(WeeklySnapshotBarsIcon)),
          const Size(20, 20));
    });
  });

  group('BanditStageGlow (A3 / D-1)', () {
    testWidgets('dark: center reads the purple falloff, corner is bare',
        (tester) async {
      final data = await _renderRgba(
        tester,
        const BanditStageGlow(),
        size: const Size(200, 200),
      );
      final center = _px(data, 200, 100, 110); // 50% / 55%
      final corner = _px(data, 200, 2, 2);
      // Core: primary @34% over the page background.
      final expectedCore = Color.alphaBlend(
        NotelColors.primary.withValues(alpha: 0.34),
        const Color(0xFF0A0A0B),
      );
      expect(_near(center, expectedCore, tol: 16), isTrue,
          reason: 'glow core: $center vs $expectedCore');
      expect(_near(corner, const Color(0xFF0A0A0B)), isTrue,
          reason: 'glow corner: $corner');
    });

    testWidgets('light: suppressed (paints nothing)', (tester) async {
      NotelColors.setBrightness(Brightness.light);
      final data = await _renderRgba(
        tester,
        const BanditStageGlow(),
        size: const Size(200, 200),
        background: NotelColors.palette.background,
      );
      expect(_near(_px(data, 200, 100, 110), NotelColors.palette.background),
          isTrue);
    });
  });
}
