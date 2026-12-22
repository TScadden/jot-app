// Labs A4 app-side sink-capture canary test (Vera condition C-APP-3,
// VERA-REVIEW.md R-3).
//
// A canary import (synthetic canary analyte/value strings) runs
// through preview → import (fake API) → detail → trend →
// sharing-toggle paths, plus the failure paths of each, with the
// app's reachable sinks captured. Zero canary strings may appear in
// any captured sink. (Canary strings appearing on SCREEN are the
// feature working — display is not a sink.)
//
// Sinks covered — exactly the ones Vera's spec names:
//  1. debugPrint/log output: `debugPrint` is overridden for the
//     whole run and every message recorded. (Flutter's print/log
//     surface is debugPrint; the labs code contains no print,
//     debugPrint, or dart:developer log call at all — grep-verified
//     in VERA-REVIEW.md R-3 — and a plain-test Zone print capture
//     below covers `print` for the non-widget paths.)
//  2. Thrown-exception `toString()`s: every exception the fake API
//     throws is recorded at the throw site and again where the test
//     catches it directly; the `toString()` of every labs model
//     object holding canary data is collected too.
//  3. Error-reporting hook: `FlutterError.onError` is wrapped with a
//     recorder (delegating to the previous handler) and the test
//     binding's captured exceptions are drained after every phase.
//     The labs code has NO Sentry/Crashlytics/analytics call site
//     (grep-verified, VERA-REVIEW.md R-3), so FlutterError is the
//     only error-reporting hook the labs code can reach; the
//     on-device run against the real SDKs is founder-stage per R-3.
//
// Positive controls (a probe through debugPrint and through the
// Zone print capture) prove the captures are live, so a silent sink
// cannot pass vacuously.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_import_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';

import 'labs_fixtures.dart';

// ── Canary strings: unique markers that must never reach a sink ───
const kCanaryAnalyte = 'ZZCANARY Analyte Alpha';
const kCanaryAnalyte2 = 'ZZCANARY Analyte Beta';
const kCanaryPanel = 'ZZCANARY PANEL Q7';
const kCanaryValue = '98765.43';
const kCanaryPrev = '98764.10';
const kCanaryTextValue = 'ZZCANARYPOSITIVE';
const kCanaryUnits = 'zzUnit';
const kCanaryRange = '111.1-222.2';
const kCanaryClinician = 'ZZCANARY CLINICIAN';
const kCanaryFixtureClinician = 'CANARY MD'; // labs_fixtures banner
const kCanaryFileName = 'zzcanary-file.pdf';

const kCanaries = [
  kCanaryAnalyte,
  kCanaryAnalyte2,
  kCanaryPanel,
  kCanaryValue,
  kCanaryPrev,
  kCanaryTextValue,
  kCanaryUnits,
  kCanaryRange,
  kCanaryClinician,
  kCanaryFixtureClinician,
  kCanaryFileName,
];

void expectNoCanary(Iterable<String> sink, String sinkName) {
  final joined = sink.join('\n');
  for (final c in kCanaries) {
    expect(joined, isNot(contains(c)),
        reason: 'canary "$c" leaked into sink: $sinkName');
  }
}

class _FixedReader implements PdfTextLayerReader {
  final PdfTextDocument doc;
  const _FixedReader(this.doc);
  @override
  Future<PdfTextDocument> read(Uint8List bytes) async => doc;
}

LabResultRow canaryRow({
  String id = 'zzcanary-result-1',
  String analyte = kCanaryAnalyte,
  String literal = kCanaryValue,
  double? numeric = 98765.43,
  LabFlag? flag = LabFlag.low,
  int order = 0,
}) =>
    LabResultRow(
      id: id,
      panelName: kCanaryPanel,
      analyteName: analyte,
      resultLiteral: literal,
      resultNumeric: numeric,
      flag: flag,
      units: kCanaryUnits,
      referenceInterval: kCanaryRange,
      prevResultLiteral: kCanaryPrev,
      prevResultDate: '2025-09-24',
      rowOrder: order,
    );

LabReportDetail canaryDetail() => LabReportDetail(
      summary: const LabReportSummary(
        id: 'zzcanary-report-1',
        drawDate: '2026-02-04',
        reportedDate: '2026-02-12',
        orderingClinician: kCanaryClinician,
        source: 'labcorp_pdf',
        panelCount: 1,
        resultCount: 2,
        flaggedCount: 2,
        panelNames: [kCanaryPanel],
        includeInReports: false,
        includeInFriendSharing: false,
      ),
      results: [
        canaryRow(),
        canaryRow(
          id: 'zzcanary-result-2',
          analyte: kCanaryAnalyte2,
          literal: kCanaryTextValue,
          numeric: null,
          flag: LabFlag.abnormal,
          order: 1,
        ),
      ],
    );

