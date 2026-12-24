import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/features/home/energy_battery_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Band and zone colors shared between the Home battery stack and the
/// Energy Battery breakdown screen.
abstract final class EnergyBatteryColors {
  static const Color highBand = Color(0xFF2DB8A0); // 70..100: calm teal-green
  static const Color midBand = Color(0xFFE8A838); // 30..69: warm amber
  static const Color lowBand = Color(0xFFEF6C6C); // 1..29: soft coral
  static const Color overOutline = Color(0xFFC85A5A); // <= 0: muted red

  static const Color zoneRest = Color(0xFF64748B); // slate
  static const Color zoneSteady = Color(0xFF2DB8A0); // teal
  static const Color zoneHigh = Color(0xFFE8A838); // amber
  static const Color zonePeak = Color(0xFFEF6C6C); // coral

  static Color bandColorFor(double remainingPercent) {
    if (batteryIsOver(remainingPercent)) return overOutline;
    if (remainingPercent >= 70) return highBand;
    if (remainingPercent >= 30) return midBand;
    return lowBand;
  }
}

enum BatteryStackMode { active, learning, preStart, noData }

/// View-model state for [EnergyBatteryStack].
class BatteryStackState {
  const BatteryStackState._({
    required this.mode,
    this.remainingPercent,
    this.validDays,
    this.historyStatus,
  });

  const BatteryStackState.active({
    required double remainingPercent,
    String? historyStatus,
  }) : this._(
          mode: BatteryStackMode.active,
          remainingPercent: remainingPercent,
          historyStatus: historyStatus,
        );

  const BatteryStackState.learning({required int validDays, String? historyStatus})
    : this._(mode: BatteryStackMode.learning, validDays: validDays,
        historyStatus: historyStatus);

  const BatteryStackState.preStart() : this._(mode: BatteryStackMode.preStart);

  const BatteryStackState.noData({String? historyStatus}) : this._(mode: BatteryStackMode.noData, historyStatus: historyStatus);

  final BatteryStackMode mode;
  final double? remainingPercent;
  final int? validDays;
  final String? historyStatus;

  bool get isOver =>
      mode == BatteryStackMode.active &&
      batteryIsOver(remainingPercent ?? 0);
}

/// Resolved Home stack and breakdown screen view-models for today.
class BatteryResolvedToday {
  const BatteryResolvedToday({
    required this.stackState,
    required this.breakdownData,
  });

  final BatteryStackState stackState;
  final BatteryBreakdownData breakdownData;
}

