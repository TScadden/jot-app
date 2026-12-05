/// Synthetic LabCorp-style PDF text fixtures for the Labs tests.
///
/// Geometry mirrors the real LabCorp layout the parser was tuned on
/// (612x792 pages, word runs, header anchors at the printed x
/// positions). All values are canary fixtures — never real lab data.
library;

import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';

class FixtureBuilder {
  final int page;
  final List<PdfTextRun> runs = [];
  FixtureBuilder(this.page);

  /// Adds one word run; returns its right edge.
  double word(double x, double y, String text, {double h = 8.4}) {
    final w = text.length * h * 0.52;
    runs.add(PdfTextRun(
      text: text,
      page: page,
      x: x,
      y: y,
      height: h,
      width: w,
      fontSize: h,
    ));
    return x + w;
  }

  /// Adds words left-to-right with small gaps (they merge into one
  /// phrase, like the real text layer's word runs).
  void words(double x, double y, String text, {double h = 8.4}) {
    var cx = x;
    for (final w in text.split(' ')) {
      if (w.isEmpty) continue;
      cx = word(cx, y, w, h: h) + 3;
    }
  }

  PdfPageText build() => PdfPageText(
        pageNumber: page,
        width: 612,
        height: 792,
        runs: runs,
      );
}

/// The patient banner + header fields the parser's header scan needs.
void addBanner(FixtureBuilder b, {String clinician = 'CANARY MD'}) {
  b.words(330, 50, 'Ordering Physician: $clinician');
  b.words(36, 73, 'Date Collected: 02/04/2026');
  b.words(330, 73, 'Date Reported: 02/12/2026');
}

/// The two-line LabCorp column header at the printed anchor x's.
void addColumnHeader(FixtureBuilder b, double y, {bool twoLine = false}) {
  b.word(36.5, y, 'Test', h: 7.6);
  b.word(191.8, y, 'Current', h: 7.6);
  b.word(219.2, y, 'Result', h: 7.6);
  b.word(241.5, y, 'and', h: 7.6);
  b.word(256.3, y, 'Flag', h: 7.6);
  b.word(325.3, y, 'Previous', h: 7.6);
  b.word(355.9, y, 'Result', h: 7.6);
  b.word(378.1, y, 'and', h: 7.6);
  b.word(392.9, y, 'Date', h: 7.6);
  b.word(464.0, y, 'Units', h: 7.6);
  b.word(522.2, y, 'Reference', h: 7.6);
  if (twoLine) {
    b.word(557.3, y + 10, 'Interval', h: 7.6);
  } else {
    b.word(557.3, y, 'Interval', h: 7.6);
  }
}

void addPanelTitle(FixtureBuilder b, double y, String title) {
  b.words(18.4, y, title, h: 11.2);
}

/// One result row at the printed column x's.
void addRow(
  FixtureBuilder b,
  double y, {
  required String analyte,
  String? result,
  String? flag,
  String? prev,
  String? prevDate,
  String? units,
  String? range,
}) {
  b.words(36.5, y, analyte);
  if (result != null) b.word(194, y, result);
  if (flag != null) b.word(261, y, flag);
  if (prev != null) b.word(329, y, prev);
  if (prevDate != null) b.word(385, y, prevDate);
  if (units != null) b.word(460, y, units);
  if (range != null) b.word(532, y, range);
}

/// A complete one-page LabCorp-style document: banner, one panel
/// titled [panel], header, then [rows] built by the caller's painter.
PdfTextDocument labDoc(
  void Function(FixtureBuilder b, double firstRowY) paintRows, {
  String panel = 'CANARY PANEL A',
  bool twoLineHeader = false,
}) {
  final b = FixtureBuilder(1);
  addBanner(b);
  addPanelTitle(b, 100, panel);
  addColumnHeader(b, 120, twoLine: twoLineHeader);
  paintRows(b, twoLineHeader ? 144 : 132);
  return PdfTextDocument([b.build()]);
}
