import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/data/quest_pdf_parser.dart';

/// Labs (DRAFT) — LabCorp native-text patient-report parser.
///
/// Implements PARSER-DESIGN.md §2–§3 on the abstract positioned text
/// runs of labs_pdf_text_layer.dart:
///
///   1. y-band row reconstruction; x-anchored columns taken from each
///      page's column-header row (a wrapped analyte name or a two-line
///      reference interval stays ONE row);
///   2. panel segmentation (panel count is an OUTPUT, never assumed);
///   3. per-row field parsing — result literal + numeric form, flag
///      normalized from the report's OWN marker, units and reference
///      interval as printed;
///   4. the "Previous Result and Date" column as a (literal, date) pair;
///   5. header block — draw date, reported date, ordering clinician;
///   6. unreadable-row accounting (named, excluded, never guessed);
///   7. dedupe identity (labs_models.dart, mirrored server-side);
///   plus §3 image-only detection as a first-class outcome.
///
/// Structure follows the metrics_csv_import.dart registry pattern:
/// [LabReportFormat] is the plug-in contract, [labReportFormats] the
/// registry, and [parseLabReport] the detect-then-parse entry point.
/// Labs v2 adds provider identification (SPEC §2 of
/// ~/workspace/build-labs-v2): every format's fingerprint is
/// evaluated and only a unique strong match dispatches a parse.
///
/// LEGAL (A2/A4): this file never compares a value to a range, never
/// produces a flag the lab did not print, never logs, and never puts
/// document text into an exception. Outcomes carry codes; document
/// text lives only in the returned on-device objects.
///
/// Source shape: drafted against PARSER-DESIGN §1's documented LabCorp
/// structure. NO real PDF was available to the drafting lane — every
/// geometric threshold below is a starting value to be tuned against
/// `labs(feb).pdf` (see PARSER-MAPPING-FEB2026.md).

// ── Outcomes ───────────────────────────────────────────────────────

sealed class LabParseOutcome {
  const LabParseOutcome();
}

/// A native-text report was read. [report] holds ONLY rows that
/// parsed; [unreadable] names every row that did not (B2). The preview
/// must show both before any confirm (C3).
class LabParseReadable extends LabParseOutcome {
  final LabReportDraft report;
  final List<LabUnreadableRow> unreadable;

  /// Panel notes / interpretation / comment blocks skipped (design:
  /// "Panel notes and interpretations are skipped — only result rows
  /// import.").
  final int skippedNoteBlocks;
  final int pageCount;

  const LabParseReadable({
    required this.report,
    required this.unreadable,
    required this.skippedNoteBlocks,
    required this.pageCount,
  });

  @override
  String toString() => 'LabParseReadable($report, '
      'unreadable: ${unreadable.length}, notes: $skippedNoteBlocks)';
}

/// PARSER-DESIGN §3: no usable text layer → "not readable yet". A
/// first-class outcome, not an error. NOTHING from this file is ever
/// imported, in any part.
class LabParseNotReadableYet extends LabParseOutcome {
  final int pageCount;
  const LabParseNotReadableYet({required this.pageCount});

  @override
  String toString() => 'LabParseNotReadableYet(pages: $pageCount)';
}

enum LabUnrecognizedReason {
  /// Text layer present but no recognized provider's result-table
  /// header anywhere (or only weak provider evidence — v2 §2).
  noResultTable,

  /// Result table found but no "Date Collected" — the identity anchor
  /// is missing, so the report cannot be stored honestly.
  noDrawDate,

  /// The PDF container could not be read (encrypted, malformed, no
  /// reader wired yet).
  unreadableFile,

  /// Labs v2: TWO or more providers' strong fingerprints are present
  /// in one document. Parsing with either lab's rules could misread
  /// the other lab's rows, so the document is declined whole
  /// (SPEC §2 — ambiguity declines).
  providerAmbiguous,
}

class LabParseUnrecognized extends LabParseOutcome {
  final LabUnrecognizedReason reason;

  /// PdfTextLayerException code when [reason] is unreadableFile.
  final String? code;
  const LabParseUnrecognized(this.reason, {this.code});

  @override
  String toString() => 'LabParseUnrecognized(${reason.name}, $code)';
}

// ── Registry (metrics_csv_import.dart pattern) ─────────────────────

/// Labs v2 (SPEC §2): how strongly a document's text layer matches
/// one provider's fingerprint. Only [strong] evidence may dispatch
/// a parse; [weak] evidence (half a fingerprint) never parses.
enum ProviderStrength { strong, weak, none }

/// The fingerprint evidence one format found in a document.
/// [signals] are signal NAMES only — never document text (A4).
class ProviderEvidence {
  final ProviderStrength strength;
  final Set<String> signals;
  const ProviderEvidence(this.strength, this.signals);

  bool get isStrong => strength == ProviderStrength.strong;

  @override
  String toString() => 'ProviderEvidence(${strength.name}, $signals)';
}

/// One lab-report format in the import registry.
abstract class LabReportFormat {
  const LabReportFormat();

  /// 'labcorp_pdf' — stored as labs_reports.source.
  String get sourceId;

  /// Cheap structural check on the text layer.
  bool canParse(PdfTextDocument doc);

  /// Labs v2: the provider fingerprint this format recognizes, at
  /// the strength the evidence supports. The default is the v1
  /// posture — the structural check alone is the whole fingerprint.
  /// Formats whose table shape is shared with other laboratories
  /// (Quest) override this with a stricter rule.
  ProviderEvidence identify(PdfTextDocument doc) => canParse(doc)
      ? ProviderEvidence(ProviderStrength.strong, {sourceId})
      : const ProviderEvidence(ProviderStrength.none, {});

  LabParseOutcome parse(PdfTextDocument doc);
}

/// The registered provider formats. Labs v2 dispatch evaluates
/// EVERY format's fingerprint (see [parseLabTextDocument]) — the
/// order of this list no longer decides anything.
const List<LabReportFormat> labReportFormats = [
  LabCorpReportFormat(),
  QuestDiagnosticsReportFormat(),
];

