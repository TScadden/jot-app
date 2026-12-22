// Labs batch import tests (ACCEPTANCE B-1…B-6 + marker + strings).
//
// Fake multi-picker (mixed entries incl. a failure entry and a
// BATCH_LIMIT entry), fake reader outcomes per state, fake API
// receipts (fresh import / already-on-file / partial-duplicate /
// throw). Synthetic fixtures only.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_batch_import.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_import_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';

import 'labs_fixtures.dart';

// ── Fixture documents ─────────────────────────────────────────────

PdfTextDocument twoRowDoc() => labDoc((b, y) {
  addRow(
    b,
    y,
    analyte: 'Canaryzyme X',
    result: '23.6',
    flag: 'Low',
    units: 'ng/mL',
    range: '30.0-100.0',
  );
  addRow(
    b,
    y + 14,
    analyte: 'Canary Count',
    result: '7',
    units: 'g/L',
    range: '4.0-9.0',
  );
});

PdfTextDocument oneRowDocB() => labDoc((b, y) {
  addRow(
    b,
    y,
    analyte: 'Beta Thing',
    result: '5',
    units: 'g/L',
    range: '4.0-9.0',
  );
}, panel: 'CANARY PANEL B');

PdfTextDocument unreadableRowDoc() => labDoc((b, y) {
  addRow(
    b,
    y,
    analyte: 'Canaryzyme X',
    result: '23.6',
    units: 'ng/mL',
    range: '30.0-100.0',
  );
  // Analyte + units/range but NO result: a named unreadable row.
  addRow(b, y + 14, analyte: 'Canary Missing', units: 'g/L', range: '4.0-9.0');
});

PdfTextDocument imageOnlyDoc() => const PdfTextDocument([
  PdfPageText(pageNumber: 1, width: 612, height: 792, runs: []),
]);

PdfTextDocument nonLabDoc() {
  final b = FixtureBuilder(1);
  b.words(36, 100, 'Hello there general document');
  return PdfTextDocument([b.build()]);
}

LabReportDraft draftOf(PdfTextDocument doc) =>
    (parseLabTextDocument(doc) as LabParseReadable).report;

// ── Fakes ─────────────────────────────────────────────────────────

class _MapReader implements PdfTextLayerReader {
  final Map<String, PdfTextDocument> docs;
  const _MapReader(this.docs);
  @override
  Future<PdfTextDocument> read(Uint8List bytes) async {
    final doc = docs[String.fromCharCodes(bytes)];
    if (doc == null) throw const PdfTextLayerException('MALFORMED');
    return doc;
  }
}

class _ControlledReader implements PdfTextLayerReader {
  final List<Completer<PdfTextDocument>> _pending = [];
  @override
  Future<PdfTextDocument> read(Uint8List bytes) {
    final c = Completer<PdfTextDocument>();
    _pending.add(c);
    return c.future;
  }

  void completeNext(PdfTextDocument doc) => _pending.removeAt(0).complete(doc);
}

class FakeBatchApi extends LabsApi {
  // This fixture supplies live DTOs, not an authenticated device
  // storage session. Explicitly model a cache miss; the separate Labs
  // offline suite exercises the real owner-bound cache.
  @override
  Future<List<LabReportSummary>?> lastKnownReports() async => null;

  @override
  Future<LabReportDetail?> lastKnownReport(String id) async => null;

  @override
  Future<LabTrend?> lastKnownTrend(String id) async => null;

  int attempts = 0;
  LabImportReceipt? lastReceipt;
  Completer<void>? importGate;

  final Map<String, String> _ids = {};
  final Set<String> _onFile = {};
  final Set<String> _failOnce = {};
  final Map<String, int> _partial = {};

  void seedOnFile(LabReportDraft d) => _onFile.add(d.reportIdentityKey);
  void failOnceFor(LabReportDraft d) => _failOnce.add(d.reportIdentityKey);
  void seedPartialFor(LabReportDraft d, int skipped) =>
      _partial[d.reportIdentityKey] = skipped;

