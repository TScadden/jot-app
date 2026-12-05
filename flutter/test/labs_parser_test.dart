// Labs parser tests — synthetic fixtures only (labs_fixtures.dart).
// The real-fixture golden numbers live in the package's
// SPIKE-EVIDENCE.md (the fixture PDF and its values never enter git).
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';

import 'labs_fixtures.dart';

LabParseReadable readable(PdfTextDocument doc) {
  final outcome = parseLabTextDocument(doc);
  expect(outcome, isA<LabParseReadable>(), reason: '$outcome');
  return outcome as LabParseReadable;
}

void main() {
  group('B1 synthetic twin', () {
    test('panel, rows, flags, previous — exact fields', () {
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            flag: 'Low',
            prev: '21.0',
            prevDate: '09/24/2025',
            units: 'ng/mL',
            range: '30.0-100.0');
        addRow(b, y + 14,
            analyte: 'Canary Textual',
            result: 'Positive',
            flag: 'Abnormal',
            units: '',
            range: 'Negative');
        addRow(b, y + 28,
            analyte: 'Canary Count', result: '7', units: 'g/L', range: '4-9');
      });
      final o = readable(doc);
      expect(o.report.resultCount, 3);
      expect(o.report.panels, ['CANARY PANEL A']);
      expect(o.report.drawDate, '2026-02-04');
      expect(o.report.reportedDate, '2026-02-12');
      expect(o.report.orderingClinician, 'CANARY MD');
      expect(o.unreadable, isEmpty);
      final r0 = o.report.results[0];
      expect(r0.analyteName, 'Canaryzyme X');
      expect(r0.resultLiteral, '23.6');
      expect(r0.resultNumeric, 23.6);
      expect(r0.flag, LabFlag.low);
      expect(r0.units, 'ng/mL');
      expect(r0.referenceInterval, '30.0-100.0');
      expect(r0.prevResultLiteral, '21.0');
      expect(r0.prevResultDate, '2025-09-24');
      final r1 = o.report.results[1];
      expect(r1.resultLiteral, 'Positive');
      expect(r1.resultNumeric, isNull);
      expect(r1.flag, LabFlag.abnormal);
      expect(o.report.flaggedCount, 2);
    });

    test('two-line column header parses the same', () {
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            flag: 'Low',
            units: 'ng/mL',
            range: '30.0-100.0');
      }, twoLineHeader: true);
      final o = readable(doc);
      expect(o.report.resultCount, 1);
      expect(o.report.results.single.flag, LabFlag.low);
    });

    test('wrapped analyte name joins across two lines', () {
      final doc = labDoc((b, y) {
        b.words(36.5, y, 'Canaryzyme Long');
        addRow(b, y + 12,
            analyte: 'Name',
            result: '5.0',
            units: 'mg/dL',
            range: '1.0-9.0');
      });
      final o = readable(doc);
      expect(o.report.resultCount, 1);
      expect(o.report.results.single.analyteName, 'Canaryzyme Long Name');
    });

    test('previous date on the continuation line still parses', () {
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            prev: '21.0',
            units: 'ng/mL',
            range: '30.0-100.0');
        b.word(385, y + 11, '09/24/2025');
      });
      final o = readable(doc);
      final r = o.report.results.single;
      expect(r.prevResultLiteral, '21.0');
      expect(r.prevResultDate, '2025-09-24');
    });

    test('note blocks are counted, never rows', () {
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            units: 'ng/mL',
            range: '30.0-100.0');
        b.words(36.5, y + 16, 'Note: 01');
        b.words(163, y + 27,
            'This canary note explains the result in a full sentence.');
      });
      final o = readable(doc);
      expect(o.report.resultCount, 1);
      expect(o.skippedNoteBlocks, greaterThanOrEqualTo(1));
      expect(o.unreadable, isEmpty);
    });

    test('continuation page extends the same panel (Cont.)', () {
      final p1 = FixtureBuilder(1);
      addBanner(p1);
      addPanelTitle(p1, 100, 'CANARY PANEL A');
      addColumnHeader(p1, 120);
      addRow(p1, 140,
          analyte: 'Canary One', result: '1', units: 'g/L', range: '0-2');
      final p2 = FixtureBuilder(2);
      addPanelTitle(p2, 100, 'CANARY PANEL A (Cont.)');
      addColumnHeader(p2, 120);
      addRow(p2, 140,
          analyte: 'Canary Two', result: '2', units: 'g/L', range: '0-2');
      final o = readable(PdfTextDocument([p1.build(), p2.build()]));
      expect(o.report.panels, ['CANARY PANEL A']);
      expect(o.report.resultCount, 2);
      expect(o.report.results.map((r) => r.analyteName),
          ['Canary One', 'Canary Two']);
    });
  });

  group('B2 unreadable honesty', () {
    test('malformed previous date excludes the row (D-e strict)', () {
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            prev: '21.0',
            prevDate: '99/99/2025',
            units: 'ng/mL',
            range: '30.0-100.0');
        addRow(b, y + 14,
            analyte: 'Canary Fine', result: '3', units: 'g/L', range: '1-9');
      });
      final o = readable(doc);
      expect(o.report.resultCount, 1);
      expect(o.report.results.single.analyteName, 'Canary Fine');
      expect(o.unreadable.length, 1);
      expect(o.unreadable.single.reason,
          LabUnreadableReason.unreadablePrevious);
      expect(o.unreadable.single.label, contains('Canaryzyme'));
    });

    test('missing result cell is a named unreadable, not a guess', () {
      final doc = labDoc((b, y) {
        addRow(b, y, analyte: 'Canary Empty', units: 'g/L', range: '1-9');
      });
      final o = readable(doc);
      expect(o.report.resultCount, 0);
      expect(o.unreadable.single.reason, LabUnreadableReason.missingResult);
    });
  });

  group('B3 image-only', () {
    test('pages with no text layer at all → not readable yet', () {
      final doc = PdfTextDocument([
        PdfPageText(pageNumber: 1, width: 612, height: 792, runs: const []),
        PdfPageText(pageNumber: 2, width: 612, height: 792, runs: const []),
      ]);
      expect(parseLabTextDocument(doc), isA<LabParseNotReadableYet>());
    });

    test('footer-stamp-only pages → not readable yet (Elation shape)', () {
      PdfPageText stamped(int n) {
        final b = FixtureBuilder(n);
        b.words(30, 760, 'Sent by Canary Clinic on Feb. 16, 2026', h: 6.5);
        return b.build();
      }

      final doc = PdfTextDocument([stamped(1), stamped(2)]);
      expect(parseLabTextDocument(doc), isA<LabParseNotReadableYet>());
    });

    test('one textless page inside a text document is accounted', () {
      final good = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            units: 'ng/mL',
            range: '30.0-100.0');
      });
      final doc = PdfTextDocument([
        good.pages.single,
        PdfPageText(pageNumber: 2, width: 612, height: 792, runs: const []),
      ]);
      final o = readable(doc);
      expect(o.report.resultCount, 1);
      expect(o.unreadable.single.reason,
          LabUnreadableReason.pageWithoutText);
    });
  });

  group('B5 unrecognized', () {
    test('text with no result table → unrecognized', () {
      final b = FixtureBuilder(1);
      b.words(36, 100, 'A perfectly ordinary document about canaries.');
      b.words(36, 120, 'It has sentences but no laboratory table at all.');
      final outcome = parseLabTextDocument(PdfTextDocument([b.build()]));
      expect(outcome, isA<LabParseUnrecognized>());
    });

    test('empty document → unrecognized', () {
      expect(parseLabTextDocument(const PdfTextDocument([])),
          isA<LabParseUnrecognized>());
    });
  });
}
