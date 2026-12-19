// MOCK ONLY (Dec 19, 2026) — full-screen Daily Summary concept.
//
// Static data, no wiring. Renders PNGs when DAILY_SUMMARY_MOCK_OUT is set:
//   DAILY_SUMMARY_MOCK_OUT=/tmp/out flutter test test/daily_summary_fullscreen_mock_test.dart
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

enum _Kind { med, habit }

class _Item {
  final _Kind kind;
  final String title;
  final String sub;
  final bool overdue;
  final IconData icon;
  const _Item(this.kind, this.title, this.sub, this.icon,
      {this.overdue = false});
}

class _Section {
  final String label;
  final String hint;
  final IconData icon;
  final List<_Item> items;
  final bool overdue;
  const _Section(this.label, this.hint, this.icon, this.items,
      {this.overdue = false});
}

const _sections = [
  _Section('Overdue', '2 items', Icons.error_outline, [
    _Item(_Kind.med, 'Ivabradine', '7.5 mg · Morning dose', Icons.medication,
        overdue: true),
    _Item(_Kind.habit, 'Stretch 10 minutes', 'Due 9:00 AM',
        Icons.self_improvement,
        overdue: true),
  ], overdue: true),
  _Section('Afternoon', '12 – 5 PM', Icons.wb_sunny_outlined, [
    _Item(_Kind.habit, 'Walk 20 minutes', '3:00 PM', Icons.directions_walk),
  ]),
  _Section('Evening', 'After 5 PM', Icons.nights_stay_outlined, [
    _Item(_Kind.med, 'Magnesium', '200 mg · Evening dose', Icons.medication),
    _Item(_Kind.habit, 'Read before bed', '9:30 PM', Icons.menu_book),
  ]),
  _Section('Anytime today', 'No set time', Icons.all_inclusive, [
    _Item(_Kind.habit, 'Drink 8 glasses of water', 'Anytime',
        Icons.water_drop_outlined),
    _Item(_Kind.med, 'Vitamin D', '2000 IU · Daily', Icons.medication),
  ]),
];

class DailySummaryFullScreenMock extends StatelessWidget {
  final ScrollController? controller;
  const DailySummaryFullScreenMock({super.key, this.controller});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const _TopBar(),
            Divider(height: 1, color: NotelColors.divider),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: [
                  const _ProgressHero(),
                  const SizedBox(height: 14),
                  const _CheckInCard(),
                  const SizedBox(height: 22),
                  for (final s in _sections) ...[
                    _SectionHeader(section: s),
                    const SizedBox(height: 8),
                    for (final i in s.items) _TaskRow(item: i),
                    const SizedBox(height: 18),
                  ],
                  const _DoneRow(),
                  const SizedBox(height: 22),
                  const _MigraineRow(),
                  const SizedBox(height: 22),
                  const _TrendsBlock(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  final IconData icon;
  const _CircleButton(this.icon);
  @override
  Widget build(BuildContext context) => Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: NotelColors.surface,
          shape: BoxShape.circle,
          border: Border.all(color: NotelColors.cardBorder),
        ),
        child: Icon(icon, size: 22, color: NotelColors.textPrimary),
      );
}

class _TopBar extends StatelessWidget {
  const _TopBar();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Row(
          children: [
            const _CircleButton(Icons.arrow_back),
            Expanded(
              child: Column(
                children: [
                  Text('Today',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 2),
                  Text('Saturday, Dec 19',
                      style: TextStyle(
                          fontSize: 13, color: NotelColors.textSecondary)),
                ],
              ),
            ),
            const _CircleButton(Icons.history),
          ],
        ),
      );
}

BoxDecoration _card() => BoxDecoration(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: NotelColors.cardBorder),
    );

class _ProgressHero extends StatelessWidget {
  const _ProgressHero();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(18),
        decoration: _card(),
        child: Row(
          children: [
            SizedBox(
              width: 92,
              height: 92,
              child: CustomPaint(
                painter: _RingPainter(
                  progress: 3 / 10,
                  track: NotelColors.primary.withValues(alpha: 0.18),
                  color: NotelColors.primary,
                ),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('3/10',
                          style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: NotelColors.textPrimary)),
                      Text('done',
                          style: TextStyle(
                              fontSize: 12,
                              color: NotelColors.textSecondary)),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('7 things left',
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 4),
                  Text('2 overdue · next: Walk at 3 PM',
                      style: TextStyle(
                          fontSize: 13, color: NotelColors.textSecondary)),
                  const SizedBox(height: 12),
                  const Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _CountPill(Icons.medication, 'Meds 1/4'),
                      _CountPill(Icons.check_circle_outline, 'Habits 2/6'),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
}

class _CountPill extends StatelessWidget {
  final IconData icon;
  final String label;
  const _CountPill(this.icon, this.label);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: NotelColors.surfaceHigh,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: NotelColors.primary),
            const SizedBox(width: 5),
            Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: NotelColors.textPrimary)),
          ],
        ),
      );
}

class _RingPainter extends CustomPainter {
  final double progress;
  final Color track;
  final Color color;
  _RingPainter(
      {required this.progress, required this.track, required this.color});
  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 10.0;
    final rect = Offset.zero & size;
    final r = rect.deflate(stroke / 2);
    canvas.drawArc(
        r,
        0,
        math.pi * 2,
        false,
        Paint()
          ..color = track
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke);
    canvas.drawArc(
        r,
        -math.pi / 2,
        math.pi * 2 * progress,
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = stroke);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _CheckInCard extends StatelessWidget {
  const _CheckInCard();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: _card(),
        child: Row(
          children: [
            Expanded(
              child: Text('How are you feeling?',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.textPrimary)),
            ),
            for (var n = 1; n <= 5; n++)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: NotelColors.isLight ? Colors.black : Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: Text('$n',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: NotelColors.isLight
                              ? Colors.white
                              : Colors.black)),
                ),
              ),
          ],
        ),
      );
}

