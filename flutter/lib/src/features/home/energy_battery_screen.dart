import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/features/home/energy_battery_stack.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// View-model for [EnergyBatteryScreen].
class BatteryBreakdownData {
  const BatteryBreakdownData({
    this.mode = BatteryStackMode.active,
    this.remainingPercent,
    this.startPercent,
    this.spentPercent,
    this.pace,
    required this.zoneMinutesRest,
    required this.zoneMinutesSteady,
    required this.zoneMinutesHigh,
    required this.zoneMinutesPeak,
    required this.sentence,
    this.paceTickPercent,
    this.canRetryHistory = false,
  });

  factory BatteryBreakdownData.fromSummary(
    BatteryDaySummary summary, {
    required BatteryPace pace,
    double? paceTickPercent,
    String? sentence,
  }) {
    final start = summary.startPercent;
    final totalZoneMinutes =
        summary.zoneMinutesRest +
        summary.zoneMinutesSteady +
        summary.zoneMinutesHigh +
        summary.zoneMinutesPeak;
    final hasWatchData = totalZoneMinutes > 0 || summary.euSpent > 0;

    if (start == null) {
      return BatteryBreakdownData(
        mode: BatteryStackMode.preStart,
        zoneMinutesRest: summary.zoneMinutesRest,
        zoneMinutesSteady: summary.zoneMinutesSteady,
        zoneMinutesHigh: summary.zoneMinutesHigh,
        zoneMinutesPeak: summary.zoneMinutesPeak,
        sentence:
            sentence ??
            "Waiting for today's Daily Score to set your starting battery.",
      );
    }

    if (!hasWatchData) {
      return BatteryBreakdownData(
        mode: BatteryStackMode.noData,
        zoneMinutesRest: 0,
        zoneMinutesSteady: 0,
        zoneMinutesHigh: 0,
        zoneMinutesPeak: 0,
        sentence:
            sentence ??
            resolveSentence(
              hold: summary.hold,
              startPercent: start,
              scoreValue: summary.scoreValue,
              euSpent: 0,
              remainingPercent: start.toDouble(),
              hasWatchData: false,
            ),
      );
    }

    final remaining = summary.endRemainingPercent ?? start.toDouble();
    final double spent;
    if (summary.endRemainingPercent != null) {
      spent = math.max(0.0, start - summary.endRemainingPercent!);
    } else if (summary.b0InForce != null && summary.b0InForce! > 0) {
      spent = math.max(0.0, summary.euSpent / summary.b0InForce! * 100);
    } else {
      spent = 0.0;
    }

    return BatteryBreakdownData(
      mode: BatteryStackMode.active,
      remainingPercent: remaining,
      startPercent: start,
      spentPercent: spent,
      pace: pace,
      paceTickPercent: paceTickPercent,
      zoneMinutesRest: summary.zoneMinutesRest,
      zoneMinutesSteady: summary.zoneMinutesSteady,
      zoneMinutesHigh: summary.zoneMinutesHigh,
      zoneMinutesPeak: summary.zoneMinutesPeak,
      sentence:
          sentence ??
          resolveSentence(
            hold: summary.hold,
            startPercent: start,
            scoreValue: summary.scoreValue,
            euSpent: summary.euSpent,
            remainingPercent: remaining,
            hasWatchData: true,
          ),
    );
  }

  final BatteryStackMode mode;
  final double? remainingPercent;
  final int? startPercent;
  final double? spentPercent;
  final BatteryPace? pace;
  final double? paceTickPercent;
  final double zoneMinutesRest;
  final double zoneMinutesSteady;
  final double zoneMinutesHigh;
  final double zoneMinutesPeak;
  final String sentence;
  final bool canRetryHistory;

  bool get isActive => mode == BatteryStackMode.active;

  /// Interim member-facing sentence selector pending the founder copy pass.
  static String resolveSentence({
    required BatteryHold hold,
    required int? startPercent,
    required int? scoreValue,
    required double euSpent,
    required double remainingPercent,
    required bool hasWatchData,
  }) {
    if (hold == BatteryHold.crash) {
      return "Yesterday went over budget, so today's starting point is the same as it was before.";
    }
    if (hold == BatteryHold.overnightHr) {
      return "Your resting heart rate ran high overnight, so today's starting point remains consistent.";
    }
    if (!hasWatchData && startPercent != null) {
      return 'No data is available from your watch to update the battery status.';
    }
    if (euSpent <= 0 && scoreValue != null && startPercent != null) {
      return "Your score of $scoreValue set today's start at $startPercent%.";
    }
    if (batteryIsOver(remainingPercent)) {
      return 'Over budget for today';
    }
    if (remainingPercent >= 70) {
      return 'Battery is full';
    }
    if (remainingPercent >= 30) {
      return 'About half left today';
    }
    return 'Battery is running low';
  }
}

