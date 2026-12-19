// Answering the header's 1–5 check-in (founder, Dec 18 2026): the
// chips all drop, vanish as they cross the header's bottom edge, and
// then the "Talk with Bandit" bar fades back in.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/home/home_checkin_strip.dart';

const _banditKey = ValueKey('test_bandit');

Widget _header({bool disableAnimations = false, List<int>? taps}) {
  var show = true;
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: 266,
            height: 64,
            child: StatefulBuilder(
              builder: (context, setState) => HomeHeaderCenter(
                showCheckIn: show,
                onSelect: (level) {
                  taps?.add(level);
                  setState(() => show = false);
                },
                bandit: const SizedBox(
                  key: _banditKey,
                  width: 200,
                  height: 40,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

double _banditOpacity(WidgetTester tester) => tester
    .widget<FadeTransition>(find.ancestor(
      of: find.byKey(_banditKey),
      matching: find.byType(FadeTransition),
    ).first)
    .opacity
    .value;

void main() {
  testWidgets('chips drop out of the header, then the bar fades in', (
    tester,
  ) async {
    final taps = <int>[];
    await tester.pumpWidget(_header(taps: taps));
    final chip = find.byKey(const ValueKey('home_checkin_number_3'));
    final restY = tester.getCenter(chip).dy;

    await tester.tap(chip);
    await tester.pump();
    expect(taps, [3]);
    // Mid-drop: the strip is still up, falling, and the bar is not.
    await tester.pump(HomeHeaderCenter.dropDuration * 0.5);
    expect(find.byKey(const ValueKey('home_checkin_strip')), findsOneWidget);
    expect(tester.getCenter(chip).dy, greaterThan(restY));
    expect(find.byKey(_banditKey), findsNothing);

    // Drop done: the strip is gone and the bar starts invisible.
    await tester.pump(HomeHeaderCenter.dropDuration * 0.5);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();
    expect(find.byKey(const ValueKey('home_checkin_strip')), findsNothing);
    expect(find.byKey(_banditKey), findsOneWidget);
    expect(_banditOpacity(tester), lessThan(0.2));

    await tester.pumpAndSettle();
    expect(_banditOpacity(tester), 1);
  });

  testWidgets('with animations off the bar appears at once', (tester) async {
    await tester.pumpWidget(_header(disableAnimations: true));
    await tester.tap(find.byKey(const ValueKey('home_checkin_number_4')));
    await tester.pump();
    expect(find.byKey(const ValueKey('home_checkin_strip')), findsNothing);
    expect(_banditOpacity(tester), 1);
  });
}
