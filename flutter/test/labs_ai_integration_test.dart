// Labs AI Integration (Dec 6, 2026) — the Flutter client half:
// §3b report include toggle + body flag + labs model + designed
// PDF section, §3c MCP people section, §3d About this test.
//
// The Juno strings are pinned against literals typed from
// JUNO-INTEGRATION-RULING.md §2 (not against the constants
// themselves), so an accidental edit or a string-concatenation
// slip in the copy file fails here.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/clinician_report_pdf.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_integration_copy.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/features/tools/labs_mcp_people_section.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_screen.dart';

import 'test_helpers.dart';

// ── Shared fixtures ────────────────────────────────────────────

Map<String, dynamic> labsDrawJson() => {
      'report_id': 'r1',
      'draw_date': '2026-02-04',
      'reported_date': '2026-02-12',
      'source': 'LabCorp',
      'results': [
        {
          'result_id': 'res-1',
          'analyte_name': 'Vitamin D, 25-Hydroxy',
          'result_literal': '23.6',
          'result_numeric': 23.6,
          'units': 'ng/mL',
          'flag': 'Low',
          'reference_interval': '30.0-100.0',
          'panel_name': 'VITAMIN D',
        },
        {
          'result_id': 'res-2',
          'analyte_name': 'Hemoglobin',
          'result_literal': '13.1',
          'result_numeric': 13.1,
          'units': 'g/dL',
          'flag': '',
          'reference_interval': '13.0-17.7',
          'panel_name': 'CBC',
        },
      ],
    };

Map<String, dynamic> labsIncludedJson() => {
      'status': 'included',
      'callouts': [
        'Vitamin D, 25-Hydroxy was flagged Low on the February 4, 2026 draw.',
      ],
      'draws': [labsDrawJson()],
    };

/// A minimal but complete designed-renderer metrics object.
Map<String, dynamic> metricsJson({Object? labs}) => {
      'range': {'start': '2026-11-24', 'end': '2026-11-30', 'days': 7},
      'rangeClass': 'R7',
      'labels': {
        'snapshotTitle': 'Tyson · Weekly snapshot, Nov 24-30, 2026',
        'rangeLabel': 'Weekly (7 Days)',
        'periodColumnHeader': 'This period',
        'priorColumnHeader': 'Prior period',
        'changedSectionTitle': 'What medication changed',
        'gridSectionTitle': 'Day by day',
      },
      'verdict': {
        'headline': 'A mixed week against his usual.',
        'supporting': 'His sleep averaged 6h19m.',
        'tallySentence': 'Of the 10 measures on the scorecard, 5 are worse.',
      },
      'scorecard': [
        {
          'key': 'dailyScore',
          'label': 'Daily Score (avg)',
          'thisPeriod': {'value': 59, 'n': 7, 'display': '59'},
          'priorPeriod': {'value': 42, 'n': 7, 'display': '42'},
          'normal': {'value': 57, 'n': 7, 'display': '57'},
          'trend': 'Better',
        },
      ],
      'tally': {
        'worse': 1,
        'better': 2,
        'same': 0,
        'mixed': 0,
        'noData': 0,
        'total': 10,
      },
      'correlations': {'text': 'Sleep and Daily Score move together.'},
      'dataAvailability': [
        {
          'source': 'Health Connect',
          'status': 'Available',
          'latestDate': '2026-11-30',
        },
      ],
      'labs': ?labs,
    };

/// Inflates every FlateDecode stream in a PDF and returns the
/// concatenated literal-string text (the designed_report_pdf_test
/// helper, copied so phrase assertions bind to rendered text).
String pdfText(List<int> bytes) {
  final out = StringBuffer();
  var i = 0;
  while (true) {
    final start = _indexOf(bytes, 'stream', i);
    if (start < 0) break;
    var dataStart = start + 6;
    if (dataStart < bytes.length && bytes[dataStart] == 13) dataStart++;
    if (dataStart < bytes.length && bytes[dataStart] == 10) dataStart++;
    final end = _indexOf(bytes, 'endstream', dataStart);
    if (end < 0) break;
    try {
      final decoded = ZLibDecoder().convert(bytes.sublist(dataStart, end));
      final content = latin1.decode(decoded, allowInvalid: true);
      for (final m in RegExp(r'\((?:\\.|[^\\()])*\)').allMatches(content)) {
        out
          ..write(m
              .group(0)!
              .substring(1, m.group(0)!.length - 1)
              .replaceAll(r'\(', '(')
              .replaceAll(r'\)', ')'))
          ..write(' ');
      }
    } catch (_) {
      // Not a flate stream (e.g. an embedded font) — skip.
    }
    i = end + 9;
  }
  return out.toString();
}

int _indexOf(List<int> bytes, String needle, int from) {
  final n = needle.codeUnits;
  outer:
  for (var i = from; i + n.length <= bytes.length; i++) {
    for (var j = 0; j < n.length; j++) {
      if (bytes[i + j] != n[j]) continue outer;
    }
    return i;
  }
  return -1;
}

/// A backend whose labs JSON transport is a test-supplied router.
class FakeLabsBackend extends TabsBackend {
  FakeLabsBackend(this.handler) : super(sessionStore: FakeSessionStore());

  final Future<({int status, Map<String, dynamic> body})?> Function(
      String method, String path, Map<String, dynamic>? body) handler;
  final calls = <(String, String)>[];

