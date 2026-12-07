import 'package:flutter/material.dart';

import 'notel_colors.dart';

/// Home finish package (Dec 3, 2026) — the ONE shared glass
/// construction for the R8 premium finish on Home's named surfaces
/// (header corner buttons, vitals pill, streak/gem chips, Today
/// Summary card, Weekly Snapshot card). Spec of record:
/// ~/workspace/home-mock-design/HOME-FINISH-SPEC.md; the values
/// below are the mock's `.glass` rule verbatim:
///
/// - fill: linear-gradient(180deg, #1D1C25, #111016)
/// - border: 1dp #2A2833 with the TOP edge lit #464353
/// - shadow: 0 8px 20px rgba(0,0,0,.60)
/// - inset top highlight: inset 0 1px 0 rgba(255,255,255,.04)
///
/// Every finish surface takes its decoration from here so the six
/// surfaces cannot drift apart (the drift this replaces: HomeGemPill
/// carried its own copy of the streak pill's decoration).
///
/// D-1 ruling (activation, Dec 3, 2026): the finish is DARK-ONLY.
/// When the palette is Light, every helper here resolves to the
/// caller-supplied current flat construction, so Light renders
/// exactly as it did before this package. The Weekly multicolor
/// bars icon is content, not finish, and ships in both modes (it
/// does not come from this unit).
abstract final class NotelGlass {
  /// Mock `.glass` gradient stops (top → bottom).
  static const Color fillTop = Color(0xFF1D1C25);
  static const Color fillBottom = Color(0xFF111016);

  /// Mock `.glass` border color (sides + bottom).
  static const Color borderColor = Color(0xFF2A2833);

  /// Mock `.glass` lit top edge (`border-top-color`).
  static const Color litEdgeColor = Color(0xFF464353);

  /// Mock `.glass` drop shadow color (black @ 60%).
  static const Color shadowColor = Color(0x99000000);

  /// Mock `.glass` inset top highlight (white @ 4%).
  static const Color insetHighlightColor = Color(0x0AFFFFFF);

  /// The finish paints only in Dark (D-1).
  static bool get isActive => !NotelColors.isLight;

  static const BoxShadow _shadow = BoxShadow(
    color: shadowColor,
    offset: Offset(0, 8),
    blurRadius: 20,
  );

  static const LinearGradient _fill = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [fillTop, fillBottom],
  );

  /// The glass card/chip/pill decoration at [radius]. In Light,
  /// returns [lightFallback] — the site's pre-finish flat
  /// construction — untouched (D-1).
  static BoxDecoration decoration({
    required double radius,
    required BoxDecoration lightFallback,
  }) {
    if (!isActive) return lightFallback;
    return BoxDecoration(
      gradient: _fill,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor, width: 1),
      boxShadow: const [_shadow],
    );
  }

  /// The glass decoration for the header's circular buttons.
  /// In Light, returns [lightFallback] untouched (D-1).
  static BoxDecoration circleDecoration({
    required BoxDecoration lightFallback,
  }) {
    if (!isActive) return lightFallback;
    return BoxDecoration(
      shape: BoxShape.circle,
      gradient: _fill,
      border: Border.all(color: borderColor, width: 1),
      boxShadow: const [_shadow],
    );
  }

  /// The foreground painter that lights the surface's top edge
  /// (the mock's `border-top-color` + inset highlight, which a
  /// single-color [Border] cannot express). Apply as a
  /// [CustomPaint] foregroundPainter wrapping the surface's full
  /// box. Null in Light (no rim on the flat construction).
  ///
  /// [radius] is the surface's corner radius — for a circular
  /// button pass half its size.
  static CustomPainter? rimPainter(double radius) =>
      isActive ? _NotelGlassRimPainter(radius) : null;
}

/// Paints the mock's lit top edge over a [NotelGlass] surface:
/// the outline stroke in [NotelGlass.litEdgeColor], clipped to
/// the top band so only the top edge/arc takes the lit color,
/// plus the white @4% inset hairline one dp inside it.
class _NotelGlassRimPainter extends CustomPainter {
  final double radius;

  const _NotelGlassRimPainter(this.radius);

  @override
  void paint(Canvas canvas, Size size) {
    // The border stroke is centered on the 0.5dp inset outline
    // (a 1dp stroke over [0, 1]); clip to the top 1.5dp band so
    // the sides keep the base border color.
    final outline = RRect.fromRectAndRadius(
      Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1),
      Radius.circular(radius),
    );
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, 1.5));
    canvas.drawRRect(
      outline,
      Paint()
        ..color = NotelGlass.litEdgeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.restore();
    // Inset highlight: the same outline one dp further in,
    // clipped to the band just under the border.
    final innerRadius = radius > 1 ? radius - 1 : radius;
    final inner = RRect.fromRectAndRadius(
      Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3),
      Radius.circular(innerRadius),
    );
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 1, size.width, 1.5));
    canvas.drawRRect(
      inner,
      Paint()
        ..color = NotelGlass.insetHighlightColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_NotelGlassRimPainter oldDelegate) =>
      oldDelegate.radius != radius;
}
