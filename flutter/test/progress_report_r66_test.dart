import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/appointment_prep.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/medications.dart';
import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

import 'test_helpers.dart';

// ── Fakes ─────────────────────────────────────────────────────────

class FakeBackend extends TabsBackend {
  List<QuickLogCategory> categories = const [];
  List<QuickLogEntry> entries = const [];
  List<BpRecord> bp = const [];
  bool pullFails = false;
  int aiCalls = 0;
  ({
    int? statusCode,
    Map<String, dynamic>? body,
    String? serverError,
    AiTransportFailure? transportFailure,
  }) aiResponse = (
    statusCode: 200,
    body: {'result': '[SECTION] USER SUMMARY\nAll good.'},
    serverError: null,
    transportFailure: null,
  );

  FakeBackend() : super(sessionStore: FakeSessionStore());

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async =>
      pullFails ? null : <String, dynamic>{};

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => categories;

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => entries;

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => bp;

  @override
  Future<
      ({
        int? statusCode,
        Map<String, dynamic>? body,
        String? serverError,
        AiTransportFailure? transportFailure,
      })> postAiDetailed(String path, Map<String, dynamic> body,
      {Duration? timeoutOverride}) async {
    aiCalls++;
    return aiResponse;
  }
}

class FakeHc extends HealthConnectService {
  bool connected = true;
  List<({String date, int mins, int deep})> sleepHist = const [];
  List<({String date, int bpm})> hrHist = const [];
  List<({String date, int kcal})> calHist = const [];
  List<({String date, int count})> spikeHist = const [];
  double? hrvValue;

  @override
  Future<bool> isConnected() async => connected;
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      sleepHist;
  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      hrHist;
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      calHist;
  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async =>
      spikeHist;
  @override
  Future<double?> readHrvRmssd(String dateStr) async => hrvValue;

  // R71: the union's HRV path is a range read now. Mirror
  // hrvValue: a null/zero value means no usable samples (the
  // zero rule), otherwise one top-tier sample per requested day.
  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
      int days) async {
    final v = hrvValue;
    if (v == null || v <= 0) return const [];
    final now = DateTime.now();
    final midday = DateTime(now.year, now.month, now.day, 12);
    return [
      for (var i = days - 1; i >= 0; i--)
        (
          t: midday.subtract(Duration(days: i)).millisecondsSinceEpoch,
          ms: v,
          tier: 100,
        ),
    ];
  }
}

QuickLogCategory cat(String id, String name) => QuickLogCategory(
    id: id, name: name, icon: 'x', colorHex: '#FF0000', isDefault: true, sortOrder: int.tryParse(id) ?? 0);

List<QuickLogCategory> defaultCats() => [
      cat('1', 'Symptoms'),
      cat('2', 'Food & Eating'),
      cat('3', 'Weight & Vitals'),
      cat('8', 'Medication'),
      cat('4', 'Goals & Habits'),
      cat('5', 'Sleep'),
      cat('6', 'Mood & Energy'),
      cat('7', 'General'),
    ];

QuickLogEntry entry(String id, String catId, int ts) => QuickLogEntry(
    id: id, categoryId: catId, body: 'b$id', chips: '', manualText: '', timestamp: ts);

ReportSnapshot fixtureSnapshot({bool last30Days = true}) {
  return ReportSnapshot(
    last30Days: last30Days,
    generationTimestampMs:
        DateTime(2026, 10, 16, 16, 17).millisecondsSinceEpoch,
    logEntries: [entry('1', '1', 1000), entry('2', '5', 2000)],
    categoriesMap: const {'1': 'Symptoms', '5': 'Sleep'},
    userContext: 'ctx',
    userAge: 22,
    userHeightIn: 70,
    userWeightLbs: 165.4,
    userGender: 'Male',
    conditions: const ['POTS', 'MCAS'],
    medications: [
      MedicationEntry(
          name: 'Ivabradine', dose: '7.5 mg', frequency: 'Twice daily'),
    ],
    heartRateSeries: const [('2026-10-01', 60), ('2026-10-02', 70)],
    sleepSeries: const [('2026-10-01', 420), ('2026-10-02', 480)],
    deepSleepSeries: const [('2026-10-01', 60), ('2026-10-02', 120)],
    caloriesSeries: const [('2026-10-01', 2000), ('2026-10-02', 2200)],
    hrvSeries: const [('2026-10-01', 50.0), ('2026-10-02', 60.0)],
    heartRateSpikes: const [('2026-10-01', 3), ('2026-10-02', 2)],
    bloodPressureSeries: const [
      ReportBpRecord(120, 80, 100000),
      ReportBpRecord(130, 90, 200000),
    ],
    sectionMetadata: const {
      'logs': SectionMetadata('logs', DataSourceStatus.success, 600),
      'conditions':
          SectionMetadata('conditions', DataSourceStatus.success, 4),
      'medications':
          SectionMetadata('medications', DataSourceStatus.success, 3),
      'documents':
          SectionMetadata('documents', DataSourceStatus.noData, 0),
      'bloodPressure':
          SectionMetadata('bloodPressure', DataSourceStatus.success, 4),
      'sleep': SectionMetadata('sleep', DataSourceStatus.success, 151),
      'deepSleep':
          SectionMetadata('deepSleep', DataSourceStatus.timedOut, 0),
      'heartRate':
          SectionMetadata('heartRate', DataSourceStatus.success, 172),
      'hrv': SectionMetadata('hrv', DataSourceStatus.success, 144),
      'calories':
          SectionMetadata('calories', DataSourceStatus.success, 14),
      'hrSpikes':
          SectionMetadata('hrSpikes', DataSourceStatus.success, 30),
    },
  );
}

