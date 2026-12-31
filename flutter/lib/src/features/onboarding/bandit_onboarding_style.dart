import 'package:flutter/material.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Local visual theme for signed-out / first-run surfaces. The application
/// palette, health screens, persistence and onboarding state machine stay
/// untouched. Existing light-mode contrast is preserved with a lilac wash.
class BanditOnboardingStyle extends ThemeExtension<BanditOnboardingStyle> {
  const BanditOnboardingStyle();

  static bool enabled(BuildContext context) =>
      Theme.of(context).extension<BanditOnboardingStyle>() != null;

  static bool _light(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light;

  static ThemeData apply(ThemeData base) {
    final light = base.brightness == Brightness.light;
    final ink = light ? const Color(0xFF33204F) : const Color(0xFFF6F1FF);
    final scheme = base.colorScheme.copyWith(
      surface: light ? const Color(0xFFF4EFFB) : const Color(0xFF24153A),
      onSurface: ink,
      onSurfaceVariant: light
          ? const Color(0xFF514466)
          : const Color(0xFFCCC0E4),
    );
    return base.copyWith(
      extensions: [
        ...base.extensions.values.where((e) => e is! BanditOnboardingStyle),
        const BanditOnboardingStyle(),
      ],
      colorScheme: scheme,
      appBarTheme: base.appBarTheme.copyWith(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: ink,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 52),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 52),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 48),
        ),
      ),
      bottomSheetTheme: base.bottomSheetTheme.copyWith(
        backgroundColor: scheme.surface,
      ),
    );
  }

  static Color surface(BuildContext context) => !enabled(context)
      ? NotelColors.surface
      : _light(context)
          ? const Color(0xFFF7F1FF)
          : const Color(0xFF25173B);

  static Color surfaceHigh(BuildContext context) => !enabled(context)
      ? NotelColors.surfaceHigh
      : _light(context)
          ? const Color(0xFFECE2F8)
          : const Color(0xFF32204B);

  static Color border(BuildContext context) => !enabled(context)
      ? NotelColors.cardBorder
      : _light(context)
          ? const Color(0xFFD3BFEA)
          : const Color(0xFF594473);

  static OutlinedBorder buttonShape(BuildContext context, double legacyRadius) =>
      enabled(context)
          ? const StadiumBorder()
          : RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(legacyRadius),
            );

  static Color brandText(BuildContext context) =>
      enabled(context) ? NotelColors.textPrimary : NotelColors.primary;

  @override
  BanditOnboardingStyle copyWith() => this;

  @override
  BanditOnboardingStyle lerp(
      covariant BanditOnboardingStyle? other, double t) => this;
}

/// The shared atmospheric background; use only in pre-home screens and keep
/// original Scaffold layout/keyboard/safe-area behavior.
class BanditOnboardingScaffold extends StatelessWidget {
  const BanditOnboardingScaffold({
    super.key,
    required this.backgroundColor,
    required this.body,
    this.appBar,
  });

  final Color backgroundColor;
  final Widget body;
  final PreferredSizeWidget? appBar;

  @override
  Widget build(BuildContext context) {
    if (!BanditOnboardingStyle.enabled(context)) {
      return Scaffold(
        backgroundColor: backgroundColor,
        appBar: appBar,
        body: body,
      );
    }
    final light = Theme.of(context).brightness == Brightness.light;
    return Scaffold(
      backgroundColor: light
          ? const Color(0xFFF3EDF9)
          : const Color(0xFF180D32),
      appBar: appBar,
      body: SizedBox.expand(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: light
                  ? const [Color(0xFFF8F4FD), Color(0xFFE7D9F4)]
                  : const [
                      Color(0xFF180D32),
                      Color(0xFF291742),
                      Color(0xFF201034),
                    ],
            ),
          ),
          child: body,
        ),
      ),
    );
  }
}

/// The welcome illustration at a small, decorative size. Reuse the same
/// source and fade its background into the page rather than adding a card.
class BanditOnboardingAccent extends StatelessWidget {
  const BanditOnboardingAccent({super.key, required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: height * 841 / 946,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
          stops: [0, 0.08, 0.90, 1],
        ).createShader(bounds),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
            stops: [0, 0.1, 0.9, 1],
          ).createShader(bounds),
          child: Image.asset(
            'assets/images/bandit_welcome_art.webp',
            fit: BoxFit.contain,
            cacheHeight: (height * 3).ceil(),
            excludeFromSemantics: true,
          ),
        ),
      ),
    );
  }
}