/// Image-only rule thresholds (PARSER-DESIGN §3: "zero or near-zero
/// extractable text runs per page"). TUNE against the two Elation
/// printouts (Feb 16 / Oct 19, 2026): a scanned printout may carry a
/// few stray text chars (a viewer stamp, a page number).
const int kLabTextlessPageMaxChars = 16;

/// Entry point for already-extracted text (tests + router).
LabParseOutcome parseLabTextDocument(PdfTextDocument doc) {
  if (doc.pages.isEmpty) {
    return const LabParseUnrecognized(LabUnrecognizedReason.unreadableFile,
        code: 'EMPTY');
  }
  // §3 detection runs BEFORE any table parsing.
  if (isImageOnlyDocument(doc)) {
    return LabParseNotReadableYet(pageCount: doc.pageCount);
  }
  // Labs v2 provider identification (SPEC §2): every registered
  // format's fingerprint is evaluated. Exactly one strong match
  // parses; two or more strong matches decline as ambiguous (each
  // lab's rules could misread the other's rows); weak evidence and
  // no evidence decline as no-result-table. Registry order and
  // first-match-wins are gone — a Quest-shaped table can satisfy
  // the loose v1 LabCorp header check, so the fingerprints, not
  // the order, decide.
  final strong = <LabReportFormat>[
    for (final format in labReportFormats)
      if (format.identify(doc).isStrong) format,
  ];
  if (strong.length > 1) {
    return const LabParseUnrecognized(
        LabUnrecognizedReason.providerAmbiguous);
  }
  if (strong.length == 1) return strong.single.parse(doc);
  return const LabParseUnrecognized(LabUnrecognizedReason.noResultTable);
}

/// Entry point from raw bytes, through the on-device adapter.
Future<LabParseOutcome> parseLabReportPdf(Uint8List bytes,
    {PdfTextLayerReader? reader}) async {
  final PdfTextDocument doc;
  try {
    doc = await (reader ?? LabsPdfTextLayer.reader).read(bytes);
  } on PdfTextLayerException catch (e) {
    return LabParseUnrecognized(LabUnrecognizedReason.unreadableFile,
        code: e.code);
  } catch (_) {
    return const LabParseUnrecognized(LabUnrecognizedReason.unreadableFile,
        code: 'READ_FAILED');
  }
  return parseLabTextDocument(doc);
}

/// PARSER-DESIGN §3 detection rule: EVERY page is textless (near-zero
/// extractable text). A document where only SOME pages are textless is
/// NOT image-only — it goes through the normal parse and the textless
/// pages are accounted as unreadable (§3 "no silent middle ground").
bool isImageOnlyDocument(PdfTextDocument doc) {
  if (doc.pages.isEmpty) return false;
  return doc.pages.every(_isTextlessPage);
}

bool _isTextlessPage(PdfPageText p) {
  if (p.textCharCount <= kLabTextlessPageMaxChars) return true;
  // TUNED on the two Elation fixtures: a scanned printout whose only
  // text layer is the viewer's footer stamp ("Sent by ... on Feb. 16,
  // 2026", ~75 chars/page, fragment tops scattered y=788-811 on an
  // 842pt page — the bottom 72pt band) is image-only in every way
  // that matters — no result text exists above the stamp.
  if (p.runs.isEmpty) return true;
  // The band is the bottom 72pt or the bottom 22% of the page,
  // whichever is deeper: the Feb 16 printout's last page carries
  // only a signature block ("Added on ... Signed electronically
  // by ...", tops from y=684 on an 842pt page).
  final band = math.max(72.0, p.height * 0.22);
  return p.runs.every((r) => r.y > p.height - band);
}

// ── LabCorp implementation ─────────────────────────────────────────

class LabCorpReportFormat extends LabReportFormat {
  const LabCorpReportFormat();

  @override
  String get sourceId => 'labcorp_pdf';

  @override
  bool canParse(PdfTextDocument doc) {
    for (final page in doc.pages) {
      final bands = _buildBands(page);
      for (var i = 0; i < bands.length; i++) {
        if (_detectColumnHeader(bands, i) != null) return true;
      }
    }
    return false;
  }

  /// Labs v2 fingerprint: the LabCorp table header INCLUDING its
  /// signature "Previous Result and Date" column. The previous
  /// column is what separates LabCorp's layout from the five-column
  /// tables other laboratories print (a Quest header satisfies the
  /// loose v1 check above — test/result/reference anchors all
  /// match — but carries no previous column). canParse stays the
  /// loose v1 check for the parse itself; identification is the
  /// stricter gate that decides whose rules run.
  @override
  ProviderEvidence identify(PdfTextDocument doc) {
    for (final page in doc.pages) {
      final bands = _buildBands(page);
      for (var i = 0; i < bands.length; i++) {
        final cols = _detectColumnHeader(bands, i);
        if (cols != null && cols.anchors.containsKey(_Col.previous)) {
          return const ProviderEvidence(
              ProviderStrength.strong, {'labcorp_table_header'});
        }
      }
    }
    return canParse(doc)
        ? const ProviderEvidence(
            ProviderStrength.weak, {'labcorp_table_header_no_previous'})
        : const ProviderEvidence(ProviderStrength.none, {});
  }

  @override
  LabParseOutcome parse(PdfTextDocument doc) => _LabCorpParse(doc).run();
}

// ── Geometry: bands and cells ──────────────────────────────────────

/// One y-band: runs whose vertical centers fall within tolerance.
class _Band {
  final int page;
  final List<PdfTextRun> runs = [];
  double _centerSum = 0;

  _Band(this.page);

  double get center => runs.isEmpty ? 0 : _centerSum / runs.length;
  double get top => runs.map((r) => r.y).reduce(math.min);
  double get bottom => runs.map((r) => r.y + r.height).reduce(math.max);
  double get lineHeight =>
      runs.map((r) => r.height).reduce((a, b) => a + b) / runs.length;
  double get maxHeight => runs.map((r) => r.height).reduce(math.max);

  void add(PdfTextRun r) {
    runs.add(r);
    _centerSum += r.centerY;
  }

