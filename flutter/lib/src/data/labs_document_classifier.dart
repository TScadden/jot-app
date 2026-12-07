import 'dart:typed_data';

import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/data/quest_pdf_parser.dart';

/// Labs (DRAFT) — lab-report classifier for the coach documents upload
/// (SPEC "Smart routing", ACCEPTANCE D1/D2).
///
/// Runs ON-DEVICE, BEFORE anything is uploaded or sent for extraction:
/// the Round 65 documents path uploads the file bytes to
/// `knowledge_documents` and sends them to Gemini
/// (`/api/ai/process-document`), so classification after either step
/// would already have leaked lab text into the documents pipeline.
///
/// Precision over recall (D2: zero false positives on ordinary
/// documents in the acceptance fixtures). A verdict of [lab] requires
/// STRUCTURE (the LabCorp result-table header the parser itself keys
/// on) or a conjunction of report markers plus result-row-shaped lines.
///
/// Pure functions; no logging; no lab text leaves this file.

enum LabDocumentVerdict {
  /// Detected as a lab report → routed to Labs, never filed as a coach
  /// document, never sent to Gemini.
  lab,

  /// Not a lab report → filed as a coach document exactly as today (D2).
  notLab,

  /// Could not be classified (no text layer — e.g. a scanned printout —
  /// or no PDF reader wired yet). DRAFT-STATUS R3: what happens to
  /// these is an open point; the draft files them as today.
  unknown,
}

class LabDocumentClassification {
  final LabDocumentVerdict verdict;

  /// Which signals fired (names only — never document text), for tests.
  final Set<String> signals;

  const LabDocumentClassification(this.verdict, this.signals);

  bool get isLab => verdict == LabDocumentVerdict.lab;

  @override
  String toString() => 'LabDocumentClassification(${verdict.name}, $signals)';
}

final RegExp _brand = RegExp(r'\blab\s?corp\b', caseSensitive: false);
final RegExp _refWords =
    RegExp(r'\breference\s+(interval|range)s?\b', caseSensitive: false);
final RegExp _collected = RegExp(
    r'\b(date\s+collected|collection\s+date|specimen\s+collected|date\s+of\s+collection)\b',
    caseSensitive: false);
final RegExp _specimen = RegExp(r'\bspecimen\s+(id|number|#)\b', caseSensitive: false);
final RegExp _ordering = RegExp(r'\bordering\s+(physician|provider)\b', caseSensitive: false);
final RegExp _reportWords = RegExp(
    r'\b(final\s+report|patient\s+report|laboratory\s+report|lab\s+report)\b',
    caseSensitive: false);

/// A line shaped like a result row: name, a value (optionally with a
/// flag word), units-ish token, and a printed "a-b" interval.
final RegExp _rowShape = RegExp(
    r'^[A-Za-z][A-Za-z0-9 ,()/\-.%]{2,60}\s+[<>]?-?\d+(?:\.\d+)?'
    r'(?:\s+(?:H|L|A|High|Low|Abnormal))?\s+\S{1,15}\s+'
    r'-?\d+(?:\.\d+)?\s*-\s*-?\d+(?:\.\d+)?\s*$');

/// Classifies plain text (a text note, or extracted text).
LabDocumentClassification classifyLabText(String text) {
  final signals = <String>{};
  if (_brand.hasMatch(text)) signals.add('brand');
  if (_refWords.hasMatch(text)) signals.add('reference');
  if (_collected.hasMatch(text)) signals.add('collected');
  if (_specimen.hasMatch(text)) signals.add('specimen');
  if (_ordering.hasMatch(text)) signals.add('ordering');
  if (_reportWords.hasMatch(text)) signals.add('report_words');
  var rows = 0;
  for (final line in text.split('\n')) {
    if (_rowShape.hasMatch(line.trim())) rows++;
  }
  if (rows >= 3) signals.add('rows3');
  if (rows >= 5) signals.add('rows5');

  final reference = signals.contains('reference');
  final collected = signals.contains('collected');
  final isLab =
      // LabCorp-branded report with its reference column and either a
      // collection date or several result-shaped lines.
      (signals.contains('brand') &&
              reference &&
              (collected || signals.contains('rows3'))) ||
          // Any laboratory report: reference + collection date + many
          // result-shaped lines + one more report marker.
          (reference &&
              collected &&
              signals.contains('rows5') &&
              (signals.contains('specimen') ||
                  signals.contains('ordering') ||
                  signals.contains('report_words')));
  return LabDocumentClassification(
      isLab ? LabDocumentVerdict.lab : LabDocumentVerdict.notLab, signals);
}

