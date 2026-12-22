// Unified Report — app lane tests (Bram).
//
// Covers: the rebuilt Progress Reports screen (Mock B v3 +
// Juno §6 copy), the unified consumption layer (legacy string
// AND {v:2, computedMetrics} envelope pickup), the mirror's
// Patterns / rollup rendering, the drawer entry (Lane 2), and
// the addendum acceptance requirements A1–A6 (no raw path,
// weekly auto-failure honesty, minutes-over-100 truthfulness,
// BP single reading, legacy charts gone, one disclaimer).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/report_generation_journal.dart';
import 'package:tabs_lab/src/data/report_generation_service.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_automation.dart';
import 'package:tabs_lab/src/data/weekly_notification.dart';
import 'package:tabs_lab/src/data/weekly_production.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/data/weather_api.dart';

import 'test_helpers.dart';

// ── Fixtures ──────────────────────────────────────────────────

Map<String, dynamic> _cell(Object? value, int n, String display) =>
    {'value': value, 'n': n, 'display': display};

const _rowLabels = {
  'dailyScore': 'Daily Score (avg)',
  'sleepVsNeed': 'Sleep vs his need',
  'minutesOver120': 'Minutes over 120 bpm (avg per day)',
  'hrv': 'HRV (RMSSD)',
  'bloodPressure': 'Blood pressure',
};

Map<String, dynamic> _row(String key, Map<String, dynamic> period,
        Map<String, dynamic> prior, Map<String, dynamic> normal) =>
    {
      'key': key,
      'label': _rowLabels[key] ?? key,
      'thisPeriod': period,
      'priorPeriod': prior,
      'thisWeek': period,
      'lastWeek': prior,
      'normal': normal,
      'displayNormal': normal,
      'trend': 'Same',
    };

/// A unified object builder in the server's landed shape
/// (reportV2.js): labels block, scorecard, grid, optional
/// patterns / rollup.
Map<String, dynamic> unifiedObject({
  String start = '2026-11-16',
  String end = '2026-11-22',
  int days = 7,
  String rangeClass = 'R7',
  int headlineKey = 2,
  Map<String, dynamic>? patterns,
  List<int>? minutesOver100,
  Map<String, dynamic>? bpPeriodCell,
  List<Map<String, dynamic>>? rollupBuckets,
}) {
  final startDate = DateTime.parse(start);
  String isoOf(DateTime d) => d.toIso8601String().substring(0, 10);
  final grid = <Map<String, dynamic>>[
    for (var i = 0; i < days && i < 14; i++)
      {
        'date': isoOf(
            DateTime(startDate.year, startDate.month, startDate.day + i)),
        'score': {'state': 'value', 'value': 45},
        'flare': {'state': 'value', 'value': false},
        'headache': {'state': 'value', 'value': false},
        'palpitations': {'state': 'value', 'value': false},
        'feeling': {'state': 'value', 'value': 3},
        'spikeCount': {'state': 'value', 'value': 5},
        'minutesOver100': {
          'state': 'value',
          'value': minutesOver100 != null && i < minutesOver100.length
              ? minutesOver100[i]
              : 100,
        },
        'peakHr': {'state': 'value', 'value': 160},
        'pt': {'state': 'value', 'value': false},
        'coldExposure': {'state': 'noneLogged', 'value': null},
      },
  ];
  final obj = <String, dynamic>{
    'range': {'start': start, 'end': end, 'days': days},
    'rangeClass': rangeClass,
    'labels': {
      'snapshotTitle': 'Tyson · Snapshot, this week ($start–$end)',
      'rangeLabel': 'Nov 16–22, 2026 · 7 days',
      'periodColumnHeader': 'This week',
      'priorColumnHeader': 'Last week',
      'changedSectionTitle': 'What changed this week',
      'noChangesLine': 'No medication changes this week.',
      'priorChangeLinePrefix': 'Most recent change before this week: ',
      'gridSectionTitle': rollupBuckets != null ? 'Week by week' : 'Day by day',
    },
    'disclaimer': weeklyV2Disclaimer,
    'scorecard': [
      _row('dailyScore', _cell(45, 7, '45'), _cell(66, 7, '66'),
          _cell(62, 30, '62')),
      _row('sleepVsNeed', _cell(70, 7, '7h41m (70% of his need)'),
          _cell(74, 7, '8h00m'), _cell(656, 7, '10h56m (his Sleep Need)')),
      _row('minutesOver120', _cell(30, 7, '30 min'), _cell(32, 7, '32 min'),
          _cell(31, 23, '31 min')),
      _row('hrv', _cell(43, 7, '43 ms'), _cell(61, 7, '61 ms'),
          _cell(57, 30, '57 ms')),
      _row(
          'bloodPressure',
          bpPeriodCell ?? _cell(null, 0, '—'),
          _cell(null, 0, '—'),
          bpPeriodCell != null
              ? _cell({'systolic': 122, 'diastolic': 77}, 1,
                  '122/77 mmHg (single reading, Nov 28)')
              : _cell(null, 0, '—')),
    ],
    'tally': {
      'worse': 7,
      'better': 0,
      'same': 1,
      'mixed': 1,
      'noData': 1,
      'total': 10,
      'noDataRowLabels': <String>[],
    },
    'headlineKey': headlineKey,
    'notableDays': <dynamic>[],
    'medChanges': {
      'inWindow': <dynamic>[],
      'latestPrior': <dynamic>[],
      'currentMedications': <dynamic>[],
    },
    'grid': grid,
    if (rollupBuckets != null)
      'gridRollup': {
        'buckets': rollupBuckets,
        'legend':
            '— means nothing was logged for that week. n/a means the value is not in the source data for that week.',
        'coverageNote':
            "Each column is one week of this report's range, starting from the range's first day. Counts are days in that week; averages and highs are over the days with data.",
      },
    'questionAnchors': <dynamic>[],
    'questions': <String>[],
    'charts': {
      'series': {
        'dailyScore': [
          {'date': start, 'value': 45}
        ],
        'restingHr': [
          {'date': start, 'value': 65}
        ],
        'hrv': [
          {'date': start, 'value': 43}
        ],
        'sleepMinutes': [
          {'date': start, 'value': 461}
        ],
        'minutesOver100': [
          {'date': start, 'value': 106}
        ],
        'peakHr': [
          {'date': start, 'value': 179}
        ],
      },
    },
    'correlations': <String, dynamic>{},
  };
  if (patterns != null) obj['patterns'] = patterns;
  return obj;
}

