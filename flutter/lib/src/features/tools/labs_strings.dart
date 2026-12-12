/// Labs (DRAFT) — every user-facing Labs string in ONE place, for the
/// Juno copy pass and Vera's A2 / A7 review (med_scan_strings.dart
/// precedent).
///
/// DISPLAY-ONLY RULE (LEGAL-CHECK §4, ACCEPTANCE A2): every string here
/// either names a UI action, states a count/date, or reproduces what
/// the lab printed. None states what a value means, draws a conclusion
/// from a trend, or recommends anything. Strings taken from the mocks
/// verbatim are marked [mock]; strings the drafting lane wrote are
/// marked [draft] and are Juno items. The three disclaimer lines are
/// LEGAL-CHECK §4's suggested wording [legal-suggested].
///
/// A7: no regulatory-compliance or certification claim (see LEGAL-CHECK
/// A7 for the two banned phrases) may appear in this file or anywhere
/// in the app.
abstract final class LabsCopy {
  /// Labs v2: the performing lab's display name for a stored
  /// report source. '' for the AI-read scanned source (its S-29
  /// provenance label carries that surface instead).
  static String providerName(String source) => switch (source) {
        'labcorp_pdf' => 'LabCorp',
        'quest_pdf' => 'Quest Diagnostics',
        _ => '',
      };

  // ── Tools tile (C1) ─────────────────────────────────────────────
  static const String tileTitle = 'Labs'; // [mock]
  static const String tileDescription = 'Lab results & trends'; // [mock]

  // ── List screen ─────────────────────────────────────────────────
  static const String listTitle = 'Labs'; // [mock]
  static String reportsOnFile(int n) =>
      n == 1 ? '1 report on file' : '$n reports on file'; // [mock]
  static String drawSpan(String first, String last) =>
      first == last ? 'Draw on $first' : 'Draws from $first to $last'; // [v2] provider suffix dropped: the list can hold more than one lab; the provider names on the report itself
  static String totalResultsOnFile(int n) =>
      n == 1 ? '1 result on file' : '$n results on file'; // FINAL — Juno pass, Dec 7, 2026 (build-labs-total-count/JUNO-STRING-PASS.md): header line 3 only, same list instance as the cards; never standalone without a fresh ruling
  static const String reportsSection = 'REPORTS'; // [mock]
  static String resultCount(int n) => n == 1 ? '1 result' : '$n results'; // [mock]
  static String flaggedChip(int n) => '$n FLAGGED'; // [mock]
  static const String importButton = 'Import a lab report PDF'; // [v2]
  static const String importIconLabel = 'Import a lab report PDF'; // [v2]
  static String panelsTitle(int n) => '$n panels'; // [draft] D-g
  static const String loadFailed =
      "Couldn't load your lab reports. Check your connection and try again."; // [draft]
  static const String retry = 'Try again'; // [draft]

  // ── Master sharing switches (Labs sharing defaults package) ────
  static const String sharingAllSection = 'SHARING FOR ALL REPORTS'; // FINAL — Juno pass, Dec 5, 2026
  static const String sharingAllInReports = 'Include all in report PDFs'; // FINAL — Juno pass, Dec 5, 2026
  static const String sharingAllInFriendSharing = 'Include all in friend sharing'; // FINAL — Juno pass, Dec 5, 2026
  static const String sharingAllHelper =
      'Applies to every report on file. You can still change individual reports.'; // FINAL — Juno pass, Dec 5, 2026
  static const String masterMixedNote = 'Some reports on, some off'; // FINAL — Juno pass, Dec 5, 2026
  static String masterReportsOn(int n) => n == 1
      ? 'Include in report PDFs turned on for 1 report.'
      : 'Include in report PDFs turned on for all $n reports.'; // FINAL — Juno pass, Dec 5, 2026
  static String masterReportsOff(int n) => n == 1
      ? 'Include in report PDFs turned off for 1 report.'
      : 'Include in report PDFs turned off for all $n reports.'; // FINAL — Juno pass, Dec 5, 2026
  static String masterFriendsOn(int n) => n == 1
      ? 'Include in friend sharing turned on for 1 report.'
      : 'Include in friend sharing turned on for all $n reports.'; // FINAL — Juno pass, Dec 5, 2026
  static String masterFriendsOff(int n) => n == 1
      ? 'Include in friend sharing turned off for 1 report.'
      : 'Include in friend sharing turned off for all $n reports.'; // FINAL — Juno pass, Dec 5, 2026

