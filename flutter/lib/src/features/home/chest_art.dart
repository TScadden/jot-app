import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../data/chest_service.dart';

/// Flat vector chest art, painted instead of a sprite.
///
/// The drawing follows the flat 2D language Tyson signed off on
/// (Dec 22, 2026): a square block where the frame colour dominates,
/// recessed panels that run to the top edge, one central lock plate,
/// four rivets, a flat diagonal highlight, a detached shadow bar.
/// No gradients, no perspective, no gloss.
///
/// It is painted rather than shipped as PNGs because the open moment
/// needs the lid as two separate pieces that fly apart, which a flat
/// sprite can't give us. One drawing serves every chest: the palette
/// and the emblem change, the geometry does not.
///
/// Design space is 240 x 230. [ChestArt] maps that onto the widget
/// and leaves headroom above the chest for the lid halves and rays.
@immutable
class ChestPalette {
  const ChestPalette({
    required this.frame,
    required this.frameLo,
    required this.frameHi,
    required this.panel,
    required this.rivet,
    required this.plate,
    required this.plateIn,
  });

  final Color frame;
  final Color frameLo;
  final Color frameHi;
  final Color panel;
  final Color rivet;
  final Color plate;
  final Color plateIn;

  /// Tabs purple — the daily and streak chests.
  static const purple = ChestPalette(
    frame: Color(0xFF7C6EFF),
    frameLo: Color(0xFF6355E0),
    frameHi: Color(0xFF9B8DFF),
    panel: Color(0xFF2A1A6B),
    rivet: Color(0xFFB7A8FF),
    plate: Color(0xFFC4B2FF),
    plateIn: Color(0xFF2A1A6B),
  );

  /// Gold frame over purple — the Milestone chest, and the legacy
  /// MEGA tier.
  static const gold = ChestPalette(
    frame: Color(0xFFFFC93C),
    frameLo: Color(0xFFE0A81C),
    frameHi: Color(0xFFFFE08A),
    panel: Color(0xFF4A27AD),
    rivet: Color(0xFFE0881C),
    plate: Color(0xFFFFF0B8),
    plateIn: Color(0xFF4A27AD),
  );

  /// Hydration blues — the Water chest.
  static const water = ChestPalette(
    frame: Color(0xFF5DB3FF),
    frameLo: Color(0xFF2F7FE0),
    frameHi: Color(0xFF9AD3FF),
    panel: Color(0xFF123A63),
    rivet: Color(0xFFBFE4FF),
    plate: Color(0xFFD6EEFF),
    plateIn: Color(0xFF123A63),
  );

  /// Night indigo — the Sleep chest.
  static const sleep = ChestPalette(
    frame: Color(0xFF6C6AC9),
    frameLo: Color(0xFF4B49A0),
    frameHi: Color(0xFF9C9AE8),
    panel: Color(0xFF1B1540),
    rivet: Color(0xFFC3C1FF),
    plate: Color(0xFFD9D8FF),
    plateIn: Color(0xFF1B1540),
  );

  /// Heart red — the Heart chest.
  static const heart = ChestPalette(
    frame: Color(0xFFF2566F),
    frameLo: Color(0xFFC93A52),
    frameHi: Color(0xFFFF8D9E),
    panel: Color(0xFF4A1030),
    rivet: Color(0xFFFFC2CC),
    plate: Color(0xFFFFD9E0),
    plateIn: Color(0xFF4A1030),
  );

  /// Movement green — the Movement chest.
  static const movement = ChestPalette(
    frame: Color(0xFF4FC27A),
    frameLo: Color(0xFF2F8F54),
    frameHi: Color(0xFF8BE0AA),
    panel: Color(0xFF0E3A24),
    rivet: Color(0xFFBDF2D2),
    plate: Color(0xFFD6F7E3),
    plateIn: Color(0xFF0E3A24),
  );

  /// Lab teal — the Labs chest.
  static const labs = ChestPalette(
    frame: Color(0xFF3FB6C4),
    frameLo: Color(0xFF26818C),
    frameHi: Color(0xFF86DCE6),
    panel: Color(0xFF0D333C),
    rivet: Color(0xFFBBEEF4),
    plate: Color(0xFFD4F4F8),
    plateIn: Color(0xFF0D333C),
  );

