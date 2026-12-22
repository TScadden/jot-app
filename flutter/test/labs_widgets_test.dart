// Labs widget/gate tests: tile visibility (C1), preview stores
// nothing before confirm (C3), sharing toggles default OFF with
// confirm-on-ON (A6), routed-import Undo deletes (router).
// Synthetic fixtures only.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_document_router.dart';
import 'package:tabs_lab/src/features/tools/labs_import_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/tools_screen.dart';

import 'labs_fixtures.dart';

class FakeLabsApi extends LabsApi {
  // This fixture supplies live DTOs, not an authenticated device
  // storage session. Explicitly model a cache miss; the separate Labs
  // offline suite exercises the real owner-bound cache.
  @override
  Future<List<LabReportSummary>?> lastKnownReports() async => null;

  @override
  Future<LabReportDetail?> lastKnownReport(String id) async => null;

  @override
  Future<LabTrend?> lastKnownTrend(String id) async => null;

  int importCalls = 0;
  final List<String> deletedIds = [];
  final List<(String, bool)> toggleCalls = [];
  LabReportDetail detail;

  FakeLabsApi(this.detail);

  @override
  Future<LabImportReceipt> importReport(LabReportDraft draft) async {
    importCalls++;
    return const LabImportReceipt(
      reportId: 'report-canary-1',
      reportAlreadyOnFile: false,
      resultsImported: 2,
      duplicatesSkipped: 0,
      flaggedCount: 1,
      panelCount: 1,
    );
  }

  @override
  Future<LabReportDetail> fetchReport(String id) async => detail;

  @override
  Future<void> deleteReport(String id) async => deletedIds.add(id);

  @override
  Future<void> setIncludeInReports(String id, bool enabled) async {
    toggleCalls.add(('reports', enabled));
    detail = LabReportDetail(
      summary: LabReportSummary(
        id: detail.summary.id,
        drawDate: detail.summary.drawDate,
        reportedDate: detail.summary.reportedDate,
        orderingClinician: detail.summary.orderingClinician,
        source: detail.summary.source,
        panelCount: detail.summary.panelCount,
        resultCount: detail.summary.resultCount,
        flaggedCount: detail.summary.flaggedCount,
        panelNames: detail.summary.panelNames,
        includeInReports: enabled,
        includeInFriendSharing: detail.summary.includeInFriendSharing,
      ),
      results: detail.results,
    );
  }

  @override
  Future<void> setIncludeInFriendSharing(String id, bool enabled) async {
    toggleCalls.add(('friends', enabled));
  }
}

class _FixedReader implements PdfTextLayerReader {
  final PdfTextDocument doc;
  const _FixedReader(this.doc);
  @override
  Future<PdfTextDocument> read(Uint8List bytes) async => doc;
}

LabReportDetail cannedDetail() => const LabReportDetail(
      summary: LabReportSummary(
        id: 'report-canary-1',
        drawDate: '2026-02-04',
        reportedDate: '2026-02-12',
        orderingClinician: 'CANARY MD',
        source: 'labcorp_pdf',
        panelCount: 1,
        resultCount: 1,
        flaggedCount: 0,
        panelNames: ['CANARY PANEL A'],
        includeInReports: false,
        includeInFriendSharing: false,
      ),
      results: [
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

void main() {
  group('tile gating (C1)', () {
    test('defaultToolTiles is unchanged: no labs tile by default', () {
      expect(defaultToolTiles.map((t) => t.id), isNot(contains('labs')));
      final applied = applyTileOrder(
          defaultToolTiles, defaultToolTiles.map((t) => t.id).toList());
      expect(applied.map((t) => t.id), isNot(contains('labs')));
    });

    test('labs tile has no NEW tag and places after Blood Pressure', () {
      expect(labsToolTile.title, LabsCopy.tileTitle);
      expect(labsToolTile.description, LabsCopy.tileDescription);
      expect(labsToolTile.title, isNot(contains('NEW')));
      expect(labsToolTile.description, isNot(contains('NEW')));
      final placed = placeLabsTile(List.of(defaultToolTiles), const []);
      final ids = placed.map((t) => t.id).toList();
      expect(ids.indexOf('labs'), ids.indexOf('blood_pressure') + 1);
    });
  });

  group('import preview (C3)', () {
    testWidgets('nothing is stored before the user confirms',
        (tester) async {
      final api = FakeLabsApi(cannedDetail());
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            flag: 'Low',
            units: 'ng/mL',
            range: '30.0-100.0');
        addRow(b, y + 14,
            analyte: 'Canary Count',
            result: '7',
            units: 'g/L',
            range: '4.0-9.0');
      });
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => LabsImportFlow.startWithPicked(
              context,
              LabsPickedPdf(name: 'canary.pdf', bytes: Uint8List(4)),
              api: api,
              reader: _FixedReader(doc),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Preview is showing; the API has NOT been called.
      expect(find.text(LabsCopy.importN(2)), findsOneWidget);
      expect(api.importCalls, 0);

      await tester.tap(find.text(LabsCopy.importN(2)));
      await tester.pumpAndSettle();
      expect(api.importCalls, 1);
      expect(find.text(LabsCopy.landedTitle), findsOneWidget);
    });
  });

  group('sharing toggles (A6)', () {
    testWidgets('default OFF; turning ON requires confirmation',
        (tester) async {
      final api = FakeLabsApi(cannedDetail());
      await tester.pumpWidget(MaterialApp(
        home: LabsReportDetailScreen(reportId: 'report-canary-1', api: api),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Canaryzyme X'), findsOneWidget);

      // Open the menu: both toggles render unchecked.
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      final reportsItem = find.text(LabsCopy.menuIncludeInReports);
      expect(reportsItem, findsOneWidget);
      final menuItems = tester
          .widgetList(find.byWidgetPredicate(
              (w) => w.runtimeType.toString().startsWith('CheckedPopupMenuItem')))
          .toList();
      expect(menuItems, hasLength(2));
      expect((menuItems.first as dynamic).checked, isFalse);

      // Tap it: a confirmation dialog appears; nothing saved yet.
      await tester.tap(reportsItem);
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.turnOn), findsOneWidget);
      expect(api.toggleCalls, isEmpty);

      // Cancel: still nothing saved.
      await tester.tap(find.text(LabsCopy.cancel));
      await tester.pumpAndSettle();
      expect(api.toggleCalls, isEmpty);

      // Again, and confirm: exactly one save, with true.
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.menuIncludeInReports));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.turnOn));
      await tester.pumpAndSettle();
      expect(api.toggleCalls, [('reports', true)]);
    });
  });

  group('routed import Undo', () {
    testWidgets('Undo on the routed snackbar deletes the report',
        (tester) async {
      final api = FakeLabsApi(cannedDetail());
      final doc = labDoc((b, y) {
        addRow(b, y,
            analyte: 'Canaryzyme X',
            result: '23.6',
            units: 'ng/mL',
            range: '30.0-100.0');
      });
      Future<void>? routing;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => routing = runLabsRouting(
                context,
                fileName: 'canary.pdf',
                pdfBytes: Uint8List(4),
                api: api,
                reader: _FixedReader(doc),
              ),
              child: const Text('route'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('route'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.importN(1)));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(LabsCopy.done));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.done));
      await tester.pumpAndSettle();

      await routing;
      await tester.pumpAndSettle();
      // The routed snackbar offers Undo; tapping it deletes.
      expect(find.text(LabsCopy.routedSaved), findsOneWidget);
      await tester.tap(find.text(LabsCopy.undo));
      await tester.pumpAndSettle();
      expect(api.deletedIds, ['report-canary-1']);
    });
  });
}