/// Resolves today's Home battery stack state and breakdown screen data from the
/// store's persisted/live state and today's Daily Score inputs without
/// recomputing raw HR samples.
///
/// When [expectedOwnerEmail] is supplied, serving fails closed if [store] is
/// not loaded or is bound to a different owner.
BatteryResolvedToday resolveTodayBattery({
  required EnergyBatteryStore store,
  required String today,
  String? expectedOwnerEmail,
  BatteryScoreInputs? scoreInputs,
  DateTime? now,
}) {
  final expectedOwner = expectedOwnerEmail?.trim().toLowerCase();
  if (expectedOwner != null &&
      expectedOwner.isNotEmpty &&
      (!store.isLoaded || store.ownerEmail != expectedOwner)) {
    return const BatteryResolvedToday(
      stackState: BatteryStackState.noData(),
      breakdownData: BatteryBreakdownData(
        mode: BatteryStackMode.noData,
        zoneMinutesRest: 0,
        zoneMinutesSteady: 0,
        zoneMinutesHigh: 0,
        zoneMinutesPeak: 0,
        sentence: '',
      ),
    );
  }
  final clock = now ?? DateTime.now();
  final calibration = store.calibration;
  final summary = store.peekDay(today);
  final validDays = store.validCalibrationDayCount(beforeDate: today);

  final zoneRest = summary?.zoneMinutesRest ?? 0.0;
  final zoneSteady = summary?.zoneMinutesSteady ?? 0.0;
  final zoneHigh = summary?.zoneMinutesHigh ?? 0.0;
  final zonePeak = summary?.zoneMinutesPeak ?? 0.0;
  final euSpent = summary?.euSpent ?? 0.0;

  if (calibration == null) {
    final clampedValidDays = validDays.clamp(0, CALIBRATION_VALID_DAYS - 1);
    final historyComplete = store.recentHistoryCompleteFor(today);
    final historyStatus = clampedValidDays != 0
        ? null
        : switch (historyComplete) {
            null => 'Waiting for history',
            false => 'Recent data incomplete',
            true => 'Not enough history',
          };
    return BatteryResolvedToday(
      stackState: BatteryStackState.learning(
          validDays: clampedValidDays, historyStatus: historyStatus),
      breakdownData: BatteryBreakdownData(
        mode: BatteryStackMode.learning,
        zoneMinutesRest: zoneRest,
        zoneMinutesSteady: zoneSteady,
        zoneMinutesHigh: zoneHigh,
        zoneMinutesPeak: zonePeak,
        canRetryHistory: historyComplete != true,
        sentence: clampedValidDays != 0
            ? 'We are learning your personal pattern.'
            : switch (historyComplete) {
                null => 'Battery needs a completed check of your recent heart-rate history.',
                false => 'Some recent heart-rate days could not be checked. Sync your tracker, then try again.',
                true => 'No qualifying heart-rate history is available to Battery yet.',
              },
      ),
    );
  }

  final hasLandedGate =
      scoreInputs != null &&
      scoreInputs.scoreValue != null &&
      scoreInputs.legsPresent >= 2;
  final morning = hasLandedGate
      ? store.morningStartFor(today, scoreInputs)
      : null;
  final int? startPercent = morning?.startPercent;
  final BatteryHold hold = morning?.hold ?? BatteryHold.none;
  final int? scoreValue = hasLandedGate ? scoreInputs.scoreValue : null;

  if (startPercent == null) {
    return BatteryResolvedToday(
      stackState: const BatteryStackState.preStart(),
      breakdownData: BatteryBreakdownData(
        mode: BatteryStackMode.preStart,
        zoneMinutesRest: zoneRest,
        zoneMinutesSteady: zoneSteady,
        zoneMinutesHigh: zoneHigh,
        zoneMinutesPeak: zonePeak,
        sentence:
            "Waiting for today's Daily Score to set your starting battery.",
      ),
    );
  }

  // Pace window follows the existing Heart waking window: device-local 07:00
  // through 22:59 ([07:00, 23:00)).
  final day = DateTime.parse(today);
  final wakingStartMs = DateTime(
    day.year,
    day.month,
    day.day,
    7,
  ).millisecondsSinceEpoch;
  final wakingEndMs = DateTime(
    day.year,
    day.month,
    day.day,
    23,
  ).millisecondsSinceEpoch;
  final tickPercent = batteryPaceTickPercent(
    startPercent: startPercent,
    nowMs: clock.millisecondsSinceEpoch,
    wakingStartMs: wakingStartMs,
    wakingEndMs: wakingEndMs,
  );

  final hasActivity = summary?.rhrBaselineUsed != null &&
      zoneRest + zoneSteady + zoneHigh + zonePeak > 0;
  final activityAt = summary?.computedAtMs ?? 0;
  final observationTarget = math.min(clock.millisecondsSinceEpoch, wakingEndMs);
  final staleActivity = hasActivity &&
      activityAt < observationTarget - const Duration(minutes: 5).inMilliseconds;
  final activityPending = !hasActivity;
  final needsActivity = activityPending || staleActivity;
  final b0 = summary?.b0InForce ?? calibration.b0;
  final double remaining;
  if (activityPending) {
    remaining = startPercent.toDouble();
  } else if (summary != null &&
      summary.endRemainingPercent != null &&
      summary.startPercent == startPercent &&
      summary.b0InForce == b0) {
    remaining = summary.endRemainingPercent!;
  } else {
    remaining = batteryRemainingPercent(
      startPercent: startPercent,
      euSpent: euSpent,
      b0: b0,
    );
  }
  final spent = hasActivity ? math.max(0.0, startPercent - remaining) : null;
  final pace = needsActivity
      ? null
      : batteryPace(remainingPercent: remaining, tickPercent: tickPercent);
  final through = DateTime.fromMillisecondsSinceEpoch(activityAt);
  final throughLabel =
      '${through.hour.toString().padLeft(2, '0')}:${through.minute.toString().padLeft(2, '0')}';

  return BatteryResolvedToday(
    stackState: BatteryStackState.active(
      remainingPercent: remaining,
      historyStatus: activityPending ? 'start' : (staleActivity ? 'syncing' : null),
    ),
    breakdownData: BatteryBreakdownData(
      remainingPercent: remaining,
      startPercent: startPercent,
      spentPercent: spent,
      pace: pace,
      paceTickPercent: needsActivity ? null : tickPercent,
      activityPending: activityPending,
      activityStale: staleActivity,
      canRetryHistory: needsActivity,
      zoneMinutesRest: zoneRest,
      zoneMinutesSteady: zoneSteady,
      zoneMinutesHigh: zoneHigh,
      zoneMinutesPeak: zonePeak,
      sentence: activityPending
          ? "Starting battery is $startPercent%. Waiting for today's heart-rate activity."
          : staleActivity
              ? 'Observed activity through $throughLabel. Catching up.'
              : BatteryBreakdownData.resolveSentence(
                  hold: hold,
                  startPercent: startPercent,
                  scoreValue: scoreValue,
                  euSpent: euSpent,
                  remainingPercent: remaining,
                ),
    ),
  );
}

