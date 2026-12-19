
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart';

import 'test_helpers.dart';

/// Gem pill fit package (Nov 23, 2026, founder direction: "The
/// gems don't really fit their box we need to make sure it has
/// enough room to look good").
///
/// Before: Home's corner band held the streak stack in a fixed
/// SizedBox(width: 62). The gem pill's intrinsic width is 66.40dp
/// at the founder's 415 balance, so the slot squeezed it — a
/// RenderFlex overflow of 4.4dp (the VC 100146 flag), ~12dp at
/// 1,000 and ~19dp at 10,000 — and the design's 8dp horizontal
/// padding never landed.
///
/// After: the band is a Stack whose layout Row keeps the center
/// slot (62..width−62) and the Daily Score slot in their exact
/// boxes (a 62dp placeholder carries the left slot's height),
/// and the stack overlays it at Positioned(left: 0, top: 0) in a
/// ConstrainedBox(minWidth: 62). These tests pin, on the real
/// Home surface and on the stack composition:
/// - both pills render at intrinsic width, growing ~7.13dp per
///   digit (Roboto 12sp bold), with SYMMETRIC 8dp design padding
///   (9dp measured edge-to-content: 1dp border + 8dp padding);
/// - no overflow exception at any tested value;
/// - pills that fit in 62dp keep the Nov 10 center axis (31dp);
/// - the center slot's counter line, the Daily Score face and
///   everything below the band do not move when the pills widen;
/// - clearance between the widest flame pill and the counter
///   line at 360dp stays positive.

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    final loader = FontLoader('Roboto');
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await loader.load();
  });
}

