import 'dart:math' as math;

import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';

/// Labs v2 — Quest Diagnostics native-text patient-report parser.
///
/// Implements SPEC §3 of ~/workspace/build-labs-v2 against
/// FORMAT-EVIDENCE.md ONLY (three published Quest sample reports):
///
///   * header blocks (Patient / Specimen / Client Information,
///     Ordering Physician, Report Status) — COLLECTED: is the draw
///     date, REPORTED: the reported date;
///   * the five-column results table — Test Name | Result | Flag |
///     Reference Range | Lab — anchored per page on the header row;
///   * flags printed as WORDS (NORMAL / HIGH / LOW), normalized
///     from the lab's own print, never derived from a value;
///   * units printed INSIDE the reference-range text, split at the
///     evidenced boundary by [questRangeSplit];
///   * panel title lines, note lines, and page furniture (repeated
///     header blocks, CLIENT SERVICES footer, PERFORMING SITE
///     blocks) accounted exactly as the LabCorp parser accounts
///     its own: notes counted, furniture silent, unreadable rows
///     named and excluded, never guessed.
///
/// LEGAL (A2/A4): this file never compares a value to a range,
/// never produces a flag the lab did not print, never logs, and
/// never puts document text into an exception.

// ── Identification (SPEC §2) ───────────────────────────────────────

final RegExp _questBrandText =
    RegExp(r'quest\s+diagnostics', caseSensitive: false);
final RegExp _questBrandFooter = RegExp(r'1-866-myquest', caseSensitive: false);
final RegExp _questTrademark =
    RegExp(r'quest,\s+quest diagnostics, the associated logo',
        caseSensitive: false);

bool _questBrandIn(PdfTextDocument doc) {
  for (final page in doc.pages) {
    final text = page.runs.map((r) => r.text).join(' ');
    if (_questBrandText.hasMatch(text) ||
        _questBrandFooter.hasMatch(text) ||
        _questTrademark.hasMatch(text)) {
      return true;
    }
  }
  return false;
}

bool _questHeaderIn(PdfTextDocument doc) {
  for (final page in doc.pages) {
    final bands = _qBuildBands(page);
    for (var i = 0; i < bands.length; i++) {
      if (_detectQuestHeader(bands, i) != null) return true;
    }
  }
  return false;
}

class QuestDiagnosticsReportFormat extends LabReportFormat {
  const QuestDiagnosticsReportFormat();

  @override
  String get sourceId => 'quest_pdf';

  /// The strong fingerprint (SPEC §2): Quest BRAND evidence AND
  /// the Quest table structure. Either alone is weak and never
  /// dispatches — other laboratories print similar five-column
  /// tables, and Quest branding can wrap a different table (a
  /// portal re-print) that these rules do not describe.
  @override
  ProviderEvidence identify(PdfTextDocument doc) {
    final brand = _questBrandIn(doc);
    final header = _questHeaderIn(doc);
    if (brand && header) {
      return const ProviderEvidence(
          ProviderStrength.strong, {'quest_brand', 'quest_table_header'});
    }
    if (header) {
      return const ProviderEvidence(
          ProviderStrength.weak, {'quest_table_header'});
    }
    if (brand) {
      return const ProviderEvidence(ProviderStrength.weak, {'quest_brand'});
    }
    return const ProviderEvidence(ProviderStrength.none, {});
  }

  @override
  bool canParse(PdfTextDocument doc) => identify(doc).isStrong;

  @override
  LabParseOutcome parse(PdfTextDocument doc) => _QuestParse(doc).run();
}

// ── Geometry: bands and cells (mirrors the LabCorp machinery) ─────

class _QBand {
  final int page;
  final List<PdfTextRun> runs = [];
  double _centerSum = 0;

  _QBand(this.page);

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

  List<_QPhrase> get phrases {
    final sorted = List<PdfTextRun>.of(runs)..sort((a, b) => a.x.compareTo(b.x));
    final out = <_QPhrase>[];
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
      out.add(_QPhrase(r));
    }
    return out;
  }

  String get text => phrases.map((p) => p.text).join('  ');
  bool? get anyBold => runs.any((r) => r.bold == true)
      ? true
      : (runs.every((r) => r.bold == false) ? false : null);
}

