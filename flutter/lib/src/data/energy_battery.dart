import 'dart:math' as math;

import 'energy_battery_config.dart';

export 'energy_battery_config.dart';

const _config = EnergyBatteryConfig.defaults;

// Public contract name used by the learning counter.
// ignore: constant_identifier_names
const int CALIBRATION_VALID_DAYS = 7;

const int batteryCalibrationWindowDays =
    EnergyBatteryConfig.defaultCalibrationWindowDays;
const _minuteMs = Duration.millisecondsPerMinute;
final _minimumB0 = _config.b0Floor;
final _startTiers = _config.morningTiers;

enum BatteryZone {
  rest(EnergyBatteryConfig.defaultRestRate),
  steady(EnergyBatteryConfig.defaultSteadyRate),
  high(EnergyBatteryConfig.defaultHighRate),
  peak(EnergyBatteryConfig.defaultPeakRate);

  const BatteryZone(this.euPerMinute);

  final double euPerMinute;
}

enum BatteryHold { none, crash, overnightHr }

enum BatteryPace { ahead, onPace, behind }

class BatteryHrSample {
  const BatteryHrSample({required this.timeMs, required this.bpm});

  final int timeMs;
  final int bpm;
}

class BatteryThresholds {
  const BatteryThresholds({
    required this.restCeiling,
    required this.tHigh,
    required this.tPeak,
  });

  final double restCeiling;
  final double tHigh;
  final double tPeak;

  BatteryZone zoneFor(num bpm) {
    if (bpm <= 0) throw ArgumentError.value(bpm, 'bpm');
    if (bpm <= restCeiling) return BatteryZone.rest;
    if (bpm < tHigh) return BatteryZone.steady;
    if (bpm < tPeak) return BatteryZone.high;
    return BatteryZone.peak;
  }
}

BatteryThresholds batteryThresholds(num rhrBaseline) {
  if (!rhrBaseline.isFinite || rhrBaseline <= 0) {
    throw ArgumentError.value(rhrBaseline, 'rhrBaseline');
  }
  final tHigh = math.min(
    _config.highLineCap,
    rhrBaseline + _config.highLineOffset,
  );
  return BatteryThresholds(
    restCeiling: rhrBaseline + _config.restCeilingOffset,
    tHigh: tHigh,
    tPeak: math.min(_config.peakCap, tHigh + _config.peakOffset),
  );
}

class BatteryAccrual {
  const BatteryAccrual._({
    required this.thresholds,
    required this.hasData,
    required this.wakingCoverageMinutes,
    required this.zoneMinutesRest,
    required this.zoneMinutesSteady,
    required this.zoneMinutesHigh,
    required this.zoneMinutesPeak,
  });

  final BatteryThresholds thresholds;
  final bool hasData;
  final double wakingCoverageMinutes;
  final double zoneMinutesRest;
  final double zoneMinutesSteady;
  final double zoneMinutesHigh;
  final double zoneMinutesPeak;

  double get coverageMinutes =>
      zoneMinutesRest + zoneMinutesSteady + zoneMinutesHigh + zoneMinutesPeak;

  double get euSpent =>
      zoneMinutesSteady * BatteryZone.steady.euPerMinute +
      zoneMinutesHigh * BatteryZone.high.euPerMinute +
      zoneMinutesPeak * BatteryZone.peak.euPerMinute;

  bool get calibrationValid =>
      _isCalibrationValid(hasData, wakingCoverageMinutes);
}

/// The contract callers also pass sample objects with integer `timeMs` and
/// `bpm` getters. Keep that boundary adaptation outside the typed calculation.
BatteryHrSample _batterySample(Object sample) {
  if (sample is BatteryHrSample) return sample;
  final dynamic input = sample;
  return BatteryHrSample(timeMs: input.timeMs as int, bpm: input.bpm as int);
}

