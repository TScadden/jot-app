import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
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
    if (remainingPercent <= 0) return overOutline;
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
  });

  const BatteryStackState.active({required double remainingPercent})
    : this._(mode: BatteryStackMode.active, remainingPercent: remainingPercent);

  const BatteryStackState.learning({required int validDays})
    : this._(mode: BatteryStackMode.learning, validDays: validDays);

  const BatteryStackState.preStart() : this._(mode: BatteryStackMode.preStart);

  const BatteryStackState.noData() : this._(mode: BatteryStackMode.noData);

  final BatteryStackMode mode;
  final double? remainingPercent;
  final int? validDays;

  bool get isOver =>
      mode == BatteryStackMode.active && (remainingPercent ?? 0) <= 0;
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