  /// Warm amber — the Comeback chest, the one you get for showing up
  /// again after a missed day.
  static const comeback = ChestPalette(
    frame: Color(0xFFF0A24B),
    frameLo: Color(0xFFC87B22),
    frameHi: Color(0xFFFFC98C),
    panel: Color(0xFF4A2A0C),
    rivet: Color(0xFFFFDFBB),
    plate: Color(0xFFFFEBD2),
    plateIn: Color(0xFF4A2A0C),
  );

  /// Deep violet — the Mystery chest, the rarest art in the set.
  static const mystery = ChestPalette(
    frame: Color(0xFFB06CFF),
    frameLo: Color(0xFF7E3FD1),
    frameHi: Color(0xFFD5A8FF),
    panel: Color(0xFF2B0F52),
    rivet: Color(0xFFE6CCFF),
    plate: Color(0xFFEEDDFF),
    plateIn: Color(0xFF2B0F52),
  );
}

/// What sits in the middle of the lock plate.
enum ChestEmblem { gem, crown, drop, moon, pulse, steps, flask, back, mystery }

ChestPalette paletteForChest(ChestKind type) {
  switch (type) {
    case ChestKind.daily:
      return ChestPalette.purple;
    case ChestKind.water:
      return ChestPalette.water;
    case ChestKind.sleep:
      return ChestPalette.sleep;
    case ChestKind.heart:
      return ChestPalette.heart;
    case ChestKind.movement:
      return ChestPalette.movement;
    case ChestKind.labs:
      return ChestPalette.labs;
    case ChestKind.milestone:
      return ChestPalette.gold;
    case ChestKind.comeback:
      return ChestPalette.comeback;
    case ChestKind.mystery:
      return ChestPalette.mystery;
  }
}

ChestEmblem emblemForChest(ChestKind type) {
  switch (type) {
    case ChestKind.daily:
      return ChestEmblem.gem;
    case ChestKind.water:
      return ChestEmblem.drop;
    case ChestKind.sleep:
      return ChestEmblem.moon;
    case ChestKind.heart:
      return ChestEmblem.pulse;
    case ChestKind.movement:
      return ChestEmblem.steps;
    case ChestKind.labs:
      return ChestEmblem.flask;
    case ChestKind.milestone:
      return ChestEmblem.crown;
    case ChestKind.comeback:
      return ChestEmblem.back;
    case ChestKind.mystery:
      return ChestEmblem.mystery;
  }
}

class ChestArt extends StatelessWidget {
  const ChestArt({
    super.key,
    required this.palette,
    required this.emblem,
    required this.chestWidth,
    this.burst = 0,
  });

  final ChestPalette palette;
  final ChestEmblem emblem;

  /// Width of the chest itself. The widget is wider and taller than
  /// this so the lid halves and rays have somewhere to go.
  final double chestWidth;

  /// 0 = shut. Above 0 the lid is off and the burst is running;
  /// 1 is the end of the burst. Values are seconds-like, driven by
  /// the open sequence, and clamped here.
  final double burst;

  static const double _designW = 240;
  static const double _designH = 230;

  /// How much room the burst needs around the chest.
  static const double widthFactor = 1.7;
  static const double heightFactor = 1.7;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: chestWidth * widthFactor,
      height: chestWidth * heightFactor,
      child: CustomPaint(
        painter: _ChestPainter(
          palette: palette,
          emblem: emblem,
          chestWidth: chestWidth,
          burst: burst.clamp(0.0, 1.0),
        ),
      ),
    );
  }
}

class _ChestPainter extends CustomPainter {
  _ChestPainter({
    required this.palette,
    required this.emblem,
    required this.chestWidth,
    required this.burst,
  });

  final ChestPalette palette;
  final ChestEmblem emblem;
  final double chestWidth;
  final double burst;

