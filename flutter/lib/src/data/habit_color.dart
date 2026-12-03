import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/health_data.dart';

/// Habits mosaic package (§2.1) — the per-habit color's ONE home.
///
/// The palette is the app's 7-color category accent palette plus
/// `chipPink` (decision D2): the same 8 stored hex strings the
/// server validates against, byte-for-byte (`#RRGGBB`, uppercase).
/// A habit's color is chosen at creation (and changeable from the
/// edit sheet) and persisted server-side (`habits.color`); habits
/// that predate the field (or carry an unrecognized value) resolve
/// deterministically from their stable id, so every habit always
/// renders in SOME palette color and the same habit always renders
/// in the same one.
const List<String> kHabitPaletteHex = [
  '#FF6B6B',
  '#FFB347',
  '#6BCB77',
  '#4ECDC4',
  '#4D96FF',
  '#A566FF',
  '#FFD93D',
  '#EC4899',
];

/// The creation sheet's default selection (D2): the mock's lead
/// card is purple, and it is the palette's primary-family color.
const String kHabitDefaultColorHex = '#A566FF';

/// The [Color] for a canonical `#RRGGBB` palette hex string.
Color habitColorFromHex(String hex) =>
    Color(int.parse('FF${hex.substring(1)}', radix: 16));

/// Canonicalizes a stored color value: the palette hex it names,
/// or null when the value is missing or not one of the 8 palette
/// colors.
///
/// Membership is EXACT (fix round, Dex C11 ruling): a stored value
/// resolves only when it is byte-equal to a palette entry — no
/// trimming, no case folding. Server validation is strict
/// (`includes` on the same literals) and no producer stores a
/// non-canonical value, so anything else is not a stored palette
/// color at all and resolves through the deterministic id
/// fallback instead of a second, lenient semantics.
String? canonicalHabitColor(String? stored) {
  if (stored == null) return null;
  return kHabitPaletteHex.contains(stored) ? stored : null;
}

/// Deterministic palette hex for a habit id (the §2.1 fallback):
/// a stable string hash of the id, reduced mod the palette size.
/// Pure function of the id — the same id always picks the same
/// color, on every device and every launch.
String habitFallbackColorHex(String habitId) {
  var hash = 0;
  for (final unit in habitId.codeUnits) {
    hash = (hash * 31 + unit) & 0x7FFFFFFF;
  }
  return kHabitPaletteHex[hash % kHabitPaletteHex.length];
}

/// The habit's resolved color as a canonical palette hex: the
/// stored palette color when it has one, else the deterministic
/// id fallback.
String habitColorHexFor(HabitDto habit) =>
    canonicalHabitColor(habit.color) ?? habitFallbackColorHex(habit.id);

/// The habit's resolved display color (see [habitColorHexFor]).
Color habitColorFor(HabitDto habit) =>
    habitColorFromHex(habitColorHexFor(habit));