  @override
  Future<LabImportReceipt> importReport(LabReportDraft draft) async {
    attempts++;
    final gate = importGate;
    if (gate != null) await gate.future;
    final key = draft.reportIdentityKey;
    if (_failOnce.remove(key)) throw const LabsApiException('SERVER');
    final id = _ids.putIfAbsent(key, () => 'report-${_ids.length + 1}');
    final skipped = _partial.remove(key);
    if (skipped != null) {
      _onFile.add(key);
      return lastReceipt = LabImportReceipt(
        reportId: id,
        reportAlreadyOnFile: true,
        resultsImported: draft.resultCount - skipped,
        duplicatesSkipped: skipped,
        flaggedCount: draft.flaggedCount,
        panelCount: draft.panelCount,
      );
    }
    if (_onFile.contains(key)) {
      return lastReceipt = LabImportReceipt(
        reportId: id,
        reportAlreadyOnFile: true,
        resultsImported: 0,
        duplicatesSkipped: draft.resultCount,
        flaggedCount: draft.flaggedCount,
        panelCount: draft.panelCount,
      );
    }
    _onFile.add(key);
    return lastReceipt = LabImportReceipt(
      reportId: id,
      reportAlreadyOnFile: false,
      resultsImported: draft.resultCount,
      duplicatesSkipped: 0,
      flaggedCount: draft.flaggedCount,
      panelCount: draft.panelCount,
    );
  }

  @override
  Future<LabReportDetail> fetchReport(String id) async => LabReportDetail(
    summary: LabReportSummary(
      id: id,
      drawDate: '2026-02-04',
      reportedDate: '2026-02-12',
      orderingClinician: 'CANARY MD',
      source: 'labcorp_pdf',
      panelCount: 1,
      resultCount: 1,
      flaggedCount: 0,
      panelNames: const ['CANARY PANEL A'],
      includeInReports: false,
      includeInFriendSharing: false,
    ),
    results: const [
      LabResultRow(
        id: 'result-canary-1',
        panelName: 'CANARY PANEL A',
        analyteName: 'Canaryzyme X',
        resultLiteral: '23.6',
        resultNumeric: 23.6,
        flag: null,
        units: 'ng/mL',
        referenceInterval: '30.0-100.0',
        prevResultLiteral: null,
        prevResultDate: null,
        rowOrder: 0,
      ),
    ],
  );
}

class FakeMultiPicker extends KnowledgeDocumentPicker {
  List<PickedDocumentEntry>? result;
  int calls = 0;
  @override
  Future<List<PickedDocumentEntry>?> pickDocuments() async {
    calls++;
    return result;
  }
}

LabsBatchEntry pdfEntry(String name, String key) => LabsBatchEntry(
  name: name,
  picked: LabsPickedPdf(name: name, bytes: Uint8List.fromList(key.codeUnits)),
);

