import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/heart/heart_spike_review_screen.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_document_router.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';

import 'labs_fixtures.dart';
import 'labs_widgets_test.dart' show FakeLabsApi, cannedDetail;
import 'runs_tool_screen_test.dart' show pumpRunDeletion;
import 'test_helpers.dart';

Future<void> expectAutoDismiss(
  WidgetTester tester,
  Finder message, {
  String? action,
}) async {
  await tester.pumpAndSettle();
  expect(message, findsOneWidget);
  if (action != null) {
    expect(find.widgetWithText(SnackBarAction, action), findsOneWidget);
  }

  await tester.pump(const Duration(milliseconds: 2900));
  expect(message, findsOneWidget);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pumpAndSettle();
  final dismissed = message.evaluate().isEmpty;

  // Unmount to cancel the SDK timer even on the pre-fix tree.
  await tester.pumpWidget(const SizedBox.shrink());
  expect(dismissed, isTrue, reason: 'SnackBar should time out after 3 seconds');
}

Future<void> pumpWaterUndo(WidgetTester tester, VoidCallback onUndo) async {
  final messenger = GlobalKey<ScaffoldMessengerState>();
  await tester.pumpWidget(
    MaterialApp(scaffoldMessengerKey: messenger, home: const Scaffold()),
  );
  showWaterUndoSnackBar(messenger.currentState, 'Drink added', onUndo);
}

class _LabReader implements PdfTextLayerReader {
  @override
  Future<PdfTextDocument> read(Uint8List bytes) async => labDoc((b, y) {
    addRow(
      b,
      y,
      analyte: 'Canaryzyme X',
      result: '23.6',
      units: 'ng/mL',
      range: '30.0-100.0',
    );
  });
}

TabsBackend logBackend({bool seedEntry = false}) {
  final store = FakeSessionStore()
    ..token = 'test-token'
    ..email = 'snackbar@example.com';
  return TabsBackend(
    sessionStore: store,
    client: MockClient((request) async {
      if (request.url.path == '/api/sync/pull') {
        return http.Response(
          jsonEncode({
            'entries': [
              if (seedEntry)
                {
                  'id': 42,
                  'categoryId': 7,
                  'body': 'Old entry',
                  'chips': '["General"]',
                  'manualText': '',
                  'timestamp': DateTime(
                    2026,
                    11,
                    12,
                    12,
                  ).millisecondsSinceEpoch,
                },
            ],
            'categories': [
              {
                'id': 7,
                'name': 'General',
                'icon': 'circle',
                'colorHex': '#CCCCCC',
                'isDefault': true,
                'sortOrder': 0,
              },
            ],
            'profile': <String, dynamic>{},
            'isUnlimited': true,
            'isAdmin': false,
          }),
          200,
        );
      }
      if (request.url.path.startsWith('/api/sync/entries')) {
        return http.Response('{"ok":true}', 200);
      }
      return http.Response('not found', 404);
    }),
  );
}

LogEntryOutbox inMemoryOutbox() {
  final disk = <String, String>{};
  return LogEntryOutbox.instance
    ..debugReset()
    ..debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async => disk[key] = value,
      delete: (key) async => disk.remove(key),
    );
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);

  testWidgets('Drink added with Undo dismisses automatically', (tester) async {
    var undoCalls = 0;
    await pumpWaterUndo(tester, () => undoCalls++);
    await expectAutoDismiss(tester, find.text('Drink added'), action: 'Undo');
    expect(undoCalls, 0);
  });

  testWidgets('Drink added Undo works within the window', (tester) async {
    var undoCalls = 0;
    await pumpWaterUndo(tester, () => undoCalls++);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(undoCalls, 1);
    expect(find.text('Drink added'), findsNothing);
  });

  testWidgets('Entry removed with Undo dismisses automatically', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: HistoryScreen(
          backend: logBackend(seedEntry: true),
          outbox: inMemoryOutbox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Old entry'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.delete).first);
    await expectAutoDismiss(tester, find.text('Entry removed'), action: 'Undo');
  });

  testWidgets('Run deleted with Undo dismisses automatically', (tester) async {
    await pumpRunDeletion(tester);
    await expectAutoDismiss(tester, find.text('Run deleted'), action: 'Undo');
  });

  testWidgets('Spike report saved with Share dismisses automatically', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: HeartSpikeReviewScreen(
          samples: [
            HrSample(
              timeMs: DateTime(2026, 10, 16, 8).millisecondsSinceEpoch,
              bpm: 60,
            ),
            HrSample(
              timeMs: DateTime(2026, 10, 16, 9).millisecondsSinceEpoch,
              bpm: 130,
            ),
          ],
          dateStr: '2026-10-16',
          now: () => DateTime(2026, 10, 16, 14, 5),
          savePdf: (bytes, name) async => '/docs/$name',
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.download));
    await expectAutoDismiss(
      tester,
      find.text('Spike report saved'),
      action: 'Share',
    );
  });

  testWidgets('Routed lab import with Undo dismisses automatically', (
    tester,
  ) async {
    final api = FakeLabsApi(cannedDetail());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => runLabsRouting(
                context,
                fileName: 'canary.pdf',
                pdfBytes: Uint8List(4),
                api: api,
                reader: _LabReader(),
              ),
              child: const Text('route'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('route'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(LabsCopy.importN(1)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(LabsCopy.done));
    await tester.pumpAndSettle();
    await tester.tap(find.text(LabsCopy.done));
    await expectAutoDismiss(
      tester,
      find.text(LabsCopy.routedSaved),
      action: LabsCopy.undo,
    );
    expect(api.deletedIds, isEmpty);
  });

  testWidgets('Entry logged is visible at 2.9s and dismisses at 3s', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: QuickLogScreen(backend: logBackend(), outbox: inMemoryOutbox()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Headache');
    await tester.pump();
    await tester.tap(find.byTooltip('Log typed note'));
    await expectAutoDismiss(tester, find.textContaining('Entry logged'));
  });
}
