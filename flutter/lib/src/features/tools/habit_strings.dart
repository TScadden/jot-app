/// Habits: user-facing strings for the habit check-in (toggle)
/// failure path, in one place (the med_scan_strings.dart
/// pattern).
///
/// STATUS: Juno ruling, Package B (Dec 11, 2026, RULING.md):
/// implemented byte-exact, including punctuation and
/// capitalisation. Other habit strings in habits_screen.dart
/// (add, time, color, delete, refresh) are not part of this
/// ruling and stay where they are.
abstract final class HabitStrings {
  /// Package B, case 1-6: the check-in write got no answer
  /// (transport failure, timeout, no session, pre-dispatch
  /// fault, or a 401 the refresh could not clear). Kept
  /// byte-exact from the pre-ruling literal.
  static const String toggleConnectionMessage =
      'Could not update that habit. Check your connection and try again.';

  /// Package B, case 7: the server answered the check-in write
  /// with a status that is not success (400, 403, 5xx, etc.).
  /// Names no cause and offers no fix; FINAL.
  static const String toggleRefusedMessage =
      'Could not update that habit. Our server did not accept the change.';
}
