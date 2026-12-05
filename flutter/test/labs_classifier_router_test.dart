// Labs classifier (D2), smart router matrix, AI guard (D3), and the
// cross-implementation identity pin. Synthetic fixtures only.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_document_classifier.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_document_router.dart';

import 'labs_fixtures.dart';

const labText = '''
LabCorp Patient Report
Date Collected: 02/04/2026  Specimen ID: 000-000-0000-0
Ordering Physician: CANARY MD
Test  Current Result and Flag  Previous Result and Date  Units  Reference Interval
Canaryzyme X  23.6 Low  21.0 09/24/2025  ng/mL  30.0-100.0
Canary Count  7 High  5 09/24/2025  g/L  4.0-9.0
Canary Ratio  1.5  1.4 09/24/2025  Ratio  0.9-2.0
Canary Protein  6.8  6.5 09/24/2025  g/dL  6.0-8.5
Canary Salt  141  140 09/24/2025  mmol/L  134-144
''';

const questText = '''
Quest Diagnostics — Laboratory Report
Date Collected: 03/01/2026  Specimen ID: Q-12345
Ordering Physician: CANARY MD
Test  Result  Units  Reference Interval
Canaryzyme Q  10.5  mg/dL  5.0-20.0
Canary Count Q  8  g/L  4-9
Canary Ratio Q  1.1  Ratio  0.9-2.0
Canary Protein Q  7.1  g/dL  6.0-8.5
Canary Salt Q  139  mmol/L  134-144
''';

const mealLog = '''
Lunch today: grilled chicken salad with olive oil and lemon.
Dinner plan: salmon 180 g, rice, steamed broccoli.
Snacks: Greek yogurt, a handful of almonds, one apple.
Water: about 2 liters across the day. Felt good after lunch.
''';

const medList = '''
Current supplements and medications:
Vitamin D3 — 1000 IU with breakfast
Magnesium glycinate — 200 mg at night
Fish oil — 1 capsule twice a day
Multivitamin — 1 tablet in the morning
''';

const dischargeSummary = '''
Discharge Summary — Canary General Hospital
Patient was admitted for observation after a fainting episode.
Heart rate and blood pressure were monitored overnight and stayed
stable. The patient tolerated meals, walked the hall twice, and was
discharged home in good condition with follow-up in two weeks.
No procedures were performed during this stay.
''';

class _FixedReader implements PdfTextLayerReader {
  final PdfTextDocument doc;
  const _FixedReader(this.doc);
  @override
  Future<PdfTextDocument> read(Uint8List bytes) async => doc;
}