class _QPhrase {
  final List<PdfTextRun> runs;
  _QPhrase(PdfTextRun first) : runs = [first];

  void add(PdfTextRun r) => runs.add(r);
  double get x => runs.first.x;
  double get right => runs.map((r) => r.right).reduce(math.max);
  String get text => runs.map((r) => r.text.trim()).join(' ').trim();
}

List<_QBand> _qBuildBands(PdfPageText page) {
  final runs = page.runs.where((r) => r.text.trim().isNotEmpty).toList()
    ..sort((a, b) {
      final c = a.centerY.compareTo(b.centerY);
      return c != 0 ? c : a.x.compareTo(b.x);
    });
  if (runs.isEmpty) return const [];
  final heights = runs.map((r) => r.height).toList()..sort();
  final median = heights[heights.length ~/ 2];
  final tol = math.max(2.0, median * 0.4);
  final bands = <_QBand>[];
  for (final r in runs) {
    if (bands.isNotEmpty && (r.centerY - bands.last.center).abs() <= tol) {
      bands.last.add(r);
    } else {
      bands.add(_QBand(page.pageNumber)..add(r));
    }
  }
  return bands;
}

// ── Column header detection ────────────────────────────────────────

enum _QCol { test, result, flag, reference, lab }

class _QColumns {
  final Map<_QCol, double> anchors;
  final int headerBandIndex;
  final double headerBottomY;

  const _QColumns(this.anchors, this.headerBandIndex, this.headerBottomY);

  /// Midpoint-boundary assignment, as the LabCorp parser assigns.
  _QCol assign(double x) {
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

  double get resultAnchor => anchors[_QCol.result]!;
}

/// Recognizes the Quest header row at band [i]: "Test Name |
/// Result | Flag | Reference Range | Lab" (FORMAT-EVIDENCE). The
/// discriminating anchors are the "Test Name" phrase, the
/// "Reference Range" phrase, and the trailing "Lab" column — a
/// LabCorp header has none of the three in this shape.
_QColumns? _detectQuestHeader(List<_QBand> bands, int i) {
  final anchors = <_QCol, double>{};
  for (final p in bands[i].phrases) {
    final t = p.text.toLowerCase();
    if (t.contains('test name')) {
      anchors.putIfAbsent(_QCol.test, () => p.x);
    } else if (t == 'result') {
      anchors.putIfAbsent(_QCol.result, () => p.x);
    } else if (t == 'flag') {
      anchors.putIfAbsent(_QCol.flag, () => p.x);
    } else if (t.contains('reference')) {
      anchors.putIfAbsent(_QCol.reference, () => p.x);
    } else if (t == 'lab') {
      anchors.putIfAbsent(_QCol.lab, () => p.x);
    }
  }
  if (!anchors.containsKey(_QCol.test) ||
      !anchors.containsKey(_QCol.result) ||
      !anchors.containsKey(_QCol.reference) ||
      !anchors.containsKey(_QCol.lab)) {
    return null;
  }
  return _QColumns(anchors, i, bands[i].bottom);
}

// ── Range / units split (SPEC §3, ACCEPTANCE Q4) ───────────────────

/// Quest prints the units inside the Reference Range text
/// ("65-99 mg/dL"). The split is a boundary rule, never a
/// reformat: the interval keeps its printed characters exactly;
/// only the trailing units move to their own field.
({String interval, String units}) questRangeSplit(String cell) {
  var t = cell.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty) return (interval: '', units: '');
  var calc = false;
  if (t.toLowerCase().endsWith('(calc)')) {
    calc = true;
    t = t.substring(0, t.length - '(calc)'.length).trim();
  }
  final suffix = calc ? ' (calc)' : '';
  if (!RegExp(r'\d').hasMatch(t)) {
    // A units-only cell (Estradiol's phase-range rows print just
    // "pg/mL" in the range column; the ranges live in a note block
    // that is never attached to the row). Only a single short
    // token qualifies; a qualitative range word ("Negative") or
    // any multi-word text stays whole as the interval.
    const qualitative = {'negative', 'positive', 'non-reactive', 'reactive'};
    final singleToken = !t.contains(' ') && t.length <= 16;
    if (singleToken && !qualitative.contains(t.toLowerCase())) {
      return (interval: calc ? t + suffix : '', units: calc ? '' : t);
    }
    return (interval: t + suffix, units: '');
  }
  // Comparator?, number, optional "- number", then the units.
  final m = RegExp(
          r'^(< OR =|> OR =|<=|>=|<|>|≤|≥)?\s*[+-]?\d+(?:\.\d+)?'
          r'(?:\s*-\s*[+-]?\d+(?:\.\d+)?)?')
      .firstMatch(t);
  if (m == null) {
    // No numeric-range shape: keep the whole printed text as the
    // interval, units empty — the print is preserved, never split
    // by a guess.
    return (interval: t + suffix, units: '');
  }
  final rangePart = t.substring(0, m.end).trim();
  final rest = t.substring(m.end).trim();
  return (interval: rangePart + suffix, units: rest);
}

