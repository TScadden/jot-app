import 'package:flutter/material.dart';

import 'wrapped_models.dart';

const _lavender = Color(0xFFC4B5FD);
const _quietColor = Color(0xFF8095B1);
const _number = r'\d+(?:[.,]\d+)*(?:%)?';

const _bandit = AssetImage('assets/images/bandit_avatar.png');
const _heartgem = AssetImage('assets/wrapped/heartgem.png');
const _tileIcons = [
  AssetImage('assets/wrapped/journal.png'),
  AssetImage('assets/wrapped/fire_blue.png'),
  AssetImage('assets/wrapped/heart_tile.png'),
  AssetImage('assets/wrapped/moon_tile.png'),
];
const _topicIcons = <String, AssetImage>{
  'g2': AssetImage('assets/wrapped/journal.png'),
  'g3': AssetImage('assets/wrapped/fire_blue.png'),
  'g4': _heartgem,
  'g5': AssetImage('assets/wrapped/moon_topic.png'),
  'g6': AssetImage('assets/wrapped/star.png'),
  'g7': AssetImage('assets/wrapped/star.png'),
  'g8': _heartgem,
  'g9': AssetImage('assets/wrapped/regimen.png'),
  'g10': AssetImage('assets/wrapped/fire_blue.png'),
  'g11': AssetImage('assets/wrapped/star.png'),
  'g13': AssetImage('assets/wrapped/water.png'),
  'g14': AssetImage('assets/wrapped/labs.png'),
  'g15': AssetImage('assets/wrapped/labs.png'),
  'g16': AssetImage('assets/wrapped/clinical_calendar.png'),
  'g17': AssetImage('assets/wrapped/clinical_imaging.png'),
  'g18': AssetImage('assets/wrapped/clinical_clock.png'),
};

AssetImage _background(WrappedCard card) {
  final swirl = card.field.swirl;
  return AssetImage(card.cardId == 'framing' ? swirl.coverAsset : swirl.topicAsset);
}

/// One card face in the Dec 12, 2026 design of record. The carousel
/// swirl on Tabs deep navy and the centered composition supersede
/// the per-topic prototype palette. The viewer, image export, and
/// video frames all render this widget.
class WrappedCardView extends StatelessWidget {
  final WrappedCard card;
  final int year;
  final double width;
  final double height;
  final List<WrappedRow> closingRows;

  const WrappedCardView({
    super.key,
    required this.card,
    required this.year,
    required this.width,
    required this.height,
    this.closingRows = const [],
  });

  static const double storyWidth = 1080;
  static const double storyHeight = 1920;

  /// The export boundary must paint after its original artwork is decoded.
  static Future<void> preloadArtwork(BuildContext context, WrappedCard card) async {
    final icon = _topicIcons[card.field.id];
    final images = [
      _background(card),
      if (card.cardId == 'framing')
        _bandit
      else if (card.cardId == 'closing') ...[
        _heartgem,
        ..._tileIcons,
      ] else
        ?icon,
    ];
    await Future.wait(images.map((image) => precacheImage(image, context)));
  }

