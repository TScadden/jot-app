import 'package:flutter/material.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Compact legal and social links for the bottom of the Settings menu.
/// Destinations and navigation remain owned by SettingsScreen.
class SettingsFooter extends StatelessWidget {
  const SettingsFooter({
    super.key,
    required this.onTerms,
    required this.onPrivacy,
    required this.onLicenses,
    required this.onInstagram,
    required this.onReddit,
  });

  final VoidCallback onTerms;
  final VoidCallback onPrivacy;
  final VoidCallback onLicenses;
  final VoidCallback onInstagram;
  final VoidCallback onReddit;

  Widget _legalLink(
    String title,
    String accessibleTitle,
    VoidCallback onPressed, {
    Key? key,
  }) =>
      TextButton(
        key: key,
        style: TextButton.styleFrom(
          foregroundColor: NotelColors.primary,
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
        onPressed: onPressed,
        child: Text(title, semanticsLabel: accessibleTitle),
      );

  Widget _socialButton(
    String title,
    bool instagram,
    VoidCallback onPressed,
  ) =>
      IconButton(
        tooltip: title,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        onPressed: onPressed,
        icon: CustomPaint(
          size: const Size.square(22),
          painter: _SocialIcon(
            instagram: instagram,
            color: NotelColors.textSecondary,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final terms = _legalLink('Terms', 'Terms of Use', onTerms);
    final privacy = _legalLink('Privacy', 'Privacy Policy', onPrivacy);
    final licenses = _legalLink(
      'Licenses',
      'Open Source Licenses',
      onLicenses,
      key: const ValueKey('open_source_licenses'),
    );
    return Column(
      children: [
        Text(
          'Tabs v1.0',
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            // Dots are decorative (not extra accessibility stops).
            // On narrow screens or enlarged text, drop the separators
            // and let links wrap instead of clipping or shrinking.
            final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
            final showDots = constraints.maxWidth >= 250 * scale;
            final dot = ExcludeSemantics(
              child: Text('·', style: TextStyle(color: NotelColors.primary)),
            );
            return Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                terms,
                if (showDots) dot,
                privacy,
                if (showDots) dot,
                licenses,
              ],
            );
          },
        ),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            _socialButton('Instagram', true, onInstagram),
            _socialButton('Reddit', false, onReddit),
          ],
        ),
      ],
    );
  }
}

/// Local monochrome vector symbols. No fetched assets, packages or
/// network requests until a user explicitly taps a social link.
class _SocialIcon extends CustomPainter {
  const _SocialIcon({required this.instagram, required this.color});

  final bool instagram;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final outline = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    if (instagram) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(2, 2, 20, 20),
          const Radius.circular(5.5),
        ),
        outline,
      );
      canvas.drawCircle(const Offset(12, 12), 4.6, outline);
      canvas.drawCircle(const Offset(18, 6), 1.35, fill);
    } else {
      // Snoo's antenna, circular ears, face and smile.
      canvas.drawPath(
        Path()
          ..moveTo(12, 8.5)
          ..lineTo(13.5, 3.5)
          ..lineTo(17.9, 4.5),
        outline,
      );
      canvas.drawCircle(const Offset(19.5, 4.9), 1.65, outline);
      canvas.drawArc(
        const Rect.fromLTWH(1, 8.5, 6.5, 6.5),
        1.9, 3.7, false, outline,
      );
      canvas.drawArc(
        const Rect.fromLTWH(16.5, 8.5, 6.5, 6.5),
        -2.45, 3.7, false, outline,
      );
      canvas.drawOval(const Rect.fromLTWH(3.3, 8.4, 17.4, 12.1), outline);
      canvas.drawCircle(const Offset(8.5, 13.6), 1.4, fill);
      canvas.drawCircle(const Offset(15.5, 13.6), 1.4, fill);
      canvas.drawPath(
        Path()
          ..moveTo(8.5, 17)
          ..quadraticBezierTo(12, 19.4, 15.5, 17),
        outline,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SocialIcon oldDelegate) =>
      oldDelegate.instagram != instagram || oldDelegate.color != color;
}