/// Visual-first Energy Battery breakdown screen.
class EnergyBatteryScreen extends StatelessWidget {
  const EnergyBatteryScreen({
    super.key,
    required this.data,
    this.onRetryHistory,
    this.retryingHistory = false,
  });

  static const startedKey = ValueKey('energy-battery-started');
  static const spentKey = ValueKey('energy-battery-spent');
  static const paceKey = ValueKey('energy-battery-pace');
  static const stripKey = ValueKey('energy-battery-zone-strip');

  final BatteryBreakdownData data;
  final VoidCallback? onRetryHistory;
  final bool retryingHistory;

  static String _paceLabel(BatteryPace pace) => switch (pace) {
    BatteryPace.ahead => 'Ahead',
    BatteryPace.onPace => 'On pace',
    BatteryPace.behind => 'Behind',
  };

  static String formatZoneMinutes(double minutes) {
    final total = minutes.round().clamp(0, 1000000);
    final hours = total ~/ 60;
    final rem = total % 60;
    if (hours > 0) {
      return '${hours}h ${rem}m';
    }
    return '${rem}m';
  }

  @override
  Widget build(BuildContext context) {
    final isActive = data.isActive;
    final remaining = data.remainingPercent ?? 0.0;
    final isOver = isActive && batteryIsOver(remaining);
    final bandColor = isActive
        ? EnergyBatteryColors.bandColorFor(remaining)
        : NotelColors.surfaceHigh;

    final zones = [
      (
        id: 'rest',
        name: 'Rest',
        minutes: data.zoneMinutesRest,
        color: EnergyBatteryColors.zoneRest,
      ),
      (
        id: 'steady',
        name: 'Steady',
        minutes: data.zoneMinutesSteady,
        color: EnergyBatteryColors.zoneSteady,
      ),
      (
        id: 'high',
        name: 'High',
        minutes: data.zoneMinutesHigh,
        color: EnergyBatteryColors.zoneHigh,
      ),
      (
        id: 'peak',
        name: 'Peak',
        minutes: data.zoneMinutesPeak,
        color: EnergyBatteryColors.zonePeak,
      ),
    ];

    final figureValueStyle = TextStyle(
      fontSize: 20,
      height: 1.15,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: NotelColors.textPrimary,
    );
    final figureLabelStyle = TextStyle(
      fontSize: 12,
      height: 1.2,
      fontWeight: FontWeight.w500,
      color: NotelColors.textSecondary,
    );

    return Scaffold(
      backgroundColor: NotelColors.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              if (isActive) ...[
                Center(
                  child: Text(
                    isOver ? 'Over' : '${remaining.round()}%',
                    style: TextStyle(
                      fontSize: 56,
                      height: 1.05,
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: isOver ? bandColor : NotelColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
              ],
              _BatteryBar(
                startPercent: isActive ? (data.startPercent ?? 0) : 100,
                remainingPercent: isActive ? remaining : 0,
                fillColor: bandColor,
                paceTickPercent: isActive ? data.paceTickPercent : null,
              ),
              const SizedBox(height: 14),
              Text(
                data.sentence,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.35,
                  fontWeight: FontWeight.w500,
                  color: NotelColors.textSecondary,
                ),
              ),
              if (data.canRetryHistory && onRetryHistory != null) ...[
                const SizedBox(height: 8),
                Center(
                  child: TextButton.icon(
                    onPressed: retryingHistory ? null : onRetryHistory,
                    icon: const Icon(Icons.sync),
                    label: Text(
                      retryingHistory ? 'Syncing history…' : 'Retry history sync',
                    ),
                  ),
                ),
              ],
              if (isActive) ...[
                const SizedBox(height: 28),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 16,
                  ),
                  decoration: BoxDecoration(
                    color: NotelColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: NotelColors.divider, width: 1),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _RichFigureColumn(
                          key: startedKey,
                          label: 'Started',
                          value: '${data.startPercent ?? 0}%',
                          labelStyle: figureLabelStyle,
                          valueStyle: figureValueStyle,
                        ),
                      ),
                      Expanded(
                        child: _RichFigureColumn(
                          key: spentKey,
                          label: 'Spent',
                          value: '${(data.spentPercent ?? 0).round()}%',
                          labelStyle: figureLabelStyle,
                          valueStyle: figureValueStyle,
                        ),
                      ),
                      Expanded(
                        child: Column(
                          key: paceKey,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('Pace', style: figureLabelStyle),
                            const SizedBox(height: 4),
                            Text(
                              _paceLabel(data.pace ?? BatteryPace.onPace),
                              style: figureValueStyle,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 28),
                _ZoneStrip(zones: zones),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: NotelColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: NotelColors.divider, width: 1),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < zones.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        Row(
                          key: ValueKey('energy-battery-legend-${zones[i].id}'),
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: zones[i].color,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                zones[i].name,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: NotelColors.textPrimary,
                                ),
                              ),
                            ),
                            Text(
                              formatZoneMinutes(zones[i].minutes),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                                color: NotelColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RichFigureColumn extends StatelessWidget {
  const _RichFigureColumn({
    super.key,
    required this.label,
    required this.value,
    required this.labelStyle,
    required this.valueStyle,
  });

  final String label;
  final String value;
  final TextStyle labelStyle;
  final TextStyle valueStyle;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: labelStyle),
        const SizedBox(height: 4),
        RichText(
          text: TextSpan(text: value, style: valueStyle),
        ),
      ],
    );
  }
}