LabTrend canaryTrend() => LabTrend(
      analyteName: kCanaryAnalyte,
      units: kCanaryUnits,
      points: [
        LabTrendPoint(
          reportId: 'zzcanary-report-0',
          drawDate: '2025-09-24',
          resultLiteral: kCanaryPrev,
          resultNumeric: 98764.10,
          flag: null,
          units: kCanaryUnits,
          referenceInterval: kCanaryRange,
          reportPanelNames: const [kCanaryPanel],
        ),
        LabTrendPoint(
          reportId: 'zzcanary-report-1',
          drawDate: '2026-02-04',
          resultLiteral: kCanaryValue,
          resultNumeric: 98765.43,
          flag: LabFlag.low,
          units: kCanaryUnits,
          referenceInterval: kCanaryRange,
          reportPanelNames: const [kCanaryPanel],
        ),
      ],
    );

/// Fake API in the shape of labs_widgets_test.dart's FakeLabsApi,
/// extended with trend + failure modes. Every exception it throws is
/// recorded into [thrownStrings] at the throw site (sink 2).
class FakeCanaryApi extends LabsApi {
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
  final List<String> thrownStrings = [];
  LabReportDraft? lastDraft;
  LabReportDetail detail;
  bool throwOnImport = false;
  bool throwOnFetch = false;
  bool throwOnTrend = false;
  bool throwOnToggle = false;

  FakeCanaryApi(this.detail);

  Never _fail() {
    const e = LabsApiException('SERVER');
    thrownStrings.add(e.toString());
    throw e;
  }

  @override
  Future<LabImportReceipt> importReport(LabReportDraft draft) async {
    importCalls++;
    lastDraft = draft;
    if (throwOnImport) _fail();
    return const LabImportReceipt(
      reportId: 'zzcanary-report-1',
      reportAlreadyOnFile: false,
      resultsImported: 2,
      duplicatesSkipped: 0,
      flaggedCount: 2,
      panelCount: 1,
    );
  }

  @override
  Future<LabReportDetail> fetchReport(String id) async {
    if (throwOnFetch) _fail();
    return detail;
  }

  @override
  Future<LabTrend> fetchTrend(String resultId) async {
    if (throwOnTrend) _fail();
    return canaryTrend();
  }

  @override
  Future<void> deleteReport(String id) async => deletedIds.add(id);

  @override
  Future<void> setIncludeInReports(String id, bool enabled) async {
    toggleCalls.add(('reports', enabled));
    if (throwOnToggle) _fail();
  }

  @override
  Future<void> setIncludeInFriendSharing(String id, bool enabled) async {
    toggleCalls.add(('friends', enabled));
    if (throwOnToggle) _fail();
  }
}

PdfTextDocument canaryDoc() => labDoc(
      (b, y) {
        addRow(b, y,
            analyte: kCanaryAnalyte,
            result: kCanaryValue,
            flag: 'Low',
            prev: kCanaryPrev,
            prevDate: '09/24/2025',
            units: kCanaryUnits,
            range: kCanaryRange);
        addRow(b, y + 14,
            analyte: kCanaryAnalyte2,
            result: kCanaryTextValue,
            flag: 'Abnormal',
            units: '',
            range: 'Negative');
      },
      panel: kCanaryPanel,
    );

/// Per-test sink capture: installs the debugPrint + FlutterError
/// recorders and returns the two sink lists plus a restore callback.
/// The test binding asserts foundation debug vars are unchanged at
/// test end, so callers MUST invoke restore() before the test body
/// ends (each test below does so in a finally block) — addTearDown
/// runs too late. Also emits the debugPrint positive-control probe.
({List<String> debugSink, List<String> errorSink, void Function() restore})
    installSinks() {
  final debugSink = <String>[];
  final errorSink = <String>[];
  final prevDebugPrint = debugPrint;
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) debugSink.add(message);
  };
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    errorSink.add(details.exceptionAsString());
    prevOnError?.call(details);
  };
  // Positive control: the debugPrint capture is live.
  debugPrint('zz-sink-probe');
  expect(debugSink, contains('zz-sink-probe'));
  return (
    debugSink: debugSink,
    errorSink: errorSink,
    restore: () {
      debugPrint = prevDebugPrint;
      FlutterError.onError = prevOnError;
    },
  );
}