// ── Pure logic ────────────────────────────────────────────────────

void main() {
  // R70 WS2 — the union helper reads/writes the shared history
  // store; reset it (in-memory backing) so cases stay isolated.
  setUp(() {
    // Report data now includes session-bound intake targets, read under
    // the Patterns session marker in secure storage; an unregistered
    // channel never answers inside a widget test's fake clock.
    FlutterSecureStorage.setMockInitialValues({});
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k),
    );
    HealthHistoryStore.instance.debugReset();
  });

  group('preset category resolution (slug fallback by id)', () {
    test('HEALTH resolves by canonical slug-by-id', () {
      final sel = resolveReportCategories(
          defaultCats(), ReportFocus.health, const {});
      expect(sel.map((c) => c.id).toSet(), {'1', '8', '5', '6', '3'});
    });
    test('TRAINING resolves by canonical slug-by-id', () {
      final sel = resolveReportCategories(
          defaultCats(), ReportFocus.training, const {});
      expect(sel.map((c) => c.id).toSet(), {'4', '3', '2'});
    });
    test('CUSTOM resolves by id set only', () {
      final sel = resolveReportCategories(
          defaultCats(), ReportFocus.custom, {'7', '99'});
      expect(sel.map((c) => c.id), ['7']);
    });
    test('non-default id has no slug and matches no preset', () {
      final cats = [...defaultCats(), cat('99', 'Custom Thing')];
      expect(effectiveSlug(cats.last), '');
      expect(
          resolveReportCategories(cats, ReportFocus.health, const {})
              .map((c) => c.id),
          isNot(contains(99)));
    });
  });

  group('coverage math', () {
    const day = 24 * 60 * 60 * 1000;
    test('distinct days uses epoch-day buckets (native)', () {
      final logs = [entry('1', '1', 5 * day), entry('2', '1', 5 * day + 100), entry('3', '1', 6 * day)];
      expect(distinctDaysLogged(logs), 2);
    });
    test('denominator: this month 30; all time span capped 180', () {
      final now = 500 * day;
      expect(
          coverageDenominator([entry('1', '1', 400 * day)],
              last30Days: true, nowMs: now),
          30);
      expect(
          coverageDenominator([entry('1', '1', 400 * day)],
              last30Days: false, nowMs: now),
          101);
      expect(
          coverageDenominator([entry('1', '1', 100 * day)],
              last30Days: false, nowMs: now),
          180);
      expect(coverageDenominator(const [], last30Days: false, nowMs: now), 1);
    });
    test('logsInRange filters cutoff + selection', () {
      final now = 100 * day;
      final logs = [
        entry('1', '1', now - 29 * day),
        entry('2', '1', now - 31 * day),
        entry('3', '5', now - day),
      ];
      expect(
          logsInRange(logs, {'1', '5'}, last30Days: true, nowMs: now)
              .map((e) => e.id),
          ['1', '3']);
      expect(
          logsInRange(logs, {'1', '5'}, last30Days: false, nowMs: now).length, 3);
    });
  });

  group('request assembly goldens (native byte formats)', () {
    test('userContext profile text', () {
      expect(
        buildReportUserContext(fixtureSnapshot()),
        'ctx\n\nREPORT RANGE: LAST_30_DAYS (30 days)\n'
        'Profile Stats: Age 22, Height 177.8cm, Weight 165.4lbs, Gender Male\n'
        'Medical Conditions: POTS, MCAS\n'
        'Active Medications: Ivabradine 7.5 mg (Twice daily)\n',
      );
    });
    test('FULL range label + duration', () {
      expect(buildReportUserContext(fixtureSnapshot(last30Days: false)),
          contains('REPORT RANGE: FULL (180 days)'));
    });
    test('health summary string', () {
      expect(
        buildHealthSummary(fixtureSnapshot()),
        'Avg Heart Rate: 65 bpm across 2 days. '
        'Avg Sleep: 7.5 hrs/night across 2 days. '
        'Total HR Spikes: 5 recorded across 2 days '
        '(2026-10-01 to 2026-10-02). '
        'Blood Pressure Avg: 125/85 mmHg across 2 readings. '
        'Avg Calories: 2100 kcal/day across 2 days. '
        'Avg HRV (RMSSD): 55.0 ms across 2 days. '
        'HRV (RMSSD) by date (sensor data): 2026-10-01: 50.0 ms; 2026-10-02: 60.0 ms. '
        'Avg Deep Sleep: 1.5 hrs/night across 2 days. ',
      );
    });
    test('availability block with disambiguated labels', () {
      expect(
        buildDataAvailability(fixtureSnapshot()),
        'Logs: Available (600 records); '
        'Conditions (profile list): Available (4 records); '
        'Medications (profile list): Available (3 records); '
        'Documents (knowledge base): Unavailable; '
        'BloodPressure: Available (4 records); '
        'Sleep: Available (151 records); '
        'DeepSleep: Unavailable; '
        'HeartRate: Available (172 records); '
        'Hrv: Available (144 records); '
        'Calories: Available (14 records); '
        'HrSpikes: Available (30 records)',
      );
    });
    test('request body shape: entries, categories, knowledgeBase null', () {
      final body = buildAiReportRequest(fixtureSnapshot());
      expect(body['categories'], {'1': 'Symptoms', '5': 'Sleep'});
      expect(body['knowledgeBase'], isNull);
      // Full entry maps, native report DTO shape: `updatedAt` is
      // the DTO default 0 — never a fabricated DateTime.now() stamp.
      expect(body['entries'], [
        {
          'id': 1,
          'categoryId': 1,
          'body': 'b1',
          'chips': '',
          'manualText': '',
          'timestamp': 1000,
          'updatedAt': 0,
        },
        {
          'id': 2,
          'categoryId': 5,
          'body': 'b2',
          'chips': '',
          'manualText': '',
          'timestamp': 2000,
          'updatedAt': 0,
        },
      ]);
      expect(body['dataAvailability'], isNotNull);
    });
  });

  group('fallback summary + failure reasons', () {
    test('no raw fallback summary exists: a null summary resolves '
        'to the fixed unavailable line (Unified A1)', () {
      expect(
          effectiveSummaryText(fixtureSnapshot(),
              aiSummary: null, isRawFallback: true),
          'Clinical summary unavailable. Analysis based on raw snapshot data.');
      expect(
          effectiveSummaryText(fixtureSnapshot(),
              aiSummary: null, isRawFallback: false),
          'Clinical summary unavailable. Analysis based on raw snapshot data.');
    });
    test('plain reasons are fixed strings mapped from status only', () {
      expect(const AiFailure(timedOut: true).plainReason,
          'network timeout');
      expect(const AiFailure(noSession: true).plainReason, 'not signed in');
      expect(const AiFailure().plainReason, 'unknown error');
      expect(const AiFailure(httpStatus: 401).plainReason,
          'HTTP 401 (signed out?)');
      expect(const AiFailure(httpStatus: 429).plainReason,
          'HTTP 429 (try again later)');
      expect(const AiFailure(httpStatus: 503).plainReason,
          'HTTP 503 (server error)');
      expect(const AiFailure(httpStatus: 400).plainReason,
          'HTTP 400 (request failed)');
      expect(const AiFailure(noResponse: true).plainReason, 'no connection');
    });
    test('retry classes: connection 4, server 2, fatal 1', () {
      expect(const AiFailure(noResponse: true).maxAttempts, 4);
      expect(const AiFailure(httpStatus: 500).maxAttempts, 2);
      expect(const AiFailure(httpStatus: 401).maxAttempts, 1);
      expect(const AiFailure(noResponse: true).backoffAfter(1),
          const Duration(seconds: 2));
      expect(const AiFailure(noResponse: true).backoffAfter(3),
          const Duration(seconds: 8));
    });
  });

  group('markup parsing + availability wording', () {
    test('sections, bullets, plain lines', () {
      final blocks = parseSummaryBlocks(
          '[SECTION] USER SUMMARY\n[BULLET] - First *point* #tag\nPlain #line *kept*\n• Already bulleted');
      expect(blocks[0], isA<SectionBlock>());
      expect((blocks[0] as SectionBlock).text, 'USER SUMMARY');
      expect((blocks[1] as BulletBlock).text, 'First point tag');
      expect((blocks[2] as TextBlock).text, 'Plain line *kept*');
      expect((blocks[3] as TextBlock).text, '• Already bulleted');
    });
    test('inline toggles', () {
      final runs = parseInlineRuns('a [BOLD]bold[BOLD] b [ITALIC]it[ITALIC] c');
      expect(runs.map((r) => r.text), ['a ', 'bold', ' b ', 'it', ' c']);
      expect(runs.map((r) => r.bold), [false, true, false, false, false]);
      expect(runs.map((r) => r.italic), [false, false, false, true, false]);
    });
    test('clean clinical wording per status', () {
      SectionMetadata m(DataSourceStatus s, [int n = 0]) =>
          SectionMetadata('x', s, n);
      expect(availabilityStatusText(m(DataSourceStatus.success, 7)),
          'Available (7 records)');
      expect(availabilityStatusText(m(DataSourceStatus.noData)),
          'No data recorded');
      // RE-PIN (Report Reliability Phase 1): this permissionDenied
      // expectation previously also covered the collector's blanket
      // gate denial — every section, whatever the real grant/read
      // state. Phase 1 makes permissionDenied a TRUE per-metric
      // status only (the metric's own permission is in the live
      // missing set and its read failed), so the string is
      // re-pinned here for that meaning alone. The two states that
      // replace the gate's false denial carry Juno's ruled strings
      // (SIGN, Phase 1 ruling), byte-exact:
      expect(availabilityStatusText(m(DataSourceStatus.permissionDenied)),
          'Unavailable. Permission not granted.');
      expect(availabilityStatusText(m(DataSourceStatus.stale)),
          'Unavailable. Permission shown as granted, but read blocked.');
      expect(availabilityStatusText(m(DataSourceStatus.storedOnly, 7)),
          'Available from stored history (7 records)');
      for (final s in [
        DataSourceStatus.unavailable,
        DataSourceStatus.timedOut,
        DataSourceStatus.error,
      ]) {
        expect(availabilityStatusText(m(s)),
            'Unavailable. Data could not be retrieved.');
      }
    });
    test('PDF labels uppercase only the first char (specimen)', () {
      // RECONCILED (Dec 1, 2026, package coordinator): the
      // bloodPressure pin expects the mechanical 'BloodPressure'.
      // Juno's delta ruling D2 ("Blood pressure") governs the
      // DESIGNED surfaces (ComputedAvailabilityEntry mapping +
      // server PDF); this legacy label is bound byte-identically
      // to the AI payload by the VC 100132 A-C3 contract
      // (report_accuracy_vc100132_test P3), so the F4 special case
      // that changed it was reverted the same day. The other
      // specimen keys keep the mechanical rule.
      expect(availabilityPdfLabel('bloodPressure'), 'BloodPressure');
      expect(availabilityPdfLabel('deepSleep'), 'DeepSleep');
      expect(availabilityPdfLabel('heartRate'), 'HeartRate');
      expect(availabilityPdfLabel('hrSpikes'), 'HrSpikes');
      expect(availabilityPdfLabel('hrv'), 'Hrv');
      expect(availabilityPdfLabel('logs'), 'Logs');
    });
  });

  group('collector', () {
    test('zero-filtering, BP range filter, gate-collapse re-pin', () async {
      // RE-PIN (fixture expiry): the HC fixture dates are computed
      // relative to today — the collector's inclusive 31-day window
      // is [today−30, today], so [windowEdge] is the window's first
      // day and [windowInner] sits one day inside it. Hard-coding
      // calendar dates here expired at the window roll-off
      // (2026-10-15 fell out on 2026-11-15).
      final now = DateTime.now();
      final windowEdge =
          dateStrOf(DateTime(now.year, now.month, now.day - 30));
      final windowInner =
          dateStrOf(DateTime(now.year, now.month, now.day - 29));
      final backend = FakeBackend()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)]
        ..bp = [
          BpRecord(
              systolic: 120,
              diastolic: 80,
              timeEpochMs: DateTime.now().millisecondsSinceEpoch),
          BpRecord(
              systolic: 110,
              diastolic: 70,
              timeEpochMs: DateTime.now()
                  .subtract(const Duration(days: 40))
                  .millisecondsSinceEpoch),
        ];
      final hc = FakeHc()
        ..sleepHist = [
          (date: windowEdge, mins: 0, deep: 0),
          (date: windowInner, mins: 430, deep: 90),
        ]
        ..hrHist = [(date: windowInner, bpm: 0), (date: windowEdge, bpm: 62)]
        ..calHist = [(date: windowInner, kcal: 0)]
        ..spikeHist = [(date: windowInner, count: 0)]
        ..hrvValue = 0;
      final collector = ReportDataCollector(backend: backend, hc: hc);
      final snap = await collector.collect(
        selectedCategories: [cat('1', 'Symptoms')],
        last30Days: true,
        profile: const ReportProfileInput(),
      );
      expect(snap.sleepSeries, [(windowInner, 430)]);
      expect(snap.deepSleepSeries, [(windowInner, 90)]);
      expect(snap.heartRateSeries, [(windowEdge, 62)]);
      expect(snap.caloriesSeries, isEmpty);
      expect(snap.hrvSeries, isEmpty);
      // A 0 spike count is a real sampled day (native keeps the row).
      expect(snap.heartRateSpikes, [(windowInner, 0)]);
      expect(snap.bloodPressureSeries.length, 1);
      expect(snap.sectionMetadata['calories']!.status,
          DataSourceStatus.noData);
      expect(snap.sectionMetadata.keys.toList(), [
        'logs', 'dailyScore', 'conditions', 'medications', 'documents',
        'bloodPressure', 'sleep', 'deepSleep', 'heartRate', 'hrv',
        'calories', 'hrSpikes',
      ]);

      // RE-PIN (Report Reliability Phase 1): this case previously
      // pinned the gate collapse — isConnected() false flattened
      // sleep to permissionDenied with no read attempted. Phase 1
      // deletes the gate: the union load runs and the store is
      // consulted, so this collect truthfully reports the sleep
      // day the FIRST collect above merged into the shared store
      // (windowInner, the zero-filtered survivor) as a union
      // success — not a denial. A TRUE per-metric
      // permissionDenied is pinned by
      // progress_report_availability_truth_test.dart.
      final denied = await ReportDataCollector(
              backend: backend, hc: FakeHc()..connected = false)
          .collect(
        selectedCategories: [cat('1', 'Symptoms')],
        last30Days: true,
        profile: const ReportProfileInput(),
      );
      expect(denied.sectionMetadata['sleep']!.status,
          DataSourceStatus.success);
      expect(denied.sectionMetadata['sleep']!.recordCount, 1);
      expect(denied.sleepSeries, [(windowInner, 430)]);
    });

    test('documents loader feeds snapshot + request knowledgeBase',
        () async {
      final collector = ReportDataCollector(
        backend: FakeBackend(),
        hc: FakeHc(),
        documentsLoader: () async => ['Doc text one', 'Doc text two'],
      );
      final snap = await collector.collect(
        selectedCategories: [cat('1', 'Symptoms')],
        last30Days: true,
        profile: const ReportProfileInput(),
      );
      expect(snap.knowledgeDocuments, ['Doc text one', 'Doc text two']);
      expect(snap.sectionMetadata['documents']!.recordCount, 2);
      expect(buildAiReportRequest(snap)['knowledgeBase'],
          'Doc text one\n\nDoc text two');
    });

    test('all-time entries capped at most recent 2000', () async {
      final backend = FakeBackend()
        ..entries = [
          for (var i = 0; i < 2005; i++) entry('$i', '1', 1000000 + i),
        ];
      final snap = await ReportDataCollector(backend: backend, hc: FakeHc())
          .collect(
        selectedCategories: [cat('1', 'Symptoms')],
        last30Days: false,
        profile: const ReportProfileInput(),
      );
      expect(snap.logEntries.length, 2000);
      expect(snap.logEntries.first.id, '2004');
    });
  });

  group('pipeline', () {
    Future<ReportOutcome> run(
      FakeBackend backend, {
      void Function(String?, bool)? onRender,
    }) {
      final collector = ReportDataCollector(backend: backend, hc: FakeHc());
      final pipeline = ReportGenerationPipeline(
        collector: collector,
        backend: backend,
        delay: (_) async {},
      );
      return pipeline.generate(
        selectedCategories: [cat('1', 'Symptoms')],
        last30Days: true,
        profile: const ReportProfileInput(),
        renderPdf: (snapshot, aiSummary,
            {required bool isRawFallback}) async {
          onRender?.call(aiSummary, isRawFallback);
          return [1, 2, 3];
        },
        savePdf: (bytes, name) async => '/tmp/$name',
      );
    }

    test('no data at all refuses generation', () async {
      final outcome = await run(FakeBackend());
      expect(outcome, isA<ReportFailed>());
      expect((outcome as ReportFailed).message,
          'No patient logs or health data found in selected range.');
      expect(outcome.allowRawFallback, isFalse);
    });

    test('AI success passes the summary through', () async {
      final backend = FakeBackend()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)];
      String? seenSummary;
      bool? seenRaw;
      final outcome = await run(backend,
          onRender: (s, raw) {
            seenSummary = s;
            seenRaw = raw;
          });
      expect(outcome, isA<ReportReady>());
      expect(seenSummary, '[SECTION] USER SUMMARY\nAll good.');
      expect(seenRaw, isFalse);
      // Phase 3: the successful attempt is recorded on the outcome.
      expect((outcome as ReportReady).aiAttempts, hasLength(1));
      expect(outcome.aiAttempts.single.succeeded, isTrue);
      expect(outcome.aiAttempts.single.failureClass, isNull);
    });

    // RE-PIN (Report Reliability Phase 3): this case previously
    // expected a silent raw-fallback ReportReady after 2 attempts.
    // Phase 3 removes the silent raw ship: exhausting a retryable
    // class HOLDS the generation as a ReportAiDecision — no PDF
    // renders, nothing ships — until the user decides.
    test('HTTP 500 retries once (2 attempts) then HOLDS as a decision',
        () async {
      final backend = FakeBackend()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)]
        ..aiResponse = (
          statusCode: 500,
          body: null,
          serverError: 'x',
          transportFailure: null,
        );
      var renders = 0;
      final outcome = await run(backend,
          onRender: (s, raw) {
            renders++;
          });
      expect(backend.aiCalls, 2);
      expect(renders, 0);
      expect(outcome, isA<ReportAiDecision>());
      final decision = outcome as ReportAiDecision;
      expect(decision.failureClass, AiFailureClass.server);
      expect(decision.aiFailureReason, 'HTTP 500 (server error)');
      expect(decision.aiAttempts, hasLength(2));
    });

    // RE-PIN (Report Reliability Phase 3): a backend-classified
    // transport timeout is its OWN retryable class now (2
    // attempts), not the connection class (was 4 attempts + a
    // raw-fallback ReportReady). It still never reads as
    // "no connection" (Juno Ruling 3).
    test('transport timeout (backend-classified) is NOT no connection',
        () async {
      final backend = FakeBackend()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)]
        ..aiResponse = (
          statusCode: null,
          body: null,
          serverError: null,
          transportFailure: AiTransportFailure.timeout,
        );
      final outcome = await run(backend);
      expect(backend.aiCalls, 2);
      expect(outcome, isA<ReportAiDecision>());
      final decision = outcome as ReportAiDecision;
      expect(decision.failureClass, AiFailureClass.timeout);
      expect(decision.aiFailureReason, 'network timeout');
      expect(
          decision.aiAttempts
              .every((a) => a.failureClass == AiFailureClass.timeout),
          isTrue);
    });

    // RE-PIN (Report Reliability Phase 3): a 401 reaching the
    // pipeline is a post-refresh session failure (fatal class) —
    // it surfaces through the failure path as a ReportFailed,
    // never as a raw ReportReady, and never as "no connection".
    test('HTTP 401 fails fast (1 attempt), reason signed out', () async {
      final backend = FakeBackend()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)]
        ..aiResponse = (
          statusCode: 401,
          body: null,
          serverError: 'x',
          transportFailure: null,
        );
      final outcome = await run(backend);
      expect(backend.aiCalls, 1);
      expect(outcome, isA<ReportFailed>());
      expect(outcome, isNot(isA<ReportAiDecision>()));
      final failed = outcome as ReportFailed;
      expect(failed.message, 'HTTP 401 (signed out?)');
      expect(failed.aiFailureReason, 'HTTP 401 (signed out?)');
      expect(failed.allowRawFallback, isTrue);
      expect(failed.aiAttempts, hasLength(1));
      expect(failed.aiAttempts.single.failureClass, AiFailureClass.session);
    });

    test('AI exhaustion holds a decision and renders NOTHING '
        '(no raw ship exists, Unified A1)', () async {
      final backend = FakeBackend()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)]
        ..aiResponse = (
          statusCode: null,
          body: null,
          serverError: null,
          transportFailure: AiTransportFailure.noResponse,
        );
      var renders = 0;
      final outcome = await run(backend, onRender: (s, raw) => renders++);
      expect(outcome, isA<ReportAiDecision>());
      expect(renders, 0);
      expect((outcome as ReportAiDecision).aiAttempts, hasLength(4));
    });
  });

  group('appointment helpers', () {
    test('countdown + formatting', () {
      final now = DateTime(2026, 10, 16);
      expect(appointmentCountdown('2026-10-16', now: now), 'today');
      expect(appointmentCountdown('2026-10-17', now: now), 'tomorrow');
      expect(appointmentCountdown('2026-10-20', now: now), 'in 4 days');
      expect(appointmentCountdown('2026-10-15', now: now), isNull);
      expect(formatIsoDate('2026-11-03'), 'Nov 3, 2026');
      // VC 100129: the artifact name is unique per generation
      // (generation timestamp carried in the name) — the old
      // date-only form made same-day generations overwrite
      // each other.
      expect(reportFileName(DateTime(2026, 10, 16)),
          'Tabs_Report_Oct_16_2026_000000000.pdf');
      expect(
          reportFileName(DateTime(2026, 10, 16, 1, 37, 5, 123)),
          'Tabs_Report_Oct_16_2026_013705123.pdf');
      expect(formatExportTimestamp(
              DateTime(2026, 10, 16, 16, 17).millisecondsSinceEpoch),
          'Oct 16, 4:17 PM');
    });
  });

  group('PDF artifact', () {
    test('generates a real PDF (AI + summary-less variants) into '
        'the audit dir',
        () async {
      // Portable: CI runners have no workspace audit dir. Locally
      // R66_AUDIT_DIR points at ~/workspace/audit-r66 for the
      // round's kept evidence; elsewhere a temp dir is used and
      // only the in-memory assertions matter.
      final override = Platform.environment['R66_AUDIT_DIR'];
      final dir = override != null && override.isNotEmpty
          ? Directory(override)
          : Directory('${Directory.systemTemp.path}/audit-r66');
      await dir.create(recursive: true);
      final ai = await buildReportPdfBytes(fixtureSnapshot(),
          aiSummary:
              '[SECTION] USER SUMMARY\n[BOLD]Notice:[BOLD] Fixture summary body with enough words to wrap across the full content width of the report page for layout sanity.\n[SECTION] CLINICAL SUMMARY FOR YOUR DOCTOR\n• Fixture bullet one\n• Fixture bullet two',
          isRawFallback: false);
      expect(ai.length, greaterThan(3000));
      expect(String.fromCharCodes(ai.take(5)), '%PDF-');
      await File('${dir.path}/fixture_report_ai.pdf').writeAsBytes(ai);

      final raw = await buildReportPdfBytes(fixtureSnapshot(),
          aiSummary: null, isRawFallback: true);
      await File('${dir.path}/fixture_report_raw.pdf').writeAsBytes(raw);
      expect(raw.length, greaterThan(3000));
    });

    test('meta line: day-count parenthetical is unconditional (native)',
        () {
      expect(reportMetaLine(fixtureSnapshot()),
          startsWith('Report Range: 30-Day Audit (30 Days) · Generated: '));
      expect(reportMetaLine(fixtureSnapshot(last30Days: false)),
          startsWith('Report Range: Full Audit (180 Days) · Generated: '));
    });
  });

  // ── Widget ──────────────────────────────────────────────────────

  group('ProgressReportsPage widget', () {
    Future<({FakeBackend backend, SettingsStore store, FakeReminderNotificationService notifs})>
        pumpPage(WidgetTester tester,
            {List<QuickLogEntry>? entries, bool premium = true, VoidCallback? onUpgrade}) async {
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      final backend = FakeBackend()
        ..categories = defaultCats()
        ..entries = entries ??
            [
              entry('1', '1', DateTime.now().millisecondsSinceEpoch),
              entry('2', '5', DateTime.now().millisecondsSinceEpoch),
            ];
      final notifs = FakeReminderNotificationService();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(children: [
            ProgressReportsPage(
              profileData: SettingsProfileData(isUnlimited: premium),
              onViewPremiumPlans: onUpgrade,
              backend: backend,
              store: store,
              healthConnectService: FakeHc(),
              notificationService: notifs,
              savePdf: (bytes, name) async => '/tmp/$name',
              sharePdf: (bytes, name) async {},
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      return (backend: backend, store: store, notifs: notifs);
    }

    testWidgets('unified screen renders (Mock B v3 sections)',
        (tester) async {
      await pumpPage(tester);
      // Retired surfaces are gone: no report-type picker, no
      // per-category counts card (the HELD element — omitted
      // pending the founder's answer), no coverage line.
      expect(find.text('Report type'), findsNothing);
      expect(find.text('Details'), findsNothing);
      expect(find.textContaining('Logged 1 of'), findsNothing);
      // The unified sections, in order.
      expect(find.text('Log activity by hour'), findsOneWidget);
      expect(find.text('New report'), findsOneWidget);
      expect(find.text('7 days'), findsOneWidget);
      expect(find.text('30 days'), findsOneWidget);
      expect(find.text('All Time'), findsOneWidget);
      expect(find.text('Custom'), findsOneWidget);
      expect(find.text('Generate Report'), findsOneWidget);
      expect(find.text('All reports'), findsOneWidget);
      expect(find.text('No reports yet'), findsOneWidget);
      expect(find.text('Prepare for an appointment'), findsOneWidget);
      expect(find.text('Set a date to prepare your report'), findsOneWidget);
      // Exactly one disclaimer line, byte-exact (Juno §6).
      expect(
          find.text(
              'Tabs is not a medical device. AI insights are informational only.'),
          findsOneWidget);
    });

    testWidgets('free accounts cannot generate reports and can open membership',
        (tester) async {
      var upgrade = false;
      await pumpPage(tester, premium: false, onUpgrade: () => upgrade = true);
      expect(find.byKey(const Key('progress_premium_gate')), findsOneWidget);
      expect(find.byKey(const Key('progress_generate_button')), findsNothing);
      expect(find.text('All reports'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('progress_premium_plans')));
      await tester.tap(find.byKey(const Key('progress_premium_plans')));
      expect(upgrade, isTrue);
    });

    testWidgets('empty state verbatim when no entries', (tester) async {
      await pumpPage(tester, entries: const []);
      expect(find.text('Nothing to show yet'), findsOneWidget);
      expect(
          find.text(
              'Log symptoms, meds, or sleep and your activity will show up here.'),
          findsOneWidget);
      expect(find.text('Add some notes first to generate a report.'),
          findsOneWidget);
    });

    // RETIRED (Unified Report): 'custom preselects all on first
    // open; clear empties' — the report-type Custom focus and its
    // category checkboxes no longer exist; the unified screen's
    // Custom is a date range (covered in
    // unified_report_app_test.dart).

    testWidgets('export opens share confirmation; Not now never shares',
        (tester) async {
      var shared = false;
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      final backend = FakeBackend()
        ..categories = defaultCats()
        ..entries = [entry('1', '1', DateTime.now().millisecondsSinceEpoch)];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView(children: [
            ProgressReportsPage(
              profileData: const SettingsProfileData(isUnlimited: true),
              backend: backend,
              store: store,
              healthConnectService: FakeHc(),
              savePdf: (bytes, name) async => '/tmp/$name',
              // Report-pdf fix: the Downloads seam is injected
              // (an unmocked platform channel never completes in a
              // widget test); false = the copy could not land, as
              // on a device without the bridge.
              saveToDownloads: (bytes, name) async => false,
              sharePdf: (bytes, name) async => shared = true,
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const Key('progress_generate_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('progress_generate_button')));
      // Generation shows an indeterminate spinner (pumpAndSettle
      // would never settle), so pump in steps until the dialog lands.
      for (var i = 0; i < 40 && find.text('Share health report').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Share health report'), findsOneWidget);
      expect(
          find.text(
              'This PDF contains your health data. Only share it with people you trust.'),
          findsOneWidget);
      expect(find.text('For informational purposes only. Not medical advice.'),
          findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(shared, isFalse);
      expect(await store.getReportLastExportMs(), 0);
      // Saved-file transparency (Juno Ruling 2): declining to share
      // still tells the user the PDF is saved in the app — with the
      // save-failed Downloads wording, since the injected seam
      // reports the copy could not land.
      expect(
          find.text(
              'Report saved in the app. It could not be saved to Downloads. Export again any time to share it.'),
          findsOneWidget);
    });

    testWidgets('appointment: picking a date in the sheet arms '
        'it immediately (Package B); per-day delete removes it '
        'and cancels its per-entry notification', (tester) async {
      final h = await pumpPage(tester);
      await tester.ensureVisible(
          find.byKey(const Key('progress_appointment_row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('progress_appointment_row')));
      await tester.pumpAndSettle();
      expect(find.text('Pick the appointment date'), findsOneWidget);
      await tester.tap(find.text('Pick the appointment date'));
      await tester.pumpAndSettle();
      // The sheet's default date is 7 days out: OK arms it at
      // once — the armed list persists, and the legacy
      // single-date path (key + id 770002 schedule) is gone.
      final now = DateTime.now();
      final appt = DateTime(now.year, now.month, now.day + 7);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      final armed = AppointmentPrepStore.decodeEntries(
          await h.store.getReportAppointmentsV1());
      expect(armed, hasLength(1));
      expect(armed.single.dateIso,
          '${appt.year.toString().padLeft(4, '0')}-${appt.month.toString().padLeft(2, '0')}-${appt.day.toString().padLeft(2, '0')}');
      expect(await h.store.getReportAppointmentDate(), isNull,
          reason: 'the legacy single-date key is never written');
      expect(h.notifs.once[appointmentReminderId], isNull,
          reason: 'the legacy day-before scheduleOnce is retired');
      // Per-day delete removes the entry and cancels the
      // per-entry notification id (840000 block).
      await tester.tap(
          find.byKey(Key('appointment_delete_${armed.single.id}')));
      await tester.pumpAndSettle();
      expect(
          AppointmentPrepStore.decodeEntries(
              await h.store.getReportAppointmentsV1()),
          isEmpty);
      expect(h.notifs.cancelled, contains(appointmentNotificationId(appt)));
    });

    testWidgets(
        'appointment with a FUTURE date arms that exact day '
        '(Package B)',
        (tester) async {
      final h = await pumpPage(tester);
      await tester.ensureVisible(
          find.byKey(const Key('progress_appointment_row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('progress_appointment_row')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pick the appointment date'));
      await tester.pumpAndSettle();
      // Move one month ahead of the picker's initial month (the
      // sheet defaults to today + 7) so the picked day is always
      // in the future, whatever today's date is.
      final now = DateTime.now();
      final initial = DateTime(now.year, now.month, now.day + 7);
      final picked = DateTime(initial.year, initial.month + 1, 15);
      await tester.tap(find.descendant(
          of: find.byType(DatePickerDialog),
          matching: find.byIcon(Icons.chevron_right)));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(DatePickerDialog),
          matching: find.text('${picked.day}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      // Picking the date arms it immediately: one entry for the
      // picked day, and no legacy reminder was scheduled.
      final armed = AppointmentPrepStore.decodeEntries(
          await h.store.getReportAppointmentsV1());
      expect(armed, hasLength(1));
      expect(armed.single.dateIso,
          '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}');
      expect(h.notifs.once, isEmpty);
    });
  });
}
