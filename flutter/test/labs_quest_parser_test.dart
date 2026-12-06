// Labs v2 — Quest Diagnostics parser + provider identification
// tests. Synthetic fixtures only (labs_quest_fixtures.dart),
// geometry per FORMAT-EVIDENCE.md in ~/workspace/build-labs-v2.
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_document_classifier.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/data/quest_pdf_parser.dart';

import 'labs_fixtures.dart';
import 'labs_quest_fixtures.dart';

LabParseReadable readable(PdfTextDocument doc) {
  final outcome = parseLabTextDocument(doc);
  expect(outcome, isA<LabParseReadable>(), reason: '$outcome');
  return outcome as LabParseReadable;
}

void main() {
  group('Q1 Quest golden', () {
    test('panels, rows, dates, clinician — exact fields', () {
      final o = readable(questGoldenDoc());
      expect(o.report.source, 'quest_pdf');
      expect(o.report.drawDate, '2026-10-19');
      expect(o.report.reportedDate, '2026-10-24');
      expect(o.report.orderingClinician, 'CANARY MD');
      expect(o.report.panels, [
        'Comprehensive Metabolic Panel',
        'CBC (includes Differential and Platelets)',
      ]);
      expect(o.report.resultCount, 12);
      expect(o.unreadable, isEmpty);
      expect(o.skippedNoteBlocks, greaterThanOrEqualTo(1));

      LabResultRow row(String name) =>
          o.report.results.firstWhere((r) => r.analyteName == name);

      final glucose = row('GLUCOSE');
      expect(glucose.resultLiteral, '86');
      expect(glucose.resultNumeric, 86);
      expect(glucose.flag, isNull); // NORMAL prints as no flag
      expect(glucose.units, 'mg/dL');
      expect(glucose.referenceInterval, '65-99');
      expect(glucose.prevResultLiteral, isNull);
      expect(glucose.prevResultDate, isNull);

      final egfr = row('EGFR');
      expect(egfr.referenceInterval, '> OR = 60');
      expect(egfr.units, 'mL/min/1.73m2');

      final ratio = row('BUN/CREATININE RATIO');
      expect(ratio.resultLiteral, 'NOT APPLICABLE');
      expect(ratio.resultNumeric, isNull);
      expect(ratio.referenceInterval, '6-22 (calc)');
      expect(ratio.units, '');

      expect(row('CALCIUM').flag, LabFlag.high);
      expect(row('HEMOGLOBIN').flag, LabFlag.low);
      expect(row('HEMOGLOBIN').referenceInterval, '11.7-15.5');
      expect(row('WHITE BLOOD CELL COUNT').units, 'Thousand/uL');
      expect(row('WHITE BLOOD CELL COUNT').referenceInterval, '3.8-10.8');
      expect(row('HEMATOCRIT').units, '%');
      expect(row('HEMATOCRIT').referenceInterval, '35.0-45.0');
      expect(o.report.flaggedCount, 2);
    });
  });

  group('D — provider identification', () {
    test('D1: LabCorp and Quest documents each dispatch to their own format',
        () {
      final lab = readable(labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            units: 'ng/mL',
            range: '30.0-100.0');
      }));
      expect(lab.report.source, 'labcorp_pdf');
      expect(readable(questGoldenDoc()).report.source, 'quest_pdf');
    });

    test('D2: both strong fingerprints in one document decline as ambiguous',
        () {
      final labPage = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            units: 'ng/mL',
            range: '30.0-100.0');
      });
      final both = PdfTextDocument(
          [...labPage.pages, ...questGoldenDoc().pages]);
      final outcome = parseLabTextDocument(both);
      expect(outcome, isA<LabParseUnrecognized>());
      expect((outcome as LabParseUnrecognized).reason,
          LabUnrecognizedReason.providerAmbiguous);
    });

    test('D3: Quest table without brand evidence declines', () {
      final outcome = parseLabTextDocument(questNoBrandDoc());
      expect(outcome, isA<LabParseUnrecognized>());
      expect((outcome as LabParseUnrecognized).reason,
          LabUnrecognizedReason.noResultTable);
      const format = QuestDiagnosticsReportFormat();
      expect(format.identify(questNoBrandDoc()).strength,
          ProviderStrength.weak);
      expect(format.identify(questGoldenDoc()).strength,
          ProviderStrength.strong);
    });

    test('D3b: Quest brand without the Quest table declines', () {
      final b = FixtureBuilder(1);
      b.words(36, 36, 'Quest Diagnostics', h: 10);
      b.words(36, 100, 'Your results are ready in the portal.');
      final outcome = parseLabTextDocument(PdfTextDocument([b.build()]));
      expect(outcome, isA<LabParseUnrecognized>());
      expect((outcome as LabParseUnrecognized).reason,
          LabUnrecognizedReason.noResultTable);
    });

    test('D4 (Vera C2): a LabCorp header without the Previous column is '
        'weak and declines', () {
      final b = FixtureBuilder(1);
      addBanner(b);
      addPanelTitle(b, 100, 'CANARY PANEL A');
      // The v1 header minus the Previous Result and Date column.
      b.word(36.5, 120, 'Test', h: 7.6);
      b.word(191.8, 120, 'Current', h: 7.6);
      b.word(219.2, 120, 'Result', h: 7.6);
      b.word(241.5, 120, 'and', h: 7.6);
      b.word(256.3, 120, 'Flag', h: 7.6);
      b.word(464.0, 120, 'Units', h: 7.6);
      b.word(522.2, 120, 'Reference', h: 7.6);
      b.word(557.3, 120, 'Interval', h: 7.6);
      addRow(b, 140,
          analyte: 'GLUCOSE', result: '90', units: 'mg/dL', range: '70-99');
      final doc = PdfTextDocument([b.build()]);
      const format = LabCorpReportFormat();
      expect(format.canParse(doc), isTrue,
          reason: 'the loose v1 check still matches — identification is '
              'the stricter gate');
      expect(format.identify(doc).strength, ProviderStrength.weak);
      final outcome = parseLabTextDocument(doc);
      expect(outcome, isA<LabParseUnrecognized>());
      expect((outcome as LabParseUnrecognized).reason,
          LabUnrecognizedReason.noResultTable);
    });

    test('a Quest document does not satisfy LabCorp strong identification',
        () {
      const labcorp = LabCorpReportFormat();
      expect(labcorp.identify(questGoldenDoc()).isStrong, isFalse);
      const quest = QuestDiagnosticsReportFormat();
      expect(quest.identify(labDoc((b, y) {})).isStrong, isFalse);
    });
  });

  group('Q2/Q3 — flags and literals', () {
    PdfTextDocument docWithFlag(String flag) {
      final b = FixtureBuilder(1);
      addQuestHeaderBlock(b);
      addQuestColumnHeader(b, 160);
      addQuestPanelTitle(b, 178, 'Comprehensive Metabolic Panel');
      addQuestRow(b, 196,
          analyte: 'GLUCOSE',
          result: '86',
          flag: flag,
          range: '65-99 mg/dL');
      addQuestRow(b, 212,
          analyte: 'SODIUM',
          result: '138',
          flag: 'NORMAL',
          range: '135-146 mmol/L');
      return PdfTextDocument([b.build()]);
    }

    test('an unknown flag token makes its row unreadable, never a guess', () {
      final o = readable(docWithFlag('WEIRD'));
      expect(o.report.resultCount, 1);
      expect(o.report.results.single.analyteName, 'SODIUM');
      expect(o.unreadable.length, 1);
      expect(o.unreadable.single.reason,
          LabUnreadableReason.unreadableResult);
    });

    test('Vera C1: flag tokens outside the Quest vocabulary (ABNORMAL, A) '
        'make the row unreadable, never a stored flag', () {
      for (final token in ['ABNORMAL', 'A']) {
        final b = FixtureBuilder(1);
        addQuestHeaderBlock(b);
        addQuestPanelTitle(b, 210, 'Comprehensive Metabolic Panel');
        addQuestColumnHeader(b, 240);
        addQuestRow(b, 262,
            analyte: 'GLUCOSE', result: '86', flag: token, range: '65-99 mg/dL');
        addQuestRow(b, 278,
            analyte: 'SODIUM', result: '138', flag: 'NORMAL', range: '135-146 mmol/L');
        final o = readable(PdfTextDocument([b.build()]));
        expect(o.report.results.map((r) => r.analyteName), ['SODIUM'],
            reason: 'token $token: only the NORMAL row parses');
        expect(o.unreadable.length, 1, reason: 'token $token');
        expect(o.unreadable.single.label, 'GLUCOSE');
        expect(o.unreadable.single.reason,
            LabUnreadableReason.unreadableResult);
      }
    });

    test('critical words normalize', () {
      final o = readable(docWithFlag('CRITICAL HIGH'));
      expect(
          o.report.results
              .firstWhere((r) => r.analyteName == 'GLUCOSE')
              .flag,
          LabFlag.criticalHigh);
    });
  });

  group('Q4 — range/units split', () {
    test('evidenced shapes split exactly', () {
      expect(questRangeSplit('65-99 mg/dL'),
          (interval: '65-99', units: 'mg/dL'));
      expect(questRangeSplit('> OR = 60 mL/min/1.73m2'),
          (interval: '> OR = 60', units: 'mL/min/1.73m2'));
      expect(questRangeSplit('6-22 (calc)'),
          (interval: '6-22 (calc)', units: ''));
      expect(questRangeSplit('-2.0 - +2.0 SD'),
          (interval: '-2.0 - +2.0', units: 'SD'));
      expect(questRangeSplit('pg/mL'), (interval: '', units: 'pg/mL'));
      expect(questRangeSplit('<200 mg/dL'),
          (interval: '<200', units: 'mg/dL'));
      expect(questRangeSplit('Negative'),
          (interval: 'Negative', units: ''));
      expect(questRangeSplit(''), (interval: '', units: ''));
    });
  });

  group('Q5 — units-only range cell and phase blocks', () {
    test('the phase block is a note, never the row interval', () {
      final b = FixtureBuilder(1);
      addQuestHeaderBlock(b);
      addQuestColumnHeader(b, 160);
      addQuestPanelTitle(b, 178, 'HORMONE PANEL');
      addQuestRow(b, 196,
          analyte: 'ESTRADIOL',
          result: '17',
          flag: 'NORMAL',
          range: 'pg/mL');
      b.words(36, 212, 'Reference Range Follicular Phase: 19-144');
      b.words(36, 224, 'Mid-Cycle: 64-357 Luteal Phase: 56-214');
      final o = readable(PdfTextDocument([b.build()]));
      final row = o.report.results.single;
      expect(row.referenceInterval, '');
      expect(row.units, 'pg/mL');
      expect(o.skippedNoteBlocks, greaterThanOrEqualTo(1));
    });
  });

  group('Q7 — identity separation', () {
    test('quest and labcorp keys differ; the labcorp key is the v1 key', () {
      final legacy = labReportIdentityKey(
          drawDate: '2026-10-19',
          panelNames: const ['CMP'],
          resultCount: 3);
      final labcorp = labReportIdentityKey(
          drawDate: '2026-10-19',
          panelNames: const ['CMP'],
          resultCount: 3,
          source: 'labcorp_pdf');
      final quest = labReportIdentityKey(
          drawDate: '2026-10-19',
          panelNames: const ['CMP'],
          resultCount: 3,
          source: 'quest_pdf');
      expect(labcorp, legacy);
      expect(quest, isNot(legacy));
    });
  });

  group('C1 — coach-upload classifier', () {
    test('a Quest-strong document classifies as a lab document', () {
      final c = classifyLabPdf(questGoldenDoc());
      expect(c.verdict, LabDocumentVerdict.lab);
      expect(c.signals, contains('quest_table_header'));
    });

    test('a Quest table without brand does not classify on that branch', () {
      final c = classifyLabPdf(questNoBrandDoc());
      expect(c.signals, isNot(contains('quest_table_header')));
    });
  });
}