// ── Band classification vocabulary ─────────────────────────────────

/// Page furniture skipped silently (FORMAT-EVIDENCE: repeated
/// header blocks, footers, status lines). The information-block
/// labels print three-across on shared bands, so they match as
/// CONTAINS patterns; the specimen/patient field labels never
/// appear inside a result row, so a band carrying one is furniture
/// wherever it starts (the LabCorp furniture list works the same
/// way for its identifier lines).
final List<RegExp> _qFurniture = [
  RegExp(r'^page\s+\d+\s+of\s+\d+', caseSensitive: false),
  RegExp(r'client services', caseSensitive: false),
  RegExp(r'trademarks of quest', caseSensitive: false),
  RegExp(r'^report status', caseSensitive: false),
  RegExp(r'patient information', caseSensitive: false),
  RegExp(r'specimen information', caseSensitive: false),
  RegExp(r'client information', caseSensitive: false),
  RegExp(r'ordering physician', caseSensitive: false),
  RegExp(r'quest diagnostics incorporated', caseSensitive: false),
  RegExp(r'^©|^\(c\)\s*\d{4}', caseSensitive: false),
  RegExp(r'\b(dob|age|gender|fasting)\s*:', caseSensitive: false),
  RegExp(r'\b(specimen|requisition|lab ref no)\s*:', caseSensitive: false),
  RegExp(r'\b(collected|received|reported)\s*:', caseSensitive: false),
  RegExp(r'\bpatient id\s*:', caseSensitive: false),
];

/// Note / comment block starts (skipped; counted).
final List<RegExp> _qNoteStarts = [
  RegExp(r'^reference range\b', caseSensitive: false),
  RegExp(r'^fasting reference', caseSensitive: false),
  RegExp(r'^this test was developed', caseSensitive: false),
  RegExp(r'^for additional information', caseSensitive: false),
  RegExp(r'^not reported\b', caseSensitive: false),
  RegExp(r'^interpretation\b', caseSensitive: false),
  RegExp(r'^methodology\b', caseSensitive: false),
  RegExp(r'^comments?\b', caseSensitive: false),
  RegExp(r'^please note\b', caseSensitive: false),
];

/// A wide flag word ("CRITICAL HIGH") can bridge the gap to the
/// range column, so the text layer merges flag + range into ONE
/// phrase assigned to the flag column by its left edge. When the
/// flag cell starts with a known flag form and the remainder reads
/// as a range (starts with a digit or comparator), split them back
/// apart — the boundary is the flag vocabulary, never a guess.
void _splitMergedFlag(Map<_QCol, String> cells) {
  final f = cells[_QCol.flag];
  if (f == null || !f.contains(' ')) return;
  const forms = [
    'CRITICAL HIGH',
    'CRITICAL LOW',
    'ABNORMAL',
    'NORMAL',
    'HIGH',
    'LOW',
    'HH',
    'LL',
  ];
  final upper = f.toUpperCase();
  for (final form in forms) {
    if (upper.startsWith('$form ')) {
      final rest = f.substring(form.length).trim();
      if (RegExp(r'^[\d<>≤≥]').hasMatch(rest)) {
        cells[_QCol.flag] = f.substring(0, form.length);
        final ref = cells[_QCol.reference];
        cells[_QCol.reference] = ref == null ? rest : '$rest $ref';
      }
      return;
    }
  }
}