class _SectionHeader extends StatelessWidget {
  final _Section section;
  const _SectionHeader({required this.section});
  @override
  Widget build(BuildContext context) {
    final c =
        section.overdue ? NotelColors.error : NotelColors.textSecondary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Icon(section.icon, size: 16, color: c),
          const SizedBox(width: 6),
          Text(section.label.toUpperCase(),
              style: TextStyle(
                  fontSize: 12,
                  letterSpacing: 1.1,
                  fontWeight: FontWeight.w800,
                  color: section.overdue
                      ? NotelColors.error
                      : NotelColors.textPrimary)),
          const Spacer(),
          Text(section.hint,
              style: TextStyle(fontSize: 12, color: NotelColors.textSecondary)),
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  final _Item item;
  const _TaskRow({required this.item});
  @override
  Widget build(BuildContext context) {
    final isMed = item.kind == _Kind.med;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: item.overdue
              ? NotelColors.error.withValues(alpha: 0.55)
              : NotelColors.cardBorder,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: NotelColors.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(item.icon, size: 22, color: NotelColors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.title,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary)),
                const SizedBox(height: 2),
                Text(item.sub,
                    style: TextStyle(
                        fontSize: 12,
                        color: item.overdue
                            ? NotelColors.error
                            : NotelColors.textSecondary)),
              ],
            ),
          ),
          if (isMed) ...[
            Text('Skip',
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: NotelColors.textSecondary)),
            const SizedBox(width: 12),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: NotelColors.primary,
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Text('Take',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.white)),
            ),
          ] else
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                    color: NotelColors.checkboxBorderIdle, width: 2),
              ),
            ),
        ],
      ),
    );
  }
}

class _DoneRow extends StatelessWidget {
  const _DoneRow();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: NotelColors.success.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(Icons.check_circle, size: 20, color: NotelColors.success),
            const SizedBox(width: 10),
            Expanded(
              child: Text('3 done today: Morning walk, Journal, Lisinopril',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: NotelColors.textPrimary)),
            ),
          ],
        ),
      );
}

class _MigraineRow extends StatelessWidget {
  const _MigraineRow();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        decoration: _card(),
        child: Row(
          children: [
            Icon(Icons.bolt, color: NotelColors.warning),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Migraine starting?',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: NotelColors.textPrimary)),
                  Text('Start a timer and log it when it ends',
                      style: TextStyle(
                          fontSize: 12, color: NotelColors.textSecondary)),
                ],
              ),
            ),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: NotelColors.cardBorder),
              ),
              child: Text('Start',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.textPrimary)),
            ),
          ],
        ),
      );
}

class _TrendsBlock extends StatelessWidget {
  const _TrendsBlock();
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                Icon(Icons.trending_up,
                    size: 16, color: NotelColors.textSecondary),
                const SizedBox(width: 6),
                Text('TRENDS VS YOUR WEEK',
                    style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w800,
                        color: NotelColors.textPrimary)),
              ],
            ),
          ),
          const SizedBox(height: 10),
          const Row(
            children: [
              Expanded(child: _TrendTile('Sleep', '8h 30', '+1h 6m', true)),
              SizedBox(width: 8),
              Expanded(child: _TrendTile('Resting HR', '58', '−3 bpm', true)),
              SizedBox(width: 8),
              Expanded(child: _TrendTile('Symptoms', '1', '+1', false)),
            ],
          ),
        ],
      );
}

class _TrendTile extends StatelessWidget {
  final String label, value, delta;
  final bool good;
  const _TrendTile(this.label, this.value, this.delta, this.good);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: NotelColors.cardBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style:
                    TextStyle(fontSize: 12, color: NotelColors.textSecondary)),
            const SizedBox(height: 4),
            Text(value,
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: NotelColors.textPrimary)),
            const SizedBox(height: 2),
            Text(delta,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: good ? NotelColors.success : NotelColors.warning)),
          ],
        ),
      );
}

void main() {
  testWidgets('daily summary full-screen mock captures', (tester) async {
    final outPath = Platform.environment['DAILY_SUMMARY_MOCK_OUT'];
    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      try {
        final icons = await File(
          '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ).readAsBytes();
        final iconLoader = FontLoader('MaterialIcons');
        iconLoader.addFont(
            Future.value(ByteData.view(Uint8List.fromList(icons).buffer)));
        await iconLoader.load();
      } catch (_) {}
    });

    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final key = GlobalKey();

    for (final (name, brightness, heightPx, scroll) in [
      ('daily_summary_full_light', Brightness.light, 2532.0, 0.0),
      ('daily_summary_full_dark', Brightness.dark, 2532.0, 0.0),
      ('daily_summary_full_light_scrolled', Brightness.light, 2532.0, 900.0),
      ('daily_summary_full_light_whole', Brightness.light, 4300.0, 0.0),
    ]) {
      tester.view.physicalSize = Size(1170, heightPx);
      NotelColors.setBrightness(brightness);
      final controller = ScrollController();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: brightness == Brightness.light
              ? notelLightTheme()
              : notelDarkTheme(),
          home: DailySummaryFullScreenMock(controller: controller),
        ),
      ));
      await tester.pumpAndSettle();
      if (scroll > 0) {
        controller.jumpTo(
            math.min(scroll, controller.position.maxScrollExtent));
        await tester.pumpAndSettle();
      }
      if (outPath == null) continue;
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 3.0);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(outPath).create(recursive: true);
        await File('$outPath/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
    }
    expect(find.text('Today'), findsOneWidget);
  });
}
