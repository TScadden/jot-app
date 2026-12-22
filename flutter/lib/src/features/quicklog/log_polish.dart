import 'package:flutter/material.dart';

import '../../theme/notel_colors.dart';
import '../../theme/notel_glass.dart';

/// Logging-area polish (Dec 19, 2026). Tyson approved a "same layout,
/// just polished" pass on Quick Log, History and Trends (mock:
/// /mnt/project-files/log-redesign/). These are the shared pieces so
/// the three screens match Home and Tools: glass cards, round header
/// buttons, pills with a category dot.

/// Card decoration matching the Tools bento cards: glass in dark,
/// plain surface + border in light.
BoxDecoration logCardDecoration({double radius = 18, Color? border}) {
  final base = NotelGlass.decoration(
    radius: radius,
    lightFallback: BoxDecoration(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: NotelColors.cardBorder),
    ),
  );
  if (border == null) return base;
  return base.copyWith(border: Border.all(color: border));
}

/// Flat field/pill decoration (no shadow) for dense rows.
BoxDecoration logFlatDecoration({double radius = 999, Color? color, Color? border}) {
  return BoxDecoration(
    color: color ?? NotelColors.surface,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: border ??
          (NotelColors.isLight
              ? NotelColors.cardBorder
              : NotelGlass.borderColor),
    ),
  );
}

/// 44dp round header button inside a 48dp hit area (Tools parity).
class LogRoundButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? iconColor;

  const LogRoundButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    // An IconButton carries the tooltip (and its semantics) the way
    // the rest of the app's header buttons do; the glass circle is
    // decoration around it.
    return SizedBox(
      width: 48,
      height: 48,
      child: Center(
        child: Container(
          width: 44,
          height: 44,
          decoration: NotelGlass.circleDecoration(
            lightFallback: BoxDecoration(
              shape: BoxShape.circle,
              color: NotelColors.surface,
              border: Border.all(color: NotelColors.cardBorder),
            ),
          ),
          child: CustomPaint(
            foregroundPainter: NotelGlass.rimPainter(22),
            child: IconButton(
              onPressed: onPressed,
              tooltip: tooltip,
              padding: EdgeInsets.zero,
              iconSize: 22,
              color: iconColor ?? NotelColors.textPrimary,
              icon: Icon(icon),
            ),
          ),
        ),
      ),
    );
  }
}

/// Rounded pill with an optional category dot. Selected pills fill
/// with [selectedColor] (default Tabs purple) and drop the dot.
class LogPill extends StatelessWidget {
  final String label;
  final Color? dotColor;
  final bool selected;
  final Color? selectedColor;
  final Color? selectedInk;
  final IconData? icon;
  final Widget? trailing;
  final double height;
  final double fontSize;

  const LogPill({
    super.key,
    required this.label,
    this.dotColor,
    this.selected = false,
    this.selectedColor,
    this.selectedInk,
    this.icon,
    this.trailing,
    this.height = 40,
    this.fontSize = 14,
  });

  @override
  Widget build(BuildContext context) {
    final fill = selectedColor ?? NotelColors.primary;
    final ink = selected
        ? (selectedInk ?? Colors.white)
        : NotelColors.textPrimary;
    return Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: selected
          ? logFlatDecoration(color: fill, border: fill)
          : logFlatDecoration(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: selected ? ink : NotelColors.textSecondary),
            const SizedBox(width: 6),
          ] else if (dotColor != null && !selected) ...[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ink,
                fontSize: fontSize,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 6), trailing!],
        ],
      ),
    );
  }
}

/// Section heading used on the logging screens ("Categories", "Recent").
class LogSectionTitle extends StatelessWidget {
  final String text;
  final EdgeInsets padding;
  final Widget? trailing;

  const LogSectionTitle(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.only(left: 18, right: 18, top: 20, bottom: 10),
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 17,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
