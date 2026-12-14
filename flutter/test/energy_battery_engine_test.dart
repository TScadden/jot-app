import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;

const _minuteMs = Duration.millisecondsPerMinute;
final _wakingStart = DateTime(2026, 12, 1, 7).millisecondsSinceEpoch;
final _wakingEnd = DateTime(2026, 12, 1, 23).millisecondsSinceEpoch;

HrSample _sample(int minute, int bpm) =>
    HrSample(timeMs: _wakingStart + minute * _minuteMs, bpm: bpm);

List<HrSample> _series(int minutes, int bpm, {int startMinute = 0}) => [
  for (var minute = 0; minute < minutes; minute++)
    _sample(startMinute + minute, bpm),
];

BatteryAccrual _accrue(List<HrSample> samples) => accrueBatteryDay(
  samples: samples,
  rhrBaseline: 62,
  wakingStartMs: _wakingStart,
  wakingEndMs: _wakingEnd,
);

BatteryCalibrationDay _day(
  int day,
  double euSpent, {
  bool hasData = true,
  double wakingCoverageMinutes = 480,
}) => BatteryCalibrationDay(
  date: '2026-12-${day.toString().padLeft(2, '0')}',
  hasData: hasData,
  wakingCoverageMinutes: wakingCoverageMinutes,
  euSpent: euSpent,
);

List<BatteryCalibrationDay> _days(List<double> totals) => [
  for (var i = 0; i < totals.length; i++) _day(i + 1, totals[i]),
];