void main() {
  group('classifier (D2: zero FP on ordinary documents)', () {
    test('meal log is not a lab', () {
      expect(classifyLabText(mealLog).verdict, LabDocumentVerdict.notLab);
    });
    test('medication list is not a lab', () {
      expect(classifyLabText(medList).verdict, LabDocumentVerdict.notLab);
    });
    test('discharge summary is not a lab', () {
      expect(
          classifyLabText(dischargeSummary).verdict, LabDocumentVerdict.notLab);
    });
    test('LabCorp-shaped text is a lab', () {
      expect(classifyLabText(labText).verdict, LabDocumentVerdict.lab);
    });
    test('Quest-format text is a lab (no LabCorp brand needed)', () {
      expect(classifyLabText(questText).verdict, LabDocumentVerdict.lab);
    });
    test('LabCorp PDF structure classifies as lab', () {
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            units: 'ng/mL',
            range: '30.0-100.0');
      });
      final c = classifyLabPdf(doc);
      expect(c.verdict, LabDocumentVerdict.lab);
      expect(c.signals, contains('labcorp_table_header'));
    });
    test('image-only PDF classifies unknown', () {
      const doc = PdfTextDocument([
        PdfPageText(pageNumber: 1, width: 612, height: 792, runs: []),
      ]);
      expect(classifyLabPdf(doc).verdict, LabDocumentVerdict.unknown);
    });
  });

  group('AI guard (D3)', () {
    tearDown(() {
      LabsAiGuard.debugEnabledOverride = null;
      LabsAiGuard.accountGateOn = false;
    });

    test('withholds lab text only when the guard is on', () {
      LabsAiGuard.debugEnabledOverride = () => true;
      expect(LabsAiGuard.withhold(labText), isTrue);
      expect(LabsAiGuard.withhold(mealLog), isFalse);
      LabsAiGuard.debugEnabledOverride = () => false;
      expect(LabsAiGuard.withhold(labText), isFalse);
    });

    test('gate fix: LabsGate records the account gate for the guard', () {
      // The display gate is the pulled dev_access flag ONLY; deciding
      // it records the same state into the AI guard (PORT-PLAN §3.1).
      expect(LabsGate.enabledForDevAccess(true), isTrue);
      expect(LabsAiGuard.accountGateOn, isTrue);
      expect(LabsGate.enabledForDevAccess(false), isFalse);
      expect(LabsAiGuard.accountGateOn, isFalse);
      expect(LabsGate.enabledForPull(null), isFalse);
      expect(LabsGate.enabledForPull({'dev_access': true}), isTrue);
    });

    test('extraction store: aiTextFor nulls lab text; joins exclude it',
        () async {
      LabsAiGuard.debugEnabledOverride = () => true;
      final mem = <String, String>{};
      final store = KnowledgeExtractionStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      await store.saveText('lab-doc', labText);
      await store.saveText('meal-doc', mealLog);
      expect(store.aiTextFor('lab-doc'), isNull);
      expect(store.aiTextFor('meal-doc'), isNotNull);
      const meta = [
        KnowledgeDocumentMeta(
            id: 'lab-doc', name: 'a.pdf', mimeType: 'application/pdf', createdAt: 2),
        KnowledgeDocumentMeta(
            id: 'meal-doc', name: 'b.txt', mimeType: 'text/plain', createdAt: 1),
      ];
      final joined = store.joinedExtractedTexts(meta);
      expect(joined, contains('grilled chicken'));
      expect(joined, isNot(contains('Canaryzyme')));
      // The owner-only viewer read is unaffected.
      expect(store.textFor('lab-doc'), isNotNull);
    });
  });

  group('router matrix', () {
    final labPdfDoc = labDoc((b, y) {
      addRow(b, y,
          analyte: 'Canaryzyme X',
          result: '23.6',
          units: 'ng/mL',
          range: '30.0-100.0');
    });

    PickedKnowledgeFile picked(String name, String mime, List<int> bytes) =>
        PickedKnowledgeFile(
            name: name, mimeType: mime, base64Data: base64Encode(bytes));

    test('gate off → fileAsDocument even for a lab PDF', () async {
      final router = LabsDocumentRouter(
        reader: _FixedReader(labPdfDoc),
        labsEnabled: () async => false,
      );
      final r = await router.decidePicked(
          picked('labs.pdf', 'application/pdf', [1, 2, 3]));
      expect(r.decision, LabsRouteDecision.fileAsDocument);
    });

    test('lab PDF → routeToLabs with bytes', () async {
      final router = LabsDocumentRouter(
        reader: _FixedReader(labPdfDoc),
        labsEnabled: () async => true,
      );
      final r = await router.decidePicked(
          picked('labs.pdf', 'application/pdf', [1, 2, 3]));
      expect(r.decision, LabsRouteDecision.routeToLabs);
      expect(r.pdfBytes, isNotNull);
    });

    test('ordinary PDF → fileAsDocument', () async {
      final b = FixtureBuilder(1);
      b.words(36, 100, 'A perfectly ordinary document about canaries.');
      final router = LabsDocumentRouter(
        reader: _FixedReader(PdfTextDocument([b.build()])),
        labsEnabled: () async => true,
      );
      final r = await router.decidePicked(
          picked('notes.pdf', 'application/pdf', [1, 2, 3]));
      expect(r.decision, LabsRouteDecision.fileAsDocument);
    });

    test('lab text note → holdOut; ordinary note → fileAsDocument',
        () async {
      final router = LabsDocumentRouter(labsEnabled: () async => true);
      expect((await router.decideTextNote(labText)).decision,
          LabsRouteDecision.holdOut);
      expect((await router.decideTextNote(mealLog)).decision,
          LabsRouteDecision.fileAsDocument);
    });

    test('picked text file with lab text → holdOut', () async {
      final router = LabsDocumentRouter(labsEnabled: () async => true);
      final r = await router.decidePicked(
          picked('labs.txt', 'text/plain', utf8.encode(labText)));
      expect(r.decision, LabsRouteDecision.holdOut);
    });
  });

  group('cross-implementation identity pin (Dart == labsImport.js)', () {
    // Vectors computed from jot-server src/utils/labsImport.js
    // (node, 2026-12-04) for the same inputs.
    test('report identity', () {
      expect(
        labReportIdentityKey(
          drawDate: '2026-02-04',
          panelNames: ['CANARY PANEL A', 'Panel B'],
          resultCount: 2,
        ),
        '6a41f03fd7854533f82069acc93ac2ecfc61fc6d92148ac0d49029fe354ae2ba',
      );
    });
    test('row identity includes the panel (D-b)', () {
      const reportKey =
          '6a41f03fd7854533f82069acc93ac2ecfc61fc6d92148ac0d49029fe354ae2ba';
      expect(
        labRowIdentityKey(
          reportIdentityKey: reportKey,
          panelName: 'CANARY PANEL A',
          analyteName: 'Canaryzyme X',
          resultLiteral: '23.6',
          units: 'ng/mL',
        ),
        '6b0fff69c2bc02ed5119bf3a7808bd46bd06de0c2bde04791d2bb00e3cd5da3f',
      );
      // Same analyte/value/units under another panel = another row.
      expect(
        labRowIdentityKey(
          reportIdentityKey: reportKey,
          panelName: 'Panel B',
          analyteName: 'Canaryzyme X',
          resultLiteral: '23.6',
          units: 'ng/mL',
        ),
        '83becfc568f5de28a5392df255ca0ab1a16305aa05a69ee92ef355ca999dc8f6',
      );
    });
  });
}