/// Drains any exception the test binding captured into [errorSink]
/// and asserts the framework reported nothing.
void drainFrameworkErrors(WidgetTester tester, List<String> errorSink) {
  final e = tester.takeException();
  if (e != null) errorSink.add('$e');
  expect(e, isNull, reason: 'framework reported: $e');
}

void main() {
  group('A4 canary sink capture (C-APP-3)', () {
    testWidgets('canary through preview → import leaks nothing',
        (tester) async {
      final sinks = installSinks();
      try {
      final api = FakeCanaryApi(canaryDetail());

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => LabsImportFlow.startWithPicked(
              context,
              LabsPickedPdf(name: kCanaryFileName, bytes: Uint8List(4)),
              api: api,
              reader: _FixedReader(canaryDoc()),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      // Preview shows the canary rows on screen (display, not a sink)
      // and nothing has been stored yet.
      expect(find.text(LabsCopy.importN(2)), findsOneWidget);
      expect(find.text(kCanaryAnalyte), findsWidgets);
      expect(api.importCalls, 0);

      await tester.tap(find.text(LabsCopy.importN(2)));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(api.importCalls, 1);
      expect(find.text(LabsCopy.landedTitle), findsOneWidget);
      // The draft the flow built carries the canary (it is the import
      // payload — the legitimate server send, NOT a sink); its
      // toString() must not.
      expect(api.lastDraft, isNotNull);
      sinks.errorSink.add(api.lastDraft.toString());

      expectNoCanary(sinks.debugSink, 'debugPrint/log output');
      expectNoCanary(
          sinks.errorSink, 'FlutterError.onError / model toString');
      expectNoCanary(api.thrownStrings, 'thrown-exception toString()s');
      } finally {
        sinks.restore();
      }
    });

    testWidgets('canary through detail → sharing toggle → trend leaks '
        'nothing', (tester) async {
      final sinks = installSinks();
      try {
      final api = FakeCanaryApi(canaryDetail());

      await tester.pumpWidget(MaterialApp(
        home: LabsReportDetailScreen(
            reportId: 'zzcanary-report-1', api: api),
      ));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(find.text(kCanaryAnalyte), findsWidgets);
      expect(find.textContaining(kCanaryClinician), findsWidgets);

      // Sharing-toggle path (A6: confirm before ON).
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.menuIncludeInReports));
      await tester.pumpAndSettle();
      expect(find.text(LabsCopy.turnOn), findsOneWidget);
      await tester.tap(find.text(LabsCopy.turnOn));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(api.toggleCalls, [('reports', true)]);

      // Trend path (tap a result row).
      await tester.tap(find.byType(LabResultTile).first);
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(find.text(LabsCopy.trendTitle), findsOneWidget);
      expect(find.text(kCanaryAnalyte), findsWidgets);

      expectNoCanary(sinks.debugSink, 'debugPrint/log output');
      expectNoCanary(sinks.errorSink, 'FlutterError.onError');
      expectNoCanary(api.thrownStrings, 'thrown-exception toString()s');
      } finally {
        sinks.restore();
      }
    });

    testWidgets('canary import failure leaks nothing', (tester) async {
      final sinks = installSinks();
      try {
      final api = FakeCanaryApi(canaryDetail())..throwOnImport = true;

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => LabsImportFlow.startWithPicked(
              context,
              LabsPickedPdf(name: kCanaryFileName, bytes: Uint8List(4)),
              api: api,
              reader: _FixedReader(canaryDoc()),
            ),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.importN(2)));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      // Generic copy only; the failure really threw (sink 2 non-empty).
      expect(find.text(LabsCopy.importFailed), findsOneWidget);
      expect(api.thrownStrings, isNotEmpty);

      expectNoCanary(sinks.debugSink, 'debugPrint/log output (import fail)');
      expectNoCanary(sinks.errorSink, 'FlutterError.onError (import fail)');
      expectNoCanary(
          api.thrownStrings, 'thrown-exception toString()s (import fail)');
      } finally {
        sinks.restore();
      }
    });

    testWidgets('canary detail-load failure leaks nothing',
        (tester) async {
      final sinks = installSinks();
      try {
      final api = FakeCanaryApi(canaryDetail())..throwOnFetch = true;

      await tester.pumpWidget(MaterialApp(
        home: LabsReportDetailScreen(
            reportId: 'zzcanary-report-1', api: api),
      ));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(find.text(LabsCopy.detailLoadFailed), findsOneWidget);
      expect(api.thrownStrings, isNotEmpty);

      expectNoCanary(sinks.debugSink, 'debugPrint/log output (detail fail)');
      expectNoCanary(sinks.errorSink, 'FlutterError.onError (detail fail)');
      expectNoCanary(
          api.thrownStrings, 'thrown-exception toString()s (detail fail)');
      } finally {
        sinks.restore();
      }
    });

    testWidgets('canary trend failure leaks nothing', (tester) async {
      final sinks = installSinks();
      try {
      final api = FakeCanaryApi(canaryDetail())..throwOnTrend = true;

      await tester.pumpWidget(MaterialApp(
        home: LabsReportDetailScreen(
            reportId: 'zzcanary-report-1', api: api),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(LabResultTile).first);
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(find.text(LabsCopy.trendLoadFailed), findsOneWidget);
      expect(api.thrownStrings, isNotEmpty);

      expectNoCanary(sinks.debugSink, 'debugPrint/log output (trend fail)');
      expectNoCanary(sinks.errorSink, 'FlutterError.onError (trend fail)');
      expectNoCanary(
          api.thrownStrings, 'thrown-exception toString()s (trend fail)');
      } finally {
        sinks.restore();
      }
    });

    testWidgets('canary sharing-toggle failure leaks nothing',
        (tester) async {
      final sinks = installSinks();
      try {
      final api = FakeCanaryApi(canaryDetail())..throwOnToggle = true;

      await tester.pumpWidget(MaterialApp(
        home: LabsReportDetailScreen(
            reportId: 'zzcanary-report-1', api: api),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.menuIncludeInFriendSharing));
      await tester.pumpAndSettle();
      await tester.tap(find.text(LabsCopy.turnOn));
      await tester.pumpAndSettle();
      drainFrameworkErrors(tester, sinks.errorSink);
      expect(find.text(LabsCopy.toggleFailed), findsOneWidget);
      expect(api.thrownStrings, isNotEmpty);

      expectNoCanary(sinks.debugSink, 'debugPrint/log output (toggle fail)');
      expectNoCanary(sinks.errorSink, 'FlutterError.onError (toggle fail)');
      expectNoCanary(
          api.thrownStrings, 'thrown-exception toString()s (toggle fail)');
      } finally {
        sinks.restore();
      }
    });

    test('model toString()s + directly caught exceptions carry no canary',
        () async {
      // Zone print capture (sink 1 for non-widget paths).
      final printSink = <String>[];
      final spec = ZoneSpecification(
        print: (self, parent, zone, line) => printSink.add(line),
      );
      final exceptionSink = <String>[];
      await Zone.current.fork(specification: spec).run(() async {
        // Positive control: the print capture is live.
        // ignore: avoid_print — print IS the sink under capture here.
        print('zz-sink-probe-print');

        final draft = LabReportDraft(
          drawDate: '2026-02-04',
          reportedDate: '2026-02-12',
          orderingClinician: kCanaryClinician,
          source: 'labcorp_pdf',
          panels: const [kCanaryPanel],
          results: [canaryRow()],
        );
        final detail = canaryDetail();
        final trend = canaryTrend();
        final objects = <Object>[
          draft,
          draft.results.single,
          detail,
          detail.summary,
          trend,
          trend.points.first,
          const LabImportReceipt(
            reportId: 'zzcanary-report-1',
            reportAlreadyOnFile: false,
            resultsImported: 2,
            duplicatesSkipped: 0,
            flaggedCount: 2,
            panelCount: 1,
          ),
          const LabUnreadableRow(
            page: 2,
            label: kCanaryAnalyte,
            visibleText: kCanaryTextValue,
            reason: LabUnreadableReason.missingResult,
          ),
          LabsPickedPdf(name: kCanaryFileName, bytes: Uint8List(4)),
          const LabsApiException('SERVER'),
        ];
        for (final o in objects) {
          exceptionSink.add(o.toString());
          // ignore: avoid_print — feeding the print sink under capture.
          print(o.toString());
        }

        // Directly caught exceptions from the failing fake API.
        final failing = FakeCanaryApi(canaryDetail())
          ..throwOnImport = true
          ..throwOnFetch = true
          ..throwOnTrend = true;
        for (final call in <Future<dynamic> Function()>[
          () => failing.importReport(draft),
          () => failing.fetchReport('zzcanary-report-1'),
          () => failing.fetchTrend('zzcanary-result-1'),
        ]) {
          try {
            await call();
            fail('expected LabsApiException');
          } catch (e) {
            exceptionSink.add(e.toString());
          }
        }
        exceptionSink.addAll(failing.thrownStrings);
      });
      expect(printSink, contains('zz-sink-probe-print'));
      expect(exceptionSink, isNotEmpty);
      expectNoCanary(printSink, 'print output');
      expectNoCanary(exceptionSink, 'toString()/exception sink');
    });
  });
}