final RegExp _qDateMdY = RegExp(r'(\d{1,2})/(\d{1,2})/(\d{4})');

String? _qIsoFromMdY(String s) {
  final m = _qDateMdY.firstMatch(s);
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

String _qCap(String s, int n) => s.length <= n ? s : '${s.substring(0, n)}…';

// ── The parse ──────────────────────────────────────────────────────

class _QRawRow {
  final int page;
  final String panel;
  final StringBuffer test = StringBuffer();
  final StringBuffer result = StringBuffer();
  final StringBuffer flag = StringBuffer();
  final List<String> referenceLines = [];
  double bottom;

  _QRawRow(this.page, this.panel, this.bottom);

  void appendCells(Map<_QCol, String> cells) {
    void add(StringBuffer b, String? v) {
      if (v == null || v.isEmpty) return;
      if (b.isNotEmpty) b.write(' ');
      b.write(v);
    }

    add(test, cells[_QCol.test]);
    add(result, cells[_QCol.result]);
    add(flag, cells[_QCol.flag]);
    final ref = cells[_QCol.reference];
    if (ref != null && ref.isNotEmpty) referenceLines.add(ref);
  }

  String get visible => [
        test.toString(),
        result.toString(),
        flag.toString(),
        referenceLines.join(' '),
      ].where((s) => s.trim().isNotEmpty).join('  ');
}

enum _QLast { none, header, row, note, panel }

class _QuestParse {
  final PdfTextDocument doc;
  _QuestParse(this.doc);

  final List<LabResultRow> _rows = [];
  final List<LabUnreadableRow> _unreadable = [];
  final List<String> _panelOrder = [];
  int _noteBlocks = 0;

  String _panel = '';
  _QRawRow? _open;
  String? _pendingName;
  _QRawRow? _pendingForRow;
  _QLast _last = _QLast.none;
  double _lastBottom = 0;
  int _rowOrder = 0;
  bool _skipRestOfPage = false;

  LabParseOutcome run() {
    _QColumns? columns;
    final header = _QHeaderFields();

    for (final page in doc.pages) {
      _skipRestOfPage = false;
      // A wrapped name never crosses a page break in the evidenced
      // layout (breaks fall between rows, under a repeated header):
      // held-back name state resets at every page boundary so the
      // repeated information block can never prefix a row.
      _pendingName = null;
      _pendingForRow = null;
      if (_isTextless(page)) {
        _closeRow();
        _unreadable.add(LabUnreadableRow(
          page: page.pageNumber,
          label: 'Page ${page.pageNumber}',
          visibleText: '',
          reason: LabUnreadableReason.pageWithoutText,
        ));
        continue;
      }
      final bands = _qBuildBands(page);
      // Quest prints the column header BEFORE the first panel title
      // on every page that carries the table (FORMAT-EVIDENCE), so
      // consumption starts at the page's header band; bands above
      // it are the repeated information blocks and feed only the
      // header-field scan.
      var headerAt = -1;
      for (var i = 0; i < bands.length; i++) {
        final c = _detectQuestHeader(bands, i);
        if (c != null) {
          headerAt = i;
          if (!header.complete) header.scan(bands.sublist(0, i));
          _closeRow();
          columns = c;
          _last = _QLast.header;
          _lastBottom = c.headerBottomY;
          break;
        }
      }
      if (headerAt < 0 && columns == null) {
        // No table anywhere yet (cover page): header fields only.
        header.scan(bands);
        continue;
      }
      final start = headerAt < 0 ? 0 : headerAt + 1;
      for (var i = start; i < bands.length; i++) {
        _consume(bands[i], columns!);
      }
      _closeRow();
    }

    if (columns == null) {
      return const LabParseUnrecognized(LabUnrecognizedReason.noResultTable);
    }
    if (header.drawDate == null) {
      return const LabParseUnrecognized(LabUnrecognizedReason.noDrawDate);
    }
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
        source: 'quest_pdf',
        panels: panels,
        results: List.unmodifiable(_rows),
      ),
      unreadable: List.unmodifiable(_unreadable),
      skippedNoteBlocks: _noteBlocks,
      pageCount: doc.pageCount,
    );
  }

  bool _isTextless(PdfPageText page) =>
      page.runs.every((r) => r.text.trim().isEmpty);

  bool _tightAfterLast(_QBand b) => b.top - _lastBottom < b.lineHeight * 0.6;

  void _consume(_QBand band, _QColumns cols) {
    final text = band.text.trim();
    if (text.isEmpty) return;
    if (_skipRestOfPage) return;
    if (RegExp(r'^performing site', caseSensitive: false).hasMatch(text)) {
      // The performing-site block runs to the end of its page
      // (site name, address, director, CLIA) — all furniture.
      _closeRow();
      _skipRestOfPage = true;
      _last = _QLast.none;
      _lastBottom = band.bottom;
      return;
    }
    if (_qFurniture.any((r) => r.hasMatch(text))) return;
    if (_detectQuestHeader([band], 0) != null) {
      // A repeated column header mid-page re-anchors nothing (the
      // anchors are the page's own); it is furniture here.
      _closeRow();
      _last = _QLast.header;
      _lastBottom = band.bottom;
      return;
    }
    if (_qNoteStarts.any((r) => r.hasMatch(text))) {
      _closeRow();
      if (_last != _QLast.note) _noteBlocks++;
      _last = _QLast.note;
      _lastBottom = band.bottom;
      return;
    }
    if (band.maxHeight >= 9.8) {
      // Panel titles print in the large face (11pt against the
      // table's 8.4pt); no result row, header row, or note does.
      // A title-height band is a panel title (or its wrap) before
      // any column assignment — a long title's words can cross a
      // column midpoint without becoming data.
      if (_last == _QLast.panel && _tightAfterLast(band)) {
        _renamePanel('$_panel ${band.text}');
      } else {
        _closeRow();
        _openPanel(band.text);
      }
      _last = _QLast.panel;
      _lastBottom = band.bottom;
      return;
    }

    final cells = <_QCol, String>{};
    double? testRight;
    for (final p in band.phrases) {
      final col = cols.assign(p.x);
      cells.update(col, (v) => '$v ${p.text}', ifAbsent: () => p.text);
      if (col == _QCol.test) testRight = math.max(testRight ?? 0, p.right);
    }
    _splitMergedFlag(cells);
    final hasTest = (cells[_QCol.test] ?? '').isNotEmpty;
    final dataCols = cells.keys.where((c) => c != _QCol.test).toSet();

    final firstX = band.runs.map((r) => r.x).reduce((a, b) => a < b ? a : b);
    if (_last == _QLast.note &&
        _tightAfterLast(band) &&
        firstX >= 28 &&
        band.maxHeight < 9.8 &&
        !(hasTest && dataCols.contains(_QCol.result))) {
      // Prose continuing the open note.
      _lastBottom = band.bottom;
      return;
    }

    if (hasTest && dataCols.isNotEmpty) {
      if (_looksLikeProse(band, cells)) {
        _closeRow();
        if (_last != _QLast.note) _noteBlocks++;
        _last = _QLast.note;
        _lastBottom = band.bottom;
        return;
      }
      if (_pendingName != null) {
        cells[_QCol.test] = '${_pendingName!} ${cells[_QCol.test] ?? ''}'.trim();
        _pendingName = null;
        _pendingForRow = null;
      }
      _closeRow();
      _open = _QRawRow(band.page, _panel, band.bottom)..appendCells(cells);
      _last = _QLast.row;
      _lastBottom = band.bottom;
      return;
    }

    if (hasTest && dataCols.isEmpty) {
      final spansIntoData = (testRight ?? 0) > cols.resultAnchor + 4;
      if (spansIntoData) {
        _closeRow();
        if (_last != _QLast.note) _noteBlocks++;
        _last = _QLast.note;
        _lastBottom = band.bottom;
        return;
      }
      final bold = band.anyBold;
      final tight = _tightAfterLast(band);
      if (firstX < 28) {
        _closeRow();
        _openPanel(cells[_QCol.test]!);
        _last = _QLast.panel;
        _lastBottom = band.bottom;
        return;
      }
      if (band.maxHeight >= 9.8 || bold == true) {
        _closeRow();
        _openPanel(cells[_QCol.test]!);
        _last = _QLast.panel;
        _lastBottom = band.bottom;
        return;
      }
      if (_pendingName != null && tight) {
        _pendingName = '$_pendingName ${cells[_QCol.test]}';
        _lastBottom = band.bottom;
        return;
      }
      if (_last == _QLast.row && tight && bold != true && _open != null) {
        _pendingName = cells[_QCol.test];
        _pendingForRow = _open;
        _lastBottom = band.bottom;
        return;
      }
      if ((_last == _QLast.header || _last == _QLast.panel) && tight) {
        _pendingName = cells[_QCol.test];
        _pendingForRow = null;
        _lastBottom = band.bottom;
        return;
      }
      if (_last == _QLast.panel && tight) {
        _renamePanel('$_panel ${cells[_QCol.test]}');
        _lastBottom = band.bottom;
        return;
      }
      _closeRow();
      if (_last != _QLast.note) _noteBlocks++;
      _last = _QLast.note;
      _lastBottom = band.bottom;
      return;
    }

    // No test cell: data-column text only.
    if (_last == _QLast.row && _open != null && _tightAfterLast(band)) {
      final wide = cells.keys.length > 2 || text.length > 40;
      if (!wide) {
        _open!.appendCells(cells);
        _open!.bottom = band.bottom;
        _lastBottom = band.bottom;
        return;
      }
      _closeRow();
      if (_last != _QLast.note) _noteBlocks++;
      _last = _QLast.note;
      _lastBottom = band.bottom;
      return;
    }
    _closeRow();
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words >= 6 || text.length > 50) {
      if (_last != _QLast.note) _noteBlocks++;
      _last = _QLast.note;
      _lastBottom = band.bottom;
      return;
    }
    _unreadable.add(LabUnreadableRow(
      page: band.page,
      label: _qCap(text, 60),
      visibleText: text,
      reason: LabUnreadableReason.orphanCells,
    ));
    _last = _QLast.none;
    _lastBottom = band.bottom;
  }

  bool _looksLikeProse(_QBand band, Map<_QCol, String> cells) {
    final test = (cells[_QCol.test] ?? '').trim();
    final result = (cells[_QCol.result] ?? '').trim();
    final text = band.text.trim();
    if (text.length > 105) return true;
    if (RegExp(r'^\d+\.\s').hasMatch(test)) return true;
    final testWords =
        test.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    final resultWords =
        result.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (testWords >= 5 &&
        resultWords >= 2 &&
        !RegExp(r'\d').hasMatch(result) &&
        !const {'positive', 'negative', 'absent', 'present'}
            .contains(result.split(' ').first.toLowerCase())) {
      return true;
    }
    if (result.isEmpty && testWords >= 5) return true;
    return false;
  }

  void _openPanel(String name) {
    _pendingName = null;
    _pendingForRow = null;
    final cleaned = name.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned == _panel && _panel.isNotEmpty) return;
    _panel = cleaned;
    if (!_panelOrder.contains(_panel)) _panelOrder.add(_panel);
  }

  void _renamePanel(String name) {
    final idx = _panelOrder.indexOf(_panel);
    _panel = name.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (idx >= 0) _panelOrder[idx] = _panel;
  }

  void _closeRow() {
    if (_pendingName != null &&
        _pendingForRow != null &&
        identical(_pendingForRow, _open)) {
      _open!.appendCells({_QCol.test: _pendingName!});
    }
    _pendingName = null;
    _pendingForRow = null;
    final raw = _open;
    _open = null;
    if (raw == null) return;
    final analyte = raw.test.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    final label = analyte.isNotEmpty ? _qCap(analyte, 60) : _qCap(raw.visible, 60);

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
    if (!isReadableLabLiteral(resultCell)) {
      _unreadable.add(bad(LabUnreadableReason.unreadableResult));
      return;
    }
    // The flag is the lab's own printed word. NORMAL is a printed
    // "no flag" — recognized, and stored as no flag. The Quest
    // vocabulary is CLOSED (SPEC §3; Vera C1): HIGH / LOW /
    // CRITICAL HIGH / CRITICAL LOW and the H / L / HH / LL letters.
    // Anything else printed in the flag cell — ABNORMAL, A, or any
    // other token — is not guessed and not normalized through the
    // shared LabCorp vocabulary: the row is excluded and named.
    LabFlag? flag;
    final flagCell =
        raw.flag.toString().trim().replaceAll(RegExp(r'\s+'), ' ');
    if (flagCell.isNotEmpty && flagCell.toLowerCase() != 'normal') {
      const questFlagTokens = {
        'high', 'low', 'critical high', 'critical low',
        'h', 'l', 'hh', 'll',
      };
      flag = questFlagTokens.contains(flagCell.toLowerCase())
          ? LabFlag.fromPrinted(flagCell)
          : null;
      if (flag == null) {
        _unreadable.add(bad(LabUnreadableReason.unreadableResult));
        return;
      }
    }
    final rangeText = raw.referenceLines
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((l) => l.isNotEmpty)
        .join('\n');
    final split = questRangeSplit(rangeText);
    final panel = raw.panel.isNotEmpty ? raw.panel : analyte;
    if (!_panelOrder.contains(panel)) _panelOrder.add(panel);
    _rows.add(LabResultRow(
      panelName: panel,
      analyteName: analyte,
      resultLiteral: resultCell,
      resultNumeric: labNumericForm(resultCell),
      flag: flag,
      units: split.units,
      referenceInterval: split.interval,
      prevResultLiteral: null,
      prevResultDate: null,
      rowOrder: _rowOrder++,
    ));
  }
}