  // ── Empty state (C4) ────────────────────────────────────────────
  static const String emptyTitle = 'No lab reports yet'; // [draft]
  static const String emptyBody =
      'Labs keeps the results from your LabCorp and Quest Diagnostics '
      "reports — each value, the lab's flag, and the reference range "
      'exactly as printed — so you can look back across draws.'; // [v2]

  // ── Disclaimers (LEGAL-CHECK §4) ────────────────────────────────
  static const String disclaimerDisplayOnly =
      'Tabs displays results exactly as reported by your laboratory. '
      'Tabs does not interpret results or provide medical advice, '
      'diagnosis, or treatment.'; // [legal-suggested]
  static const String disclaimerCareTeam =
      'Talk to your care team about what your results mean.'; // [legal-suggested]
  static const String disclaimerOwnResults =
      'Only import your own results.'; // [legal-suggested]

  // ── Detail screen ───────────────────────────────────────────────
  static String collectedReported(
          String source, String collected, String? reported) =>
      reported == null
          ? '${providerName(source)} · Collected $collected'
          : '${providerName(source)} · Collected $collected · Reported $reported'; // [v2]
  static String orderedBy(String clinician) => 'Ordered by $clinician'; // [mock]
  static String panelsChip(int n) => n == 1 ? '1 panel' : '$n panels'; // [mock]
  static String flaggedChipLower(int n) => '$n flagged'; // [mock]
  static const String flaggedFirst = 'FLAGGED FIRST'; // [mock]
  static String panelHeader(String name, int n) =>
      '${name.toUpperCase()} ($n)'; // [mock]
  static String rangeLine(String printed) => 'Range $printed'; // [mock]
  static String previousLine(String literal, String date) =>
      'was $literal · $date'; // [mock]
  static const String noPrevious = 'no previous result'; // [mock]
  static String showAllPanels(int n) => 'Show all $n panels'; // [mock]
  static const String showFewerPanels = 'Show fewer panels'; // [draft]
  static const String detailLoadFailed =
      "Couldn't load this report. Check your connection and try again."; // [draft]
  static const String menuIncludeInReports = 'Include in report PDFs'; // [draft] L6
  static const String menuIncludeInFriendSharing =
      'Include in friend sharing'; // [draft] L6
  static const String menuDelete = 'Delete report'; // [draft]
  static const String sharingOffNote =
      'Turning this on is your choice and you can turn it off any time.'; // Juno FINAL (Dec 5, 2026 sharing-defaults pass, item 6 rewrite)
  static const String turnOn = 'Turn on'; // [draft] L6 — consent-grade copy pending
  static const String deleteTitle = 'Delete this report?'; // [draft]
  static String deleteBody(int n) =>
      'This removes the report and its $n results from your account. '
      "This can't be undone."; // [draft]
  static const String deleteConfirm = 'Delete'; // [draft]
  static const String cancel = 'Cancel'; // [mock]
  static const String deleteFailed = "Couldn't delete this report. Try again."; // [draft]
  static const String toggleFailed = "Couldn't save that change. Try again."; // [draft]

  // ── Import step 1 — pick (bottom sheet) ─────────────────────────
  static const String pickTitle = 'Import lab results'; // [mock]
  // JUNO ITEM L8: the mock reads "Tabs reads the result tables —
  // nothing is uploaded anywhere." The confirmed RESULTS are saved to
  // the user's account on the server, so "nothing is uploaded anywhere"
  // would be inaccurate (FTC §5 / LEGAL-CHECK §2.2). Drafted
  // replacement below — Juno to rule.
  static const String pickSubtitle =
      'Pick a LabCorp or Quest Diagnostics patient report (PDF). Tabs '
      'reads the result tables on this phone. The PDF itself is never '
      'uploaded — only the results you confirm are saved to your '
      'account.'; // [v2]
  static const String chooseFile = 'Choose a PDF'; // [draft]
  static const String chooseDifferentFile = 'Choose a different PDF'; // [draft]
  static const String csvNote =
      'Importing a spreadsheet instead? CSV health history lives in '
      'Settings → Import Health History (CSV).'; // [mock]
  static const String continueButton = 'Continue'; // [mock]