  /// Runs merged into phrases (cells): neighbours whose horizontal gap
  /// is below ~0.8 of the line height are one phrase (word spacing);
  /// wider gaps separate table columns.
  List<_Phrase> get phrases {
    final sorted = List<PdfTextRun>.of(runs)..sort((a, b) => a.x.compareTo(b.x));
    final out = <_Phrase>[];
    for (final r in sorted) {
      if (r.text.trim().isEmpty) continue;
      if (out.isNotEmpty) {
        final last = out.last;
        final gap = r.x - last.right;
        if (gap <= math.max(2.0, r.height * 0.8)) {
          last.add(r);
          continue;
        }
      }
      out.add(_Phrase(r));
    }
    return out;
  }

  String get text => phrases.map((p) => p.text).join('  ');
  bool? get anyBold => runs.any((r) => r.bold == true)
      ? true
      : (runs.every((r) => r.bold == false) ? false : null);
}

class _Phrase {
  final List<PdfTextRun> runs;
  _Phrase(PdfTextRun first) : runs = [first];

  void add(PdfTextRun r) => runs.add(r);
  double get x => runs.first.x;
  double get right => runs.map((r) => r.right).reduce(math.max);
  String get text => runs.map((r) => r.text.trim()).join(' ').trim();
  bool get bold => runs.every((r) => r.bold == true);
}

List<_Band> _buildBands(PdfPageText page) {
  final runs = page.runs.where((r) => r.text.trim().isNotEmpty).toList()
    ..sort((a, b) {
      final c = a.centerY.compareTo(b.centerY);
      return c != 0 ? c : a.x.compareTo(b.x);
    });
  if (runs.isEmpty) return const [];
  final heights = runs.map((r) => r.height).toList()..sort();
  final median = heights[heights.length ~/ 2];
  final tol = math.max(2.0, median * 0.4);
  final bands = <_Band>[];
  for (final r in runs) {
    if (bands.isNotEmpty && (r.centerY - bands.last.center).abs() <= tol) {
      bands.last.add(r);
    } else {
      bands.add(_Band(page.pageNumber)..add(r));
    }
  }
  return bands;
}

// ── Column header detection ────────────────────────────────────────

enum _Col { test, result, flag, previous, units, reference }

class _Columns {
  /// Column → left anchor x, sorted by x when assigning.
  final Map<_Col, double> anchors;

  /// Index of the LAST band belonging to the header (two-line headers
  /// such as "Previous Result" / "and Date").
  final int lastHeaderBand;

  /// y of the header's bottom edge on the page it was found on. A
  /// continuation page WITHOUT its own header reuses these anchors and
  /// skips every band above this y (the repeated patient banner), so
  /// banner text can never be read as a result row.
  final double headerBottomY;

  const _Columns(this.anchors, this.lastHeaderBand, this.headerBottomY);

  /// Column for a phrase starting at [x] (TUNED on labs(feb).pdf):
  /// columns are separated at the MIDPOINTS between header anchors,
  /// and a phrase belongs to the column whose interval contains its
  /// left edge. Printed values sit up to ~19pt left of their header
  /// anchor (Units values at x=454.9 and "mL/min/1.73" at ~445 vs the
  /// header at 464), while the previous column's phrases never start
  /// past its own interval — midpoint boundaries separate the two
  /// cleanly where a fixed slack could not.
  _Col assign(double x) {
    final sorted = anchors.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    var col = sorted.first.key;
    for (var i = 0; i < sorted.length; i++) {
      final boundary = i == 0
          ? double.negativeInfinity
          : (sorted[i - 1].value + sorted[i].value) / 2;
      if (x >= boundary) col = sorted[i].key;
    }
    return col;
  }

  double get resultAnchor => anchors[_Col.result]!;
}

final RegExp _hdrTest = RegExp(r'^tests?\b', caseSensitive: false);

/// Recognizes the LabCorp result-table header at band [i]:
/// "Test(s) | (Current) Result (and Flag) | [Flag] | Previous Result and
/// Date | Units | Reference Interval". Requires test + result and at
/// least one of units / reference interval.
_Columns? _detectColumnHeader(List<_Band> bands, int i) {
  final anchors = <_Col, double>{};
  void classify(_Phrase p) {
    final t = p.text.toLowerCase();
    if (t.contains('previous')) {
      anchors.putIfAbsent(_Col.previous, () => p.x);
    } else if (t.contains('reference') || t == 'interval') {
      anchors.putIfAbsent(_Col.reference, () => p.x);
    } else if (t == 'units' || t == 'unit') {
      anchors.putIfAbsent(_Col.units, () => p.x);
    } else if (t == 'flag') {
      anchors.putIfAbsent(_Col.flag, () => p.x);
    } else if (t.contains('result')) {
      anchors.putIfAbsent(_Col.result, () => p.x);
    } else if (_hdrTest.hasMatch(t)) {
      anchors.putIfAbsent(_Col.test, () => p.x);
    }
  }

  final band = bands[i];
  for (final p in band.phrases) {
    classify(p);
  }
  // The flag sub-column: inside "Current Result and Flag", the word
  // "Flag" itself marks where printed flags sit (labs(feb).pdf:
  // x=256.3, values at x=261-285) — right of the result/previous
  // midpoint, so without this anchor flags fall into Previous.
  for (final r in band.runs) {
    if (r.text.trim().toLowerCase() == 'flag') {
      anchors.putIfAbsent(_Col.flag, () => r.x);
    }
  }
  if (!anchors.containsKey(_Col.test) || !anchors.containsKey(_Col.result)) {
    return null;
  }
  // Two-line header: a following band, tight below, made only of
  // header-continuation words ("and Date", "and Flag", "Interval").
  var last = i;
  if (i + 1 < bands.length) {
    final next = bands[i + 1];
    final tight = next.top - band.bottom < band.lineHeight * 0.9;
    const contWords = {
      'and date', 'and flag', 'interval', 'date', 'flag', 'result',
      'and', 'range',
    };
    final allHeaderish = next.phrases
        .every((p) => contWords.contains(p.text.toLowerCase().trim()));
    if (tight && allHeaderish && next.phrases.isNotEmpty) {
      for (final p in next.phrases) {
        // Only adds a column that the first line did not already
        // anchor (e.g. a separate "Flag" column printed on line 2).
        if (p.text.toLowerCase().trim() == 'flag') {
          anchors.putIfAbsent(_Col.flag, () => p.x);
        }
      }
      last = i + 1;
    }
  }
  if (!anchors.containsKey(_Col.units) &&
      !anchors.containsKey(_Col.reference)) {
    return null;
  }
  return _Columns(anchors, last, bands[last].bottom);
}

