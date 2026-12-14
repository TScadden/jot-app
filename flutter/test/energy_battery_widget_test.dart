import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/theme/animations.dart';

const _trackKey = ValueKey('energy-battery-glyph-track');
const _fillKey = ValueKey('energy-battery-glyph-fill');
const _stripKey = ValueKey('energy-battery-zone-strip');
const _sentence = 'You spent most of the day in Rest.';

final _stack = find.byType(EnergyBatteryStack, skipOffstage: false);
final _screen = find.byType(EnergyBatteryScreen, skipOffstage: false);

Finder _inside(Finder root, Finder leaf) =>
    find.descendant(of: root, matching: leaf, skipOffstage: false);

Finder _keyInside(Finder root, Key key) =>
    _inside(root, find.byKey(key, skipOffstage: false));

Finder _stackPercent() => _inside(
  _stack,
  find.textContaining('%', findRichText: true, skipOffstage: false),
);

double _area(Size size) => size.width * size.height;

Future<void> _pumpStack(WidgetTester tester, BatteryStackState state) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(child: EnergyBatteryStack(state: state)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// Home's first body band keeps the score face in the 62 dp right slot.
// Add the battery directly below that face in the same slot.
Widget _homeBand(BatteryStackState state) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggeredEntrance(
            index: 0,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(width: 62, height: 34),
                      const Expanded(child: SizedBox(height: 34)),
                      SizedBox(
                        width: 62,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 62,
                              child: Semantics(
                                button: true,
                                child: InkWell(
                                  onTap: () {},
                                  borderRadius: BorderRadius.circular(12),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minWidth: 48,
                                      minHeight: 48,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      child: DailyScoreFace(
                                        score: 81,
                                        size: 54,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            EnergyBatteryStack(state: state),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 62),
                      child: const SizedBox(height: 34),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  ),
);

final _summary = BatteryDaySummary(
  date: '2026-12-15',
  rhrBaselineUsed: 62,
  tHigh: 92,
  tPeak: 112,
  b0InForce: 306.25,
  startPercent: 75,
  hold: BatteryHold.none,
  scoreValue: 62,
  legsPresent: 3,
  startTimestampMs: 1797346800000,
  euSpent: 98,
  zoneMinutesRest: 492,
  zoneMinutesSteady: 160,
  zoneMinutesHigh: 34,
  zoneMinutesPeak: 12,
  endRemainingPercent: 43,
  crashFlag: false,
  calibrationValidFlag: true,
  computedAtMs: 1797408000000,
  version: 'energy_battery_v1',
);

Future<void> _pumpBreakdown(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      home: EnergyBatteryScreen(
        data: BatteryBreakdownData.fromSummary(
          _summary,
          pace: BatteryPace.ahead,
          sentence: _sentence,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('w1 Home stack', () {
    testWidgets('active shows remaining percent and fills to that fraction', (
      tester,
    ) async {
      for (final remaining in [43.0, 18.0]) {
        await _pumpStack(
          tester,
          BatteryStackState.active(remainingPercent: remaining),
        );
        expect(
          _inside(
            _stack,
            find.text('${remaining.toInt()}%', findRichText: true),
          ),
          findsOneWidget,
        );
        expect(_stackPercent(), findsOneWidget);

        final track = tester.getSize(_keyInside(_stack, _trackKey));
        final fill = tester.getSize(_keyInside(_stack, _fillKey));
        expect(_area(track), greaterThan(0));
        expect(_area(fill) / _area(track), closeTo(remaining / 100, 0.01));
      }
    });

    testWidgets('learning shows its day and the named calibration total', (
      tester,
    ) async {
      for (final validDays in [0, CALIBRATION_VALID_DAYS - 1]) {
        await _pumpStack(
          tester,
          BatteryStackState.learning(validDays: validDays),
        );
        expect(
          _inside(
            _stack,
            find.text('Day ${validDays + 1} of $CALIBRATION_VALID_DAYS'),
          ),
          findsOneWidget,
        );
        expect(_stackPercent(), findsNothing);
      }
    });

    testWidgets('pre-start keeps the glyph and has no percent in its subtree', (
      tester,
    ) async {
      await _pumpStack(tester, BatteryStackState.preStart());
      expect(
        tester.getSize(_keyInside(_stack, _trackKey)).height,
        greaterThan(0),
      );
      expect(_stackPercent(), findsNothing);
    });

    testWidgets(
      'no-data shows an empty glyph without a percent or day counter',
      (tester) async {
        await _pumpStack(tester, BatteryStackState.noData());
        expect(
          tester.getSize(_keyInside(_stack, _trackKey)).height,
          greaterThan(0),
        );
        final fill = _keyInside(_stack, _fillKey);
        if (fill.evaluate().isNotEmpty) {
          expect(_area(tester.getSize(fill)), 0);
        }
        expect(_stackPercent(), findsNothing);
        expect(
          _inside(_stack, find.textContaining(RegExp(r'Day \d+ of'))),
          findsNothing,
        );
      },
    );

    testWidgets(
      'battery stack and Daily Score disc share the Home center axis',
      (tester) async {
        await tester.pumpWidget(
          _homeBand(BatteryStackState.active(remainingPercent: 43)),
        );
        await tester.pumpAndSettle();

        final face = find.byType(DailyScoreFace);
        final disc = _inside(face, find.byType(CustomPaint));
        expect(tester.getSize(disc), const Size(54, 54));
        expect(
          tester.getCenter(_stack).dx,
          closeTo(tester.getCenter(disc).dx, 0.01),
        );
        expect(
          tester.getCenter(_stack).dy,
          greaterThan(tester.getCenter(disc).dy),
        );
      },
    );
  });

  testWidgets(
    'w2 breakdown shows the exact figures, zones and text inventory',
    (tester) async {
      await _pumpBreakdown(tester);

      for (final (id, label, value) in [
        ('started', 'Started', '75%'),
        ('spent', 'Spent', '32%'),
        ('pace', 'Pace', 'Ahead'),
      ]) {
        final figure = _keyInside(_screen, ValueKey('energy-battery-$id'));
        expect(_inside(figure, find.text(label)), findsOneWidget);
        expect(
          _inside(figure, find.text(value, findRichText: true)),
          findsOneWidget,
        );
      }

      final strip = _keyInside(_screen, _stripKey);
      final stripWidth = tester.getSize(strip).width;
      expect(stripWidth, greaterThan(0));
      var segmentWidthSum = 0.0;
      for (final (zone, name, minutes, formatted) in [
        ('rest', 'Rest', 492, '8h 12m'),
        ('steady', 'Steady', 160, '2h 40m'),
        ('high', 'High', 34, '34m'),
        ('peak', 'Peak', 12, '12m'),
      ]) {
        final segment = _keyInside(
          strip,
          ValueKey('energy-battery-zone-$zone'),
        );
        final width = tester.getSize(segment).width;
        expect(width, greaterThan(0));
        expect(width / stripWidth, closeTo(minutes / 698, 0.003), reason: zone);
        segmentWidthSum += width;

        final legend = _keyInside(
          _screen,
          ValueKey('energy-battery-legend-$zone'),
        );
        expect(_inside(legend, find.text(name)), findsOneWidget);
        expect(_inside(legend, find.text(formatted)), findsOneWidget);
      }
      expect(segmentWidthSum, closeTo(stripWidth, 1.0));

      final textWidgets = tester.widgetList<Text>(
        _inside(_screen, find.byType(Text, skipOffstage: false)),
      );
      expect(
        textWidgets.map((text) => text.data ?? text.textSpan!.toPlainText()),
        unorderedEquals(const [
          '43%',
          'Started',
          'Spent',
          'Pace',
          'Ahead',
          'Rest',
          'Steady',
          'High',
          'Peak',
          '8h 12m',
          '2h 40m',
          '34m',
          '12m',
          _sentence,
        ]),
      );
    },
  );
}