  // ── Batch import (Dec 2026) — Juno-ruled FINAL (JUNO-STRING-PASS,
  // Dec 4, 2026); the [draft-batch] markers are off per that pass.
  // Binding conditions from the pass: importNReports takes the READY
  // count only and is hidden at ready 0 (item 6); outcomeSaveFailed
  // names the row itself as the retry tap target (item 7);
  // batchReviewSummary never breaks out a pre-import
  // already-imported count (§C).
  static const String pickSubtitleBatch =
      'Pick one or more LabCorp or Quest Diagnostics patient reports '
      '(PDF). Tabs reads the result tables on this phone. The PDFs '
      'themselves are never uploaded — only the results you confirm '
      'are saved to your account.';
  static const String chooseFiles = 'Choose PDFs';
  static const String chooseDifferentFiles = 'Choose different PDFs';
  static String selectedCount(int n) =>
      n == 1 ? '1 file selected' : '$n files selected';
  static const String batchReviewTitle = 'Review imports';
  static String batchReading(int k, int n) => 'Reading file $k of $n…';
  static String batchImporting(int k, int n) => 'Importing file $k of $n…';
  static String importNReports(int n) =>
      n == 1 ? 'Import 1 report' : 'Import $n reports';
  static const String outcomeImported = 'Imported';
  static const String outcomeAlreadyImported = 'Already imported';
  static const String outcomeNotALab = 'Not a lab report';
  static const String outcomeNotReadable = 'Not readable yet';
  static const String outcomeUnreadable = "Couldn't be read";
  static const String outcomeSaveFailed = "Couldn't save — tap to retry";
  static const String outcomeBatchLimit =
      'Not added — a batch holds up to 20 files';
  static const String fileNotPdf = "This file isn't a PDF.";
  static const String batchNothingReady = 'No reports here can be imported';
  static String batchReviewSummary(int ready, int total) =>
      '$ready of $total ready to import';
  static const String notAPdf =
      "That file isn't a PDF. Pick a LabCorp or Quest Diagnostics patient report PDF."; // [v2]
  static const String pickFailed = "Couldn't open the file picker."; // [draft]
  static const String reading = 'Reading the result tables…'; // [draft]
  static String fileMeta(String sizeLabel) => 'PDF · $sizeLabel'; // [mock]

  // ── Import step 2 — preview ─────────────────────────────────────
  static const String previewTitle = 'Review import'; // [mock]
  static String filePages(String source, int pages) =>
      pages == 1
          ? '${providerName(source)} Patient Report · 1 page'
          : '${providerName(source)} Patient Report · $pages pages'; // [v2]
  static const String statResults = 'results found'; // [mock]
  static const String statPanels = 'panels'; // [mock]
  static const String statDate = 'date collected'; // [mock]
  static const String sampleSection = 'A LOOK AT WHAT WAS READ'; // [mock]
  static String previousKept(String literal) => 'previous $literal kept'; // [mock]
  static String needsALook(int n) =>
      n == 1 ? '1 thing needs a look' : '$n things need a look'; // [mock]
  static String unreadableResult(String label) =>
      '$label — the result text could not be read, so it is left out.'; // [mock]
  static String unreadableMissing(String label) =>
      '$label — no result was printed where Tabs expected one, so it is left out.'; // [draft]
  static String unreadablePrevious(String label) =>
      '$label — the previous result could not be read, so this row is left out.'; // [draft] D-e
  static String unreadableOrphan(String label) =>
      '$label — this line could not be matched to a result, so it is left out.'; // [draft]
  static String unreadablePage(int page) =>
      'Page $page has no readable text, so anything on it is left out.'; // [draft]
  static const String notesSkipped =
      'Panel notes and interpretations are skipped — only result rows import.'; // [mock]
  static String importN(int n) =>
      n == 1 ? 'Import 1 result' : 'Import $n results'; // [mock]
  static const String nothingToImport = 'No results could be read'; // [draft]
  static const String importing = 'Saving…'; // [draft]
  static const String importFailed =
      "Couldn't save these results. Nothing was saved — try again."; // [draft]