  @override
  void paint(Canvas canvas, Size size) {
    final k = chestWidth / ChestArt._designW;
    canvas.save();
    // Chest bottom sits on the box bottom, centred: everything the
    // burst throws upward then has the headroom above it.
    canvas.translate(
      (size.width - chestWidth) / 2,
      size.height - ChestArt._designH * k,
    );
    canvas.scale(k);

    if (burst > 0) {
      _rays(canvas);
      _shadow(canvas);
      _lidHalves(canvas);
      _openBody(canvas);
    } else {
      _shadow(canvas);
      _closed(canvas);
    }
    canvas.restore();
  }

  Paint _fill(Color c, [double opacity = 1]) =>
      Paint()..color = opacity == 1 ? c : c.withValues(alpha: c.a * opacity);

  void _rect(
    Canvas c,
    double x,
    double y,
    double w,
    double h,
    Color color, [
    double opacity = 1,
  ]) {
    c.drawRect(Rect.fromLTWH(x, y, w, h), _fill(color, opacity));
  }

  void _rrect(
    Canvas c,
    double x,
    double y,
    double w,
    double h,
    double r,
    Color color,
  ) {
    c.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)),
      _fill(color),
    );
  }

  void _tri(Canvas c, List<Offset> p, Color color, double opacity) {
    final path = Path()..moveTo(p[0].dx, p[0].dy);
    for (final o in p.skip(1)) {
      path.lineTo(o.dx, o.dy);
    }
    path.close();
    c.drawPath(path, _fill(color, opacity));
  }

  void _shadow(Canvas c) {
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(26, 210, 188, 12),
        const Radius.circular(6),
      ),
      Paint()..color = const Color(0x42000000),
    );
  }

  void _closed(Canvas c) {
    c.save();
    c.clipRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(20, 28, 200, 176),
        const Radius.circular(18),
      ),
    );
    _rect(c, 20, 28, 200, 176, palette.frame);
    // Panels run all the way to the top edge: no frame bar above
    // them, and no stripes inside them.
    _rect(c, 54, 28, 52, 72, palette.panel);
    _rect(c, 134, 28, 52, 72, palette.panel);
    _rect(c, 54, 130, 132, 54, palette.panel);
    _rect(c, 20, 100, 200, 30, palette.frame);
    _rect(c, 20, 124, 200, 6, palette.frameLo);
    _rect(c, 20, 184, 200, 20, palette.frame);
    _rect(c, 20, 196, 200, 8, palette.frameLo);
    _tri(
      c,
      const [Offset(20, 28), Offset(96, 28), Offset(20, 104)],
      palette.frameHi,
      0.26,
    );
    _tri(
      c,
      const [Offset(220, 204), Offset(148, 204), Offset(220, 132)],
      palette.frameLo,
      0.28,
    );
    for (final o in const [
      Offset(37, 60),
      Offset(203, 60),
      Offset(37, 150),
      Offset(203, 150),
    ]) {
      c.drawCircle(o, 5, _fill(palette.rivet));
    }
    _rrect(c, 82, 80, 76, 70, 22, palette.plate);
    _rrect(c, 92, 90, 56, 50, 16, palette.plateIn);
    c.restore();
    _emblem(c, const Offset(120, 115), 1);
  }

  void _openBody(Canvas c) {
    c.save();
    c.clipRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(20, 92, 200, 112),
        const Radius.circular(18),
      ),
    );
    _rect(c, 20, 92, 200, 112, palette.frame);
    _rect(c, 54, 124, 132, 60, palette.panel);
    _rect(c, 20, 92, 200, 30, palette.frame);
    _rect(c, 20, 116, 200, 6, palette.frameLo);
    _rect(c, 20, 184, 200, 20, palette.frame);
    _rect(c, 20, 196, 200, 8, palette.frameLo);
    _tri(
      c,
      const [Offset(220, 204), Offset(148, 204), Offset(220, 132)],
      palette.frameLo,
      0.28,
    );
    for (final o in const [Offset(37, 150), Offset(203, 150)]) {
      c.drawCircle(o, 5, _fill(palette.rivet));
    }
    // The mouth, then the lower half of the lock plate.
    _rrect(c, 30, 92, 180, 30, 12, palette.plateIn);
    _rrect(c, 88, 104, 64, 38, 15, palette.plate);
    _rrect(c, 96, 112, 48, 22, 10, palette.plateIn);
    c.restore();
    _emblem(c, const Offset(120, 123), 0.62);
  }

  /// The two lid halves tumble out and fade. They keep very nearly
  /// their own size on the way: shrinking them turns them into
  /// unreadable debris instead of a lid coming apart.
  void _lidHalves(Canvas c) {
    final f = _easeOut(_ph(burst, 0.12, 0.62));
    final g = _ph(burst, 0.12, 0.62);
    final fade = 1 - _ph(burst, 0.45, 0.72);
    if (fade <= 0) return;
    _lidHalf(
      c,
      -1,
      10 - 62 * f,
      34 - 74 * f,
      -16 - 44 * g,
      0.80 - 0.06 * f,
      fade,
    );
    _lidHalf(
      c,
      1,
      44 + 62 * f,
      34 - 78 * f,
      16 + 46 * g,
      0.80 - 0.06 * f,
      fade,
    );
  }

  void _lidHalf(
    Canvas c,
    int side,
    double dx,
    double dy,
    double degrees,
    double scale,
    double fade,
  ) {
    final x = side < 0 ? 20.0 : 120.0;
    final px = side < 0 ? 54.0 : 134.0;
    final pivot = Offset(side < 0 ? 70 : 170, 32);
    c.saveLayer(
      const Rect.fromLTWH(-200, -300, 700, 700),
      Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: fade),
    );
    c.translate(dx, dy);
    c.translate(pivot.dx, pivot.dy);
    c.rotate(degrees * math.pi / 180);
    c.scale(scale);
    c.translate(-pivot.dx, -pivot.dy);
    c.save();
    c.clipRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, 0, 100, 64),
        const Radius.circular(16),
      ),
    );
    _rect(c, x, 0, 100, 64, palette.frame);
    _rect(c, px, 0, 52, 44, palette.panel);
    _rect(c, x, 44, 100, 20, palette.frame);
    _rect(c, x, 56, 100, 8, palette.frameLo);
    c.drawCircle(Offset(side < 0 ? 37 : 203, 22), 5, _fill(palette.rivet));
    c.restore();
    c.restore();
  }

  /// Thin flat triangles fanning out of the mouth. Anything much
  /// over 15% opacity stops reading as light and starts reading as
  /// solid wedges.
  void _rays(Canvas c) {
    final grow = _easeOut(_ph(burst, 0.14, 0.42));
    final op = 0.16 * grow * (1 - 0.75 * _ph(burst, 0.62, 1));
    if (op <= 0.001) return;
    final len = 70 + 110 * grow;
    final spin = (-6 + 12 * _easeOut(burst)) * math.pi / 180;
    const n = 7;
    const w = 7.0;
    const origin = Offset(120, 102);
    c.save();
    c.translate(origin.dx, origin.dy);
    c.rotate(spin);
    c.translate(-origin.dx, -origin.dy);
    for (var i = 0; i < n; i++) {
      final a = (-90 + (i - (n - 1) / 2) * (150 / (n - 1))) * math.pi / 180;
      final tip = Offset(
        origin.dx + math.cos(a) * len,
        origin.dy + math.sin(a) * len,
      );
      _tri(
        c,
        [origin, Offset(tip.dx - w, tip.dy), Offset(tip.dx + w, tip.dy)],
        palette.frameHi,
        op,
      );
    }
    c.restore();
  }

  void _emblem(Canvas c, Offset at, double scale) {
    c.save();
    c.translate(at.dx, at.dy);
    c.scale(scale);
    switch (emblem) {
      case ChestEmblem.gem:
        final body = Path()
          ..moveTo(0, -13)
          ..lineTo(11, -4)
          ..lineTo(0, 14)
          ..lineTo(-11, -4)
          ..close();
        c.drawPath(body, _fill(const Color(0xFFB7A8FF)));
        final facet = Path()
          ..moveTo(0, -13)
          ..lineTo(11, -4)
          ..lineTo(0, 14)
          ..close();
        c.drawPath(facet, _fill(const Color(0xFF7C6EFF), 0.55));
      case ChestEmblem.crown:
        final crown = Path()
          ..moveTo(-14, 8)
          ..lineTo(-14, -9)
          ..lineTo(-6, -2)
          ..lineTo(0, -12)
          ..lineTo(6, -2)
          ..lineTo(14, -9)
          ..lineTo(14, 8)
          ..close();
        c.drawPath(crown, _fill(const Color(0xFFFFF0B8)));
        _rrect(c, -14, 8, 28, 4, 2, const Color(0xFFFFF0B8));
      // The seven chests added with the set (Dec 22, 2026) draw
      // their emblem in the palette's own frame colours, so each one
      // reads against its plate without a per-emblem colour table.
      case ChestEmblem.drop:
        // A circle with a triangular cap: the flat way to draw a
        // droplet without relying on arc maths.
        c.drawCircle(const Offset(0, 4), 9, _fill(palette.frame));
        c.drawPath(
          Path()
            ..moveTo(0, -14)
            ..lineTo(8.6, 5)
            ..lineTo(-8.6, 5)
            ..close(),
          _fill(palette.frame),
        );
        c.drawCircle(const Offset(-3, 5), 2.6, _fill(palette.frameHi, 0.9));
      case ChestEmblem.moon:
        final moon = Path()
          ..addOval(Rect.fromCircle(center: Offset.zero, radius: 12))
          ..addOval(Rect.fromCircle(center: const Offset(6, -4), radius: 10.5))
          ..fillType = PathFillType.evenOdd;
        c.drawPath(moon, _fill(palette.frame));
      case ChestEmblem.pulse:
        final line = Path()
          ..moveTo(-14, 0)
          ..lineTo(-6, 0)
          ..lineTo(-2.5, -9)
          ..lineTo(2.5, 9)
          ..lineTo(6, 0)
          ..lineTo(14, 0);
        c.drawPath(
          line,
          Paint()
            ..color = palette.frame
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.4
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round
            ..isAntiAlias = true,
        );
      case ChestEmblem.steps:
        // Three bars stepping up to the right: movement, and it
        // stays legible at the 26 px the plate gives it.
        _rrect(c, -13, 2, 7, 11, 2.5, palette.frameLo);
        _rrect(c, -3.5, -4, 7, 17, 2.5, palette.frame);
        _rrect(c, 6, -11, 7, 24, 2.5, palette.frame);
      case ChestEmblem.flask:
        final flask = Path()
          ..moveTo(-4, -13)
          ..lineTo(4, -13)
          ..lineTo(4, -4)
          ..lineTo(12, 10)
          ..lineTo(-12, 10)
          ..lineTo(-4, -4)
          ..close();
        c.drawPath(flask, _fill(palette.frame));
        _rrect(c, -7, 3, 14, 7, 2, palette.frameLo);
      case ChestEmblem.back:
        // A ring broken at the top left with an arrowhead on the
        // open end: coming back round.
        c.drawArc(
          Rect.fromCircle(center: const Offset(0, 1), radius: 10),
          -math.pi * 0.72,
          math.pi * 1.62,
          false,
          Paint()
            ..color = palette.frame
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.6
            ..strokeCap = StrokeCap.round
            ..isAntiAlias = true,
        );
        c.drawPath(
          Path()
            ..moveTo(-13, -10)
            ..lineTo(-1.5, -9)
            ..lineTo(-8, 0)
            ..close(),
          _fill(palette.frame),
        );
      case ChestEmblem.mystery:
        // A question mark, drawn as shapes so it needs no font.
        c.drawPath(
          Path()
            ..moveTo(-7, -7)
            ..arcToPoint(const Offset(0.5, -0.5), radius: const Radius.circular(7))
            ..lineTo(0, 3),
          Paint()
            ..color = palette.frame
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.6
            ..strokeCap = StrokeCap.round
            ..isAntiAlias = true,
        );
        c.drawCircle(const Offset(0, 10), 2.4, _fill(palette.frame));
    }
    c.restore();
  }

  static double _ph(double t, double a, double b) =>
      ((t - a) / (b - a)).clamp(0.0, 1.0);

  static double _easeOut(double t) => 1 - math.pow(1 - t, 3).toDouble();

  @override
  bool shouldRepaint(_ChestPainter old) =>
      old.burst != burst ||
      old.palette != palette ||
      old.emblem != emblem ||
      old.chestWidth != chestWidth;
}