/// Classifies a PDF's text layer. Structure first (the parser's own
/// LabCorp table-header detection), then the text markers.
LabDocumentClassification classifyLabPdf(PdfTextDocument doc) {
  if (doc.pages.isEmpty || isImageOnlyDocument(doc)) {
    return const LabDocumentClassification(
        LabDocumentVerdict.unknown, {'no_text_layer'});
  }
  if (const LabCorpReportFormat().identify(doc).isStrong) {
    return const LabDocumentClassification(
        LabDocumentVerdict.lab, {'labcorp_table_header'});
  }
  // Labs v2: the Quest strong fingerprint (brand + table) routes
  // to Labs on the same terms. Identification strength, not the
  // loose canParse, is the gate — the two providers' fingerprints
  // are mutually exclusive by construction (SPEC §2), so the
  // branch order decides nothing.
  if (const QuestDiagnosticsReportFormat().identify(doc).isStrong) {
    return const LabDocumentClassification(
        LabDocumentVerdict.lab, {'quest_table_header'});
  }
  // Rebuild rough lines (runs sorted by page, y, x) for marker matching.
  final buf = StringBuffer();
  for (final p in doc.pages) {
    final runs = List<PdfTextRun>.of(p.runs)
      ..sort((a, b) {
        final c = a.y.compareTo(b.y);
        return c != 0 ? c : a.x.compareTo(b.x);
      });
    double? lastY;
    for (final r in runs) {
      if (lastY != null && (r.y - lastY).abs() > r.height * 0.5) {
        buf.write('\n');
      } else if (lastY != null) {
        buf.write('  ');
      }
      buf.write(r.text);
      lastY = r.y;
    }
    buf.write('\n');
  }
  return classifyLabText(buf.toString());
}

/// Classifies PDF bytes through the on-device text layer. Unknown when
/// no reader is wired or the PDF cannot be read.
Future<LabDocumentClassification> classifyLabPdfBytes(Uint8List bytes,
    {PdfTextLayerReader? reader}) async {
  try {
    final doc = await (reader ?? LabsPdfTextLayer.reader).read(bytes);
    return classifyLabPdf(doc);
  } on PdfTextLayerException catch (e) {
    return LabDocumentClassification(
        LabDocumentVerdict.unknown, {'reader_${e.code}'});
  } catch (_) {
    return const LabDocumentClassification(
        LabDocumentVerdict.unknown, {'reader_failed'});
  }
}

// ── AI-surface guard (SPEC: "a detected lab must never feed the coach
// text index or any AI surface") ───────────────────────────────────

/// Gate for the read-side guard in knowledge_documents.dart.
///
/// GATE FIX (PORT-PLAN §3.1, Dec 4, 2026): the draft gated this guard
/// on the Lab build flavor, so in the shipped prod flavor the guard
/// would have been OFF while the account gate was ON — lab text could
/// have leaked into the coach. The guard is now live wherever the
/// ACCOUNT gate is on: [LabsGate] records every pulled-flag decision
/// into [accountGateOn], and the guard follows it. (The wider R2
/// question — guard for ALL accounts regardless of Labs access —
/// stays a Vera/Juno item for the pre-other-user stage, not v1.)
abstract final class LabsAiGuard {
  static bool Function()? debugEnabledOverride;

  /// The account gate as last resolved by LabsGate (pulled
  /// `dev_access`). False until a pull resolves it.
  static bool accountGateOn = false;

  static bool get enabled =>
      debugEnabledOverride?.call() ?? accountGateOn;

  /// True when [text] must be withheld from every AI surface.
  static bool withhold(String text) => enabled && classifyLabText(text).isLab;
}
