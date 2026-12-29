import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_launch_teaser.dart';

void main() {
  test('Denver launch boundary, ceil to seconds, and no negative timer', () {
    final launch = DateTime.utc(2026, 12, 31, 7);
    expect(wrapped2026Launch, launch);
    expect(wrappedSecondsUntilLaunch(launch.subtract(
      const Duration(days: 1, hours: 2, minutes: 3, seconds: 4),
    )), 93784);
    expect(wrappedSecondsUntilLaunch(launch.subtract(
      const Duration(milliseconds: 1),
    )), 1);
    expect(wrappedSecondsUntilLaunch(launch), 0);
    expect(wrappedSecondsUntilLaunch(launch.add(
      const Duration(hours: 3),
    )), 0);
    expect(wrapped2026TeaserVisible(DateTime.utc(2026, 11, 30)), isFalse);
    expect(wrapped2026TeaserVisible(launch), isTrue);
    expect(wrapped2026TeaserVisible(DateTime.utc(2027, 1, 1, 7)), isFalse);
  });

  Future<void> show(
    WidgetTester tester,
    DateTime Function() now, {
    bool reduceMotion = true,
    double textScale = 1,
    Size size = const Size(360, 640),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: reduceMotion,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(body: WrappedLaunchTeaser(now: now)),
      ),
    ));
    await tester.pump();
  }

  String digit(WidgetTester tester, String unit) => tester.widget<Text>(
    find.byKey(ValueKey('wrappedCountdown_$unit')),
  ).data!;

  testWidgets('live clock updates and moves to launch-day pending at zero',
      (tester) async {
    var now = wrapped2026Launch.subtract(const Duration(days: 1, seconds: 2));
    await show(tester, () => now);
    expect(digit(tester, 'DAYS'), '01');
    expect(digit(tester, 'SEC'), '02');
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(digit(tester, 'SEC'), '01');

    // A clock jump or resume cannot accumulate timer drift.
    now = wrapped2026Launch.subtract(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(digit(tester, 'DAYS'), '00');
    expect(digit(tester, 'SEC'), '01');
    now = wrapped2026Launch;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('COMING TODAY'), findsOneWidget);
    expect(find.byKey(const ValueKey('wrappedLaunchPending')), findsOneWidget);
    expect(find.byKey(const ValueKey('wrappedCountdown_SEC')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('after launch day keeps the ordinary unavailable state',
      (tester) async {
    await show(tester, () => DateTime.utc(2027, 1, 1, 7));
    expect(find.textContaining("Your Wrapped isn't ready yet."), findsOneWidget);
    expect(find.text('COMING SOON'), findsNothing);
  });

  testWidgets('large font countdown is scrollable and reduced motion settles',
      (tester) async {
    final now = wrapped2026Launch.subtract(const Duration(hours: 1));
    await show(tester, () => now, textScale: 1.8);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(digit(tester, 'HRS'), '01');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('accessible teaser is vertically centered on a tall phone',
      (tester) async {
    final now = wrapped2026Launch.subtract(const Duration(hours: 1));
    await show(tester, () => now, textScale: 1.2, size: const Size(360, 850));
    final body = tester.getRect(find.byType(WrappedLaunchTeaser));
    final title = tester.getRect(find.text('Tabs'));
    final date = tester.getRect(find.text('DECEMBER 31'));
    expect((title.top + date.bottom) / 2, closeTo(body.center.dy, 1));
    expect(title.top - body.top, greaterThan(32));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('short viewport retains scrolling at large text sizes',
      (tester) async {
    final now = wrapped2026Launch.subtract(const Duration(hours: 1));
    await show(tester, () => now, textScale: 1.8, size: const Size(320, 360));
    final body = tester.getRect(find.byType(WrappedLaunchTeaser));
    final date = find.text('DECEMBER 31');
    expect(tester.getBottomLeft(date).dy, greaterThan(body.bottom));
    await tester.ensureVisible(date);
    await tester.pump();
    expect(tester.getBottomLeft(date).dy, lessThanOrEqualTo(body.bottom + 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('animated artwork and timer dispose cleanly', (tester) async {
    var now = wrapped2026Launch.subtract(const Duration(seconds: 5));
    await show(tester, () => now, reduceMotion: false);
    expect(digit(tester, 'SEC'), '05');
    now = now.add(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(digit(tester, 'SEC'), '04');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