class _BatteryBar extends StatelessWidget {
  const _BatteryBar({
    required this.startPercent,
    required this.remainingPercent,
    required this.fillColor,
    required this.paceTickPercent,
  });

  final int startPercent;
  final double remainingPercent;
  final Color fillColor;
  final double? paceTickPercent;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 24,
      width: double.infinity,
      child: CustomPaint(
        painter: _BatteryBarPainter(
          startFraction: (startPercent / 100).clamp(0.0, 1.0),
          remainingFraction: (remainingPercent / 100).clamp(0.0, 1.0),
          tickFraction: paceTickPercent == null
              ? null
              : (paceTickPercent! / 100).clamp(0.0, 1.0),
          trackColor: NotelColors.surfaceHigh,
          ghostColor: NotelColors.textSecondary.withValues(alpha: 0.16),
          fillColor: fillColor,
        ),
      ),
    );
  }
}

class _BatteryBarPainter extends CustomPainter {
  const _BatteryBarPainter({
    required this.startFraction,
    required this.remainingFraction,
    required this.tickFraction,
    required this.trackColor,
    required this.ghostColor,
    required this.fillColor,
  });

  final double startFraction;
  final double remainingFraction;
  final double? tickFraction;
  final Color trackColor;
  final Color ghostColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    final fullRect = Offset.zero & size;
    final clipRRect = RRect.fromRectAndRadius(fullRect, radius);

    canvas.save();
    canvas.clipRRect(clipRRect);

    // Base track.
    canvas.drawRect(fullRect, Paint()..color = trackColor);

    // Ghost region from today's start percent to 100%.
    if (startFraction < 1.0) {
      final ghostLeft = size.width * startFraction;
      canvas.drawRect(
        Rect.fromLTRB(ghostLeft, 0, size.width, size.height),
        Paint()..color = ghostColor,
      );
    }

    // Remaining battery fill.
    if (remainingFraction > 0) {
      final fillWidth = size.width * remainingFraction;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, fillWidth, size.height),
          radius,
        ),
        Paint()..color = fillColor,
      );
    }

    // White pacesetter tick at the tick position.
    if (tickFraction != null) {
      const tickWidth = 2.5;
      final tickX = (size.width * tickFraction! - tickWidth / 2)
          .clamp(0.0, math.max(0.0, size.width - tickWidth))
          .toDouble();
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(tickX, 2, tickWidth, math.max(0.0, size.height - 4)),
          const Radius.circular(1.25),
        ),
        Paint()..color = Colors.white,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_BatteryBarPainter oldDelegate) =>
      oldDelegate.startFraction != startFraction ||
      oldDelegate.remainingFraction != remainingFraction ||
      oldDelegate.tickFraction != tickFraction ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.ghostColor != ghostColor ||
      oldDelegate.fillColor != fillColor;
}

class _ZoneStrip extends StatelessWidget {
  const _ZoneStrip({required this.zones});

  final List<({String id, String name, double minutes, Color color})> zones;

  @override
  Widget build(BuildContext context) {
    final total = zones.fold<double>(0, (sum, z) => sum + math.max(0, z.minutes));
    return ClipRRect(
      borderRadius: BorderRadius.circular(7),
      child: SizedBox(
        key: EnergyBatteryScreen.stripKey,
        height: 14,
        width: double.infinity,
        child: total <= 0
            ? ColoredBox(color: NotelColors.surfaceHigh)
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final zone in zones)
                    if (zone.minutes > 0)
                      Expanded(
                        flex: math.max(1, (zone.minutes * 1000).round()),
                        child: ColoredBox(
                          key: ValueKey('energy-battery-zone-${zone.id}'),
                          color: zone.color,
                        ),
                      ),
                ],
              ),
      ),
    );
  }
}
