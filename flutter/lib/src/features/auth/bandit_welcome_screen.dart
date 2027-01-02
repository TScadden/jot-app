import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../settings/optional_analytics_link.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'package:tabs_lab/src/widgets/image_decode_bounds.dart';

/// Signed-out Android welcome page for the universal onboarding flow.
/// The approved Bandit illustration is a bounded static asset; all text,
/// actions, loading and errors remain native Flutter UI.
class BanditWelcomeScreen extends StatelessWidget {
  const BanditWelcomeScreen({
    super.key,
    required this.onGoogle,
    required this.onEmail,
    this.busy = false,
    this.error,
  });

  final VoidCallback onGoogle;
  final VoidCallback onEmail;
  final bool busy;
  final String? error;

  static const artworkAsset = 'assets/images/bandit_welcome_art.webp';
  static const _ink = Color(0xFF180D32);
  static const _white = Color(0xFFF8F5FF);

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _ink,
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                _ink,
                Color(0xFF2C174F),
                Color(0xFF73509D),
                Color(0xFF271345),
                _ink,
              ],
              stops: [0, 0.29, 0.70, 0.88, 1],
            ),
          ),
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = math.min(constraints.maxWidth, 460.0);
                final imageHeight = math.min(
                  width * 946 / 841,
                  math.max(180.0, constraints.maxHeight * 0.49),
                );
                final horizontal = width < 350 ? 20.0 : 28.0;
                return SingleChildScrollView(
                  child: Center(
                    child: SizedBox(
                      width: width,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                horizontal, 22, horizontal, 12,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Image.asset(
                                        'assets/images/ic_tabs_note.png',
                                        width: 30,
                                        height: 30,
                                        cacheWidth: imageDecodeExtent(30),
                                        cacheHeight: imageDecodeExtent(30),
                                        excludeFromSemantics: true,
                                      ),
                                      const SizedBox(width: 10),
                                      const Text(
                                        'Tabs',
                                        style: TextStyle(
                                          color: _white,
                                          fontSize: 24,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 24),
                                  Semantics(
                                    header: true,
                                    child: Text(
                                      'Welcome\nto Tabs',
                                      style: TextStyle(
                                        color: _white,
                                        fontSize: width < 350 ? 42 : 48,
                                        height: 1.04,
                                        fontWeight: FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  if (TabsEnvironment.isStaging)
                                    const Text(TabsEnvironment.stagingHealthLocalPreviewCandidate
                                          ? 'Tabs Staging: use your separate test account and synthetic records. The optional Steps preview stays on this phone.'
                                          : 'Tabs Staging: use a separate test account and synthetic data only.',
                                      style: TextStyle(color: _white, fontSize: 16, height: 1.35)),
                                  if (!TabsEnvironment.isStaging)
                                  const Text(
                                    'A little help keeping tabs on your health.',
                                    style: TextStyle(
                                      color: _white,
                                      fontSize: 16,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // Match both alpha masks to the *painted* art,
                            // not the wider column. Otherwise BoxFit.contain
                            // leaves an opaque vertical edge on narrow phones.
                            Center(
                              child: SizedBox(
                                height: imageHeight,
                                width: imageHeight * 841 / 946,
                                child: ShaderMask(
                                  key: const ValueKey('welcome_art_vertical_fade'),
                                  blendMode: BlendMode.dstIn,
                                  shaderCallback: (bounds) =>
                                      const LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.transparent,
                                      Colors.white,
                                      Colors.white,
                                      Colors.transparent,
                                    ],
                                    stops: [0, 0.06, 0.86, 1],
                                  ).createShader(bounds),
                                  child: ShaderMask(
                                    key: const ValueKey('welcome_art_horizontal_fade'),
                                    blendMode: BlendMode.dstIn,
                                    shaderCallback: (bounds) =>
                                        const LinearGradient(
                                      begin: Alignment.centerLeft,
                                      end: Alignment.centerRight,
                                      colors: [
                                        Colors.transparent,
                                        Color(0x80FFFFFF),
                                        Colors.white,
                                        Colors.white,
                                        Color(0x80FFFFFF),
                                        Colors.transparent,
                                      ],
                                      stops: [0, .035, .10, .90, .965, 1],
                                    ).createShader(bounds),
                                    child: Image.asset(
                                      artworkAsset,
                                      fit: BoxFit.contain,
                                      cacheHeight: imageDecodeExtent(imageHeight),
                                      excludeFromSemantics: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                horizontal, 10, horizontal, 20,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (error != null) ...[
                                    Semantics(
                                      liveRegion: true,
                                      child: Text(
                                        error!,
                                        key: const ValueKey('welcome_auth_error'),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: _white,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                  ],
                                  // Keep the production layout, but never open Google in staging.
                                  FilledButton(
                                    key: const ValueKey('welcome_google'),
                                    onPressed: (busy || TabsEnvironment.isStaging)
                                        ? null : onGoogle,
                                    style: FilledButton.styleFrom(
                                      minimumSize: const Size(0, 56),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18, vertical: 14,
                                      ),
                                      backgroundColor: Colors.white,
                                      foregroundColor: _ink,
                                      disabledBackgroundColor:
                                          TabsEnvironment.isStaging
                                              ? const Color(0x55FFFFFF)
                                              : const Color(0xFFD7D1E2),
                                      disabledForegroundColor:
                                          TabsEnvironment.isStaging ? _white : _ink,
                                      shape: const StadiumBorder(),
                                      textStyle: const TextStyle(
                                        fontFamily: 'Roboto',
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    child: busy && !TabsEnvironment.isStaging
                                        ? const SizedBox.square(
                                            dimension: 22,
                                            child: CircularProgressIndicator(
                                              color: _ink,
                                              strokeWidth: 2,
                                              semanticsLabel: 'Signing in',
                                            ),
                                          )
                                        : Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Opacity(
                                                opacity: TabsEnvironment.isStaging
                                                    ? .45 : 1,
                                                child: Image.asset(
                                                  'assets/images/ic_google_logo.png',
                                                  width: 22,
                                                  height: 22,
                                                  cacheWidth: kGoogleLogoDecodeExtent,
                                                  cacheHeight: kGoogleLogoDecodeExtent,
                                                  excludeFromSemantics: true,
                                                ),
                                              ),
                                              const SizedBox(width: 12),
                                              const Flexible(
                                                child: Text(
                                                  'Continue with Google',
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    fontFamily: 'Roboto',
                                                    fontSize: 16,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                  ),
                                  const SizedBox(height: 8),
                                  TextButton(
                                    key: const ValueKey('welcome_email'),
                                    onPressed: busy ? null : onEmail,
                                    style: TextButton.styleFrom(
                                      foregroundColor: _white,
                                      minimumSize: const Size(0, 48),
                                      textStyle: const TextStyle(
                                        fontFamily: 'Roboto',
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    child: const Text(
                                      'Log in / Sign up',
                                      style: TextStyle(
                                        fontFamily: 'Roboto',
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const OptionalAnalyticsLink(preAccount: true),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