ComputedMetrics metricsOf(Map<String, dynamic> o) =>
    ComputedMetrics.tryParse(o)!;

// ── Screen harness ────────────────────────────────────────────

class _Backend extends TabsBackend {
  _Backend() : super(sessionStore: FakeSessionStore());

  @override
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      (isUnlimited: true, isAdmin: false);

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => <String, dynamic>{};

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => [
        QuickLogCategory(
            id: '1',
            name: 'Symptoms',
            icon: 'x',
            colorHex: '#FF0000',
            isDefault: true,
            sortOrder: 0),
      ];

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => [
        QuickLogEntry(
          id: 'e1',
          categoryId: '1',
          body: 'entry',
          chips: '',
          manualText: '',
          timestamp: DateTime(2026, 11, 20, 12).millisecondsSinceEpoch,
        ),
      ];

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => const [];
}

class _RecordingNotifier implements ReportReadyNotifier {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showReportReady() async => true;
}

class _CapturePipeline extends ReportGenerationPipeline {
  _CapturePipeline({required super.collector, required super.backend});

  Map<String, Object?>? lastCall;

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
    lastCall = {
      'last30Days': last30Days,
      'weekStart': weekStart,
      'weekEnd': weekEnd,
      'explicitRange': explicitRange,
      'rangeAllTime': rangeAllTime,
    };
    return const ReportFailed('capture pipeline: no generation');
  }
}

/// The custom sheet's min-span pick (A2 test health): from the
/// sheet's displayed [start] (where the picker opens) and [end], the
/// start date to pick — end − 3 days by calendar construction, 4
/// inclusive days — and how many months to page forward to reach it.
({DateTime target, int monthDelta}) _minSpanPick(
    DateTime start, DateTime end) {
  final target = DateTime(end.year, end.month, end.day - 3);
  return (
    target: target,
    monthDelta:
        (target.year - start.year) * 12 + (target.month - start.month),
  );
}