// ── Band classification vocabulary ─────────────────────────────────

/// Page furniture skipped silently (not notes, not rows).
final List<RegExp> _furniture = [
  RegExp(r'^page\s+\d+\s+of\s+\d+', caseSensitive: false),
  RegExp(r'date created and stored', caseSensitive: false),
  RegExp(r'^final report', caseSensitive: false),
  RegExp(r'^©|^\(c\)\s*\d{4}', caseSensitive: false),
  RegExp(r'all rights reserved', caseSensitive: false),
  RegExp(r'^patient report\b', caseSensitive: false),
  RegExp(r'contains private and confidential', caseSensitive: false),
  RegExp(r'^patient (name|id|details)\b', caseSensitive: false),
  RegExp(r'^(dob|specimen id|control id|acct #|account number)\b',
      caseSensitive: false),
  // Identifier lines printed mid-page (the final lab-information
  // block): a band carrying one of these labels is furniture wherever
  // it starts.
  RegExp(r'specimen id:', caseSensitive: false),
  RegExp(r'control id:', caseSensitive: false),
  RegExp(r'account number:', caseSensitive: false),
  RegExp(r'alternate patient id:', caseSensitive: false),
  RegExp(r'date (received|reported):', caseSensitive: false),
  RegExp(r'^phone\b', caseSensitive: false),
  // Legend column headings at the end of the report (not panels).
  RegExp(r'^(previous|current) result$', caseSensitive: false),
];

/// Starts of note / comment / interpretation blocks (skipped; counted).
final List<RegExp> _noteStarts = [
  RegExp(r'^comments?\b', caseSensitive: false),
  RegExp(r'^please note\b', caseSensitive: false),
  RegExp(r'^notes?\s*:', caseSensitive: false),
  RegExp(r'^interpretation\b', caseSensitive: false),
  RegExp(r'^reference (range|interval)s?\b', caseSensitive: false),
  RegExp(r'^disclaimer\b', caseSensitive: false),
  RegExp(r'^this test (was|has)\b', caseSensitive: false),
  RegExp(r'^results? (for|of) this test\b', caseSensitive: false),
  RegExp(r'^detection limit\b', caseSensitive: false),
  RegExp(r'^methodology\b', caseSensitive: false),
  RegExp(r'^performing (lab|laboratory|site)', caseSensitive: false),
  RegExp(r'^for inquiries\b', caseSensitive: false),
  RegExp(r'^icon legend\b', caseSensitive: false),
  RegExp(r'^out of reference range\b', caseSensitive: false),
  RegExp(r'^icap\s+nomenclature\b', caseSensitive: false),
  // Performing-site footer: "01  BN  Labcorp Burlington  1447 York Ct…"
  RegExp(r'^0\d\s+[A-Z]{2}\s', caseSensitive: true),
];

/// LabCorp appends performing-site footnote codes to the test name
/// ("Glucose 01", "Vitamin D, 25-Hydroxy 01, 02"). Stripped from the
/// stored analyte name (they identify the lab site, not the analyte).
final RegExp _footnoteTail = RegExp(r'(\s+0\d(\s*,\s*0\d)*)+$');

/// Attached performing-site codes with no separating space, as printed
/// in labs(feb).pdf ("WBC02", "Hemoglobin02", "Vitamin B1202" =
/// "Vitamin B12" + site 02). Only a trailing 0N is stripped, and only
/// when what remains is at least 2 chars — names that legitimately end
/// in digits ("Vitamin B12", "Complement C4", "IgG P93") never match
/// the 0N shape at their own end.
final RegExp _footnoteAttached = RegExp(r'0\d$');

final RegExp _dateMdY = RegExp(r'(\d{1,2})/(\d{1,2})/(\d{4})');