BatteryAccrual accrueBatteryDay({
  required Iterable<Object> samples,
  required num rhrBaseline,
  required int wakingStartMs,
  required int wakingEndMs,
}) {
  final thresholds = batteryThresholds(rhrBaseline);
  final zoneMs = List<int>.filled(BatteryZone.values.length, 0);
  var wakingMs = 0;
  var hasData = false;
  for (final (ms, zone, representedMs) in batteryAccrualSegments(
    samples.map(_batterySample),
    thresholds,
  )) {
    hasData = true;
    zoneMs[zone.index] += representedMs;
    final overlapStart = math.max(ms - representedMs, wakingStartMs);
    final overlapEnd = math.min(ms, wakingEndMs);
    if (overlapEnd > overlapStart) wakingMs += overlapEnd - overlapStart;
  }

  return BatteryAccrual._(
    thresholds: thresholds,
    hasData: hasData,
    wakingCoverageMinutes: wakingMs / _minuteMs,
    zoneMinutesRest: zoneMs[BatteryZone.rest.index] / _minuteMs,
    zoneMinutesSteady: zoneMs[BatteryZone.steady.index] / _minuteMs,
    zoneMinutesHigh: zoneMs[BatteryZone.high.index] / _minuteMs,
    zoneMinutesPeak: zoneMs[BatteryZone.peak.index] / _minuteMs,
  );
}

Iterable<(int, BatteryZone, int)> batteryAccrualSegments(
  Iterable<BatteryHrSample> samples,
  BatteryThresholds thresholds,
) sync* {
  final valid = samples.where((s) => s.bpm > 0).toList()
    ..sort((a, b) {
      final byTime = a.timeMs.compareTo(b.timeMs);
      return byTime == 0 ? a.bpm.compareTo(b.bpm) : byTime;
    });
  int? previousMs;
  for (final sample in valid) {
    final ms = sample.timeMs;
    final representedMs = previousMs == null
        ? _minuteMs
        : math.min(ms - previousMs, _config.segmentCapMinutes * _minuteMs);
    yield (ms, thresholds.zoneFor(sample.bpm), representedMs);
    previousMs = ms;
  }
}

bool isBatteryCalibrationValid({
  required bool hasData,
  required double wakingCoverageMinutes,
}) => _isCalibrationValid(hasData, wakingCoverageMinutes);

bool _isCalibrationValid(bool hasData, double wakingMinutes) =>
    hasData && wakingMinutes >= _config.validDayWakingMinutes;

class BatteryCalibrationDay {
  const BatteryCalibrationDay({
    required this.date,
    required this.hasData,
    required this.wakingCoverageMinutes,
    required this.euSpent,
  });

  final String date;
  final bool hasData;
  final double wakingCoverageMinutes;
  final double euSpent;

  bool get isValid => _isCalibrationValid(hasData, wakingCoverageMinutes);
}

