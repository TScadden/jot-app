/// Synthetic Quest Diagnostics-style PDF text fixtures for the
/// Labs v2 tests. Geometry mirrors FORMAT-EVIDENCE.md
/// (~/workspace/build-labs-v2): the three-block header, the
/// five-column table (Test Name | Result | Flag | Reference Range
/// | Lab), word flags, units inside the range text, page
/// furniture. All values are canary fixtures — never real lab data.
library;

import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';

import 'labs_fixtures.dart';

/// The header block the evidenced layout prints: brand line, the
/// three information blocks, specimen dates, ordering physician,
/// report status.
void addQuestHeaderBlock(FixtureBuilder b, {bool brand = true}) {
  if (brand) {
    b.words(36, 36, 'Quest Diagnostics', h: 10);
  }
  b.words(36, 58, 'PATIENT INFORMATION');
  b.words(230, 58, 'SPECIMEN INFORMATION');
  b.words(430, 58, 'CLIENT INFORMATION');
  b.words(36, 74, 'Name CANARY, PATIENT');
  b.words(230, 74, 'SPECIMEN: QSTCANARY1');
  b.words(430, 74, 'CLIENT #: 00000000');
  b.words(36, 90, 'DOB: 01/01/1990');
  b.words(230, 90, 'REQUISITION: 0215083');
  b.words(430, 90, 'ORDERING PHYSICIAN');
  b.words(36, 106, 'AGE: 36');
  b.words(230, 106, 'COLLECTED: 10/19/2026 09:55AM PDT');
  b.words(430, 106, 'Name CANARY MD');
  b.words(36, 122, 'GENDER: F');
  b.words(230, 122, 'REPORTED: 10/24/2026 12:18PM PDT');
  b.words(36, 140, 'REPORT STATUS: FINAL');
}

/// The five-column Quest header at its anchors.
void addQuestColumnHeader(FixtureBuilder b, double y) {
  b.word(36, y, 'Test', h: 7.6);
  b.word(55, y, 'Name', h: 7.6);
  b.word(250, y, 'Result', h: 7.6);
  b.word(330, y, 'Flag', h: 7.6);
  b.word(390, y, 'Reference', h: 7.6);
  b.word(452, y, 'Range', h: 7.6);
  b.word(545, y, 'Lab', h: 7.6);
}

/// One Quest result row at the column x's.
void addQuestRow(
  FixtureBuilder b,
  double y, {
  required String analyte,
  String? result,
  String? flag,
  String? range,
  String lab = '01',
}) {
  b.words(36, y, analyte);
  if (result != null) b.words(250, y, result);
  if (flag != null) b.word(330, y, flag);
  if (range != null) b.words(390, y, range);
  b.word(545, y, lab);
}

void addQuestPanelTitle(FixtureBuilder b, double y, String title) {
  b.words(18.4, y, title, h: 11.2);
}

void addQuestFooter(FixtureBuilder b, {bool brand = true}) {
  if (brand) {
    b.words(36, 756, 'CLIENT SERVICES: 1-866-MYQUEST');
  }
  b.words(330, 756, 'SPECIMEN: QSTCANARY1 PAGE 1 OF 1');
  if (brand) {
    b.words(18.4, 770,
        'Quest, Quest Diagnostics, the associated logo and all associated Quest Diagnostics marks are the trademarks of Quest Diagnostics.',
        h: 7);
  }
}

/// The Quest golden document: header block, CMP + CBC panels,
/// 12 rows, one note line, a performing-site block. Pinned
/// expectations live in labs_quest_parser_test.dart.
PdfTextDocument questGoldenDoc() {
  final b = FixtureBuilder(1);
  addQuestHeaderBlock(b);
  addQuestColumnHeader(b, 160);
  addQuestPanelTitle(b, 178, 'Comprehensive Metabolic Panel');
  var y = 196.0;
  addQuestRow(b, y,
      analyte: 'GLUCOSE', result: '86', flag: 'NORMAL', range: '65-99 mg/dL');
  b.words(36, y + 12, 'Fasting reference interval');
  y += 28;
  addQuestRow(b, y,
      analyte: 'UREA NITROGEN (BUN)',
      result: '16',
      flag: 'NORMAL',
      range: '7-25 mg/dL');
  y += 16;
  addQuestRow(b, y,
      analyte: 'CREATININE',
      result: '0.81',
      flag: 'NORMAL',
      range: '0.50-0.96 mg/dL');
  y += 16;
  addQuestRow(b, y,
      analyte: 'EGFR',
      result: '101',
      flag: 'NORMAL',
      range: '> OR = 60 mL/min/1.73m2');
  y += 16;
  addQuestRow(b, y,
      analyte: 'BUN/CREATININE RATIO',
      result: 'NOT APPLICABLE',
      flag: 'NORMAL',
      range: '6-22 (calc)');
  y += 16;
  addQuestRow(b, y,
      analyte: 'SODIUM',
      result: '138',
      flag: 'NORMAL',
      range: '135-146 mmol/L');
  y += 16;
  addQuestRow(b, y,
      analyte: 'CALCIUM',
      result: '10.3',
      flag: 'HIGH',
      range: '8.6-10.2 mg/dL');
  y += 16;
  addQuestRow(b, y,
      analyte: 'PROTEIN, TOTAL',
      result: '7.2',
      flag: 'NORMAL',
      range: '6.1-8.1 g/dL');
  y += 22;
  addQuestPanelTitle(b, y, 'CBC (includes Differential and Platelets)');
  y += 18;
  addQuestRow(b, y,
      analyte: 'WHITE BLOOD CELL COUNT',
      result: '7.7',
      flag: 'NORMAL',
      range: '3.8-10.8 Thousand/uL');
  y += 16;
  addQuestRow(b, y,
      analyte: 'HEMOGLOBIN',
      result: '10.4',
      flag: 'LOW',
      range: '11.7-15.5 g/dL');
  y += 16;
  addQuestRow(b, y,
      analyte: 'HEMATOCRIT',
      result: '44.8',
      flag: 'NORMAL',
      range: '35.0-45.0 %');
  y += 16;
  addQuestRow(b, y,
      analyte: 'MCV', result: '92.4', flag: 'NORMAL', range: '80.0-100.0 fL');
  y += 22;
  b.words(36, y, 'PERFORMING SITE:');
  b.words(36, y + 12,
      '01 CANARY DIAGNOSTICS CENTER, 1 CANARY WAY, CANARY, UT 84000');
  b.words(36, y + 24, 'Laboratory Director: CANARY MD, CLIA: 00D0000000');
  addQuestFooter(b);
  return PdfTextDocument([b.build()]);
}

/// The same golden with every brand trace removed (no brand line,
/// no MYQUEST footer, no trademark line): the table shape alone.
PdfTextDocument questNoBrandDoc() {
  final b = FixtureBuilder(1);
  addQuestHeaderBlock(b, brand: false);
  addQuestColumnHeader(b, 160);
  addQuestPanelTitle(b, 178, 'Comprehensive Metabolic Panel');
  addQuestRow(b, 196,
      analyte: 'GLUCOSE', result: '86', flag: 'NORMAL', range: '65-99 mg/dL');
  addQuestFooter(b, brand: false);
  return PdfTextDocument([b.build()]);
}