String? _isoFromMdY(String s) {
  final m = _dateMdY.firstMatch(s);
  if (m == null) return null;
  final mo = int.parse(m.group(1)!);
  final d = int.parse(m.group(2)!);
  final y = int.parse(m.group(3)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final dt = DateTime(y, mo, d);
  if (dt.year != y || dt.month != mo || dt.day != d) return null;
  return '${y.toString().padLeft(4, '0')}-'
      '${mo.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
}

// ── Field parsing ──────────────────────────────────────────────────

final RegExp _pureNumeric = RegExp(r'^-?\d+(\.\d+)?$');
final RegExp _groupedNumeric = RegExp(r'^\d{1,3}(,\d{3})+(\.\d+)?$');

/// Numeric form only for a PURELY numeric literal (PARSER-DESIGN §2.3).
/// Thousands-grouped literals ("1,234") count as numeric with the
/// grouping removed; anything with a comparator, ratio, or word does not.
double? labNumericForm(String literal) {
  final t = literal.trim();
  if (_pureNumeric.hasMatch(t)) return double.parse(t);
  if (_groupedNumeric.hasMatch(t)) return double.parse(t.replaceAll(',', ''));
  return null;
}

/// A literal is readable when it is non-empty, carries no replacement
/// or private-use glyphs (the signature of a font without a usable
/// ToUnicode map), no control characters, at least one letter or
/// digit, and is not implausibly long for a result cell.
bool isReadableLabLiteral(String s) {
  final t = s.trim();
  if (t.isEmpty || t.length > 60) return false;
  for (final cu in t.runes) {
    if (cu == 0xFFFD) return false;
    if (cu >= 0xE000 && cu <= 0xF8FF) return false;
    if (cu < 0x20 && cu != 0x09) return false;
  }
  return RegExp(r'[A-Za-z0-9]').hasMatch(t);
}

typedef _ResultSplit = ({String literal, LabFlag? flag});

/// Splits the result cell (plus a separate flag cell, when the layout
/// has one) into the literal and the lab's printed flag. A flag is
/// taken ONLY from a recognized marker in the flag position — the
/// trailing token(s) of a combined "Current Result and Flag" cell, or
/// the whole separate flag cell. Single-letter markers (H/L/A/C) are
/// accepted in a combined cell only after a numeric literal, so a
/// textual result is never truncated into a guessed flag.
_ResultSplit? _splitResult(String resultCell, String flagCell) {
  var literal = resultCell.trim().replaceAll(RegExp(r'\s+'), ' ');
  LabFlag? flag;
  final sepFlag = flagCell.trim();
  if (sepFlag.isNotEmpty) {
    flag = LabFlag.fromPrinted(sepFlag);
    if (flag == null) return null; // unknown text in the flag column
  } else if (literal.contains(' ')) {
    final tokens = literal.split(' ');
    // Two-word markers first ("Critical High").
    if (tokens.length >= 3) {
      final two = '${tokens[tokens.length - 2]} ${tokens.last}';
      final f2 = LabFlag.fromPrinted(two);
      if (f2 != null) {
        flag = f2;
        literal = tokens.sublist(0, tokens.length - 2).join(' ');
      }
    }
    if (flag == null) {
      final lastTok = tokens.last;
      final f1 = LabFlag.fromPrinted(lastTok);
      final head = tokens.sublist(0, tokens.length - 1).join(' ');
      final singleLetter = lastTok.length <= 2;
      final headNumericish = RegExp(r'^[<>]?=?\s*-?[\d.,:]+$').hasMatch(head);
      if (f1 != null && (!singleLetter || headNumericish)) {
        flag = f1;
        literal = head;
      }
    }
  }
  if (!isReadableLabLiteral(literal)) return null;
  return (literal: literal, flag: flag);
}

typedef _Previous = ({String literal, String date});

/// "21.0  09/24/2025" → ("21.0", "2025-09-24"). Null when the cell is
/// present but does not read as (value, date).
_Previous? _splitPrevious(String cell) {
  final t = cell.trim().replaceAll(RegExp(r'\s+'), ' ');
  final m = RegExp(r'^(.*?)\s*(\d{1,2}/\d{1,2}/\d{4})$').firstMatch(t);
  if (m == null) return null;
  final lit = m.group(1)!.trim();
  final iso = _isoFromMdY(m.group(2)!);
  if (iso == null || !isReadableLabLiteral(lit)) return null;
  return (literal: lit, date: iso);
}

String _cleanAnalyte(String s) {
  var out = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  out = out.replaceAll(_footnoteTail, '').trim();
  // Attached code, possibly after a spaced one ("... A, 01" handled
  // above; "WBC02" here). Strip repeatedly for stacked codes.
  while (out.length > 3 && _footnoteAttached.hasMatch(out)) {
    out = out.substring(0, out.length - 2).trim();
    out = out.replaceAll(_footnoteTail, '').trim();
  }
  return out;
}

/// Panel names get the same footnote cleaning, plus the continuation
/// marker LabCorp appends when a panel spans pages ("(Cont.)").
String _cleanPanelName(String s) {
  var out = _cleanAnalyte(s);
  out = out.replaceAll(RegExp(r'\s*\(cont\.\)\s*$', caseSensitive: false), '').trim();
  return out;
}

String _cap(String s, int n) => s.length <= n ? s : '${s.substring(0, n)}…';

// ── The parse ──────────────────────────────────────────────────────

/// A row under construction (continuation bands append to it).
class _RawRow {
  final int page;
  final String panel;
  final StringBuffer test = StringBuffer();
  final StringBuffer result = StringBuffer();
  final StringBuffer flag = StringBuffer();
  final StringBuffer previous = StringBuffer();
  final StringBuffer units = StringBuffer();
  final List<String> referenceLines = [];
  double bottom;

  _RawRow(this.page, this.panel, this.bottom);

  void appendCells(Map<_Col, String> cells) {
    void add(StringBuffer b, String? v) {
      if (v == null || v.isEmpty) return;
      if (b.isNotEmpty) b.write(' ');
      b.write(v);
    }

    add(test, cells[_Col.test]);
    add(result, cells[_Col.result]);
    add(flag, cells[_Col.flag]);
    add(previous, cells[_Col.previous]);
    add(units, cells[_Col.units]);
    final ref = cells[_Col.reference];
    if (ref != null && ref.isNotEmpty) referenceLines.add(ref);
  }

  String get visible => [
        test.toString(),
        result.toString(),
        flag.toString(),
        previous.toString(),
        units.toString(),
        referenceLines.join(' '),
      ].where((s) => s.trim().isNotEmpty).join('  ');
}

enum _Last { none, header, row, note, panel }

class _LabCorpParse {
  final PdfTextDocument doc;
  _LabCorpParse(this.doc);

  final List<LabResultRow> _rows = [];
  final List<LabUnreadableRow> _unreadable = [];
  final List<String> _panelOrder = [];
  int _noteBlocks = 0;

  String _panel = '';
  _RawRow? _open;
  // A test-only band held back one band: it may be the first line
  // of a wrapped analyte name. If the next band carries data, it
  // was the NEXT row's name line (SARS-CoV-2 Semi-Quant IgG Ab,
  // CMV Ab, Immunoglobulin Qn, Anti-Centromere Ab, Rheumatoid
  // Factor in the Feb fixture); if not, it wraps the row above.
  String? _pendingName;
  _RawRow? _pendingForRow;
  _Last _last = _Last.none;
  double _lastBottom = 0;
  int _rowOrder = 0;

  LabParseOutcome run() {
    _Columns? columns;
    final header = _HeaderFields();

    for (final page in doc.pages) {
      if (_isTextlessPage(page)) {
        _closeRow();
        _unreadable.add(LabUnreadableRow(
          page: page.pageNumber,
          label: 'Page ${page.pageNumber}',
          visibleText: '',
          reason: LabUnreadableReason.pageWithoutText,
        ));
        continue;
      }
      final bands = _buildBands(page);
      // Sequential consumption (TUNED on labs(feb).pdf): a panel's
      // title band sits ABOVE its own repeated column header, and a
      // page can hold several panel blocks, so bands are consumed in
      // order — a detected header re-anchors and consumption resumes
      // right after it; bands before the first header of the document
      // feed the header-field scan; the repeated patient banner at
      // the top of every later page (top <= 85pt) is skipped.
      var scannedPreHeader = false;
      for (var i = 0; i < bands.length; i++) {
        final c = _detectColumnHeader(bands, i);
        if (c != null) {
          if (!scannedPreHeader &&
              (page.pageNumber == doc.pages.first.pageNumber ||
                  !header.complete)) {
            header.scan(bands.sublist(0, i));
            scannedPreHeader = true;
          }
          _closeRow();
          columns = c;
          _last = _Last.header;
          _lastBottom = bands[c.lastHeaderBand].bottom;
          i = c.lastHeaderBand;
          continue;
        }
        if (columns == null) {
          // Pre-table text (banner/intro) — except a panel title:
          // the first panel's title band sits ABOVE the first column
          // header (labs(feb).pdf p1: "NK and Activated T
          // Cells/IL2r" at y=214, header at y=235).
          final b = bands[i];
          if (b.top > 85 && b.phrases.isNotEmpty) {
            final firstX = b.runs.map((r) => r.x).reduce((a, c) => a < c ? a : c);
            final testOnly = b.phrases.every((ph) => ph.x < 185);
            if (testOnly && (firstX < 28 || b.maxHeight >= 9.8)) {
              _openPanel(b.text);
              _last = _Last.panel;
              _lastBottom = b.bottom;
            }
          }
          continue;
        }
        if (page.pageNumber != doc.pages.first.pageNumber &&
            bands[i].top <= 85) {
          continue; // repeated patient banner
        }
        _consume(bands[i], columns);
      }
      if (columns == null) {
        // Text before the first table (cover page): header fields only.
        header.scan(bands);
      }
      _closeRow();
    }

    if (columns == null) {
      return const LabParseUnrecognized(LabUnrecognizedReason.noResultTable);
    }
    if (header.drawDate == null) {
      return const LabParseUnrecognized(LabUnrecognizedReason.noDrawDate);
    }
    // Panel count is a parse OUTPUT: only panels that own at least one
    // imported row count. Header-like lines that never own a row (a
    // banner fragment, a panel whose every row was unreadable) do not.
    final panels = <String>[];
    for (final p in _panelOrder) {
      if (_rows.any((r) => r.panelName == p) && !panels.contains(p)) {
        panels.add(p);
      }
    }
    return LabParseReadable(
      report: LabReportDraft(
        drawDate: header.drawDate!,
        reportedDate: header.reportedDate,
        orderingClinician: header.clinician,
        source: 'labcorp_pdf',
        panels: panels,
        results: List.unmodifiable(_rows),
      ),
      unreadable: List.unmodifiable(_unreadable),
      skippedNoteBlocks: _noteBlocks,
      pageCount: doc.pageCount,
    );
  }

  bool _tightAfterLast(_Band b) =>
      b.top - _lastBottom < b.lineHeight * 0.6;

  void _consume(_Band band, _Columns cols) {
    final text = band.text.trim();
    if (text.isEmpty) return;
    if (_furniture.any((r) => r.hasMatch(text))) return;

    // Note blocks: an explicit start marker, or a continuation of a
    // note already open (prose flowing on tight lines).
    if (_noteStarts.any((r) => r.hasMatch(text))) {
      _closeRow();
      if (_last != _Last.note) _noteBlocks++;
      _last = _Last.note;
      _lastBottom = band.bottom;
      return;
    }

    final cells = <_Col, String>{};
    double? testRight;
    for (final p in band.phrases) {
      final col = cols.assign(p.x);
      cells.update(col, (v) => '$v ${p.text}', ifAbsent: () => p.text);
      if (col == _Col.test) testRight = math.max(testRight ?? 0, p.right);
    }
    final hasTest = (cells[_Col.test] ?? '').isNotEmpty;
    final dataCols = cells.keys.where((c) => c != _Col.test).toSet();

    final firstX0 = band.runs.map((r) => r.x).reduce((a, b) => a < b ? a : b);
    if (_last == _Last.note && _tightAfterLast(band) &&
        firstX0 >= 28 && band.maxHeight < 9.8 &&
        !(hasTest && dataCols.contains(_Col.result))) {
      // Prose continuing the open note (not a result row).
      _lastBottom = band.bottom;
      return;
    }

    if (hasTest && dataCols.isNotEmpty) {
      // Prose that spans the table (interpretation paragraphs,
      // numbered references) can drop fragments into data columns;
      // it is a note block, never a row.
      if (_looksLikeProse(band, cells)) {
        _closeRow();
        if (_last != _Last.note) _noteBlocks++;
        _last = _Last.note;
        _lastBottom = band.bottom;
        return;
      }
      // A result-row candidate. A held-back name line prefixes it.
      if (_pendingName != null) {
        cells[_Col.test] = '${_pendingName!} ${cells[_Col.test] ?? ''}'.trim();
        _pendingName = null;
        _pendingForRow = null;
      }
      _closeRow();
      _open = _RawRow(band.page, _panel, band.bottom)..appendCells(cells);
      _last = _Last.row;
      _lastBottom = band.bottom;
      return;
    }

    if (hasTest && dataCols.isEmpty) {
      // Test-column-only band: wrapped analyte name, wrapped panel
      // name, panel header, or prose (a note without a start marker).
      final spansIntoData = (testRight ?? 0) > cols.resultAnchor + 4;
      if (spansIntoData) {
        // Long prose running across the table: a note.
        _closeRow();
        if (_last != _Last.note) _noteBlocks++;
        _last = _Last.note;
        _lastBottom = band.bottom;
        return;
      }
      final bold = band.anyBold;
      final tight = _tightAfterLast(band);
      final firstX = band.runs
          .map((r) => r.x)
          .reduce((a, b) => a < b ? a : b);
      if (firstX < 28) {
        // Margin title (TUNED on labs(feb).pdf): panel titles start
        // at the page margin (x≈18) while analyte cells start at
        // x≈36. Titles print big (NK, Lyme) or at row height
        // ("FSH and LH"); both are titles. Prose also starts at the
        // margin, but prose spans into data columns and never
        // reaches this test-only branch.
        _closeRow();
        _openPanel(cells[_Col.test]!);
        _last = _Last.panel;
        _lastBottom = band.bottom;
        return;
      }
      // Big-face band (panel titles ~10.6–11.3pt vs rows ~7.8–8.4pt):
      // a new panel, never a wrapped analyte line.
      if (band.maxHeight >= 9.8 || bold == true) {
        _closeRow();
        _openPanel(cells[_Col.test]!);
        _last = _Last.panel;
        _lastBottom = band.bottom;
        return;
      }
      if (_pendingName != null && tight) {
        // Third line of a wrapped name: extend the held-back text.
        _pendingName = '$_pendingName ${cells[_Col.test]}';
        _lastBottom = band.bottom;
        return;
      }
      if (_last == _Last.row && tight && bold != true && _open != null) {
        // Could wrap the open row OR be the next row's name line;
        // decide when the next band lands (see _closeRow flush).
        _pendingName = cells[_Col.test];
        _pendingForRow = _open;
        _lastBottom = band.bottom;
        return;
      }
      if ((_last == _Last.header || _last == _Last.panel) && tight) {
        // First row's name line at a block start.
        _pendingName = cells[_Col.test];
        _pendingForRow = null;
        _lastBottom = band.bottom;
        return;
      }
      if (_last == _Last.note &&
          tight &&
          (cells[_Col.test]?.length ?? 99) <= 40 &&
          !(cells[_Col.test]?.contains('.') ?? true) &&
          !RegExp(r'\d').hasMatch(cells[_Col.test] ?? '')) {
        // Short fragment after a note block: a wrapped name line
        // ("Anti-Centromere Ab by" after the ANA note lines).
        _pendingName = cells[_Col.test];
        _pendingForRow = null;
        _lastBottom = band.bottom;
        return;
      }
      if (_last == _Last.panel && tight) {
        // Wrapped panel name.
        _renamePanel('$_panel ${cells[_Col.test]}');
        _lastBottom = band.bottom;
        return;
      }
      // Row-height, not tight under a row or a panel: a prose line
      // with no note marker (interpretation text). Count it as a
      // note block rather than inventing a panel from it.
      _closeRow();
      if (_last != _Last.note) _noteBlocks++;
      _last = _Last.note;
      _lastBottom = band.bottom;
      return;
    }

    // No test cell: data-column text only.
    if (_last == _Last.row && _open != null && _tightAfterLast(band)) {
      // Two-line reference interval / wrapped units / previous date
      // — SHORT fragments in at most two columns. Anything longer or
      // wider is prose printed beside/under the row (labs(feb).pdf
      // prints panel notes in two columns under SARS-CoV-2, Vitamin
      // D and Testosterone rows) and must not pollute the row.
      final wide = cells.keys.length > 2 || text.length > 40;
      // Scale-legend fragments ("Negative <1:80") print in the
      // units/reference zone under qualitative rows; not row
      // continuations.
      final legend = cells.values.any((v) => RegExp(
            r'^(negative|borderline|positive|weak|moderate|strong)\b',
            caseSensitive: false,
          ).hasMatch(v.trim()));
      if (!wide && !legend) {
        _open!.appendCells(cells);
        _open!.bottom = band.bottom;
        _lastBottom = band.bottom;
        return;
      }
      _closeRow();
      if (_last != _Last.note) _noteBlocks++;
      _last = _Last.note;
      _lastBottom = band.bottom;
      return;
    }
    _closeRow();
    if (cells.values.any((v) => RegExp(
          r'^(negative|borderline|positive|weak|moderate|strong)\b',
          caseSensitive: false,
        ).hasMatch(v.trim()))) {
      if (_last != _Last.note) _noteBlocks++;
      _last = _Last.note;
      _lastBottom = band.bottom;
      return;
    }
    // Sentence-length prose (interpretation paragraphs printed from
    // the result column rightward) is a note block. Short data-like
    // fragments stay named unreadable orphans (B2).
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words >= 6 || text.length > 50) {
      if (_last != _Last.note) _noteBlocks++;
      _last = _Last.note;
      _lastBottom = band.bottom;
      return;
    }
    _unreadable.add(LabUnreadableRow(
      page: band.page,
      label: _cap(text, 60),
      visibleText: text,
      reason: LabUnreadableReason.orphanCells,
    ));
    _last = _Last.none;
    _lastBottom = band.bottom;
  }

  /// Prose detection for row candidates (TUNED on labs(feb).pdf).
  bool _looksLikeProse(_Band band, Map<_Col, String> cells) {
    final test = (cells[_Col.test] ?? '').trim();
    final result = (cells[_Col.result] ?? '').trim();
    final text = band.text.trim();
    if (text.length > 105) return true;
    // Numbered reference citations ("1. IOM ...", "2. Holick ...").
    if (RegExp(r'^\d+\.\s').hasMatch(test)) return true;
    final testWords = test.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    final resultWords =
        result.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    // A long analyte-side phrase with a multi-word, digit-free
    // "result" is a sentence, not a result (SARS-CoV-2 interpretation
    // first line: "...spike protein," / "including the").
    if (testWords >= 5 &&
        resultWords >= 2 &&
        !RegExp(r'\d').hasMatch(result) &&
        !const {'positive', 'negative', 'absent', 'present'}
            .contains(result.split(' ').first.toLowerCase())) {
      return true;
    }
    // No result at all under a long test phrase: prose or a wrapped
    // heading, accounted as a note — a real row with a missing result
    // has a short analyte name (B2 fixtures cover that case).
    if (result.isEmpty && testWords >= 5) return true;
    return false;
  }

  void _openPanel(String name) {
    _pendingName = null;
    _pendingForRow = null;
    final cleaned = _cleanPanelName(name);
    // A "(Cont.)" header for the panel already open is the SAME
    // panel continuing across a page break, not a new panel.
    if (cleaned == _panel && _panel.isNotEmpty) return;
    _panel = cleaned;
    if (!_panelOrder.contains(_panel)) _panelOrder.add(_panel);
  }

  void _renamePanel(String name) {
    final idx = _panelOrder.indexOf(_panel);
    _panel = _cleanPanelName(name);
    if (idx >= 0) _panelOrder[idx] = _panel;
  }

  /// Finalizes the open row: parse fields → a stored row, or an
  /// unreadable entry. Never both, never neither.
  void _closeRow() {
    // A held-back name line with no following data band was a wrap
    // of the row being closed.
    if (_pendingName != null &&
        _pendingForRow != null &&
        identical(_pendingForRow, _open)) {
      _open!.appendCells({_Col.test: _pendingName!});
    }
    _pendingName = null;
    _pendingForRow = null;
    final raw = _open;
    _open = null;
    if (raw == null) return;
    final analyte = _cleanAnalyte(raw.test.toString());
    final label = analyte.isNotEmpty ? _cap(analyte, 60) : _cap(raw.visible, 60);

    LabUnreadableRow bad(LabUnreadableReason why) => LabUnreadableRow(
          page: raw.page,
          label: label,
          visibleText: raw.visible,
          reason: why,
        );

    if (analyte.isEmpty || !isReadableLabLiteral(analyte)) {
      _unreadable.add(bad(LabUnreadableReason.orphanCells));
      return;
    }
    final resultCell = raw.result.toString().trim();
    if (resultCell.isEmpty) {
      _unreadable.add(bad(LabUnreadableReason.missingResult));
      return;
    }
    final split = _splitResult(resultCell, raw.flag.toString());
    if (split == null) {
      _unreadable.add(bad(LabUnreadableReason.unreadableResult));
      return;
    }
    _Previous? prev;
    final prevCell = raw.previous.toString().trim();
    if (prevCell.isNotEmpty) {
      prev = _splitPrevious(prevCell);
      if (prev == null) {
        // TUNED on labs(feb).pdf: the Previous column region also
        // catches legend/note text printed beside a row (EBV legend
        // wording, "**Please note" flags). A cell with NO date-shaped
        // token is not a previous result at all — it is ignored. A
        // cell that carries a date-shaped token which does not parse
        // IS a malformed previous (D-e strict): the row is excluded.
        if (RegExp(r'\d{1,2}/\d{1,2}/\d{2,4}').hasMatch(prevCell)) {
          _unreadable.add(bad(LabUnreadableReason.unreadablePrevious));
          return;
        }
        prev = null;
      }
    }
    // Single-test orders may print no separate panel header: the
    // analyte then names its own panel (MAPPING doc, "panel fallback").
    final panel = raw.panel.isNotEmpty ? raw.panel : analyte;
    if (!_panelOrder.contains(panel)) _panelOrder.add(panel);
    _rows.add(LabResultRow(
      panelName: panel,
      analyteName: analyte,
      resultLiteral: split.literal,
      resultNumeric: labNumericForm(split.literal),
      flag: split.flag,
      units: raw.units.toString().replaceAll(RegExp(r'\s+'), ' ').trim(),
      referenceInterval: raw.referenceLines
          .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
          .where((l) => l.isNotEmpty)
          .join('\n'),
      prevResultLiteral: prev?.literal,
      prevResultDate: prev?.date,
      rowOrder: _rowOrder++,
    ));
  }
}