double _median(List<double> sorted) {
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

double? calibrateBatteryB0(
  Iterable<BatteryCalibrationDay> days, {
  int requiredDays = CALIBRATION_VALID_DAYS,
}) {
  final totals = [
    for (final day in days)
      if (day.isValid) day.euSpent,
  ]..sort();
  if (totals.length < requiredDays || totals.length < 2) return null;
  totals.removeLast();
  return _median(totals).clamp(_minimumB0, _config.b0Ceiling);
}

/// Date-only values use UTC arithmetic so daylight-saving changes cannot
/// change the number of calendar dates in a trailing window.
DateTime batteryCalendarDate(String date) =>
    DateTime.parse('${date}T00:00:00Z');

String batteryDateKey(DateTime date) => date.toIso8601String().split('T').first;

String batteryTrailingWindowStart(String asOfDate) => batteryDateKey(
  batteryCalendarDate(asOfDate)
      .subtract(const Duration(days: batteryCalibrationWindowDays)),
);

bool isDateInBatteryTrailingWindow(String date, String asOfDate) {
  final first = batteryTrailingWindowStart(asOfDate);
  return date.compareTo(first) >= 0 && date.compareTo(asOfDate) < 0;
}

/// The first date of the fresh-history window: the window
/// [start, asOfDate) holds exactly
/// [EnergyBatteryConfig.calibrationFreshDays] dates.
String batteryFreshWindowStart(String asOfDate) => batteryDateKey(
  batteryCalendarDate(asOfDate).subtract(
    Duration(days: _config.calibrationFreshDays),
  ),
);

/// Whether a past day may count toward the INITIAL calibration (Tyson's
/// ruling, Dec 17, 2026). A day counts when it is fresh — inside the last
/// [EnergyBatteryConfig.calibrationFreshDays] days before [asOfDate], so
/// stored Health Connect history backfills the calibration — or when it
/// landed on or after [firstBoundDate], the day the battery first bound
/// to the account, so the count runs forward from account creation.
/// Older history is stale and never counts; with no data at all the
/// battery simply holds its pre-start form.
bool isBatteryCalibrationDayEligible({
  required String date,
  required String asOfDate,
  required String? firstBoundDate,
}) {
  if (date.compareTo(asOfDate) >= 0) return false;
  if (date.compareTo(batteryFreshWindowStart(asOfDate)) >= 0) return true;
  final bound = firstBoundDate;
  return bound != null && date.compareTo(bound) >= 0;
}

double refineBatteryB0({
  required double currentB0,
  required Iterable<BatteryCalibrationDay> days,
  required String asOfDate,
  required Duration elapsed,
  bool crashHold = false,
}) {
  final fullWeeks = elapsed.inDays ~/ DateTime.daysPerWeek;
  final floorAdjusted = math.max(_minimumB0, currentB0);
  if (fullWeeks <= 0) return floorAdjusted;

  final first = batteryTrailingWindowStart(asOfDate);
  final totals = [
    for (final day in days)
      if (day.isValid &&
          day.date.compareTo(first) >= 0 &&
          day.date.compareTo(asOfDate) < 0)
        day.euSpent,
  ]..sort();
  if (totals.isEmpty) return floorAdjusted;

  final delta = _median(totals) - currentB0;
  final limit = currentB0 * _config.refineWeeklyFraction * fullWeeks;
  final move = delta.clamp(-limit, crashHold ? 0.0 : limit);
  return math.max(_minimumB0, currentB0 + move);
}

double aggregateBatteryEu({
  required num minutesOver100,
  required num minutesOver120,
  required int spikeCount,
}) =>
    (minutesOver100 - minutesOver120) +
    _config.peakEuWeight * minutesOver120 +
    _config.spikeEuWeight * spikeCount;

class BatteryMorningStart {
  const BatteryMorningStart({this.startPercent, this.hold = BatteryHold.none});

  final int? startPercent;
  final BatteryHold hold;

  bool get isPreStart => startPercent == null;
}

int _scoreTier(int score) {
  final minimums = _config.scoreTierMinimums;
  final tiers = _config.morningTiers;
  for (var i = 0; i < minimums.length; i++) {
    if (score >= minimums[i]) return tiers[tiers.length - 1 - i];
  }
  return tiers.first;
}

int applyBatteryTierSteps(int startPercent, int steps) {
  if (steps == 0) return math.max(_startTiers.first, startPercent);
  final firstAtOrAbove = _startTiers.indexWhere((tier) => tier >= startPercent);
  final anchor = firstAtOrAbove == -1 ? _startTiers.length - 1 : firstAtOrAbove;
  final exact = _startTiers[anchor] == startPercent;
  final offset = steps > 0 && !exact && startPercent < _startTiers.last
      ? -1
      : 0;
  return _startTiers[(anchor + offset + steps).clamp(
    0,
    _startTiers.length - 1,
  )];
}

bool batteryIsOver(double remainingPercent) => remainingPercent <= 0;

BatteryMorningStart computeBatteryMorningStart({
  required int? scoreValue,
  required int legsPresent,
  int? previousStartPercent,
  double? previousEndRemainingPercent,
  bool rhrAboveBaseline = false,
  int tierSteps = 0,
}) {
  if (legsPresent < 2 || scoreValue == null) return const BatteryMorningStart();

  var start = applyBatteryTierSteps(_scoreTier(scoreValue), tierSteps);
  var hold = BatteryHold.none;
  final previous = previousStartPercent;
  final crashed =
      previousEndRemainingPercent != null &&
      batteryIsOver(previousEndRemainingPercent);
  if (previous != null && crashed && start >= previous) {
    start = previous;
    hold = BatteryHold.crash;
  }
  if (previous != null && rhrAboveBaseline && start < previous) {
    start = previous;
    hold = BatteryHold.overnightHr;
  }
  return BatteryMorningStart(
    startPercent: math.max(_startTiers.first, start),
    hold: hold,
  );
}

double batteryRemainingPercent({
  required num startPercent,
  required double euSpent,
  required double b0,
}) => startPercent - euSpent / b0 * 100;

double batteryPaceTickPercent({
  required num startPercent,
  required int nowMs,
  required int wakingStartMs,
  required int wakingEndMs,
}) {
  if (wakingEndMs <= wakingStartMs) {
    throw ArgumentError.value(wakingEndMs, 'wakingEndMs');
  }
  final fraction = (nowMs - wakingStartMs) / (wakingEndMs - wakingStartMs);
  return startPercent * (1 - fraction.clamp(0.0, 1.0));
}

/// Where the day stands against the even-burn line.
///
/// Read from the member's side (founder report, Dec 30, 2026): more
/// battery left than the line means the day is being spent slower than
/// budgeted, which is [BatteryPace.ahead]. Less left than the line means
/// it is going faster than budgeted, which is [BatteryPace.behind]. The
/// screen shows these words as they are, so they have to mean what a
/// member would take them to mean: a battery at its full starting
/// percent in the evening is ahead, never behind.
BatteryPace batteryPace({
  required double remainingPercent,
  required double tickPercent,
}) {
  if (remainingPercent > tickPercent + 1.0) return BatteryPace.ahead;
  if (remainingPercent < tickPercent - 1.0) return BatteryPace.behind;
  return BatteryPace.onPace;
}

class BatteryToday {
  const BatteryToday({
    required this.morning,
    required this.accrual,
    required this.startTimestampMs,
    required this.remainingPercent,
  });

  final BatteryMorningStart morning;
  final BatteryAccrual accrual;
  final int? startTimestampMs;
  final double? remainingPercent;
}

BatteryToday computeBatteryToday({
  required Iterable<Object> samples,
  required num rhrBaseline,
  required double? b0,
  required int? scoreValue,
  required int legsPresent,
  required int? startTimestampMs,
  required int wakingStartMs,
  required int wakingEndMs,
  int? previousStartPercent,
  double? previousEndRemainingPercent,
  bool rhrAboveBaseline = false,
  int tierSteps = 0,
}) {
  final morning = computeBatteryMorningStart(
    scoreValue: scoreValue,
    legsPresent: legsPresent,
    previousStartPercent: previousStartPercent,
    previousEndRemainingPercent: previousEndRemainingPercent,
    rhrAboveBaseline: rhrAboveBaseline,
    tierSteps: tierSteps,
  );
  final accrual = accrueBatteryDay(
    samples: samples,
    rhrBaseline: rhrBaseline,
    wakingStartMs: wakingStartMs,
    wakingEndMs: wakingEndMs,
  );
  final start = morning.startPercent;
  return BatteryToday(
    morning: morning,
    accrual: accrual,
    startTimestampMs: start == null ? null : startTimestampMs,
    remainingPercent: start == null || b0 == null
        ? null
        : batteryRemainingPercent(
            startPercent: start,
            euSpent: accrual.euSpent,
            b0: b0,
          ),
  );
}
