/// One spacing scale for the whole app.
///
/// Every gap, padding and inset in Tabs sits on a 4dp grid, with 2, 6 and 10
/// kept as half steps for tight interiors (chip insets, icon gutters, hairline
/// separators). Anything off that grid reads as a mistake once two screens sit
/// next to each other, so `test/spacing_scale_test.dart` fails the build when a
/// new off-grid `EdgeInsets` constant shows up in `lib/src`.
class Spacing {
  const Spacing._();

  /// Hairline separation, e.g. a label sitting on the value above it.
  static const double xxs = 2;
  static const double xs = 4;

  /// Tight interior: chip insets, icon gutters.
  static const double sm = 6;
  static const double smPlus = 8;
  static const double md = 10;

  /// The workhorse gap inside a card.
  static const double lg = 12;

  /// The app's content gutter, and the padding inside a card.
  static const double screen = 16;
  static const double xl = 20;

  /// Separation between sections of a screen.
  static const double section = 24;
  static const double xxl = 32;

  /// Bottom padding that clears the floating dock on scrollable screens.
  static const double dockClearance = 110;
}