  @override
  Future<({int status, Map<String, dynamic>? body})?> labsJsonRequest(
      String method, String path,
      {Map<String, dynamic>? body}) async {
    calls.add((method, path));
    return handler(method, path, body);
  }
}

class _PipelineBackend extends TabsBackend {
  List<QuickLogCategory> categories = const [];
  List<QuickLogEntry> entries = const [];

  _PipelineBackend() : super(sessionStore: FakeSessionStore());

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async =>
      <String, dynamic>{};

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => categories;

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => entries;

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => const [];
}

class _FakeHc extends HealthConnectService {
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      const [];
  @override
  Future<double?> readHrvRmssd(String dateStr) async => null;
  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      const [];
}

void main() {
  group('Juno copy is verbatim (ruling §2)', () {
    test('report strings I-04…I-13', () {
      expect(LabsIntegrationCopy.pdfSectionTitle, 'Lab results');
      expect(LabsIntegrationCopy.includeToggleLabel,
          'Include my lab results in this report');
      expect(LabsIntegrationCopy.includeToggleSubline,
          'Off by default. Turning this on applies to this report only.');
      expect(LabsIntegrationCopy.exportNote,
          "Copies you export are outside Tabs' control.");
      expect(LabsIntegrationCopy.emptyNote,
          "No lab results are on file for this report's dates.");
      expect(LabsIntegrationCopy.provenanceLine('LabCorp', '2026-02-04'),
          'Shown exactly as reported by LabCorp for the draw on 2026-02-04.');
      expect(LabsIntegrationCopy.generationLine('December 6, 2026'),
          'Generated at your direction on December 6, 2026.');
      expect(
          LabsIntegrationCopy.loadFailure,
          "Tabs couldn't load your lab results for this report. "
          'You can try again, or make this report without lab results.');
      expect(LabsIntegrationCopy.loadFailureRetry, 'Try again');
      expect(LabsIntegrationCopy.loadFailureWithoutLabs,
          'Make it without lab results');
      expect(
          LabsIntegrationCopy.pdfSectionDisclaimer,
          'Tabs displays results exactly as reported by your laboratory. '
          'Tabs does not interpret results or provide medical advice, '
          'diagnosis, or treatment.');
    });

    test('MCP strings I-15…I-27 (em-dashes included)', () {
      expect(LabsIntegrationCopy.mcpSectionTitle,
          'People who can pull your lab results');
      expect(LabsIntegrationCopy.mcpSharingOn,
          'Lab sharing is on for the people listed below.');
      expect(LabsIntegrationCopy.mcpSharingOff,
          'Lab sharing is off. No one can pull your lab results.');
      expect(LabsIntegrationCopy.mcpGrantRow('Mom'),
          'Mom can pull your lab results.');
      expect(LabsIntegrationCopy.mcpLastPulled('Dec 1, 2026'),
          'Last pulled on Dec 1, 2026.');
      expect(
          LabsIntegrationCopy.mcpAddDisclosure('Mom'),
          'Adding Mom turns on their access right away. Mom will be able '
          'to pull your lab results — the values, units, flags, and '
          'reference ranges exactly as reported, with the report dates '
          'and source — through their MCP client, until you remove them. '
          'Their client can copy and keep what it receives, and Tabs '
          'cannot take back results after they have been pulled. You can '
          'remove Mom at any time, and removal stops new pulls right '
          'away.');
      expect(LabsIntegrationCopy.mcpAddButton('Mom'),
          'Add Mom and turn on access');
      expect(LabsIntegrationCopy.mcpCancel, 'Cancel');
      expect(
          LabsIntegrationCopy.mcpRevokeBody('Dad'),
          'Remove Dad? Their access stops right away. Results they '
          'already pulled stay in their client — Tabs cannot take those '
          'back.');
      expect(LabsIntegrationCopy.mcpRemoveButton('Dad'), 'Remove Dad');
      expect(LabsIntegrationCopy.mcpKeepAccess, 'Keep access');
      expect(
          LabsIntegrationCopy.mcpAdded('Mom'),
          'Mom can now pull your lab results. You can remove them at '
          'any time in this list.');
      expect(LabsIntegrationCopy.mcpRemoved('Dad'),
          "Dad was removed. They can't pull your lab results anymore.");
    });

    test('About strings I-28/I-29', () {
      expect(LabsIntegrationCopy.aboutButton, 'About this test');
      expect(LabsIntegrationCopy.aboutFailure,
          "This explanation isn't available right now.");
    });
  });

  group('labs model parsing (§3b)', () {
    test('absent labs key parses to null (no Labs read occurred)', () {
      final m = ComputedMetrics.tryParse(metricsJson())!;
      expect(m.labs, isNull);
    });

    test('included: draws, callouts, row lines, header, pieces order', () {
      final m = ComputedMetrics.tryParse(metricsJson(labs: labsIncludedJson()))!;
      final labs = m.labs!;
      expect(labs.isIncluded, isTrue);
      expect(labs.callouts, [
        'Vitamin D, 25-Hydroxy was flagged Low on the February 4, 2026 draw.',
      ]);
      expect(labs.draws, hasLength(1));
      final draw = labs.draws.single;
      expect(draw.headerLine, 'Drawn February 4, 2026 · Source: LabCorp');
      expect(draw.results[0].rowLine,
          'Vitamin D, 25-Hydroxy: 23.6 ng/mL · Flag: Low · Reference range: 30.0-100.0');
      // No stored flag → no Flag segment (stored strings verbatim).
      expect(draw.results[1].rowLine,
          'Hemoglobin: 13.1 g/dL · Reference range: 13.0-17.7');

      final pieces = labs.sectionPieces('December 6, 2026');
      expect(pieces.map((p) => p.text).toList(), [
        'Vitamin D, 25-Hydroxy was flagged Low on the February 4, 2026 draw.',
        'Drawn February 4, 2026 · Source: LabCorp',
        'Shown exactly as reported by LabCorp for the draw on 2026-02-04.',
        'VITAMIN D',
        'Vitamin D, 25-Hydroxy: 23.6 ng/mL · Flag: Low · Reference range: 30.0-100.0',
        'CBC',
        'Hemoglobin: 13.1 g/dL · Reference range: 13.0-17.7',
        'Generated at your direction on December 6, 2026.',
        'Tabs displays results exactly as reported by your laboratory. '
            'Tabs does not interpret results or provide medical advice, '
            'diagnosis, or treatment.',
      ]);
      expect(pieces[1].bold, isTrue, reason: 'draw header is bold');
      expect(pieces[3].bold, isTrue, reason: 'panel subhead is bold');
      expect(pieces[0].bold, isFalse);
    });

    test('empty and failed statuses parse; pieces only when included', () {
      final empty =
          ComputedMetrics.tryParse(metricsJson(labs: {'status': 'empty'}))!;
      expect(empty.labs!.isEmpty, isTrue);
      expect(empty.labs!.sectionPieces('December 6, 2026'), isEmpty);
      final failed =
          ComputedMetrics.tryParse(metricsJson(labs: {'status': 'failed'}))!;
      expect(failed.labs!.isFailed, isTrue);
      expect(failed.labs!.sectionPieces('December 6, 2026'), isEmpty);
    });
  });

  group('report request body flag (§3b)', () {
    const snap = ReportSnapshot(
      last30Days: true,
      generationTimestampMs: 0,
      logEntries: [],
      categoriesMap: {},
    );

    test('includeLabs defaults to false', () {
      expect(buildAiReportRequest(snap)['includeLabs'], isFalse);
    });

    test('includeLabs true is sent when authorized', () {
      expect(buildAiReportRequest(snap, includeLabs: true)['includeLabs'],
          isTrue);
    });
  });

  group('designed PDF labs section (§3b)', () {
    test('section titles: labs after correlations, before availability',
        () {
      final titles = designedReportSectionTitles(
          ComputedMetrics.tryParse(metricsJson(labs: labsIncludedJson()))!);
      expect(titles, contains('Lab results'));
      expect(titles.indexOf('Appendix · Correlations'),
          lessThan(titles.indexOf('Lab results')));
      expect(titles.indexOf('Lab results'),
          lessThan(titles.indexOf('Data availability and source freshness')));
    });

    test('no labs section title when labs were not included', () {
      final titles = designedReportSectionTitles(
          ComputedMetrics.tryParse(metricsJson())!);
      expect(titles, isNot(contains('Lab results')));
      final failedTitles = designedReportSectionTitles(ComputedMetrics
          .tryParse(metricsJson(labs: {'status': 'failed'}))!);
      expect(failedTitles, isNot(contains('Lab results')));
    });

    test('rendered PDF carries the section, verbatim rows, closing line',
        () async {
      const snap = ReportSnapshot(
        last30Days: false,
        generationTimestampMs: 0,
        logEntries: [],
        categoriesMap: {},
      );
      final metrics =
          ComputedMetrics.tryParse(metricsJson(labs: labsIncludedJson()))!;
      final bytes = await buildReportPdfBytes(
        snap.withComputedMetrics(metrics),
        aiSummary: null,
        isRawFallback: false,
      );
      final text = pdfText(bytes);
      expect(text, contains('LAB RESULTS'));
      expect(text, contains('Drawn February 4, 2026'));
      expect(text, contains('Source: LabCorp'));
      expect(text,
          contains('Shown exactly as reported by LabCorp for the draw on 2026-02-04.'));
      expect(text,
          contains('Vitamin D, 25-Hydroxy: 23.6 ng/mL · Flag: Low · Reference range: 30.0-100.0'));
      expect(text, contains('Hemoglobin: 13.1 g/dL'));
      expect(text, contains('Generated at your direction on'));
      expect(text,
          contains('Tabs displays results exactly as reported by your laboratory.'));
    });

    test('rendered PDF has no labs section when not included', () async {
      const snap = ReportSnapshot(
        last30Days: false,
        generationTimestampMs: 0,
        logEntries: [],
        categoriesMap: {},
      );
      final metrics = ComputedMetrics.tryParse(metricsJson())!;
      final bytes = await buildReportPdfBytes(
        snap.withComputedMetrics(metrics),
        aiSummary: null,
        isRawFallback: false,
      );
      expect(pdfText(bytes), isNot(contains('LAB RESULTS')));
    });
  });

  group('pipeline carries includeLabs and the labs outcome (§3b)', () {
    setUp(() {
      final mem = <String, String>{};
      HealthHistoryStore.instance.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      HealthHistoryStore.instance.debugReset();
    });

    QuickLogCategory cat(String id, String name) => QuickLogCategory(
        id: id,
        name: name,
        icon: 'x',
        colorHex: '#FF0000',
        isDefault: true,
        sortOrder: int.tryParse(id) ?? 0);

    Future<ReportOutcome> runPipeline({
      required bool includeLabs,
      required Map<String, dynamic> responseMetrics,
      required void Function(Map<String, dynamic> body) onBody,
      required void Function(ReportSnapshot snapshot) onRender,
    }) {
      final backend = _PipelineBackend()
        ..categories = [cat('1', 'Symptoms')]
        ..entries = [
          QuickLogEntry(
            id: '1',
            categoryId: '1',
            body: 'b1',
            chips: '',
            manualText: '',
            timestamp: DateTime.now().millisecondsSinceEpoch,
          ),
        ];
      final pipeline = ReportGenerationPipeline(
        collector: ReportDataCollector(backend: backend, hc: _FakeHc()),
        backend: backend,
        includeLabs: includeLabs,
        aiCall: (body) async {
          onBody(body);
          return (
            statusCode: 200,
            body: {'result': 'ok', 'computedMetrics': responseMetrics},
            serverError: null,
            transportFailure: null,
          );
        },
        delay: (_) async {},
      );
      return pipeline.generate(
        selectedCategories: [cat('1', 'Symptoms')],
        last30Days: true,
        profile: const ReportProfileInput(),
        renderPdf: (snapshot, aiSummary, {required bool isRawFallback}) async {
          onRender(snapshot);
          return [1, 2, 3];
        },
        savePdf: (bytes, name) async => '/tmp/$name',
      );
    }

    test('includeLabs true reaches the POST body; labs outcome parses',
        () async {
      Map<String, dynamic>? sentBody;
      ReportSnapshot? rendered;
      final outcome = await runPipeline(
        includeLabs: true,
        responseMetrics: metricsJson(labs: {'status': 'failed'}),
        onBody: (b) => sentBody = b,
        onRender: (s) => rendered = s,
      );
      expect(sentBody?['includeLabs'], isTrue);
      expect(outcome, isA<ReportReady>());
      expect((outcome as ReportReady).computedMetrics?.labs?.status,
          'failed');
      expect(rendered?.computedMetrics?.labs?.isFailed, isTrue);
    });

    test('default pipeline sends includeLabs false', () async {
      Map<String, dynamic>? sentBody;
      final outcome = await runPipeline(
        includeLabs: false,
        responseMetrics: metricsJson(),
        onBody: (b) => sentBody = b,
        onRender: (_) {},
      );
      expect(sentBody?['includeLabs'], isFalse);
      expect(outcome, isA<ReportReady>());
      expect((outcome as ReportReady).computedMetrics?.labs, isNull);
    });
  });

  group('MCP people section (§3c)', () {
    Map<String, dynamic> grantJson({
      required String id,
      String? tag,
      String? name,
      String status = 'active',
      String? lastPulledAt,
    }) =>
        {
          'delegate_user_id': id,
          'delegate_tag': tag,
          'delegate_name': name,
          'status': status,
          'version': 1,
          'created_at': '2026-12-01T00:00:00.000Z',
          'updated_at': '2026-12-01T00:00:00.000Z',
          'last_pulled_at': lastPulledAt,
        };

    Future<void> pumpSection(
        WidgetTester tester, FakeLabsBackend backend) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: LabsMcpPeopleSection(api: LabsApi(backend: backend)),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('active grant renders I-16/I-18; no pull line when null',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (path == '/api/labs/mcp-grants') {
          return (
            status: 200,
            body: {
              'grants': [
                grantJson(id: 'u-dad', tag: 'dadtag', name: 'Dad'),
              ],
            },
          );
        }
        return null;
      });
      await pumpSection(tester, backend);
      expect(find.text('People who can pull your lab results'),
          findsOneWidget);
      expect(find.text('Lab sharing is on for the people listed below.'),
          findsOneWidget);
      expect(find.text('Dad can pull your lab results.'), findsOneWidget);
      expect(find.textContaining('Last pulled on'), findsNothing);
    });

    testWidgets('last pulled line renders only with a recorded pull',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (path == '/api/labs/mcp-grants') {
          return (
            status: 200,
            body: {
              'grants': [
                grantJson(
                    id: 'u-dad',
                    tag: 'dadtag',
                    name: 'Dad',
                    lastPulledAt: '2026-12-01T10:00:00.000Z'),
              ],
            },
          );
        }
        return null;
      });
      await pumpSection(tester, backend);
      expect(find.text('Last pulled on Dec 1, 2026.'), findsOneWidget);
    });

    testWidgets('no active grants renders I-17 (revoked rows hidden)',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (path == '/api/labs/mcp-grants') {
          return (
            status: 200,
            body: {
              'grants': [
                grantJson(id: 'u-old', tag: 'oldtag', status: 'revoked'),
              ],
            },
          );
        }
        return null;
      });
      await pumpSection(tester, backend);
      expect(
          find.text('Lab sharing is off. No one can pull your lab results.'),
          findsOneWidget);
      expect(find.text('oldtag can pull your lab results.'), findsNothing);
    });

    testWidgets('grant without a display name falls back to the tag',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (path == '/api/labs/mcp-grants') {
          return (
            status: 200,
            body: {
              'grants': [grantJson(id: 'u-pal', tag: 'paltag', name: null)],
            },
          );
        }
        return null;
      });
      await pumpSection(tester, backend);
      expect(find.text('paltag can pull your lab results.'), findsOneWidget);
    });

    testWidgets('add flow: lookup → I-20 disclosure → POST → I-26 + row',
        (tester) async {
      var grants = <Map<String, dynamic>>[];
      final backend = FakeLabsBackend((method, path, body) async {
        if (method == 'GET' && path == '/api/labs/mcp-grants') {
          return (status: 200, body: {'grants': grants});
        }
        if (method == 'GET' && path.startsWith('/api/labs/mcp-grants/lookup')) {
          return (status: 200, body: {'tag': 'momtag', 'name': 'Mom'});
        }
        if (method == 'POST' && path == '/api/labs/mcp-grants') {
          final g = grantJson(id: 'u-mom', tag: 'momtag', name: 'Mom');
          grants = [g];
          return (status: 201, body: {'grant': g});
        }
        return null;
      });
      await pumpSection(tester, backend);
      expect(
          find.text('Lab sharing is off. No one can pull your lab results.'),
          findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('labs_mcp_tag_field')), 'momtag');
      await tester.tap(find.byKey(const ValueKey('labs_mcp_lookup_button')));
      await tester.pumpAndSettle();

      expect(
          find.text(
              'Adding Mom turns on their access right away. Mom will be '
              'able to pull your lab results — the values, units, flags, '
              'and reference ranges exactly as reported, with the report '
              'dates and source — through their MCP client, until you '
              'remove them. Their client can copy and keep what it '
              'receives, and Tabs cannot take back results after they '
              'have been pulled. You can remove Mom at any time, and '
              'removal stops new pulls right away.'),
          findsOneWidget);
      expect(find.text('Add Mom and turn on access'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('labs_mcp_add_confirm')));
      await tester.pumpAndSettle();

      expect(
          find.text('Mom can now pull your lab results. You can remove '
              'them at any time in this list.'),
          findsOneWidget);
      expect(find.text('Mom can pull your lab results.'), findsOneWidget);
      expect(find.text('Lab sharing is on for the people listed below.'),
          findsOneWidget);
    });

    testWidgets('failed add: no success message, disclosure stays',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (method == 'GET' && path == '/api/labs/mcp-grants') {
          return (status: 200, body: {'grants': const []});
        }
        if (method == 'GET' && path.startsWith('/api/labs/mcp-grants/lookup')) {
          return (status: 200, body: {'tag': 'momtag', 'name': 'Mom'});
        }
        if (method == 'POST' && path == '/api/labs/mcp-grants') {
          return (
            status: 500,
            body: {'error': 'Could not add that person'}
          );
        }
        return null;
      });
      await pumpSection(tester, backend);
      await tester.enterText(
          find.byKey(const ValueKey('labs_mcp_tag_field')), 'momtag');
      await tester.tap(find.byKey(const ValueKey('labs_mcp_lookup_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('labs_mcp_add_confirm')));
      await tester.pumpAndSettle();

      expect(find.textContaining('can now pull your lab results'),
          findsNothing);
      expect(find.text('Could not add that person'), findsOneWidget);
      // Prior state (the disclosure, pre-add) is still on screen.
      expect(find.text('Add Mom and turn on access'), findsOneWidget);
    });

    testWidgets('lookup PERSON_NOT_FOUND shows the server error text',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (method == 'GET' && path == '/api/labs/mcp-grants') {
          return (status: 200, body: {'grants': const []});
        }
        if (method == 'GET' && path.startsWith('/api/labs/mcp-grants/lookup')) {
          return (
            status: 404,
            body: {'error': 'No account with that tag', 'code': 'PERSON_NOT_FOUND'}
          );
        }
        return null;
      });
      await pumpSection(tester, backend);
      await tester.enterText(
          find.byKey(const ValueKey('labs_mcp_tag_field')), 'ghost');
      await tester.tap(find.byKey(const ValueKey('labs_mcp_lookup_button')));
      await tester.pumpAndSettle();
      expect(find.text('No account with that tag'), findsOneWidget);
      expect(find.textContaining('turns on their access'), findsNothing);
    });

    testWidgets('revoke flow: I-23 confirm → DELETE → I-27 + I-17',
        (tester) async {
      var grants = [
        grantJson(id: 'u-dad', tag: 'dadtag', name: 'Dad'),
      ];
      final backend = FakeLabsBackend((method, path, body) async {
        if (method == 'GET' && path == '/api/labs/mcp-grants') {
          return (status: 200, body: {'grants': grants});
        }
        if (method == 'DELETE' && path == '/api/labs/mcp-grants/u-dad') {
          grants = [];
          return (status: 200, body: {'status': 'revoked'});
        }
        return null;
      });
      await pumpSection(tester, backend);
      await tester.tap(find.byKey(const ValueKey('labs_mcp_remove_u-dad')));
      await tester.pumpAndSettle();

      expect(
          find.text('Remove Dad? Their access stops right away. Results '
              'they already pulled stay in their client — Tabs cannot take '
              'those back.'),
          findsOneWidget);
      expect(find.text('Keep access'), findsOneWidget);

      await tester
          .tap(find.byKey(const ValueKey('labs_mcp_revoke_confirm')));
      await tester.pumpAndSettle();

      expect(
          find.text("Dad was removed. They can't pull your lab results "
              'anymore.'),
          findsOneWidget);
      expect(
          find.text('Lab sharing is off. No one can pull your lab results.'),
          findsOneWidget);
      expect(find.text('Dad can pull your lab results.'), findsNothing);
    });

    testWidgets('failed revoke: no success message, row stays',
        (tester) async {
      final backend = FakeLabsBackend((method, path, body) async {
        if (method == 'GET' && path == '/api/labs/mcp-grants') {
          return (
            status: 200,
            body: {
              'grants': [grantJson(id: 'u-dad', tag: 'dadtag', name: 'Dad')],
            },
          );
        }
        if (method == 'DELETE') {
          return (status: 500, body: {'error': 'Revoke failed on server'});
        }
        return null;
      });
      await pumpSection(tester, backend);
      await tester.tap(find.byKey(const ValueKey('labs_mcp_remove_u-dad')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('labs_mcp_revoke_confirm')));
      await tester.pumpAndSettle();

      expect(find.textContaining('was removed'), findsNothing);
      expect(find.text('Dad can pull your lab results.'), findsOneWidget);
      expect(find.text('Revoke failed on server'), findsOneWidget);
    });
  });

  group('Labs screen MCP gate (§3c)', () {
    FakeLabsBackend backendWithDelegates(bool delegates) =>
        FakeLabsBackend((method, path, body) async {
          if (path == '/api/labs/ai-features') {
            return (
              status: 200,
              body: {
                'coach_context': false,
                'about_test': false,
                'mcp_delegates': delegates,
              },
            );
          }
          if (path == '/api/labs/reports') {
            return (status: 200, body: {'reports': const []});
          }
          if (path == '/api/labs/mcp-grants') {
            return (status: 200, body: {'grants': const []});
          }
          return null;
        });

    testWidgets('section hidden while mcp_delegates is false',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
          home: LabsScreen(api: LabsApi(backend: backendWithDelegates(false)))));
      await tester.pumpAndSettle();
      expect(find.text('People who can pull your lab results'),
          findsNothing);
    });

    testWidgets('section renders when mcp_delegates is true',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
          home: LabsScreen(api: LabsApi(backend: backendWithDelegates(true)))));
      await tester.pumpAndSettle();
      expect(find.text('People who can pull your lab results'),
          findsOneWidget);
      expect(
          find.text('Lab sharing is off. No one can pull your lab results.'),
          findsOneWidget);
    });
  });

  group('About this test (§3d)', () {
    final aboutPayload = <String, dynamic>{
      'framing': {
        'intro': 'Intro framing line from the payload.',
        'disclaimer': 'Disclaimer framing line from the payload.',
        'not_meaning': 'Not-meaning framing line from the payload.',
      },
      'headings': {
        'restated': 'Your result, as reported',
        'education': 'What this test measures, in general',
        'questions': 'Questions you could ask your care team',
      },
      'restated': {
        'analyte_name': 'Vitamin D, 25-Hydroxy',
        'result_literal': '23.6',
        'units': 'ng/mL',
        'flag': 'Low',
        'reference_interval': '30.0-100.0',
        'source': 'LabCorp',
        'draw_date': '2026-02-04',
        'reported_date': '2026-02-12',
      },
      'education': 'Education body from the payload.',
      'questions': ['First payload question?', 'Second payload question?'],
      'closing': 'Talk to your care team about what your results mean.',
      'model': 'medgemma-test',
      'prompt_version': 'labs-about-v1',
    };

    LabReportDetail detail() => const LabReportDetail(
          summary: LabReportSummary(
            id: 'report-1',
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
              id: 'result-1',
              panelName: 'CANARY PANEL A',
              analyteName: 'Vitamin D, 25-Hydroxy',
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

    Future<void> pumpDetail(
      WidgetTester tester, {
      required bool aboutEnabled,
      required Future<({int status, Map<String, dynamic> body})?> Function(
              String, String, Map<String, dynamic>?)
          aboutHandler,
      void Function(String method, String path)? onCall,
    }) async {
      final backend = FakeLabsBackend((method, path, body) async {
        onCall?.call(method, path);
        if (path == '/api/labs/ai-features') {
          return (
            status: 200,
            body: {
              'coach_context': false,
              'about_test': aboutEnabled,
              'mcp_delegates': false,
            },
          );
        }
        if (path == '/api/labs/results/result-1/about') {
          return aboutHandler(method, path, body);
        }
        return null;
      });
      final api = _DetailApi(detail(), backend: backend);
      await tester.pumpWidget(MaterialApp(
          home: LabsReportDetailScreen(reportId: 'report-1', api: api)));
      await tester.pumpAndSettle();
    }

    testWidgets('button hidden while about_test is false', (tester) async {
      await pumpDetail(
        tester,
        aboutEnabled: false,
        aboutHandler: (m, p, b) async => (status: 200, body: aboutPayload),
      );
      expect(find.text('About this test'), findsNothing);
    });

    testWidgets('button renders when about_test is true; success renders '
        'the payload in order', (tester) async {
      await pumpDetail(
        tester,
        aboutEnabled: true,
        aboutHandler: (m, p, b) async => (status: 200, body: aboutPayload),
      );
      final button = find.byKey(const ValueKey('labs_about_button_result-1'));
      expect(button, findsOneWidget);
      expect(find.text('About this test'), findsOneWidget);

      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(find.text('Intro framing line from the payload.'),
          findsOneWidget);
      expect(find.text('Disclaimer framing line from the payload.'),
          findsOneWidget);
      expect(find.text('Not-meaning framing line from the payload.'),
          findsOneWidget);
      expect(find.text('Your result, as reported'), findsOneWidget);
      expect(find.text('Vitamin D, 25-Hydroxy'), findsWidgets);
      expect(find.text('What this test measures, in general'),
          findsOneWidget);
      expect(find.text('Education body from the payload.'), findsOneWidget);
      expect(find.text('Questions you could ask your care team'),
          findsOneWidget);
      expect(find.text('First payload question?'), findsOneWidget);
      expect(find.text('Second payload question?'), findsOneWidget);
      // The closing line also appears in the detail screen's own
      // disclaimer — scope this one to the sheet's content list.
      expect(
          find.descendant(
            of: find.byKey(const ValueKey('labs_about_content')),
            matching: find
                .text('Talk to your care team about what your results mean.'),
          ),
          findsOneWidget);
      expect(find.text("This explanation isn't available right now."),
          findsNothing);
    });

    testWidgets('503 shows ONLY I-29', (tester) async {
      await pumpDetail(
        tester,
        aboutEnabled: true,
        aboutHandler: (m, p, b) async => (
          status: 503,
          body: {
            'error': "This explanation isn't available right now.",
            'code': 'ABOUT_UNAVAILABLE',
          },
        ),
      );
      final button = find.byKey(const ValueKey('labs_about_button_result-1'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(find.text("This explanation isn't available right now."),
          findsOneWidget);
      expect(find.text('Education body from the payload.'), findsNothing);
      expect(find.text('Intro framing line from the payload.'),
          findsNothing);
    });

    testWidgets('403 with recorded consent: gate passes, retry renders',
        (tester) async {
      var aboutPosts = 0;
      final backend = FakeLabsBackend((method, path, body) async {
        if (path == '/api/labs/ai-features') {
          return (
            status: 200,
            body: {
              'coach_context': false,
              'about_test': true,
              'mcp_delegates': false,
            },
          );
        }
        if (path == '/api/ai-consent') {
          return (
            status: 200,
            body: {
              'accepted': true,
              'accepted_at': '2026-12-01T00:00:00.000Z',
              'copy_version': 'ai-consent-v1',
            },
          );
        }
        if (path == '/api/labs/results/result-1/about') {
          aboutPosts++;
          if (aboutPosts == 1) {
            return (status: 403, body: {'code': 'AI_CONSENT_REQUIRED'});
          }
          return (status: 200, body: aboutPayload);
        }
        return null;
      });
      final api = _DetailApi(detail(), backend: backend);
      await tester.pumpWidget(MaterialApp(
          home: LabsReportDetailScreen(reportId: 'report-1', api: api)));
      await tester.pumpAndSettle();

      final button = find.byKey(const ValueKey('labs_about_button_result-1'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(aboutPosts, 2,
          reason: 'the consent-gated tap retries exactly once');
      expect(find.text('Education body from the payload.'), findsOneWidget);
      expect(find.text("This explanation isn't available right now."),
          findsNothing);
    });
  });

  group('report page labs toggle + outcome notes (§3b)', () {
    late WeeklyReportStore weeklyStore;
    late _RecordingNotifier notifier;

    setUp(() {
      weeklyStore = WeeklyReportStore.inMemory(<String, String>{});
      notifier = _RecordingNotifier();
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      required bool devAccess,
      _LabsOutcomePipeline? pipeline,
    }) async {
      if (pipeline != null) {
        // Warm the real renderer before running with the fake widget clock.
        // The test asset bundle can be missing; the PDF renderer's built-in
        // fonts are valid for these report-outcome and retry assertions.
        await tester.runAsync(loadClinicianPdfFonts);
      }
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ProgressReportsPage(
            profileData: SettingsProfileData(isUnlimited: true, devAccess: devAccess),
            backend: _PageBackend(),
            store: store,
            pipeline: pipeline,
            clinicianPremiumCheck: () async => true,
            reportReadyNotifier: notifier,
            healthConnectService: _FakeHc(),
            savePdf: (bytes, name) async => '/tmp/$name',
            saveToDownloads: (bytes, name) async => true,
            sharePdf: (bytes, name) async {},
            weeklyEntitlementCheck: () async => WeeklyEntitlement.free,
            weeklyStore: weeklyStore,
            weeklyNotifier: WeeklySilentNotifier(),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> dismissShareIfPresent(WidgetTester tester) async {
      await tester.pumpAndSettle();
      if (find.text('Share health report').evaluate().isNotEmpty) {
        await tester.tap(find.text('Not now').first);
        await tester.pumpAndSettle();
      }
    }

    testWidgets('toggle hidden without Labs access', (tester) async {
      await pumpPage(tester, devAccess: false);
      expect(find.byKey(const Key('progress_include_labs_switch')),
          findsNothing);
      expect(find.text('Include my lab results in this report'),
          findsNothing);
    });

    testWidgets('toggle visible with Labs access, defaults OFF, '
        'I-05/I-06 verbatim', (tester) async {
      await pumpPage(tester, devAccess: true);
      final toggle = find.byKey(const Key('progress_include_labs_switch'));
      expect(toggle, findsOneWidget);
      expect(tester.widget<Switch>(toggle).value, isFalse);
      expect(find.text('Include my lab results in this report'),
          findsOneWidget);
      expect(
          find.text(
              'Off by default. Turning this on applies to this report only.'),
          findsOneWidget);
    });

    testWidgets('failed outcome: I-11 + both I-12 actions; toggle reset; '
        'Try again regenerates to the included note I-07', (tester) async {
      final backend = _PageBackend();
      final pipeline = _LabsOutcomePipeline(
        collector: ReportDataCollector(backend: backend, hc: _FakeHc()),
        backend: backend,
        outcomes: [
          ComputedMetrics.tryParse(metricsJson(labs: {'status': 'failed'}))!,
          ComputedMetrics.tryParse(
              metricsJson(labs: labsIncludedJson()))!,
        ],
      );
      await pumpPage(tester, devAccess: true, pipeline: pipeline);

      final toggle = find.byKey(const Key('progress_include_labs_switch'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, isTrue);

      await tester.tap(find.byKey(const Key('progress_generate_button')));
      await dismissShareIfPresent(tester);

      expect(
          find.text("Tabs couldn't load your lab results for this report. "
              'You can try again, or make this report without lab results.'),
          findsOneWidget);
      expect(find.byKey(const Key('progress_labs_failed_retry')),
          findsOneWidget);
      expect(find.byKey(const Key('progress_labs_failed_without')),
          findsOneWidget);
      // The authorization never sticks: the toggle is OFF again.
      expect(tester.widget<Switch>(toggle).value, isFalse);
      expect(pipeline.generateCalls, 1);

      await tester.tap(find.byKey(const Key('progress_labs_failed_retry')));
      await dismissShareIfPresent(tester);

      expect(pipeline.generateCalls, 2);
      expect(find.text("Copies you export are outside Tabs' control."),
          findsOneWidget);
      expect(
          find.text("Tabs couldn't load your lab results for this report. "
              'You can try again, or make this report without lab results.'),
          findsNothing);
    });

    testWidgets('empty outcome shows I-08', (tester) async {
      final backend = _PageBackend();
      final pipeline = _LabsOutcomePipeline(
        collector: ReportDataCollector(backend: backend, hc: _FakeHc()),
        backend: backend,
        outcomes: [
          ComputedMetrics.tryParse(metricsJson(labs: {'status': 'empty'}))!,
        ],
      );
      await pumpPage(tester, devAccess: true, pipeline: pipeline);
      await tester.tap(find.byKey(const Key('progress_generate_button')));
      await dismissShareIfPresent(tester);
      expect(
          find.text("No lab results are on file for this report's dates."),
          findsOneWidget);
    });
  });
}

/// A detail-screen API: fetchReport is canned; the integration
/// calls ride the fake backend through the real LabsApi.
class _DetailApi extends LabsApi {
  // This fixture supplies live DTOs, not an authenticated device
  // storage session. Explicitly model a cache miss; the separate Labs
  // offline suite exercises the real owner-bound cache.
  @override
  Future<List<LabReportSummary>?> lastKnownReports() async => null;

  @override
  Future<LabReportDetail?> lastKnownReport(String id) async => null;

  @override
  Future<LabTrend?> lastKnownTrend(String id) async => null;

  final LabReportDetail canned;
  _DetailApi(this.canned, {required super.backend});

  @override
  Future<LabReportDetail> fetchReport(String id) async => canned;
}

class _RecordingNotifier implements ReportReadyNotifier {
  int shows = 0;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showReportReady() async {
    shows++;
    return true;
  }
}

class _PageBackend extends TabsBackend {
  _PageBackend() : super(sessionStore: FakeSessionStore());

  @override
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      (isUnlimited: true, isAdmin: false);

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async =>
      <String, dynamic>{};

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => [
        const QuickLogCategory(
          id: '1',
          name: 'Symptoms',
          icon: 'x',
          colorHex: '#FF0000',
          isDefault: true,
          sortOrder: 1,
        ),
      ];

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => [
        QuickLogEntry(
          id: '1',
          categoryId: '1',
          body: 'entry 1',
          chips: '',
          manualText: '',
          timestamp: DateTime.now().millisecondsSinceEpoch,
        ),
      ];

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => const [];
}

/// A page-test pipeline: skips collection and returns the next
/// canned labs outcome per generate call.
class _LabsOutcomePipeline extends ReportGenerationPipeline {
  _LabsOutcomePipeline({
    required super.collector,
    required super.backend,
    required this.outcomes,
  });

  final List<ComputedMetrics> outcomes;
  int generateCalls = 0;

  @override
  Future<ReportOutcome> generate({
    required List<QuickLogCategory> selectedCategories,
    required bool last30Days,
    required ReportProfileInput profile,
    required ReportRenderPdf renderPdf,
    required Future<String> Function(List<int> bytes, String fileName)
        savePdf,
    Future<bool> Function(List<int> bytes, String fileName)? saveToDownloads,
    void Function(ReportStage stage)? onStage,
    bool Function()? isCancelled,
    DateTime? now,
    String? reportGenerationId,
    bool? checkPickupFirst,
    String? pickupCheckGenerationId,
    DateTime? weekStart,
    DateTime? weekEnd,
    bool explicitRange = false,
    bool rangeAllTime = false,
  }) async {
    final metrics = outcomes[generateCalls];
    generateCalls++;
    onStage?.call(ReportStage.collecting);
    final snapshot = ReportSnapshot(
      last30Days: last30Days,
      generationTimestampMs: DateTime.now().millisecondsSinceEpoch,
      logEntries: const [],
      categoriesMap: const {'1': 'Symptoms'},
    ).withComputedMetrics(metrics);
    final bytes = await renderPdf(snapshot, '', isRawFallback: false);
    final fileName = reportFileName(
        DateTime.fromMillisecondsSinceEpoch(snapshot.generationTimestampMs));
    final savedPath = await savePdf(bytes, fileName);
    return ReportReady(
      snapshot: snapshot,
      pdfBytes: bytes,
      fileName: fileName,
      savedPath: savedPath,
      isRawFallback: false,
      computedMetrics: metrics,
    );
  }
}
