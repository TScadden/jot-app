import 'tabs_backend.dart';

/// Designed Report package — the report-preferences client
/// wrapper (ACCEPTANCE §5), wired to Mason's server lane
/// (branch crew/report-pdf-server, Dec 1, 2026):
///
/// - `GET /api/report-preferences` →
///   `{focusLabels: string[]|null, theme: 'light'|'dark'}`
///   (session auth). A saved focus outranks inference; the
///   saved theme governs server generation (explicit arg >
///   saved preference > light).
/// - `PUT /api/report-preferences` saves either field.
///
/// These two functions are the only app-side seams for the
/// endpoints; the page and the weekly production path consume
/// them here so the wire shape lives in exactly one place.

/// Fetches the saved report preferences, or null on failure.
Future<({List<String>? focusLabels, String theme})?>
    fetchReportPreferences(TabsBackend backend) =>
        backend.fetchReportPreferences();

/// Saves a focus correction (the chosen focus labels) to the
/// server preference. Returns true only when the server
/// accepted it (HTTP 200).
Future<bool> saveReportFocusCorrection(
  TabsBackend backend,
  List<String> labels,
) async {
  if (labels.isEmpty) return false;
  try {
    return await backend.saveReportPreferences(focusLabels: labels);
  } catch (_) {
    return false;
  }
}

/// Saves the PDF theme choice to the server preference.
/// Returns true only on HTTP 200.
Future<bool> saveReportThemePreference(
  TabsBackend backend,
  String theme,
) async {
  try {
    return await backend.saveReportPreferences(theme: theme);
  } catch (_) {
    return false;
  }
}