void main() {
  test('t1 RHR 62 sets Rest ceiling 72, High 92 and Peak 112', () {
    final thresholds = batteryThresholds(62);
    expect(thresholds.restCeiling, 72);
    expect(thresholds.tHigh, 92);
    expect(thresholds.tPeak, 112);
  });

  test('t2 RHR 78 hits the High and Peak caps', () {
    final thresholds = batteryThresholds(78);
    expect(thresholds.tHigh, 100);
    expect(thresholds.tPeak, 120);
  });

  test('t3 RHR 45 sets High 75 and Peak 95', () {
    final thresholds = batteryThresholds(45);
    expect(thresholds.tHigh, 75);
    expect(thresholds.tPeak, 95);
  });

  test('t4 each exact HR boundary belongs to the specified zone', () {
    final thresholds = batteryThresholds(62);
    for (final (bpm, expectedZone) in [
      (72, BatteryZone.rest),
      (73, BatteryZone.steady),
      (91, BatteryZone.steady),
      (92, BatteryZone.high),
      (111, BatteryZone.high),
      (112, BatteryZone.peak),
    ]) {
      expect(thresholds.zoneFor(bpm), expectedZone, reason: '$bpm bpm');
    }
  });

  test('t5 a 60-minute Steady series accrues 15 EU', () {
    final day = _accrue(_series(60, 80));
    expect(day.euSpent, 15.0);
    expect(day.zoneMinutesSteady, 60.0);
    expect(day.coverageMinutes, 60.0);
  });

  test('t6 High, Peak and Rest accrue at their respective rates', () {
    final high = _accrue(_series(30, 92));
    expect(high.euSpent, 30.0);
    expect(high.zoneMinutesHigh, 30.0);

    final peak = _accrue(_series(10, 112));
    expect(peak.euSpent, 20.0);
    expect(peak.zoneMinutesPeak, 10.0);

    final rest = _accrue(_series(240, 72));
    expect(rest.euSpent, 0.0);
    expect(rest.zoneMinutesRest, 240.0);
    expect(rest.coverageMinutes, 240.0);
  });

  test('t7 a 15-minute gap gives the second sample five minutes', () {
    final day = _accrue([_sample(0, 80), _sample(15, 112)]);
    expect(day.zoneMinutesSteady, 1.0);
    expect(day.zoneMinutesPeak, 5.0);
    expect(day.coverageMinutes, 6.0);
    expect(day.euSpent, 10.25);
  });

  test('t8 a lone sample represents exactly one minute at its own zone', () {
    final day = _accrue([_sample(173, 112)]);
    expect(day.hasData, isTrue);
    expect(day.zoneMinutesPeak, 1.0);
    expect(day.coverageMinutes, 1.0);
    expect(day.euSpent, 2.0);
  });

  test('t9 unsorted mixed samples accrue fractional minutes in every zone', () {
    final day = _accrue([
      _sample(9, 112),
      _sample(0, 72),
      HrSample(timeMs: _wakingStart + 150000, bpm: 80),
      _sample(4, 92),
    ]);
    // Rest 1, Steady 2.5, High 1.5, Peak 5. EU = 0 + .625 + 1.5 + 10.
    expect(day.zoneMinutesRest, 1.0);
    expect(day.zoneMinutesSteady, 2.5);
    expect(day.zoneMinutesHigh, 1.5);
    expect(day.zoneMinutesPeak, 5.0);
    expect(day.coverageMinutes, 10.0);
    expect(day.euSpent, 12.125);
  });

  test('t10 invalid BPMs cannot reset the gap between valid samples', () {
    final clean = _accrue([_sample(4, 80), _sample(19, 112)]);
    final noisy = _accrue([
      _sample(1, 0),
      _sample(4, 80),
      _sample(11, 0),
      _sample(18, -10),
      _sample(19, 112),
      _sample(39, 0),
    ]);
    expect(clean.euSpent, 10.25);
    expect(noisy.euSpent, clean.euSpent);
    expect(noisy.coverageMinutes, clean.coverageMinutes);
    expect(noisy.zoneMinutesSteady, clean.zoneMinutesSteady);
    expect(noisy.zoneMinutesPeak, clean.zoneMinutesPeak);
  });

  test('t11 zeros-only is no data and cannot count for calibration', () {
    final empty = _accrue(_series(480, 0));
    expect(empty.hasData, isFalse);
    expect(empty.euSpent, 0.0);
    expect(empty.coverageMinutes, 0.0);
    expect(empty.wakingCoverageMinutes, 0.0);
    expect(
      calibrateBatteryB0([
        ..._days([20, 25, 30, 40, 50, 60]),
        _day(
          7,
          empty.euSpent,
          hasData: empty.hasData,
          wakingCoverageMinutes: empty.wakingCoverageMinutes,
        ),
      ]),
      isNull,
    );
  });

  test('t12 B0 is the median after removing the single highest day', () {
    // Plain median: 40. Drop the highest: (30 + 40) / 2 = 35.
    expect(calibrateBatteryB0(_days([60, 20, 100, 40, 25, 50, 30])), 35.0);
  });

  test('t13 initial B0 clamps both ends of the allowed range', () {
    expect(calibrateBatteryB0(_days([1, 2, 3, 4, 5, 6, 7])), 15.0);
    expect(
      calibrateBatteryB0(_days([130, 140, 150, 160, 170, 180, 190])),
      120.0,
    );
  });

  test('t14 eight waking hours qualify and a no-data day neither counts nor '
      'resets the window', () {
    final history = [
      ..._days([20, 25, 30, 40, 50, 60]),
      _day(7, 100, hasData: false),
    ];
    final shortDay = _accrue([
      ..._series(479, 80, startMinute: 1),
      _sample(970, 80),
    ]);
    expect(shortDay.hasData, isTrue);
    expect(shortDay.coverageMinutes, greaterThanOrEqualTo(480.0));
    expect(shortDay.wakingCoverageMinutes, 479.0);
    expect(
      calibrateBatteryB0([
        ...history,
        _day(8, 100, wakingCoverageMinutes: shortDay.wakingCoverageMinutes),
      ]),
      isNull,
    );
    final fullDay = _accrue(_series(480, 80, startMinute: 1));
    expect(fullDay.wakingCoverageMinutes, 480.0);
    expect(
      calibrateBatteryB0([
        ...history,
        _day(8, 100, wakingCoverageMinutes: fullDay.wakingCoverageMinutes),
      ]),
      35.0,
    );
  });

  test('t16 the default comes from the single named calibration count', () {
    expect(CALIBRATION_VALID_DAYS, 7);
    final history = _days([20, 30, 40, 50, 60, 70, 80]);
    expect(calibrateBatteryB0(history.take(6).toList()), isNull);
    expect(calibrateBatteryB0(history), 45.0);
    expect(calibrateBatteryB0(history.take(3).toList(), requiredDays: 3), 25.0);
    expect(calibrateBatteryB0(history, requiredDays: 8), isNull);

    final declarations = RegExp(
      r'\bconst\s+(?:int\s+)?CALIBRATION_VALID_DAYS\s*=\s*7\s*;',
    );
    final countLiteral = RegExp(
      r'\b\w*(?:calibrat|validDays|daysValid|requiredDays|learningDays|dayCount)'
      r'\w*\s*(?:[:=<>!]+\s*)7\b|'
      r'\b7\s*(?:[=<>!]+\s*)\w*'
      r'(?:calibrat|validDays|daysValid|requiredDays|learningDays|dayCount)\w*\b|'
      r'\b\w*(?:calibrat|validDays|daysValid|requiredDays|learningDays|dayCount)'
      r'\w*\.(?:length|take|skip)\s*(?:(?:[=<>!]+\s*)|\(\s*)7\b',
      caseSensitive: false,
    );
    for (final basename in [
      'energy_battery.dart',
      'energy_battery_store.dart',
      'energy_battery_features.dart',
    ]) {
      final source = File('lib/src/data/$basename').readAsStringSync();
      final code = source.replaceAll(RegExp(r'/\*[\s\S]*?\*/|//[^\r\n]*'), '');
      if (basename == 'energy_battery.dart') {
        expect(
          code,
          isNot(
            matches(
              RegExp(r'''\bimport\b[^;]*['"](?:package:flutter/|dart:ui)'''),
            ),
          ),
          reason: 'The engine must have no direct Flutter imports',
        );
      }
      expect(
        declarations.allMatches(code),
        hasLength(basename == 'energy_battery.dart' ? 1 : 0),
        reason: basename,
      );
      expect(
        countLiteral.firstMatch(code.replaceAll(declarations, ''))?.group(0),
        isNull,
        reason: '$basename has a second hard-coded calibration count',
      );
    }
  });

  test('t15 fallback weights the two HR bands and spikes without overlap', () {
    expect(
      aggregateBatteryEu(
        minutesOver100: 46,
        minutesOver120: 12,
        spikeCount: 42,
      ),
      79.0,
    );
  });

  test('remaining uses B0 and can go below zero', () {
    expect(
      batteryRemainingPercent(startPercent: 75, euSpent: 16, b0: 50),
      43.0,
    );
    expect(
      batteryRemainingPercent(startPercent: 45, euSpent: 50, b0: 100),
      -5.0,
    );
  });

  test(
    'waking pace uses explicit bounds, clamping and a one-point deadband',
    () {
      final start = DateTime(2026, 12, 1, 8);
      final end = DateTime(2026, 12, 1, 18);
      final middle = DateTime(2026, 12, 1, 13);

      double tick(DateTime at) => batteryPaceTickPercent(
        startPercent: 80,
        nowMs: at.millisecondsSinceEpoch,
        wakingStartMs: start.millisecondsSinceEpoch,
        wakingEndMs: end.millisecondsSinceEpoch,
      );

      expect(tick(DateTime(2026, 12, 1, 7)), 80.0);
      expect(tick(start), 80.0);
      expect(tick(middle), 40.0);
      expect(tick(end), 0.0);
      expect(tick(DateTime(2026, 12, 1, 19)), 0.0);
      for (final (remaining, state) in [
        (41.01, BatteryPace.behind),
        (41.0, BatteryPace.onPace),
        (40.0, BatteryPace.onPace),
        (39.0, BatteryPace.onPace),
        (38.99, BatteryPace.ahead),
      ]) {
        expect(
          batteryPace(remainingPercent: remaining, tickPercent: tick(middle)),
          state,
          reason: '$remaining% remaining at ${tick(middle)}% pace',
        );
      }
    },
  );

  test(
    'g4-1 waking coverage clips pre-window intervals at the 07:00 boundary',
    () {
      final endingAtStart = _accrue([_sample(-5, 80), _sample(0, 80)]);
      expect(endingAtStart.wakingCoverageMinutes, 0.0);

      final crossingStart = _accrue([_sample(-2, 80), _sample(3, 80)]);
      expect(crossingStart.wakingCoverageMinutes, 3.0);
    },
  );

  test(
    'g4-2 waking coverage clips evening intervals at 23:00 and excludes post-window',
    () {
      final beforeBoundary = _accrue([_sample(958, 80)]);
      final crossingEnd = _accrue([_sample(958, 80), _sample(963, 80)]);
      expect(
        crossingEnd.wakingCoverageMinutes -
            beforeBoundary.wakingCoverageMinutes,
        2.0,
      );
      expect(crossingEnd.wakingCoverageMinutes, 3.0);

      final afterEnd = _accrue([_sample(965, 80), _sample(970, 80)]);
      expect(afterEnd.wakingCoverageMinutes, 0.0);
    },
  );

  test(
    'g4-3 480-minute calibration threshold applies to clipped waking coverage at both boundaries',
    () {
      // 06:55 -> 07:00 adds 5 pre-window minutes + 475 in-window minutes = 475 waking min.
      final preWindowInflated = _accrue([
        _sample(-5, 80),
        _sample(0, 80),
        ..._series(475, 80, startMinute: 1),
      ]);
      expect(preWindowInflated.wakingCoverageMinutes, 475.0);
      expect(preWindowInflated.calibrationValid, isFalse);

      // 06:58 -> 07:03 adds 3 in-window minutes + 477 in-window minutes = 480 waking min.
      final exactMorningBoundary = _accrue([
        _sample(-2, 80),
        _sample(3, 80),
        ..._series(477, 80, startMinute: 4),
      ]);
      expect(exactMorningBoundary.wakingCoverageMinutes, 480.0);
      expect(exactMorningBoundary.calibrationValid, isTrue);

      // 478 in-window minutes ending at 22:58 + 22:58 -> 23:03 (2 waking min) = 480 waking min.
      final exactEveningBoundary = _accrue([
        ..._series(478, 80, startMinute: 481),
        _sample(963, 80),
      ]);
      expect(exactEveningBoundary.wakingCoverageMinutes, 480.0);
      expect(exactEveningBoundary.calibrationValid, isTrue);
    },
  );
}