Future<void> pumpBatch(
  WidgetTester tester, {
  required List<LabsBatchEntry> entries,
  required FakeBatchApi api,
  required PdfTextLayerReader reader,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: LabsBatchImportScreen(entries: entries, api: api, reader: reader),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Juno strings (exact)', () {
    test('batch strings match the ruled pass verbatim', () {
      expect(LabsCopy.chooseFiles, 'Choose PDFs');
      expect(LabsCopy.chooseDifferentFiles, 'Choose different PDFs');
      expect(LabsCopy.selectedCount(1), '1 file selected');
      expect(LabsCopy.selectedCount(4), '4 files selected');
      expect(LabsCopy.batchReviewTitle, 'Review imports');
      expect(LabsCopy.batchReading(2, 5), 'Reading file 2 of 5…');
      expect(LabsCopy.batchImporting(1, 3), 'Importing file 1 of 3…');
      expect(LabsCopy.importNReports(1), 'Import 1 report');
      expect(LabsCopy.importNReports(3), 'Import 3 reports');
      expect(LabsCopy.outcomeImported, 'Imported');
      expect(LabsCopy.outcomeAlreadyImported, 'Already imported');
      expect(LabsCopy.outcomeNotALab, 'Not a lab report');
      expect(LabsCopy.outcomeNotReadable, 'Not readable yet');
      expect(LabsCopy.outcomeUnreadable, "Couldn't be read");
      expect(LabsCopy.outcomeSaveFailed, "Couldn't save — tap to retry");
      expect(
        LabsCopy.outcomeBatchLimit,
        'Not added — a batch holds up to 20 files',
      );
      expect(LabsCopy.fileNotPdf, "This file isn't a PDF.");
      expect(LabsCopy.batchNothingReady, 'No reports here can be imported');
      expect(LabsCopy.batchReviewSummary(3, 5), '3 of 5 ready to import');
      expect(LabsCopy.batchReviewSummary(0, 4), '0 of 4 ready to import');
      expect(LabsCopy.pickSubtitleBatch, contains('never uploaded'));
    });
  });

  group('batch ship marker (runtime path)', () {
    tearDown(() => LabsBatchGate.lastDecision = null);

    test('marker flows through LabsBatchDecision, not a bare const', () {
      expect(labsBatchImportMarker, 'labs_batch_import_v1');
      const d = LabsBatchDecision(fileCount: 3);
      expect(d.marker, 'labs_batch_import_v1');
      expect(d.on, isTrue);
      expect(d.toString(), contains('labs_batch_import_v1'));
      expect(const LabsBatchDecision(fileCount: 0).on, isFalse);

      expect(LabsBatchGate.enabledForCount(2), isTrue);
      expect(LabsBatchGate.lastDecision, isNotNull);
      expect(LabsBatchGate.lastDecision!.marker, 'labs_batch_import_v1');
      expect(LabsBatchGate.lastDecision!.fileCount, 2);
    });
  });

  group('pickDocuments channel parsing', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/pick_multi');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('mixed entries parse: success, failure, BATCH_LIMIT', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'pickDocumentFiles');
            return [
              {
                'name': 'a.pdf',
                'mimeType': 'application/pdf',
                'base64Data': base64Encode(utf8.encode('bytes-a')),
              },
              {'name': 'b.pdf', 'errorCode': 'READ_FAILED'},
              {'name': 'c.pdf', 'errorCode': 'BATCH_LIMIT'},
            ];
          });
      final picker = KnowledgeDocumentPicker(channel: channel);
      final entries = await picker.pickDocuments();
      expect(entries, hasLength(3));
      expect(entries![0].isSuccess, isTrue);
      expect(entries[0].file!.name, 'a.pdf');
      expect(entries[1].isSuccess, isFalse);
      expect(entries[1].errorCode, 'READ_FAILED');
      expect(entries[2].errorCode, 'BATCH_LIMIT');
    });

    test('null from the channel is a cancel', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
      final picker = KnowledgeDocumentPicker(channel: channel);
      expect(await picker.pickDocuments(), isNull);
    });

    test('entry conversion: non-PDF flagged, bytes dropped', () {
      final entry = LabsBatchEntry.fromPick(
        const PickedDocumentEntry(
          name: 'notes.txt',
          file: PickedKnowledgeFile(
            name: 'notes.txt',
            mimeType: 'text/plain',
            base64Data: 'aGVsbG8=',
          ),
        ),
      );
      expect(entry.isPdf, isFalse);
      expect(entry.picked, isNull);
    });
  });

  group('B-1 mixed set review', () {
    testWidgets('all five files listed with the right pre-import '
        'states; confirm imports only the readable ones', (tester) async {
      // The scanned row legitimately grew (Juno S-36 note + S-05 line,
      // Labs AI fallback): give the surface room so all five rows
      // build inside the ListView cache extent.
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final api = FakeBatchApi();
      final reader = _MapReader({
        'bytes-a': twoRowDoc(),
        'bytes-b': oneRowDocB(),
        'bytes-img': imageOnlyDoc(),
        'bytes-nonlab': nonLabDoc(),
      });
      await pumpBatch(
        tester,
        api: api,
        reader: reader,
        entries: [
          pdfEntry('a.pdf', 'bytes-a'),
          pdfEntry('b.pdf', 'bytes-b'),
          pdfEntry('img.pdf', 'bytes-img'),
          pdfEntry('nonlab.pdf', 'bytes-nonlab'),
          const LabsBatchEntry(name: 'notes.txt', isPdf: false),
        ],
      );

      expect(find.text(LabsCopy.batchReviewTitle), findsOneWidget);
      expect(find.text(LabsCopy.batchReviewSummary(2, 5)), findsOneWidget);
      expect(find.text(LabsCopy.importNReports(2)), findsOneWidget);
      expect(find.text(LabsCopy.outcomeNotReadable), findsOneWidget);
      // Juno S-05 (Labs AI fallback): with the fallback unavailable,
      // the not-readable row carries the S-05 line, not the retired
      // v1 body (JUNO-GAP-RESOLUTION Item 5).
      expect(find.text(LabsAiCopy.unavailable), findsOneWidget);
      expect(find.text(LabsCopy.outcomeNotALab), findsOneWidget);
      expect(find.text(LabsCopy.unrecognizedNoTable), findsOneWidget);
      expect(find.text(LabsCopy.fileNotPdf), findsOneWidget);
      // C3: nothing stored before the confirm tap.
      expect(api.attempts, 0);

      await tester.tap(find.text(LabsCopy.importNReports(2)));
      await tester.pumpAndSettle();
      expect(api.attempts, 2);
      expect(find.text(LabsCopy.outcomeImported), findsNWidgets(2));
      expect(find.text(LabsCopy.done), findsOneWidget);
    });

    testWidgets('picker failure + BATCH_LIMIT entries get explained '
        'rows and nothing imports', (tester) async {
      final api = FakeBatchApi();
      await pumpBatch(
        tester,
        api: api,
        reader: const _MapReader({}),
        entries: const [
          LabsBatchEntry(name: 'gone.pdf', errorCode: 'READ_FAILED'),
          LabsBatchEntry(name: 'extra.pdf', errorCode: 'BATCH_LIMIT'),
        ],
      );
      expect(find.text(LabsCopy.batchReviewSummary(0, 2)), findsOneWidget);
      expect(find.text(LabsCopy.batchNothingReady), findsOneWidget);
      expect(find.text(LabsCopy.outcomeUnreadable), findsOneWidget);
      expect(find.text(LabsCopy.unrecognizedFile), findsOneWidget);
      expect(find.text(LabsCopy.outcomeBatchLimit), findsWidgets);
      // Juno item 6 condition: no import button at ready 0.
      expect(
        find.byKey(const ValueKey('labs_batch_import_confirm')),
        findsNothing,
      );
      expect(api.attempts, 0);
    });

    testWidgets('B2: a readable row expands to its unreadable lines', (
      tester,
    ) async {
      final api = FakeBatchApi();
      await pumpBatch(
        tester,
        api: api,
        reader: _MapReader({'bytes-u': unreadableRowDoc()}),
        entries: [pdfEntry('u.pdf', 'bytes-u')],
      );
      expect(find.text(LabsCopy.needsALook(1)), findsOneWidget);
      await tester.tap(find.text(LabsCopy.needsALook(1)));
      await tester.pumpAndSettle();
      expect(
        find.text(LabsCopy.unreadableMissing('Canary Missing')),
        findsOneWidget,
      );
      expect(api.attempts, 0);
    });
  });

  group('B-2 / partial duplicate receipt mapping', () {
    testWidgets('a report already on file reads Already imported, '
        '0 new results', (tester) async {
      final api = FakeBatchApi()..seedOnFile(draftOf(twoRowDoc()));
      await pumpBatch(
        tester,
        api: api,
        reader: _MapReader({'bytes-a': twoRowDoc()}),
        entries: [pdfEntry('a.pdf', 'bytes-a')],
      );
      await tester.tap(find.text(LabsCopy.importNReports(1)));
      await tester.pumpAndSettle();
      expect(api.lastReceipt!.reportAlreadyOnFile, isTrue);
      expect(api.lastReceipt!.resultsImported, 0);
      expect(find.text(LabsCopy.outcomeAlreadyImported), findsOneWidget);
      expect(find.text(LabsCopy.outcomeImported), findsNothing);
    });

    testWidgets('a partial-duplicate receipt reads Imported', (tester) async {
      final api = FakeBatchApi()..seedPartialFor(draftOf(twoRowDoc()), 1);
      await pumpBatch(
        tester,
        api: api,
        reader: _MapReader({'bytes-a': twoRowDoc()}),
        entries: [pdfEntry('a.pdf', 'bytes-a')],
      );
      await tester.tap(find.text(LabsCopy.importNReports(1)));
      await tester.pumpAndSettle();
      expect(api.lastReceipt!.resultsImported, 1);
      expect(find.text(LabsCopy.outcomeImported), findsOneWidget);
      expect(find.text(LabsCopy.outcomeAlreadyImported), findsNothing);
    });
  });

  group('B-3 within-batch duplicate', () {
    testWidgets('the same file twice: first imported, second already '
        'imported', (tester) async {
      final api = FakeBatchApi();
      await pumpBatch(
        tester,
        api: api,
        reader: _MapReader({'bytes-a': twoRowDoc()}),
        entries: [
          pdfEntry('a.pdf', 'bytes-a'),
          pdfEntry('a-copy.pdf', 'bytes-a'),
        ],
      );
      expect(find.text(LabsCopy.batchReviewSummary(2, 2)), findsOneWidget);
      await tester.tap(find.text(LabsCopy.importNReports(2)));
      await tester.pumpAndSettle();
      expect(api.attempts, 2);
      expect(find.text(LabsCopy.outcomeImported), findsOneWidget);
      expect(find.text(LabsCopy.outcomeAlreadyImported), findsOneWidget);
    });
  });

  group('B-4 cancel at review', () {
    testWidgets('cancel stores nothing (zero import calls)', (tester) async {
      final api = FakeBatchApi();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => LabsBatchImportScreen(
                    entries: [pdfEntry('a.pdf', 'bytes-a')],
                    api: api,
                    reader: _MapReader({'bytes-a': twoRowDoc()}),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.importNReports(1)), findsOneWidget);
      await tester.tap(find.text(LabsCopy.cancel));
      await tester.pumpAndSettle();
      expect(find.text('open'), findsOneWidget);
      expect(api.attempts, 0);
    });
  });

  group('B-5 save failure + per-file retry', () {
    testWidgets('a mid-batch failure ends Couldn\'t save, the rest '
        'completes, and tapping the row retries to success', (tester) async {
      final api = FakeBatchApi()..failOnceFor(draftOf(twoRowDoc()));
      await pumpBatch(
        tester,
        api: api,
        reader: _MapReader({'bytes-a': twoRowDoc(), 'bytes-b': oneRowDocB()}),
        entries: [pdfEntry('a.pdf', 'bytes-a'), pdfEntry('b.pdf', 'bytes-b')],
      );
      await tester.tap(find.text(LabsCopy.importNReports(2)));
      await tester.pumpAndSettle();
      expect(api.attempts, 2);
      expect(find.text(LabsCopy.outcomeSaveFailed), findsOneWidget);
      expect(find.text(LabsCopy.outcomeImported), findsOneWidget);

      // The row itself is the retry tap target (Juno item 7).
      await tester.tap(find.text(LabsCopy.outcomeSaveFailed));
      await tester.pumpAndSettle();
      expect(api.attempts, 3);
      expect(find.text(LabsCopy.outcomeSaveFailed), findsNothing);
      expect(find.text(LabsCopy.outcomeImported), findsNWidgets(2));
    });
  });

  group('B-6 progress k-of-N in both phases', () {
    testWidgets('reading and importing progress reflect k of N', (
      tester,
    ) async {
      final api = FakeBatchApi();
      final reader = _ControlledReader();
      await tester.pumpWidget(
        MaterialApp(
          home: LabsBatchImportScreen(
            entries: [
              pdfEntry('a.pdf', 'bytes-a'),
              pdfEntry('b.pdf', 'bytes-b'),
            ],
            api: api,
            reader: reader,
          ),
        ),
      );
      await tester.pump();
      expect(find.text(LabsCopy.batchReading(1, 2)), findsOneWidget);
      reader.completeNext(twoRowDoc());
      await tester.pump();
      await tester.pump();
      expect(find.text(LabsCopy.batchReading(2, 2)), findsOneWidget);
      reader.completeNext(oneRowDocB());
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.batchReviewSummary(2, 2)), findsOneWidget);

      api.importGate = Completer<void>();
      await tester.tap(find.text(LabsCopy.importNReports(2)));
      await tester.pump();
      expect(find.text(LabsCopy.batchImporting(1, 2)), findsOneWidget);
      api.importGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.outcomeImported), findsNWidgets(2));
    });
  });

  group('imported rows open the report detail', () {
    testWidgets('tapping an imported row opens its report', (tester) async {
      final api = FakeBatchApi();
      await pumpBatch(
        tester,
        api: api,
        reader: _MapReader({'bytes-a': twoRowDoc()}),
        entries: [pdfEntry('a.pdf', 'bytes-a')],
      );
      await tester.tap(find.text(LabsCopy.importNReports(1)));
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.outcomeImported), findsOneWidget);
      await tester.tap(find.text('a.pdf'));
      await tester.pumpAndSettle();
      expect(find.byType(LabsReportDetailScreen), findsOneWidget);
      expect(find.text('Canaryzyme X'), findsWidgets);
    });
  });

  group('pick sheet goes multi', () {
    testWidgets('selected-file list + count, Continue returns the '
        'batch entries', (tester) async {
      final picker = FakeMultiPicker()
        ..result = [
          PickedDocumentEntry(
            name: 'a.pdf',
            file: PickedKnowledgeFile(
              name: 'a.pdf',
              mimeType: 'application/pdf',
              base64Data: base64Encode(utf8.encode('bytes-a')),
            ),
          ),
          PickedDocumentEntry(
            name: 'b.pdf',
            file: PickedKnowledgeFile(
              name: 'b.pdf',
              mimeType: 'application/pdf',
              base64Data: base64Encode(utf8.encode('bytes-b')),
            ),
          ),
          const PickedDocumentEntry(name: 'c.pdf', errorCode: 'BATCH_LIMIT'),
        ];
      List<LabsBatchEntry>? captured;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                captured = await showModalBottomSheet<List<LabsBatchEntry>>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => LabsPickSheet(picker: picker),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.pickSubtitleBatch), findsOneWidget);
      expect(find.text(LabsCopy.chooseFiles), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('labs_choose_pdf')));
      await tester.pumpAndSettle();
      expect(picker.calls, 1);
      expect(find.text(LabsCopy.selectedCount(3)), findsOneWidget);
      expect(find.text(LabsCopy.chooseDifferentFiles), findsOneWidget);
      expect(find.text('a.pdf'), findsOneWidget);
      expect(find.text('c.pdf'), findsOneWidget);
      expect(find.text(LabsCopy.outcomeBatchLimit), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('labs_pick_continue')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('labs_pick_continue')));
      await tester.pumpAndSettle();
      expect(captured, hasLength(3));
      expect(captured![0].picked, isNotNull);
      expect(captured![1].picked, isNotNull);
      expect(captured![2].errorCode, 'BATCH_LIMIT');
    });
  });
}
