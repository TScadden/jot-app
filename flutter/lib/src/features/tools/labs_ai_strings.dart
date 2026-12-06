// Labs AI intake fallback (Dec 5, 2026) — server-flag gated (LABS_AI_FALLBACK_ENABLED). See ~/workspace/build-labs-ai-fallback/.

abstract final class LabsAiCopy {
  // Juno S-01
  static const lab =
      "We found a lab report. Check each result in Labs before saving — nothing is saved until you confirm it.";

  // Juno S-02
  static const imaging =
      "This looks like an imaging report, such as a scan or ultrasound report. Labs imports lab results, so this was not imported. Nothing was saved.";

  // Juno S-03
  static const genetic =
      "This looks like a genetic report. Labs imports lab results, so this was not imported. Nothing was saved.";

  // Juno S-04
  static const other =
      "This document isn't a lab report. Nothing was saved to Labs. If it's a document the Coach can use, you can add it in Coach Documents instead — that is a separate choice.";

  // Juno S-05
  static const unavailable =
      "Tabs can't read this document yet. Nothing from it was saved. An original PDF with selectable text can be imported in Labs.";

  // Juno S-06
  static const abstain =
      "Tabs couldn't tell what kind of document this is, so nothing was imported. Nothing was saved. An original PDF with selectable text can be imported in Labs.";

  // Juno S-07
  static const undone = "Nothing was saved.";

  // Juno S-08
  static const stopped =
      "Stopped. Processing that already happened can't be undone, and the copies Tabs held were removed. Nothing was saved.";

  // Juno S-09
  static const undo = "Undo";

  // Juno S-10…S-16 (per-attempt consent strings) were REMOVED
  // Dec 5, 2026: the one-time first-use AI acceptance
  // (JUNO-CONSENT-COPY.md, copy version ai-consent-v1) supersedes
  // them on this surface per Juno §1.1. The acceptance copy lives
  // in ai_consent_strings.dart.

  // Juno S-17
  static const reviewTitle = "Check each result before saving";

  // Juno S-18
  static const reviewInstructions =
      "An AI read these results from your scanned report. Check each row against the report before you save it. Only rows you confirm are saved. Tabs displays results exactly as reported by your laboratory. Tabs does not interpret results or provide medical advice, diagnosis, or treatment.";

  // Juno S-19
  static const anchorTemplate = "From page {page} of your report";

  // Juno S-20
  static const looksRight = "Looks right";

  // Juno S-21
  static const fixRow = "Fix this row";

  // Juno S-22
  static const leaveOut = "Leave this row out";

  // Juno S-23
  static const namedUnreadable =
      "{Test name} — Tabs could not read this row on page {page}, so it is left out.";

  // Juno S-24
  static const unnamedUnreadable =
      "A row on page {page} could not be read, so it is left out.";

  // Juno S-25
  static const missing = "Not printed on the report";

  // Juno S-26
  static const countsTemplate =
      "{a} to save · {b} left out · {c} could not be read";

  // Juno S-27
  static const saveTemplate = "Save {n} verified results";

  // Juno S-28
  static const saved =
      "Saved to Labs. These results were read by AI from a scanned report and verified by you.";

  // Juno S-29
  static const provenance = "AI-read from a scanned report · Verified by you";

  // Juno S-30
  static const provenanceDetails =
      "This report was a scanned image. An AI read the results, and you checked each one before it was saved. Reports with selectable text are read directly by Tabs and do not carry this label.";

  // Juno S-31
  static const noRows =
      "This looks like a lab report, but Tabs couldn't read any results from it. Nothing was saved. An original PDF with selectable text can be imported in Labs.";

  // Juno S-32
  static const allExcluded =
      "You left out every row, so nothing will be saved.";

  // Juno S-33
  static const processingFailed =
      "Tabs couldn't read this report with AI. Nothing was saved. You can try again, or import an original PDF with selectable text.";

  // Juno S-34
  static const beforeDispatchFailed =
      "That didn't send. Check your connection and try again. Nothing was saved.";

  // Juno S-36
  static const pickScan =
      "This file is a scanned image with no text Tabs can read directly. Tabs will ask before anything is sent anywhere. Nothing is saved unless you confirm results.";

  // Juno S-37
  static const scanTemplate =
      "{file} is a scanned image with no text Tabs can read directly. You can choose AI reading, or import an original PDF with selectable text. Nothing from it was saved.";

  // Juno S-38
  static const displayOnly =
      "Tabs displays results exactly as reported by your laboratory. Tabs does not interpret results or provide medical advice, diagnosis, or treatment.";

  // Juno S-39 (Labs v2)
  static const providerDecline =
      "Tabs doesn't read reports from this lab yet. Tabs reads LabCorp and Quest Diagnostics reports. Nothing was saved.";

  // Juno S-27
  static const saveOne = "Save 1 verified result";

  static String anchor(int page) =>
      anchorTemplate.replaceFirst('{page}', '$page');

  static String unreadable(String analyte, int page) => analyte.isEmpty
      ? unnamedUnreadable.replaceFirst('{page}', '$page')
      : namedUnreadable
            .replaceFirst('{page}', '$page')
            .replaceFirst('{Test name}', analyte);

  static String counts(int verified, int excluded, int unreadable) =>
      countsTemplate
          .replaceFirst('{a}', '$verified')
          .replaceFirst('{b}', '$excluded')
          .replaceFirst('{c}', '$unreadable');

  static String save(int count) =>
      count == 1 ? saveOne : saveTemplate.replaceFirst('{n}', '$count');

  static String scan(String file) => scanTemplate.replaceFirst('{file}', file);
}