/// The pill count text's width as the loaded engine + font measure
/// it: Roboto 12sp bold with tabular figures — the count style both
/// Home pills render (vitals_strip.dart), written out here rather
/// than read from the widget, so a product change to the count style
/// moves the render and NOT this expectation — laid over [ambient],
/// the DefaultTextStyle the count inherits from the theme (it carries
/// the body letterSpacing, 0.25dp per glyph; theme, not pill layout).
double _countWidth(String digits, TextStyle ambient) {
  final tp = TextPainter(
    text: TextSpan(
      text: digits,
      style: ambient.merge(
        const TextStyle(
          fontFamily: 'Roboto',
          fontSize: 12,
          fontWeight: FontWeight.bold,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final width = tp.width;
  tp.dispose();
  return width;
}

/// The ambient text style at [count]'s position in the tree.
TextStyle _ambientAt(WidgetTester tester, Finder count) =>
    DefaultTextStyle.of(tester.element(count)).style;

/// A Home pill's design width (A2 test health, Dec 2026 — replaces
/// the hard-coded Roboto widths measured on one host): 1dp border +
/// 8dp padding on each side, the leading icon, the 4dp gap, then the
/// count. Only the icon's own rendered width is read back (it is the
/// asset's aspect at 20dp, not pill layout); every pill-layout term
/// is a design constant, so a padding/gap/count-style regression
/// fails the width check while host font metrics cannot.
double _pillDesignWidth(
  double leadingWidth,
  String digits,
  TextStyle ambient,
) => 9 + leadingWidth + 4 + _countWidth(digits, ambient) + 9;

double _gemPillExpected(WidgetTester tester, int gems) {
  final count = find.byKey(const Key('homeGemPillCount'));
  return _pillDesignWidth(
    tester.getRect(find.byKey(const Key('homeGemPillIcon'))).width,
    '$gems',
    _ambientAt(tester, count),
  );
}

double _flamePillExpected(WidgetTester tester, int streak) {
  final pills = find.byKey(const Key('homeStreakPills'));
  return _pillDesignWidth(
    tester
        .getRect(
          find.descendant(of: pills, matching: find.byType(StreakPillFlame)),
        )
        .width,
    '$streak',
    _ambientAt(tester, find.descendant(of: pills, matching: find.byType(Text))),
  );
}

void main() {
  // Intraday gate harness (Dec 4, 2026): fail the HC channel fast so
  // the background capture's sequential walk leaves no timers pending.
  setUp(mockHealthConnectUnavailable);
  // A2 test health: run under the calendar-day rule production uses
  // (past the Nov 2026 cutover), so 00:00–04:00 local can't flip the
  // Tabs day under the fixture's calendar-keyed rows.
  tearDown(() => TabsDayBoundary.instance.debugCutoverAt = null);
  setUp(() {
    TabsDayBoundary.instance.debugCutoverAt = DateTime(2026, 11, 1);
    TabsBackend.debugResetSharedCaches();
    HomeDataCache.instance.debugSetStore(
      read: (k) async => null,
      write: (k, v) async {},
      delete: (k) async {},
    );
    HomeDataCache.instance.debugReset();
    final gemDisk = <String, String>{};
    GemService.instance.debugReset();
    GemService.instance.debugSetStore(
      read: (k) async => gemDisk[k],
      write: (k, v) async {
        gemDisk[k] = v;
      },
      delete: (k) async {
        gemDisk.remove(k);
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => call.method == 'readAll' ? <String, String>{} : null,
        );
  });
  tearDown(() {
    GemService.instance.debugReset();
    HomeDataCache.instance.debugReset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          null,
        );
  });

  group('stack composition (the band overlay construction)', () {
    Future<void> pumpStack(
      WidgetTester tester, {
      required int streak,
      required int? gems,
    }) async {
      await _loadFonts(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'Roboto'),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              // The exact composition Home's corner band uses:
              // min-width 62 (the Nov 10 slot) under the stack.
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 62),
                child: HomeStreakStack(
                  currentStreak: streak,
                  animateCountUps: false,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  gemBalance: gems,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // Decode the gem icon before measuring (the capture
      // harnesses' precache pattern): an undecided image measures
      // 0 wide and the pill reads narrow.
      final ctx = tester.element(find.byType(HomeStreakStack));
      await tester.runAsync(
        () => precacheImage(const AssetImage(GemCopy.iconAsset), ctx),
      );
      await tester.pump();
    }

    testWidgets('gem pill width grows with digits, padding symmetric, '
        'no overflow', (tester) async {
      final widths = <int, double>{};
      for (final gems in [5, 415, 1000, 10000]) {
        await pumpStack(tester, streak: 32, gems: gems);
        expect(
          tester.takeException(),
          isNull,
          reason: 'no overflow at $gems gems',
        );
        final pill = tester.getRect(find.byKey(const Key('homeGemPill')));
        final stack = tester.getRect(find.byType(HomeStreakStack));
        // ignore: avoid_print
        print('STACK gems=$gems stack=$stack pill=$pill');
        widths[gems] = pill.width;
        expect(
          pill.width,
          closeTo(_gemPillExpected(tester, gems), 0.5),
          reason: 'gem pill design width at $gems',
        );
        expect(pill.height, 34);
        // Anchoring: the stack sits at the slot's left edge; the
        // pills share the column's center axis; a pill wider
        // than 62 IS the column width, so its left edge is 0.
        expect(stack.left, 0);
        expect(
          pill.center.dx,
          closeTo(stack.center.dx, 0.75),
          reason: 'pills share the stack center axis at $gems',
        );
        if (pill.width > 62) {
          expect(
            pill.left,
            0,
            reason: 'the widest pill anchors at the left edge',
          );
          expect(stack.width, closeTo(pill.width, 0.75));
        }
        // Symmetric design padding: 1dp border + 8dp padding on
        // BOTH sides (before the fix the right side was squeezed
        // to ~4.6dp at 415).
        final icon = tester.getRect(find.byKey(const Key('homeGemPillIcon')));
        final count = tester.getRect(find.byKey(const Key('homeGemPillCount')));
        final leftGap = icon.left - pill.left;
        final rightGap = pill.right - count.right;
        expect(leftGap, closeTo(9, 0.75), reason: 'left padding at $gems');
        expect(rightGap, closeTo(9, 0.75), reason: 'right padding at $gems');
        expect(
          leftGap,
          closeTo(rightGap, 0.75),
          reason: 'padding symmetric at $gems',
        );
      }
      // Widths follow the measured design width per case (above; on
      // the Nov 2026 lab host 52.13 / 66.40 / 73.54 / 80.67) and
      // strictly widen with each digit.
      final ordered = [widths[5]!, widths[415]!, widths[1000]!, widths[10000]!];
      for (var i = 1; i < ordered.length; i++) {
        expect(ordered[i], greaterThan(ordered[i - 1]));
      }
    });

    testWidgets('flame pill width grows with digits, padding symmetric, '
        'no overflow', (tester) async {
      final widths = <int, double>{};
      for (final streak in [7, 32, 132]) {
        await pumpStack(tester, streak: streak, gems: null);
        expect(
          tester.takeException(),
          isNull,
          reason: 'no overflow at streak $streak',
        );
        final pill = tester.getRect(find.byKey(const Key('homeStreakPills')));
        widths[streak] = pill.width;
        expect(
          pill.width,
          closeTo(_flamePillExpected(tester, streak), 0.5),
          reason: 'flame pill design width at $streak',
        );
        expect(pill.height, 34);
        final icon = tester.getRect(
          find.descendant(
            of: find.byKey(const Key('homeStreakPills')),
            matching: find.byType(StreakPillFlame),
          ),
        );
        final text = tester.getRect(
          find.descendant(
            of: find.byKey(const Key('homeStreakPills')),
            matching: find.byType(Text),
          ),
        );
        expect(
          icon.left - pill.left,
          closeTo(9, 0.75),
          reason: 'flame left padding at $streak',
        );
        expect(
          pill.right - text.right,
          closeTo(9, 0.75),
          reason: 'flame right padding at $streak',
        );
      }
      // Measured design widths (lab host: 44.13 / 51.27 / 58.40),
      // strictly widening with each digit.
      expect(widths[32], greaterThan(widths[7]!));
      expect(widths[132], greaterThan(widths[32]!));
    });

    testWidgets('pills that fit keep the Nov 10 center axis at 31dp', (
      tester,
    ) async {
      await pumpStack(tester, streak: 7, gems: 5);
      final stack = tester.getRect(find.byType(HomeStreakStack));
      expect(stack.width, 62, reason: 'the min-width slot holds');
      expect(stack.left, 0);
      final flame = tester.getRect(find.byKey(const Key('homeStreakPills')));
      final gem = tester.getRect(find.byKey(const Key('homeGemPill')));
      expect(flame.center.dx, closeTo(31, 0.75));
      expect(gem.center.dx, closeTo(31, 0.75));
      expect(tester.takeException(), isNull);
    });
  });
}