  // Not-readable-yet (PARSER-DESIGN §3, ACCEPTANCE B3). The body copy
  // is Juno S-05 / S-37 in labs_ai_strings.dart (Labs AI fallback,
  // Dec 2026): the v1 body was retired in every not-readable branch
  // by JUNO-GAP-RESOLUTION Item 5.
  static const String notReadableTitle = 'Not readable yet'; // [draft]
  static const String unrecognizedTitle = "Couldn't read this report"; // [draft]
  static const String unrecognizedNoTable =
      "This doesn't look like a lab report Tabs can read yet. Tabs "
      'reads LabCorp and Quest Diagnostics reports. Nothing was '
      'saved.'; // [v2]
  static const String unrecognizedAmbiguous =
      'This report carries the marks of more than one lab, so Tabs '
      "can't tell whose results these are. Nothing was saved."; // [v2]
  static const String unrecognizedNoDate =
      "Tabs couldn't find the date collected on this report, so it "
      "can't be added. Nothing was saved."; // [draft]
  static const String unrecognizedFile =
      "This PDF couldn't be opened. Nothing was saved."; // [draft]
  static const String done = 'Done'; // [mock]

  // ── Import step 3 — landed ──────────────────────────────────────
  static const String landedAppBar = 'Import'; // [mock]
  static const String landedTitle = 'Report added'; // [mock]
  static const String landedAlreadyTitle = 'Already on file'; // [draft]
  static String landedSub(String date, String title, String source) =>
      '$date · $title · ${providerName(source)}'; // [v2]
  static const String rowResultsImported = 'Results imported'; // [mock]
  static String acrossPanels(int n) =>
      n == 1 ? 'Across 1 panel' : 'Across $n panels'; // [mock]
  // JUNO ITEM L3: mock reads "Flagged values · Outside their reference
  // range". The count is flags the LAB printed, which is not always
  // the same as "outside the range" (e.g. Abnormal on a text result).
  static const String rowFlagged = 'Flagged values'; // [mock]
  static const String rowFlaggedSub = 'Flagged by the lab on this report.'; // [draft] L3
  static String rowTrendUpdated(String analyte) => '$analyte trend updated'; // [mock]
  static String rowTrendSub(int n) => 'Now $n draws on file'; // [mock, trimmed]
  static const String rowDuplicates = 'Duplicates skipped'; // [mock]
  static const String rowDuplicatesSub = 'Nothing was overwritten'; // [mock]
  static const String viewReport = 'View report'; // [mock]

  // ── Trend ───────────────────────────────────────────────────────
  static const String trendTitle = 'Trend'; // [mock]
  static String latestDraw(String date, String? range) => range == null || range.isEmpty
      ? 'Latest draw · $date'
      : 'Latest draw · $date · Reference range $range'; // [mock]
  static String allDraws(String span) => 'ALL DRAWS · $span'; // [mock]
  // JUNO ITEM: mock legend is "shaded = in range"; drafted as the
  // lab's range to keep the attribution explicit.
  static const String shadedLegend = "shaded = lab's reference range"; // [draft]
  static const String drawsSection = 'DRAWS'; // [mock]
  static const String trendNotNumeric =
      'These results are not numbers, so there is no chart. Every draw on file is listed below.'; // [draft]
  static String otherUnitsNote(int n) => n == 1
      ? '1 draw reported in different units is listed below but not charted.'
      : '$n draws reported in different units are listed below but not charted.'; // [draft]
  static const String trendLoadFailed =
      "Couldn't load this trend. Check your connection and try again."; // [draft]

  // ── Smart routing from the coach documents upload (D1–D4) ───────
  // All [draft]; Juno items. OPEN POINT 1 (moment) drafted as the
  // recorded default lean; OPEN POINT 2 (declined) drafted as the safe
  // posture — see DRAFT-STATUS R1.
  static const String routedNotice =
      'This looks like a lab report, so Tabs sent it to Labs instead of '
      'your documents. Review it here — nothing is saved until you tap '
      'Import.'; // [draft] D4
  static const String routedSaved =
      'Saved to Labs — not added to your documents.'; // [draft] D4
  static const String undo = 'Undo'; // [draft]
  static const String routedUndone =
      'Removed from Labs. It was not added to your documents.'; // [draft] R1
  static const String routedNotSaved =
      'Nothing was saved. Lab reports are not added to your documents.'; // [draft] R1
  static const String heldOutTitle = 'This looks like lab results'; // [draft]
  static const String heldOutBody =
      'Lab results are not added as documents. To keep them in Tabs, '
      'import the report in Labs. Nothing was saved.'; // [v2]

  // ── Settings mirror (C2) ────────────────────────────────────────
  static const String settingsRowTitle = 'Import Lab Results (LabCorp or Quest PDF)'; // [v2]
  static const String settingsRowSub =
      'Add a LabCorp or Quest Diagnostics patient report to Labs. Same steps as on the Labs screen.'; // [v2]
}