  @override
  Widget build(BuildContext context) {
    final kind = card.cardId;
    final face = switch (kind) {
      'framing' => _cover(),
      'closing' => _closing(),
      _ => _topic(),
    };
    return SizedBox(
      width: width,
      height: height,
      child: ColoredBox(
        color: card.field.swirl.baseColor,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image(
              key: ValueKey('wrappedSwirl_${card.cardId}'),
              image: _background(card),
              fit: BoxFit.fill,
              excludeFromSemantics: true,
            ),
            FittedBox(
              fit: BoxFit.contain,
              child: SizedBox(width: storyWidth, height: storyHeight, child: face),
            ),
          ],
        ),
      ),
    );
  }

  TextStyle _type(
    double size, {
    FontWeight weight = FontWeight.w400,
    Color? color,
    String family = 'Montserrat',
    double height = 1.2,
    double? tracking,
  }) =>
      TextStyle(
        fontFamily: family,
        fontWeight: weight,
        fontSize: size,
        color: color ?? card.field.textColor,
        height: height,
        letterSpacing: tracking,
      );

  Widget _kicker(String text) => Text(
        text,
        key: ValueKey('wrappedKicker_${card.cardId}'),
        textAlign: TextAlign.center,
        style: _type(42, weight: FontWeight.w800, color: _lavender, tracking: 2.2),
      );

  Widget _cover() => Stack(
        alignment: Alignment.topCenter,
        children: [
          Positioned(
            top: 400,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(42),
              child: const ColoredBox(
                color: Color(0xFF7C6EFF),
                child: Image(image: _bandit, width: 300, height: 300, fit: BoxFit.cover),
              ),
            ),
          ),
          Positioned(
            top: 790,
            child: Text(
              'Your $year',
              key: ValueKey('wrappedKicker_${card.cardId}'),
              style: _type(88, weight: FontWeight.w800),
            ),
          ),
          Positioned(
            top: 973,
            left: 55,
            right: 55,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'WRAPPED',
                key: ValueKey('wrappedHero_${card.cardId}'),
                style: _type(267, family: 'Anton', height: 1.12),
              ),
            ),
          ),
          Positioned(
            top: 1290,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: card.field.textColor,
                borderRadius: BorderRadius.circular(60),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 72, vertical: 14),
                child: Text(
                  'Tabs Edition',
                  style: _type(44, weight: FontWeight.w700, color: kWrappedNavy),
                ),
              ),
            ),
          ),
          Positioned(
            top: 1468,
            left: 122,
            right: 122,
            height: 160,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: 836,
                child: Text(
                  card.body,
                  key: ValueKey('wrappedBody_${card.cardId}'),
                  textAlign: TextAlign.center,
                  style: _type(42, color: _lavender, height: 1.36),
                ),
              ),
            ),
          ),
          if (card.sourceLine != null) _foot(),
        ],
      );

  Widget _topic() {
    final icon = _topicIcons[card.field.id];
    final comparison = card.forScale?.trim() ?? '';
    final body = card.body.trim();
    final copy = comparison.isEmpty ? body : comparison;
    final lineBreak = copy.indexOf('\n');
    final sentence = RegExp(r'[.!?]\s+(?=[A-Z])|;\s+(?=yours\b)').firstMatch(copy);
    final breakAfter = lineBreak >= 0
        ? lineBreak
        : (sentence?.start ?? copy.length - 1) + 1;
    final summary = copy.substring(0, breakAfter).trim();
    final remainder = copy.substring(breakAfter).trim();
    final detail = remainder.isEmpty && comparison.isNotEmpty ? body : remainder;
    final hasHero = card.heroValue.isNotEmpty;
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        Positioned(top: 248, left: 72, right: 72, child: _kicker(card.kicker.toUpperCase())),
        if (icon != null)
          Positioned(
            top: 345,
            child: _glyph(icon, 300, key: ValueKey('wrappedIcon_${card.cardId}'), badge: card.field.id == 'g6'),
          ),
        if (hasHero)
          Positioned(
            top: 766,
            left: 60,
            right: 60,
            height: 315,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text.rich(
                TextSpan(
                  text: card.heroValue,
                  children: [
                    if (card.heroUnit != null)
                      TextSpan(text: ' ${card.heroUnit}', style: _type(90, family: 'Anton')),
                  ],
                ),
                key: ValueKey('wrappedHero_${card.cardId}'),
                style: _type(249, family: 'Anton', height: 1.18),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        if (hasHero && card.heroLabel.isNotEmpty)
          Positioned(
            top: 1057,
            left: 72,
            right: 72,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(card.heroLabel, style: _type(56, weight: FontWeight.w800)),
            ),
          ),
        Positioned(
          top: hasHero ? 1185 : 765,
          left: 100,
          right: 100,
          bottom: card.sourceLine == null ? 154 : 208,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 824,
              child: Column(
                children: [
                  if (summary.isNotEmpty)
                    _highlighted(
                      summary,
                      _type(47, weight: FontWeight.w700, height: 1.4),
                      key: ValueKey('wrappedBody_${card.cardId}'),
                    ),
                  if (detail.isNotEmpty && detail != summary) ...[
                    const SizedBox(height: 32),
                    Text(detail, textAlign: TextAlign.center, style: _type(40, color: _quietColor, height: 1.4)),
                  ],
                ],
              ),
            ),
          ),
        ),
        _foot(),
      ],
    );
  }

  Widget _closing() {
    final tiles = [
      for (final (index, row) in card.rows.take(_tileIcons.length).indexed)
        (row: row, icon: _tileIcons[index]),
    ];
    final fallbacks = [
      ...closingRows.take(_tileIcons.length).indexed,
      ...WrappedPayload.closingPlaceholderRows.indexed,
    ];
    for (final (index, row) in fallbacks) {
      if (tiles.length == _tileIcons.length) break;
      if (tiles.any((tile) => tile.row.label == row.label)) continue;
      tiles.add((row: row, icon: _tileIcons[index]));
    }
    return Stack(
        alignment: Alignment.topCenter,
        children: [
          Positioned(
            left: 62,
            top: 96,
            child: Text('tabs', style: _type(64, weight: FontWeight.w800)),
          ),
          Positioned(
            right: 62,
            top: 110,
            child: Text('$year YEAR IN REVIEW',
                style: _type(28, weight: FontWeight.w700, color: _lavender, tracking: 2.2)),
          ),
          Positioned(top: 205, child: _glyph(_heartgem, 370)),
          Positioned(
            top: 601,
            child: Text(
              '$year',
              key: ValueKey('wrappedHero_${card.cardId}'),
              style: _type(198, family: 'Anton', color: _lavender, height: 1.1),
            ),
          ),
          Positioned(
            top: 827,
            left: 90,
            right: 90,
            height: 315,
            // Lay the paragraph out at its actual available width. A FittedBox
            // around an oversized paragraph shrinks the entire width with it.
            child: LayoutBuilder(
              builder: (context, constraints) {
                final style = _closingBodyStyle(context,
                    constraints.maxWidth, constraints.maxHeight);
                return Center(
                  child: SizedBox(
                    width: constraints.maxWidth,
                    child: _highlighted(
                      card.body,
                      style,
                      key: ValueKey('wrappedBody_${card.cardId}'),
                      textScaler: TextScaler.noScaling,
                    ),
                  ),
                );
              },
            ),
          ),
          Positioned(
            top: 1185,
            left: 62,
            right: 62,
            child: Column(
              children: [
                for (var index = 0; index < tiles.length; index += 2) ...[
                  if (index > 0) const SizedBox(height: 30),
                  Row(
                    children: [
                      Expanded(child: _tile(tiles[index].row, tiles[index].icon)),
                      const SizedBox(width: 24),
                      Expanded(child: _tile(tiles[index + 1].row, tiles[index + 1].icon)),
                    ],
                  ),
                ],
              ],
            ),
          ),
          // Closing stats end at y=1675. Reserve a separate region for
          // even a multi-line source/date footer in exports and playback.
          Positioned(
            left: 101,
            right: 80,
            top: 1700,
            bottom: 68,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomLeft,
                child: SizedBox(width: 899, child: _footContent()),
              ),
            ),
          ),
        ],
      );
  }

  TextStyle _closingBodyStyle(BuildContext context, double width, double height) {
    // Fit the font, rather than the whole column, to preserve legible
    // full-width centered lines for short and long closing summaries.
    var size = 44.0;
    while (size > 12) {
      final style = _type(size, weight: FontWeight.w800, height: 1.23);
      final painter = TextPainter(
        text: TextSpan(text: card.body, style: style),
        textAlign: TextAlign.center,
        textDirection: Directionality.of(context),
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: width);
      final fits = painter.height <= height;
      painter.dispose();
      if (fits) return style;
      size -= 1;
    }
    return _type(size, weight: FontWeight.w800, height: 1.23);
  }

  Widget _tile(WrappedRow row, AssetImage icon) {
    return Container(
      key: ValueKey('wrappedRow_${card.cardId}_${row.label}'),
      height: 230,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      decoration: BoxDecoration(
        color: const Color(0xFF16203E),
        border: Border.all(color: _lavender, width: 2),
        borderRadius: BorderRadius.circular(35),
      ),
      child: Row(
        children: [
          _glyph(icon, 90),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(fit: BoxFit.scaleDown, child: Text(row.value, style: _type(54, weight: FontWeight.w800))),
                Text(row.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: _type(34, color: _quietColor)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _foot() => Positioned(
        left: 101,
        right: 80,
        bottom: 68,
        child: _footContent(),
      );

  Widget _footContent() => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (card.sourceLine != null)
              Text(
                card.sourceLine!,
                key: ValueKey('wrappedSource_${card.cardId}'),
                style: _type(30, color: _quietColor, height: 1.33),
              ),
            Text(
              'Tabs · Health Wrapped $year',
              key: ValueKey('wrappedFoot_${card.cardId}'),
              style: _type(30, color: _quietColor),
            ),
          ],
        );

  Widget _glyph(AssetImage image, double size, {Key? key, bool badge = false}) {
    final glyph = Image(
      key: key,
      image: image,
      width: badge ? 127 : size,
      height: badge ? 127 : size,
      excludeFromSemantics: true,
    );
    if (!badge) return glyph;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      child: Container(
        width: 218,
        height: 218,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: Color(0xFF7C6EFF), shape: BoxShape.circle),
        child: glyph,
      ),
    );
  }

  Widget _highlighted(String text, TextStyle style,
          {Key? key, TextScaler? textScaler}) => Text.rich(
        TextSpan(
          children: [
            for (final part in RegExp('($_number)|([^0-9]+)').allMatches(text))
              TextSpan(
                text: part.group(0),
                style: part.group(1) == null ? null : const TextStyle(color: _lavender),
              ),
          ],
        ),
        key: key,
        textAlign: TextAlign.center,
        textScaler: textScaler,
        style: style,
      );
}