// ── Header block (PARSER-DESIGN §2.5) ──────────────────────────────

class _HeaderFields {
  String? drawDate;
  String? reportedDate;
  String? clinician;

  bool get complete =>
      drawDate != null && reportedDate != null && clinician != null;

  static const _drawLabels = ['date collected', 'collection date', 'collected'];
  static const _reportedLabels = ['date reported', 'report date', 'reported'];
  static const _clinicianLabels = [
    'ordering physician',
    'ordering provider',
    'physician name',
    'ordered by',
  ];

  /// Scans the bands above a page's result table for label/value pairs
  /// printed either inline ("Date Collected: 02/04/2026 0000 Local"),
  /// label-then-value on one band, or label-above-value (LabCorp's
  /// header grid).
  void scan(List<_Band> bands) {
    drawDate ??= _date(_valueFor(bands, _drawLabels));
    reportedDate ??= _date(_valueFor(bands, _reportedLabels));
    clinician ??= _clinician(_valueFor(bands, _clinicianLabels));
  }

  static String? _date(String? v) => v == null ? null : _isoFromMdY(v);

  static String? _clinician(String? v) {
    if (v == null) return null;
    final t = v.replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'^[:\s]+'), '').trim();
    if (t.isEmpty || !RegExp(r'[A-Za-z]').hasMatch(t)) return null;
    return _cap(t, 80);
  }

  static String? _valueFor(List<_Band> bands, List<String> labels) {
    for (final label in labels) {
      for (var bi = 0; bi < bands.length; bi++) {
        final phrases = bands[bi].phrases;
        for (var pi = 0; pi < phrases.length; pi++) {
          final p = phrases[pi];
          final lower = p.text.toLowerCase();
          final at = lower.indexOf(label);
          if (at < 0) continue;
          // Inline value after the label.
          final rest = p.text
              .substring(at + label.length)
              .replaceAll(RegExp(r'^[\s:#]+'), '')
              .trim();
          if (rest.isNotEmpty) return rest;
          // Next phrase on the same band.
          if (pi + 1 < phrases.length) return phrases[pi + 1].text;
          // Label above value: the phrase on the next band whose x
          // range overlaps the label's.
          if (bi + 1 < bands.length) {
            _Phrase? best;
            for (final q in bands[bi + 1].phrases) {
              final overlaps = q.x < p.right + 4 && q.right > p.x - 4;
              if (overlaps && (best == null ||
                  (q.x - p.x).abs() < (best.x - p.x).abs())) {
                best = q;
              }
            }
            if (best != null) return best.text;
          }
        }
      }
    }
    return null;
  }
}
