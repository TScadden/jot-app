import 'package:flutter/material.dart';

import 'wrapped_models.dart';

/// One Wrapped card face, in the prototype's design of record
/// (SPEC "Design of record", ACCEPTANCE F-9): the card's per-topic
/// 160deg three-stop gradient field, then in order — kicker, hero
/// number (+ unit + label), the fuller body sentence, up to four
/// stat rows, the FOR SCALE panel (translucent white panel with
/// the "FOR SCALE" label), and the small source line at the foot.
///
/// The same widget renders the in-app deck (viewer size), the
/// per-slide share image and the video frames (story size,
/// [WrappedCardView.storyWidth] × [WrappedCardView.storyHeight]) —
/// a share export is therefore exactly the in-app card (D-1),
/// apart from the payload's own share-variant fields.
class WrappedCardView extends StatelessWidget {
  final WrappedCard card;

  /// The Wrapped year — the J-5 foot line carries it
  /// ("Tabs · Health Wrapped {year}"), so every render of a
  /// card face, in-app or exported, needs it (C-A5).
  final int year;

  /// Logical size the card is composed at. Text scales with the
  /// width relative to the story composition (1080 wide), so the
  /// phone-size deck and the 1080×1920 export keep one layout.
  final double width;
  final double height;

  const WrappedCardView({
    super.key,
    required this.card,
    required this.year,
    required this.width,
    required this.height,
  });

  static const double storyWidth = 1080;
  static const double storyHeight = 1920;

  @override
  Widget build(BuildContext context) {
    final field = card.field;
    final textColor = field.textColor;
    // Scale by the tighter dimension so the composed card fits
    // its frame at any aspect (story frames are exact; phone
    // screens vary).
    final scaleW = width / storyWidth;
    final scaleH = height / storyHeight;
    final scale = scaleW < scaleH ? scaleW : scaleH;
    double sp(double v) => v * scale;

    final muted = textColor.withValues(alpha: 0.85);
    final rowBorder = field.darkText
        ? Colors.black.withValues(alpha: 0.25)
        : Colors.white.withValues(alpha: 0.25);

    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: field.gradient),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            sp(102),
            sp(168),
            sp(102),
            sp(78),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                card.kicker.toUpperCase(),
                key: ValueKey('wrappedKicker_${card.cardId}'),
                style: TextStyle(
                  fontSize: sp(39),
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2.2,
                  color: muted,
                ),
              ),
              SizedBox(height: sp(54)),
              if (card.heroValue.isNotEmpty) ...[
                RichText(
                  key: ValueKey('wrappedHero_${card.cardId}'),
                  text: TextSpan(
                    children: [
                      TextSpan(
                        text: card.heroValue,
                        style: TextStyle(
                          fontSize: sp(228),
                          fontWeight: FontWeight.w900,
                          height: 0.98,
                          letterSpacing: -1,
                          color: textColor,
                        ),
                      ),
                      if (card.heroUnit != null)
                        TextSpan(
                          text: ' ${card.heroUnit}',
                          style: TextStyle(
                            fontSize: sp(90),
                            fontWeight: FontWeight.w800,
                            color: textColor,
                          ),
                        ),
                    ],
                  ),
                ),
                if (card.heroLabel.isNotEmpty) ...[
                  SizedBox(height: sp(18)),
                  Text(
                    card.heroLabel,
                    style: TextStyle(
                      fontSize: sp(57),
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                      color: textColor,
                    ),
                  ),
                ],
              ],
              if (card.body.isNotEmpty) ...[
                SizedBox(height: sp(54)),
                Text(
                  card.body,
                  key: ValueKey('wrappedBody_${card.cardId}'),
                  style: TextStyle(
                    fontSize: sp(57),
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                    color: textColor.withValues(alpha: 0.94),
                  ),
                ),
              ],
              if (card.rows.isNotEmpty) ...[
                SizedBox(height: sp(78)),
                ...card.rows.map(
                  (row) => Container(
                    key: ValueKey(
                        'wrappedRow_${card.cardId}_${row.label}'),
                    padding: EdgeInsets.symmetric(vertical: sp(33)),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: rowBorder, width: 2)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(
                          child: Text(
                            row.label,
                            style: TextStyle(
                              fontSize: sp(51),
                              fontWeight: FontWeight.w700,
                              color: textColor,
                            ),
                          ),
                        ),
                        SizedBox(width: sp(24)),
                        Text(
                          row.value,
                          style: TextStyle(
                            fontSize: sp(60),
                            fontWeight: FontWeight.w900,
                            color: textColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (card.forScale != null) ...[
                SizedBox(height: sp(66)),
                Container(
                  key: ValueKey('wrappedForScale_${card.cardId}'),
                  width: double.infinity,
                  padding: EdgeInsets.all(sp(48)),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.26),
                    borderRadius: BorderRadius.circular(sp(36)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'FOR SCALE',
                        style: TextStyle(
                          fontSize: sp(36),
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2.2,
                          color: textColor.withValues(alpha: 0.85),
                        ),
                      ),
                      SizedBox(height: sp(24)),
                      Text(
                        card.forScale!,
                        style: TextStyle(
                          fontSize: sp(54),
                          fontWeight: FontWeight.w600,
                          height: 1.45,
                          color: textColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const Spacer(),
              // J-5 branding on every face: the ruled foot line,
              // wordmark + "Tabs · Health Wrapped {year}" — nothing
              // else, on in-app faces and exports alike (C-A5).
              Text(
                'Tabs · Health Wrapped $year',
                key: ValueKey('wrappedFoot_${card.cardId}'),
                style: TextStyle(
                  fontSize: sp(48),
                  fontWeight: FontWeight.w700,
                  color: textColor.withValues(alpha: 0.9),
                ),
              ),
              if (card.sourceLine != null) ...[
                SizedBox(height: sp(18)),
                Text(
                  card.sourceLine!,
                  key: ValueKey('wrappedSource_${card.cardId}'),
                  style: TextStyle(
                    fontSize: sp(37),
                    fontWeight: FontWeight.w600,
                    height: 1.5,
                    color: textColor.withValues(alpha: 0.65),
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
