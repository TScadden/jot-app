/// Decode bound, in image pixels, for art drawn at [displayExtent]
/// logical pixels: 3x the drawn size, the same density cap the
/// profile pictures use (see avatarDecodeExtent in user_avatar.dart).
///
/// Pass it as `cacheWidth` / `cacheHeight`. For art that is not
/// square, pass only the axis that limits the drawn size so the
/// decoder keeps the source aspect. Flutter never decodes above the
/// source size, so a bound larger than the source is harmless.
///
/// The image cache is keyed by bound as well as asset. Where one asset
/// is drawn at several nearby sizes, bound every site at the largest
/// so they share one decoded copy.
int imageDecodeExtent(double displayExtent) {
  final extent = (displayExtent * 3).ceil();
  return extent < 1 ? 1 : extent;
}

/// Shared bound for the 1024x1024 Google mark, drawn at 20-22 dp.
final int kGoogleLogoDecodeExtent = imageDecodeExtent(22);

/// Shared bound for the 192x192 Health Connect mark, drawn at 24-28 dp.
final int kHealthConnectLogoDecodeExtent = imageDecodeExtent(28);

/// Shared height bound for the 1467x1639 cheering Bandit, drawn in
/// 110-140 dp boxes during onboarding. The streak share card draws the
/// same art 724 px tall and keeps the full-size decode.
final int kBanditCheerDecodeHeight = imageDecodeExtent(140);
