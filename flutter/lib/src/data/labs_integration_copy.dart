/// Labs AI Integration — the Juno-ruled user-facing strings for the
/// integration surfaces (JUNO-INTEGRATION-RULING.md §2, Dec 6, 2026).
///
/// Every string here is FINAL Juno-ruled copy: ship verbatim,
/// character-for-character, including punctuation and the em-dashes
/// in I-20/I-23. Do not paraphrase. Strings the ruling marks as
/// server-rendered (the §3d framing/headings/closing, I-30…I-36)
/// arrive in the About payload and are NOT duplicated here.
library;

/// I-04…I-36 (see the ruling's §2 inventory for each ID's surface).
abstract final class LabsIntegrationCopy {
  // ── Report PDF labs section (§3b) ─────────────────────────────

  /// I-04 — PDF section title.
  static const String pdfSectionTitle = 'Lab results';

  /// I-05 — include toggle label (a control label: NO trailing
  /// period, per the ruling's rewrite).
  static const String includeToggleLabel =
      'Include my lab results in this report';

  /// I-06 — toggle subline, shown directly under I-05.
  static const String includeToggleSubline =
      'Off by default. Turning this on applies to this report only.';

  /// I-07 — export note, shown in the generation flow when labs
  /// are included.
  static const String exportNote =
      "Copies you export are outside Tabs' control.";

  /// I-08 — opted-in-but-empty line.
  static const String emptyNote =
      "No lab results are on file for this report's dates.";

  /// I-09 — per-draw provenance line ({source} and {date} exactly
  /// as stored).
  static String provenanceLine(String source, String date) =>
      'Shown exactly as reported by $source for the draw on $date.';

  /// I-10 — generation line ({date} is the generation date).
  static String generationLine(String date) =>
      'Generated at your direction on $date.';

  /// I-11 — read/permission failure after inclusion was requested.
  static const String loadFailure =
      "Tabs couldn't load your lab results for this report. "
      'You can try again, or make this report without lab results.';

  /// I-12 — the two I-11 action buttons.
  static const String loadFailureRetry = 'Try again';
  static const String loadFailureWithoutLabs =
      'Make it without lab results';

  /// I-13 — the labs section's closing line, printed on the
  /// artifact itself.
  static const String pdfSectionDisclaimer =
      'Tabs displays results exactly as reported by your '
      'laboratory. Tabs does not interpret results or provide '
      'medical advice, diagnosis, or treatment.';

  // ── MCP people section (§3c) ──────────────────────────────────

  /// I-15 — section title.
  static const String mcpSectionTitle =
      'People who can pull your lab results';

  /// I-16 — grant list header, access ON (≥1 active grant).
  static const String mcpSharingOn =
      'Lab sharing is on for the people listed below.';

  /// I-17 — grant list header / empty state, access OFF.
  static const String mcpSharingOff =
      'Lab sharing is off. No one can pull your lab results.';

  /// I-18 — active grant row.
  static String mcpGrantRow(String name) =>
      '$name can pull your lab results.';

  /// I-19 — last-pull line (shown ONLY when a pull exists).
  static String mcpLastPulled(String date) => 'Last pulled on $date.';

  /// I-20 — add-person disclosure body, shown BEFORE the
  /// activating tap (adding IS the activation).
  static String mcpAddDisclosure(String name) =>
      'Adding $name turns on their access right away. $name will '
      'be able to pull your lab results — the values, units, '
      'flags, and reference ranges exactly as reported, with the '
      'report dates and source — through their MCP client, until '
      'you remove them. Their client can copy and keep what it '
      'receives, and Tabs cannot take back results after they have '
      'been pulled. You can remove $name at any time, and removal '
      'stops new pulls right away.';

  /// I-21 — add-person activating button.
  static String mcpAddButton(String name) =>
      'Add $name and turn on access';

  /// I-22 — add-screen cancel button.
  static const String mcpCancel = 'Cancel';

  /// I-23 — revoke confirmation body.
  static String mcpRevokeBody(String name) =>
      'Remove $name? Their access stops right away. Results they '
      'already pulled stay in their client — Tabs cannot take '
      'those back.';

  /// I-24 — revoke confirmation button.
  static String mcpRemoveButton(String name) => 'Remove $name';

  /// I-25 — revoke cancel button.
  static const String mcpKeepAccess = 'Keep access';

  /// I-26 — added confirmation (after server confirmation).
  static String mcpAdded(String name) =>
      '$name can now pull your lab results. You can remove them '
      'at any time in this list.';

  /// I-27 — removed confirmation (after server confirmation).
  static String mcpRemoved(String name) =>
      "$name was removed. They can't pull your lab results "
      'anymore.';

  // ── About this test (§3d) ─────────────────────────────────────

  /// I-28 — per-result button label.
  static const String aboutButton = 'About this test';

  /// I-29 — the ONLY content shown on any About failure.
  static const String aboutFailure =
      "This explanation isn't available right now.";
}
