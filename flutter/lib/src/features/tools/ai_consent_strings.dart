// One-time first-use AI consent — Juno copy (JUNO-CONSENT-COPY.md,
// copy version ai-consent-v1; founder decision
// 2026-12-05-ai-consent-one-time-first-use). Every string here is
// FINAL and verbatim; the canonical body must match the server's
// src/utils/aiConsentCopy.js character for character — its SHA-256
// is the copy version hash stored on the consent receipt.

abstract final class AiConsentCopy {
  // Juno C2-01
  static const title = 'Use AI in Tabs?';

  // Juno C2-02
  static const framing =
      'You accept once. After that, this covers every AI feature in Tabs.';

  // Juno C2-03 — canonical body: six paragraphs joined by exactly one
  // blank line each. Do not reformat; any change is a new copy
  // version and returns to Juno.
  static const body = "When you use an AI feature, Tabs sends the document or report you choose, including the identifiers printed on it, through Tabs' servers to Google. Google provides the Gemini API on its paid tier and acts as Tabs' processor. Only import your own results."
      '\n\n'
      'Tabs uses AI only to read a document and pull out the information printed on it, such as identifying the kind of document and, for a lab report, transcribing its result rows. Tabs does not interpret results and does not provide medical advice, diagnosis, or treatment.'
      '\n\n'
      'Under the paid terms that apply, Google does not use what Tabs sends, or what the Gemini API returns, to improve its products. Google logs the prompts and responses for 55 days to detect abuse and keep its services safe. Content flagged by that monitoring may be reviewed by a person. That log may be held in any country where Google operates.'
      '\n\n'
      'Tabs holds the file in memory only during the AI read and keeps no copy of it afterward. Nothing from an AI read is saved unless you check and confirm each row. If you cancel after pages have been sent, that processing has already happened and cannot be undone. Cancelling stops any further processing and saves nothing.'
      '\n\n'
      'Tabs does not use what you send for AI reading for advertising, and Tabs does not sell it.'
      '\n\n'
      'You accept once. This acceptance covers AI features across Tabs, and Tabs will ask you to accept again only if these terms materially change. You can withdraw in Settings at any time. If you withdraw, AI features stop working until you accept again, results you already saved stay in Labs unless you delete them, and the 55-day log Google holds cannot be recalled or deleted early.';

  // Juno C2-04
  static const accept = 'Yes, I accept';

  // Juno C2-05
  static const decline = 'No, not now';

  // Juno C2-06
  static const declined =
      'Nothing was sent and nothing was saved. You can accept later in Settings, or the next time you use an AI feature.';

  // Juno C2-07
  static const sectionTitle = 'AI features';

  // Juno C2-08
  static const acceptedTemplate = 'Accepted on {date}. AI features are on.';

  // Juno C2-09
  static const notAccepted = 'Not accepted. AI features are off.';

  // Juno C2-10
  static const withdraw = 'Withdraw permission';

  // Juno C2-11
  static const withdrawBody =
      'If you withdraw, AI features stop working right away until you accept the AI terms again. Results you already saved stay in Labs unless you delete them in Labs. The 55-day log Google holds cannot be recalled or deleted early, and processing that already happened cannot be undone.';

  // Juno C2-12
  static const withdrawn =
      'You withdrew AI permission. AI features are off, and nothing new will be sent for AI reading.';

  // Juno C2-13
  static const reviewTerms = 'Review the AI terms';

  // Juno C2-14
  static const blocked =
      'Tabs needs your permission again before this AI feature can run. Review the AI terms and accept to continue.';

  static String acceptedOn(String date) =>
      acceptedTemplate.replaceFirst('{date}', date);
}