/// Home screen Energy Battery stack: a small horizontal battery glyph stacked
/// directly above the remaining percent (or Over pill / learning day counter).
class EnergyBatteryStack extends StatelessWidget {
  const EnergyBatteryStack({super.key, required this.state, this.onTap});

  static const trackKey = ValueKey('energy-battery-glyph-track');
  static const fillKey = ValueKey('energy-battery-glyph-fill');

  final BatteryStackState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isOver = state.isOver;
    final remaining = state.remainingPercent;
    final fillFraction =
        state.mode == BatteryStackMode.active &&
            remaining != null &&
            remaining > 0
        ? (remaining / 100).clamp(0.0, 1.0)
        : 0.0;

    final Color outlineColor;
    final Color? fillColor;
    if (isOver) {
      outlineColor = EnergyBatteryColors.overOutline;
      fillColor = null;
    } else if (state.mode == BatteryStackMode.active && remaining != null) {
      outlineColor = NotelColors.textSecondary.withValues(alpha: 0.55);
      fillColor = EnergyBatteryColors.bandColorFor(
        remaining,
      ).withValues(alpha: 0.78);
    } else {
      outlineColor = NotelColors.textSecondary.withValues(alpha: 0.35);
      fillColor = null;
    }

    final Widget? label = switch (state.mode) {
      BatteryStackMode.active when isOver => _OverPill(
        borderColor: EnergyBatteryColors.overOutline,
      ),
      BatteryStackMode.active => Text(
        '${remaining!.round()}%',
        style: TextStyle(
          fontSize: 11,
          height: 1.1,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: NotelColors.textSecondary,
        ),
      ),
      BatteryStackMode.learning => FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          state.historyStatus ??
              'Day ${(state.validDays ?? 0) + 1} of $CALIBRATION_VALID_DAYS',
          maxLines: 1,
          style: TextStyle(
            fontSize: 9.5,
            height: 1.1,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: NotelColors.textSecondary,
          ),
        ),
      ),
      BatteryStackMode.preStart || BatteryStackMode.noData => null,
    };

    return Semantics(
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _BatteryGlyph(
                outlineColor: outlineColor,
                fillColor: fillColor,
                fillFraction: fillFraction,
              ),
              if (label != null) ...[const SizedBox(height: 3), label],
            ],
          ),
        ),
      ),
    );
  }
}

class _BatteryGlyph extends StatelessWidget {
  const _BatteryGlyph({
    required this.outlineColor,
    required this.fillColor,
    required this.fillFraction,
  });

  final Color outlineColor;
  final Color? fillColor;
  final double fillFraction;

  static const double _trackWidth = 22;
  static const double _trackHeight = 10;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.all(1.5),
          decoration: BoxDecoration(
            border: Border.all(color: outlineColor, width: 1.25),
            borderRadius: BorderRadius.circular(3.5),
          ),
          child: SizedBox(
            key: EnergyBatteryStack.trackKey,
            width: _trackWidth,
            height: _trackHeight,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(1.5),
              child: fillColor != null && fillFraction > 0
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: fillFraction,
                        heightFactor: 1.0,
                        child: ColoredBox(
                          key: EnergyBatteryStack.fillKey,
                          color: fillColor!,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
        const SizedBox(width: 1),
        Container(
          width: 2,
          height: 5,
          decoration: BoxDecoration(
            color: outlineColor,
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(1.5),
              bottomRight: Radius.circular(1.5),
            ),
          ),
        ),
      ],
    );
  }
}

class _OverPill extends StatelessWidget {
  const _OverPill({required this.borderColor});

  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: borderColor.withValues(alpha: 0.16),
        border: Border.all(color: borderColor.withValues(alpha: 0.7), width: 1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        'Over',
        style: TextStyle(
          fontSize: 10,
          height: 1.1,
          fontWeight: FontWeight.w700,
          color: borderColor,
        ),
      ),
    );
  }
}