void main() {
  group('featured card copy (Juno §6.1/§6.3)', () {
    test('eyebrow: same-month form', () {
      final m = metricsOf(unifiedObject());
      expect(lastReportEyebrow(m), 'Last report · Nov 16–22 averages');
      expect(rangeChipText(m), 'WEEKLY');
      expect(reportKindSublabel(m), 'Weekly report');
    });

    test('eyebrow: cross-month form', () {
      final m = metricsOf(unifiedObject(
          start: '2026-11-28', end: '2026-12-04', rangeClass: 'RF'));
      expect(eyebrowRangeLabel(m), 'Nov 28–Dec 4');
    });

    test('eyebrow: cross-year form is the full rangeShort', () {
      final m = metricsOf(unifiedObject(
          start: '2026-12-28', end: '2027-01-03', rangeClass: 'RF'));
      expect(eyebrowRangeLabel(m), 'Dec 28, 2026–Jan 3, 2027');
    });

    test('eyebrow + chip + sublabel: all-time forms', () {
      final m = metricsOf(unifiedObject(
          start: '2025-01-05', end: '2026-11-22', days: 687,
          rangeClass: 'RA'));
      expect(lastReportEyebrow(m), 'Last report · All time averages');
      expect(rangeChipText(m), 'ALL TIME');
      expect(reportKindSublabel(m), 'All-time report');
    });

    test('chip + sublabel: 30-day forms', () {
      final m = metricsOf(unifiedObject(
          start: '2026-10-24', end: '2026-11-22', days: 30,
          rangeClass: 'RF'));
      expect(rangeChipText(m), '30 DAYS');
      expect(reportKindSublabel(m), '30-day report');
    });

    test('stat tiles read the report\'s own scorecard displays, '
        'spikes tile relabeled "Over 120 bpm"', () {
      final tiles = featuredStatTiles(metricsOf(unifiedObject()));
      expect(tiles.map((t) => t.$1),
          ['Daily Score', 'Sleep', 'Over 120 bpm', 'HRV']);
      expect(tiles.map((t) => t.$2),
          ['45', '7h41m (70% of his need)', '30 min', '43 ms']);
    });

    test('verdict is the object\'s own headline', () {
      final m = metricsOf(unifiedObject(headlineKey: 2));
      expect(m.headline, 'Harder week than his usual.');
    });
  });

  group('consumption: pickup shapes (DESIGN-SERVER §5)', () {
    TabsBackend backendWith(MockClient client) {
      final store = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'rt'
        ..email = 'a@b.c';
      return TabsBackend(client: client, sessionStore: store);
    }

    http.Response json200(Map<String, dynamic> body) => http.Response.bytes(
          utf8.encode(jsonEncode(body)),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );

    test('legacy string result parses as a narrative PickupReady',
        () async {
      final backend = backendWith(MockClient((req) async {
        if (req.url.path.contains('/api/ai/report/result/')) {
          return json200({
            'status': 'ready',
            'result': '[SECTION] USER SUMMARY\nAll good.',
            'completedAt': 1764000000000,
          });
        }
        return http.Response('{}', 404);
      }));
      final outcome = await backend.fetchReportPickup('gen-1');
      expect(outcome, isA<PickupReady>());
      final ready = outcome as PickupReady;
      expect(ready.result, contains('All good.'));
      expect(ready.computedMetrics, isNull);
      expect(ready.isUnified, isFalse);
    });

    test('envelope result parses as a unified PickupReady', () async {
      final obj = unifiedObject();
      final backend = backendWith(MockClient((req) async {
        if (req.url.path.contains('/api/ai/report/result/')) {
          return json200({
            'status': 'ready',
            'result': '',
            'v': 2,
            'computedMetrics': obj,
            'completedAt': 1764000000000,
          });
        }
        return http.Response('{}', 404);
      }));
      final outcome = await backend.fetchReportPickup('gen-2');
      expect(outcome, isA<PickupReady>());
      final ready = outcome as PickupReady;
      expect(ready.isUnified, isTrue);
      expect(ready.computedMetrics, isNotNull);
      final m = ComputedMetrics.tryParse(ready.computedMetrics);
      expect(m, isNotNull);
      expect(m!.headline, 'Harder week than his usual.');
    });

    test('combined serve (compat result + computedMetrics) '
        'parses as a unified PickupReady WITH the object — the '
        'pickup parser prefers the unified object', () async {
      // Deploy-B serves held unified generations on every serve
      // path with BOTH a compat `result` string (v2 markup, for
      // the old VC 100212 parser) AND top-level computedMetrics.
      // The parser must not let the non-empty compat string
      // shadow the object: pickup-collected unified generations
      // (the long ones — all-time, patterns) populate the object
      // or they never mirror / update the featured card.
      final obj = unifiedObject(patterns: {
        'status': 'completed',
        'findings': [
          {
            'label': 'Headache days rose',
            'evidence': 'Headache days rose from 1 to 2.',
            'avenue': 'Ask about headache triggers.',
          },
        ],
      });
      final backend = backendWith(MockClient((req) async {
        if (req.url.path.contains('/api/ai/report/result/')) {
          return json200({
            'status': 'ready',
            'result': '[SECTION] USER SUMMARY\nCompat markup.',
            'v': 2,
            'computedMetrics': obj,
            'completedAt': 1764000000000,
          });
        }
        return http.Response('{}', 404);
      }));
      final outcome = await backend.fetchReportPickup('gen-3');
      expect(outcome, isA<PickupReady>());
      final ready = outcome as PickupReady;
      // The compat narrative is carried byte-for-byte…
      expect(ready.result, '[SECTION] USER SUMMARY\nCompat markup.');
      // …AND the object is populated (this is the regression:
      // the result-first branch used to return without it).
      expect(ready.isUnified, isTrue);
      expect(ready.computedMetrics, isNotNull);
      final m = ComputedMetrics.tryParse(ready.computedMetrics);
      expect(m, isNotNull);
      // The object's own headline and labels survive.
      expect(m!.headline, 'Harder week than his usual.');
      expect(m.labels['rangeLabel'], 'Nov 16–22, 2026 · 7 days');
      expect(m.labels['snapshotTitle'],
          'Tyson · Snapshot, this week (2026-11-16–2026-11-22)');
      expect(m.patterns, isNotNull);
      expect(ready.completedAt,
          DateTime.fromMillisecondsSinceEpoch(1764000000000));
    });

    test('combined serve with a non-String-keyed metrics map '
        'still populates the object (Map-cast branch)', () async {
      final backend = backendWith(MockClient((req) async {
        if (req.url.path.contains('/api/ai/report/result/')) {
          return json200({
            'status': 'ready',
            'result': 'Compat markup.',
            'computedMetrics': <dynamic, dynamic>{
              'range': <dynamic, dynamic>{
                'start': '2026-11-16',
                'end': '2026-11-22',
                'days': 7,
              },
              'headlineKey': 2,
            },
            'completedAt': 1764000000000,
          });
        }
        return http.Response('{}', 404);
      }));
      final outcome = await backend.fetchReportPickup('gen-4');
      expect(outcome, isA<PickupReady>());
      final ready = outcome as PickupReady;
      expect(ready.result, 'Compat markup.');
      expect(ready.isUnified, isTrue);
      expect(ready.computedMetrics, isA<Map<String, dynamic>>());
      expect(ready.computedMetrics?['headlineKey'], 2);
    });
  });

  group('consumption: mirror rendering at any range', () {
    test('patterns present render in PDF order (after Notable '
        'days, before Questions)', () {
      final m = metricsOf(unifiedObject(patterns: {
        'status': 'completed',
        'findings': [
          {
            'label': 'Headache days rose',
            'evidence': 'Headache days rose from 1 to 2.',
            'avenue': 'Ask about headache triggers.',
          },
        ],
      }));
      final titles =
          weeklyV2MirrorSections(m).map((s) => s.title).toList();
      final patternsAt = titles.indexOf('Patterns and avenues');
      expect(patternsAt, greaterThan(titles.indexOf('Notable days')));
      expect(patternsAt, lessThan(titles.indexOf('Questions for Brad')));
      final section =
          weeklyV2MirrorSections(m).firstWhere((s) => s.title == 'Patterns and avenues');
      expect(section.lines.first,
          'Each finding lists what changed, what it lines up with, and an avenue to discuss with the care team.');
      expect(section.lines, contains('Headache days rose'));
      expect(section.lines,
          contains('Evidence: Headache days rose from 1 to 2.'));
      expect(section.lines,
          contains('Avenue: Ask about headache triggers.'));
    });

    test('patterns unavailable renders Juno\'s ruled line', () {
      final m = metricsOf(unifiedObject(patterns: {
        'status': 'unavailable',
        'findings': <dynamic>[],
      }));
      final section = weeklyV2MirrorSections(m)
          .firstWhere((s) => s.title == 'Patterns and avenues');
      expect(section.lines, [
        'Patterns and avenues are unavailable in this report. The computed sections above are complete.',
      ]);
    });

    test('rollup grid renders beyond 14 days ("Week by week")', () {
      final bucket = {
        'start': '2026-10-24',
        'end': '2026-10-30',
        'days': 7,
        'cells': {
          'dailyScore': {'state': 'value', 'value': 50, 'display': '50'},
          'minutesOver100': {'state': 'value', 'value': 100, 'display': '100'},
        },
      };
      final m = metricsOf(unifiedObject(
          start: '2026-10-24', end: '2026-11-13', days: 21,
          rangeClass: 'RF', rollupBuckets: [bucket, bucket, bucket]));
      final grid = weeklyV2MirrorSections(m)
          .firstWhere((s) => s.title == 'Week by week');
      expect(grid.lines.first, startsWith('Week | '));
      expect(grid.lines.first, contains('Oct 24–30'));
      expect(grid.lines.join('\n'), contains('Daily Score'));
      // The daily grid title must NOT be the one rendered.
      expect(
          weeklyV2MirrorSections(m).map((s) => s.title),
          isNot(contains('Day by day')));
    });

    test('daily grid at ≤14 days carries NO spike-count row (A3)',
        () {
      final m = metricsOf(unifiedObject());
      final grid = weeklyV2MirrorSections(m)
          .firstWhere((s) => s.title == 'Day by day');
      expect(grid.lines.first, isNot(contains('Spikes')));
      expect(grid.lines.join('\n'), isNot(contains('spike')));
    });
  });

  group('A3: minutes-over-100 truthfulness (Nov 23–29 shape)', () {
    test('the v2 text renders the nonzero minutes, never a '
        'spike-count figure', () {
      final m = metricsOf(unifiedObject(
        start: '2026-11-23',
        end: '2026-11-29',
        minutesOver100: const [62, 216, 112, 159, 299, 145, 121],
      ));
      final text = buildWeeklyReportV2Text(m);
      for (final v in ['62', '216', '112', '159', '299', '145', '121']) {
        expect(text, contains(v), reason: 'missing minutes value $v');
      }
      expect(text, contains('Minutes over 100'));
      expect(text.toLowerCase(), isNot(contains('spikes (count)')));
      expect(text, isNot(contains('HR Spikes')));
      // The grid's spikeCount cell (5/day in the fixture) never
      // renders: no row of 5s and no "Spikes" row label.
      final grid = weeklyV2MirrorSections(m)
          .firstWhere((s) => s.title == 'Day by day');
      expect(grid.lines.first, isNot(contains('Spikes')));
    });

    test('A5: the v2 chart set is the ruled six — no Calories '
        'Burned anywhere', () {
      final m = metricsOf(unifiedObject());
      final text = buildWeeklyReportV2Text(m);
      expect(text, isNot(contains('Calories')));
      final charts = weeklyV2AppendixSections(m)
          .firstWhere((s) => s.title == 'Charts');
      final keys = charts.lines
          .where((l) => l.contains(':'))
          .map((l) => l.split(':').first)
          .where((k) => !k.startsWith('His usual'))
          .toList();
      expect(keys, [
        'dailyScore',
        'restingHr',
        'hrv',
        'sleepMinutes',
        'minutesOver100',
        'peakHr',
      ]);
    });

    test('A6: the v2 disclaimer appears exactly once in the '
        'rendered text', () {
      final m = metricsOf(unifiedObject());
      final text = buildWeeklyReportV2Text(m);
      expect(weeklyV2Disclaimer.allMatches(text).length, 1);
      expect(text, isNot(contains('RAW DATA REPORT')));
      expect(text,
          isNot(contains('You chose to make this report without AI analysis')));
    });
  });

  group('A4: BP single reading', () {
    test('an n=1 BP fixture renders the reading itself and the '
        'ruled single-reading normal — never a bare absence', () {
      final m = metricsOf(unifiedObject(
        start: '2026-11-23',
        end: '2026-11-29',
        bpPeriodCell: _cell({'systolic': 122, 'diastolic': 77}, 1, '122/77 mmHg'),
      ));
      final scorecard = weeklyV2MirrorSections(m)
          .firstWhere((s) => s.title == 'Scorecard');
      final bpLine = scorecard.lines
          .firstWhere((l) => l.startsWith('Blood pressure'));
      expect(bpLine, contains('122/77 mmHg'));
      expect(bpLine, contains('(single reading, Nov 28)'));
      final text = buildWeeklyReportV2Text(m);
      expect(text, isNot(contains('Not enough data to display chart')));
    });
  });

  group('A1: no raw path survives (source-level)', () {
    test('the banned raw strings exist nowhere in the PDF '
        'renderer\'s vocabulary', () {
      // The lib-wide grep is in the lane report; here the
      // behavioral half: a narrative-less unified render carries
      // no raw banner text.
      final m = metricsOf(unifiedObject());
      final text = buildWeeklyReportV2Text(m);
      for (final banned in [
        'RAW DATA REPORT',
        'RAW CLINICAL LOG SUMMARY',
        'You chose to make this report without AI analysis',
      ]) {
        expect(text, isNot(contains(banned)));
      }
    });
  });

  // ── Screen widget tests ─────────────────────────────────────

  group('Progress Reports screen (Mock B v3)', () {
    late Map<String, String> settingsMem;
    late _Backend backend;

    setUp(() {
      settingsMem = <String, String>{};
      backend = _Backend();
    });

    SettingsStore store() => SettingsStore.withStorage(
          read: (k) async => settingsMem[k],
          write: (k, v) async => settingsMem[k] = v,
          delete: (k) async => settingsMem.remove(k),
        );

    Future<void> pumpPage(WidgetTester tester,
        {ReportGenerationPipeline? pipeline}) async {
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // Seed the automation's due weeks as already generated so
      // the first-open check is a pure no-op in these fixtures
      // (the page clock sits after both Sundays).
      final weeklyStore = WeeklyReportStore.inMemory({});
      for (final (ws, we) in [
        ('2026-11-09', '2026-11-15'),
        ('2026-11-16', '2026-11-22'),
      ]) {
        await weeklyStore.upsert(WeeklyArchiveRecord(
          weekStartKey: ws,
          weekEndKey: we,
          generatedAtMs: DateTime(2026, 11, 23).millisecondsSinceEpoch,
          fileName: 'weekly.pdf',
          savedPath: '/tmp/weekly.pdf',
          label: WeeklyCompleteness.complete,
          blockedSections: const [],
          dailyScoreDays: 7,
          sleepNights: 7,
          loggedDays: 5,
          completeDays: 6,
          avgScoreCompleteDays: 60.0,
        ));
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ProgressReportsPage(
                profileData: const SettingsProfileData(isUnlimited: true),
                backend: backend,
                store: store(),
                pipeline: pipeline,
                reportReadyNotifier: _RecordingNotifier(),
                healthConnectService: HealthConnectService(),
                savePdf: (bytes, name) async => '/tmp/$name',
                saveToDownloads: (bytes, name) async => true,
                sharePdf: (bytes, name) async {},
                weeklyStore: weeklyStore,
                weeklyNotifier: WeeklySilentNotifier(),
                weeklyBackgroundAccessCheck: () async => true,
                weeklyClock: () => DateTime(2026, 11, 23, 12),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('featured card: eyebrow, chip, verdict from the '
        'object, 4 stat tiles', (tester) async {
      settingsMem[SettingsStore.reportLastMetricsKey] =
          jsonEncode(unifiedObject());
      settingsMem[SettingsStore.reportLastPdfPathKey] = '/tmp/r.pdf';
      settingsMem[SettingsStore.reportLastPdfNameKey] = 'r.pdf';
      await pumpPage(tester);
      expect(find.byKey(const Key('progress_featured_card')), findsOneWidget);
      // Juno §6.3: the "Latest report" section label renders
      // above the featured card (Vera C-B).
      expect(find.text('Latest report'), findsOneWidget);
      // The eyebrow copy is lastReportEyebrow's ruled form,
      // rendered uppercase per Mock B v3 (text-transform).
      expect(find.text('LAST REPORT · NOV 16–22 AVERAGES'), findsOneWidget);
      expect(find.text('WEEKLY'), findsOneWidget);
      final card = find.byKey(const Key('progress_featured_card'));
      expect(
          find.descendant(of: card, matching: find.text('Nov 16–22, 2026')),
          findsOneWidget);
      // The report's OWN headline — never the mock's invented line.
      expect(find.text('Harder week than his usual.'), findsOneWidget);
      expect(find.textContaining('A tough week'), findsNothing);
      expect(find.text('Daily Score'), findsOneWidget);
      expect(find.text('Sleep'), findsOneWidget);
      expect(find.text('Over 120 bpm'), findsOneWidget);
      expect(find.text('HRV'), findsOneWidget);
      expect(find.text('45'), findsWidgets);
      expect(find.text('7h41m (70% of his need)'), findsOneWidget);
      expect(find.text('30 min'), findsOneWidget);
      expect(find.text('43 ms'), findsOneWidget);
      expect(find.text('View Report'), findsOneWidget);
      expect(find.text('Export PDF'), findsOneWidget);

      // Mock B v3 hierarchy (Vera C-B): section label above the
      // card; inside the card, date → verdict → eyebrow directly
      // above the stat grid.
      final labelY = tester.getTopLeft(find.text('Latest report')).dy;
      final cardY = tester.getTopLeft(card).dy;
      expect(labelY, lessThan(cardY));
      final dateFinder =
          find.descendant(of: card, matching: find.text('Nov 16–22, 2026'));
      final verdictFinder = find.text('Harder week than his usual.');
      final eyebrowFinder = find.text('LAST REPORT · NOV 16–22 AVERAGES');
      final dateY = tester.getCenter(dateFinder).dy;
      final verdictY = tester.getCenter(verdictFinder).dy;
      final eyebrowY = tester.getCenter(eyebrowFinder).dy;
      final gridY = tester.getCenter(find.text('Daily Score')).dy;
      expect(dateY, lessThan(verdictY));
      expect(verdictY, lessThan(eyebrowY));
      expect(eyebrowY, lessThan(gridY));
      // The verdict is the card's prominent line: 20px, w800,
      // upright — not italic.
      final verdictStyle = tester.widget<Text>(verdictFinder).style!;
      expect(verdictStyle.fontSize, 20);
      expect(verdictStyle.fontWeight, FontWeight.w800);
      expect(verdictStyle.fontStyle, isNot(FontStyle.italic));
      // The date is 15px w800; the eyebrow 11.5px w800
      // letterspaced, directly over the grid.
      final dateStyle = tester.widget<Text>(dateFinder).style!;
      expect(dateStyle.fontSize, 15);
      expect(dateStyle.fontWeight, FontWeight.w800);
      final eyebrowStyle = tester.widget<Text>(eyebrowFinder).style!;
      expect(eyebrowStyle.fontSize, 11.5);
      expect(eyebrowStyle.fontWeight, FontWeight.w800);
      expect(eyebrowStyle.letterSpacing, 1.4);
    });

    testWidgets('all reports: a weekly record matching the '
        'featured latest range renders once (Vera C-A)',
        (tester) async {
      settingsMem[SettingsStore.reportLastMetricsKey] =
          jsonEncode(unifiedObject());
      settingsMem[SettingsStore.reportLastPdfPathKey] = '/tmp/r.pdf';
      settingsMem[SettingsStore.reportLastPdfNameKey] = 'r.pdf';
      // pumpPage seeds the archive with Nov 9–15 AND Nov 16–22;
      // the featured latest is the same Nov 16–22 report.
      await pumpPage(tester);
      // Exactly one row for the Nov 16–22 week: the featured
      // latest row survives, the duplicate archive row (titled
      // in the archive's label form) is not rendered.
      expect(find.byKey(const Key('progress_all_reports_latest')),
          findsOneWidget);
      expect(find.text('Nov 16 – Nov 22, 2026'), findsNothing);
      // The distinct week still renders its own row: two
      // "Weekly report · Complete" rows in total, not three.
      expect(find.text('Nov 9 – Nov 15, 2026'), findsOneWidget);
      expect(find.text('Weekly report · Complete'), findsNWidgets(2));
      // The surviving row opens that report.
      await tester
          .tap(find.byKey(const Key('progress_all_reports_latest')));
      await tester.pumpAndSettle();
      // Re-furniture: section labels print small-caps uppercase.
      expect(find.text('VERDICT'), findsOneWidget);
      expect(find.text('Harder week than his usual.'), findsWidgets);
    });

    testWidgets('all reports: two distinct weeks both render '
        'when no featured report duplicates one', (tester) async {
      // No latest metrics seeded — both archive weeks render.
      await pumpPage(tester);
      expect(find.text('Nov 9 – Nov 15, 2026'), findsOneWidget);
      expect(find.text('Nov 16 – Nov 22, 2026'), findsOneWidget);
      expect(find.text('Weekly report · Complete'), findsNWidgets(2));
      expect(find.text('No reports yet'), findsNothing);
    });

    testWidgets('disclaimer renders exactly once; retired '
        'surfaces are gone', (tester) async {
      await pumpPage(tester);
      expect(
          find.text(
              'Tabs is not a medical device. AI insights are informational only.'),
          findsOneWidget);
      expect(find.textContaining("AI analysis couldn't be completed"),
          findsNothing);
      expect(find.textContaining('Make report without AI analysis'),
          findsNothing);
      expect(find.textContaining('Export Clinician Report'), findsNothing);
      expect(find.textContaining('HR Spikes'), findsNothing);
      expect(find.textContaining('Generate Raw Data Report'), findsNothing);
      // The appointment is ONE row with Juno's exact sublabel.
      expect(find.text('Prepare for an appointment'), findsOneWidget);
      expect(find.text('Set a date to prepare your report'), findsOneWidget);
    });

    testWidgets('range pills: founder order, All Time is the '
        'default generation', (tester) async {
      final capture = _CapturePipeline(
        collector: ReportDataCollector(
            backend: backend, hc: HealthConnectService()),
        backend: backend,
      );
      await pumpPage(tester, pipeline: capture);
      final dx = <String, double>{};
      for (final (key, label) in [
        (const Key('progress_range_7d'), '7 days'),
        (const Key('progress_range_30d'), '30 days'),
        (const Key('progress_range_alltime'), 'All Time'),
        (const Key('progress_range_custom'), 'Custom'),
      ]) {
        expect(find.byKey(key), findsOneWidget);
        expect(find.text(label), findsOneWidget);
        dx[label] = tester.getTopLeft(find.byKey(key)).dx;
      }
      expect(dx['7 days']!, lessThan(dx['30 days']!));
      expect(dx['30 days']!, lessThan(dx['All Time']!));
      expect(dx['All Time']!, lessThan(dx['Custom']!));

      // Default (no pill tapped): All Time generation.
      await tester.tap(find.byKey(const Key('progress_generate_button')));
      await tester.pumpAndSettle();
      expect(capture.lastCall, isNotNull);
      expect(capture.lastCall!['rangeAllTime'], isTrue);
      expect(capture.lastCall!['explicitRange'], isFalse);

      // 7 days: an explicit fixed range.
      await tester.tap(find.byKey(const Key('progress_range_7d')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('progress_generate_button')));
      await tester.pumpAndSettle();
      expect(capture.lastCall!['explicitRange'], isTrue);
      expect(capture.lastCall!['rangeAllTime'], isFalse);
      final start = capture.lastCall!['weekStart'] as DateTime;
      final end = capture.lastCall!['weekEnd'] as DateTime;
      expect(end.difference(start).inDays, 6);
    });

    testWidgets('custom sheet: min-span message gates the range',
        (tester) async {
      await pumpPage(tester);
      await tester.tap(find.byKey(const Key('progress_range_custom')));
      await tester.pumpAndSettle();
      expect(find.text('Custom range'), findsOneWidget);
      // A2 test health (Antigravity draft, consumed): derive the
      // target start from the sheet's RENDERED start/end dates
      // (end − 3 days = 4 inclusive days < 7) instead of tapping a
      // hard-coded '28' — the sheet defaults from the real clock, so
      // the old tap only produced a sub-7-day span on some dates.
      final isoPattern = RegExp(r'\d{4}-\d{2}-\d{2}');
      String labelOf(String key) => tester
          .widget<Text>(find.descendant(
            of: find.byKey(Key(key)),
            matching: find.byType(Text),
          ))
          .data!;
      final pick = _minSpanPick(
        DateTime.parse(
            isoPattern.firstMatch(labelOf('progress_custom_start'))!.group(0)!),
        DateTime.parse(
            isoPattern.firstMatch(labelOf('progress_custom_end'))!.group(0)!),
      );
      await tester.tap(find.byKey(const Key('progress_custom_start')));
      await tester.pumpAndSettle();
      // The picker opens on the displayed start's month; page 0 or 1
      // months forward, then tap the day cell inside the calendar
      // (scoped so the sheet behind and the dialog header can't match).
      for (var i = 0; i < pick.monthDelta; i++) {
        await tester.tap(find.byTooltip('Next month'));
        await tester.pumpAndSettle();
      }
      final dayFinder = find.descendant(
        of: find.byType(CalendarDatePicker),
        matching: find.text('${pick.target.day}'),
      );
      expect(dayFinder, findsOneWidget);
      await tester.tap(dayFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Pick at least 7 days.'), findsOneWidget);
      final useButton = tester.widget<ElevatedButton>(
          find.byKey(const Key('progress_custom_use')));
      expect(useButton.onPressed, isNull);
    });
  });

  // A2 test health: the min-span pick's date arithmetic, driven at
  // fixed "today" dates (the widget test above can only run at the
  // real date — the sheet's default range reads the real clock in
  // production). Covers month and year rollovers, non-leap and leap
  // February, and both DST transitions (America/Denver).
  test('min-span pick: 4 inclusive days, 0-or-1 month page, any date', () {
    for (final today in [
      DateTime(2026, 12, 3),
      DateTime(2026, 12, 4),
      DateTime(2026, 12, 31),
      DateTime(2027, 1, 1),
      DateTime(2027, 1, 4),
      DateTime(2027, 3, 1),
      DateTime(2028, 2, 29),
      DateTime(2027, 3, 16),
      DateTime(2026, 11, 3),
      DateTime(2026, 3, 9),
      DateTime(2026, 11, 2),
    ]) {
      // The sheet's default: end = today, start = today − 29 days.
      final end = DateTime(today.year, today.month, today.day);
      final start = DateTime(today.year, today.month, today.day - 29);
      final pick = _minSpanPick(start, end);
      final days = DateTime.utc(end.year, end.month, end.day)
              .difference(DateTime.utc(
                  pick.target.year, pick.target.month, pick.target.day))
              .inDays +
          1;
      expect(days, inInclusiveRange(1, 6), reason: 'span at $today');
      expect(pick.monthDelta, inInclusiveRange(0, 1), reason: 'at $today');
      final paged = DateTime(start.year, start.month + pick.monthDelta);
      expect(
        (paged.year, paged.month),
        (pick.target.year, pick.target.month),
        reason: 'paging lands on the target month at $today',
      );
    }
  });

  // ── A2: weekly automation failure honesty ─────────────────────

  group('A2: weekly auto-generation failure is honest', () {
    test('executor: a failed generation returns null (nothing '
        'to archive or notify)', () async {
      final weeklyService = ReportGenerationService(
        notifier: WeeklySilentNotifier(),
        journal: ReportGenerationJournal.inMemory({}),
      );
      final backend = _Backend();
      final failing = _CapturePipeline(
        collector: ReportDataCollector(
            backend: backend, hc: HealthConnectService()),
        backend: backend,
      );
      final executor = WeeklyGenerationExecutor(
        weeklyService: weeklyService,
        pipelineBuilder: () => failing,
        categoriesLoader: () async => const [],
        profileLoader: () async =>
            reportProfileInputFromSettings(const SettingsProfileData()),
        recordsLoader: () async => const [],
        savePdf: (bytes, name) async => '/tmp/$name',
        saveToDownloads: (bytes, name) async => true,
        otherServiceGenerating: () => false,
        fallbackCategories: (all) => all,
      );
      final week = WeeklyWeekWindow(DateTime(2026, 11, 16), DateTime(2026, 11, 22));
      final result =
          await executor.runAutoGeneration(week, DateTime(2026, 11, 23, 12));
      expect(result, isNull);
      expect(weeklyService.pendingShare, isNull);
    });

    test('coordinator: a failed generation archives nothing and '
        'notifies nothing; the week stays due', () async {
      final store = WeeklyReportStore.inMemory({});
      var sends = 0;
      final coordinator = WeeklyAutomationCoordinator(
        checkEntitlement: () async => WeeklyEntitlement.premium,
        store: store,
        generate: (week, now) async => null, // the failed run
        notifier: _CountingWeeklyNotifier(() => sends++),
      );
      final outcome =
          await coordinator.maybeGenerate(now: DateTime(2026, 11, 23, 12));
      expect(outcome.record, isNull);
      expect(await store.readAll(), isEmpty);
      expect(sends, 0);
    });
  });

  // ── Lane 2: drawer entry ──────────────────────────────────────

  group('drawer entry (Lane 2)', () {
    WeatherApiClient testWeather() => WeatherApiClient(
          client: MockClient((request) async {
            if (request.url.host == 'ipinfo.io') {
              return http.Response(
                  '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
                  200);
            }
            return http.Response('not found', 404);
          }),
        );

    Future<void> loadRoboto(WidgetTester tester) async {
      await tester.runAsync(() async {
        final loader = FontLoader('Roboto');
        loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
        loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
        await loader.load();
      });
    }

    Future<void> openDrawer(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('home_drawer_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.byType(Drawer), findsOneWidget);
    }

    Future<void> pumpHome(WidgetTester tester,
        {required Future<bool> Function() memberCheck}) async {
      tester.view.physicalSize = const Size(360 * 3, 800 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      await loadRoboto(tester);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: HomeScreen(
          weatherApi: testWeather(),
          reportMembershipCheck: memberCheck,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('member: entry is full-opacity, below Medications, '
        'tap opens the generation flow', (tester) async {
      await pumpHome(tester, memberCheck: () async => true);
      await openDrawer(tester);
      final entry =
          find.byKey(const ValueKey('home_drawer_generate_weekly_report'));
      expect(entry, findsOneWidget);
      expect(find.text('Generate Weekly Report'), findsOneWidget);
      // Bottom area: below the Medications row.
      expect(tester.getTopLeft(entry).dy,
          greaterThan(tester
              .getTopLeft(find.byKey(const ValueKey('home_drawer_medications')))
              .dy));
      final opacity = tester.widget<Opacity>(find
          .ancestor(of: entry, matching: find.byType(Opacity))
          .first);
      expect(opacity.opacity, 1.0);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(ProgressReportsPage), findsOneWidget);
    });

    testWidgets('non-member: entry is dimmed but tappable, tap '
        'routes to Membership, no added copy', (tester) async {
      await pumpHome(tester, memberCheck: () async => false);
      await openDrawer(tester);
      final entry =
          find.byKey(const ValueKey('home_drawer_generate_weekly_report'));
      expect(entry, findsOneWidget);
      final opacity = tester.widget<Opacity>(find
          .ancestor(of: entry, matching: find.byType(Opacity))
          .first);
      expect(opacity.opacity, lessThan(1.0));
      // NO badge / lock / "Premium" copy on the entry.
      expect(
          find.descendant(of: entry, matching: find.textContaining('Premium')),
          findsNothing);
      expect(
          find.descendant(of: entry, matching: find.byIcon(Icons.lock)),
          findsNothing);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(ProgressReportsPage), findsNothing);
      expect(find.text('Membership'), findsWidgets);
    });
  });
}

class _CountingWeeklyNotifier implements WeeklyNotifier {
  _CountingWeeklyNotifier(this.onSend);
  final void Function() onSend;
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showWeeklyReady() async {
    onSend();
    return true;
  }
}