// ── Header block (FORMAT-EVIDENCE: specimen block) ─────────────────

class _QHeaderFields {
  String? drawDate;
  String? reportedDate;
  String? clinician;

  bool get complete =>
      drawDate != null && reportedDate != null && clinician != null;

  void scan(List<_QBand> bands) {
    drawDate ??= _qIsoFromMdY(_valueFor(bands, ['collected']) ?? '');
    reportedDate ??= _qIsoFromMdY(_valueFor(bands, ['reported']) ?? '');
    clinician ??= _clinician(_valueFor(bands, ['ordering physician'],
        clinicianShape: true));
  }

  static String? _clinician(String? v) {
    if (v == null) return null;
    var t = v.replaceAll(RegExp(r'\s+'), ' ').trim();
    // The block prints a "Name" label above/beside the value.
    t = t.replaceAll(RegExp(r'^name[\s:]+', caseSensitive: false), '').trim();
    if (t.isEmpty || !RegExp(r'[A-Za-z]').hasMatch(t)) return null;
    if (RegExp(r'\d').hasMatch(t)) return null;
    return _qCap(t, 80);
  }

  /// Label/value lookup in the header grid: inline value after the
  /// label, or the value printed under the label (x-overlapping
  /// phrase on the next band). For the clinician, the next-phrase
  /// shortcut is NOT used — the grid's other blocks sit on the same
  /// bands, and the name belongs to the ordering block's column.
  static String? _valueFor(List<_QBand> bands, List<String> labels,
      {bool clinicianShape = false}) {
    for (final label in labels) {
      for (var bi = 0; bi < bands.length; bi++) {
        final phrases = bands[bi].phrases;
        for (var pi = 0; pi < phrases.length; pi++) {
          final p = phrases[pi];
          final at = p.text.toLowerCase().indexOf(label);
          if (at < 0) continue;
          final rest = p.text
              .substring(at + label.length)
              .replaceAll(RegExp(r'^[\s:#]+'), '')
              .trim();
          if (rest.isNotEmpty) return rest;
          if (!clinicianShape && pi + 1 < phrases.length) {
            return phrases[pi + 1].text;
          }
          if (bi + 1 < bands.length) {
            _QPhrase? best;
            for (final q in bands[bi + 1].phrases) {
              final overlaps = q.x < p.right + 4 && q.right > p.x - 4;
              if (overlaps &&
                  (best == null || (q.x - p.x).abs() < (best.x - p.x).abs())) {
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
