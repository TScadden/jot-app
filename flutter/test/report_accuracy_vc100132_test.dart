import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/clinician_report.dart';
import 'package:tabs_lab/src/data/clinician_report_pdf.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/medications.dart';
import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// VC 100132 Round 4 — founder report accuracy, client half.
///
/// Pins the four fixes against the founder's VC 100131 artifact:
/// P1 the structured medications channel reaches the payload;
/// P2 Daily Score carries real stored scores (Juno Ruling 1's
/// three states); P3 blood pressure status derives from its own
/// series (Juno Ruling 2); P4 spike coverage is restored by a
/// persisted backfill flag and the spike total is framed by the
/// days it actually covers.

final _now = DateTime(2026, 11, 13, 15);

QuickLogCategory _cat(String id, String name) => QuickLogCategory(
    id: id, name: name, icon: 'x', colorHex: '#FF0000',
    isDefault: true, sortOrder: int.tryParse(id) ?? 0);

class _Backend extends TabsBackend {
  _Backend() : super(sessionStore: FakeSessionStore());

  bool pullFails = false;
  List<BpRecord> bp = const [];
  bool bpSourceParsed = false;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async =>
      pullFails ? null : <String, dynamic>{};

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => const [];

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => bp;

  @override
  Future<bool> manualBpSourceParsed() async => bpSourceParsed;
}

class _Hc extends HealthConnectService {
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
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      const [];
}

Future<ReportSnapshot> _collect(
  _Backend backend, {
  ReportProfileInput profile = const ReportProfileInput(),
  Future<Map<String, int>> Function()? scoreLoader,
  HealthHistoryStore? store,
  bool useDefaultScoreLoader = false,
}) {
  final hc = _Hc();
  final s = store ?? HealthHistoryStore.testInstance();
  return ReportDataCollector(
    backend: backend,
    hc: hc,
    historyQueries: HealthHistoryQueries(hc: hc, store: s),
    // Bram verification addendum (VC 100132 recovery): production
    // constructs the collector with NO scoreLoader (the page's
    // standard pipeline), so the default store read is the
    // production path — [useDefaultScoreLoader] exercises it
    // verbatim instead of masking it behind an injected loader.
    scoreLoader:
        useDefaultScoreLoader ? null : (scoreLoader ?? () async => const {}),
  ).collect(
    selectedCategories: [_cat('1', 'Symptoms')],
    last30Days: false,
    profile: profile,
    now: _now,
  );
}

void main() {
  group('P1 — structured medications channel', () {
    final bpc = MedicationEntry(
        name: 'BPC-157 Peptide', dose: '0.5', frequency: 'Once daily',
        startDate: 'Oct 6, 2026', endDate: 'Present');
    final iva = MedicationEntry(
        name: 'Ivabradine', dose: '7.5mg', frequency: 'Twice daily',
        startDate: 'May 26, 2026', endDate: 'Present');
    final esc = MedicationEntry(
        name: 'Escitalopram', dose: '50mg', frequency: 'Daily',
        startDate: 'Sep 1, 2026', endDate: 'Oct 16, 2026',
        isPresent: false);

    test('payload carries current AND discontinued entries with '
        'dose/frequency truth intact', () async {
      final snap = await _collect(
        _Backend(),
        profile: ReportProfileInput(
          activeMedications: [bpc, iva],
          allMedications: [bpc, iva, esc],
        ),
      );
      final body = buildAiReportRequest(snap);
      final meds = body['medications'] as List<dynamic>;
      expect(meds.length, 3);
      final byName = {
        for (final m in meds) (m as Map)['name'] as String: m,
      };
      // The founder's two wrong values, pinned at their truth.
      expect(byName['BPC-157 Peptide']!['dose'], '0.5');
      expect(byName['Ivabradine']!['frequency'], 'Twice daily');
      expect(byName['Ivabradine']!['archived'], false);
      expect(byName['Escitalopram']!['archived'], true);
      expect(byName['Escitalopram']!['endDate'], 'Oct 16, 2026');
      // The snapshot's local active list is unchanged.
      expect(snap.medications.map((m) => m.name),
          ['BPC-157 Peptide', 'Ivabradine']);
    });

    test('a caller supplying only the active list degrades to '
        'exactly that list', () {
      final snap = ReportSnapshot(
        last30Days: false,
        generationTimestampMs: _now.millisecondsSinceEpoch,
        logEntries: const [],
        categoriesMap: const {},
        medications: [iva],
      );
      final meds = structuredProfileMedications(snap);
      expect(meds.length, 1);
      expect(meds.single['frequency'], 'Twice daily');
    });
  });

  group('C2 follow-up — rangeStart/rangeEnd ride the AI request '
      '(server PR #68 coverage backstop)', () {
    // The server binds its medication-coverage bullet dates to
    // these top-level body fields and skips the bullet when they
    // are unknown; they must be the report's own range endpoints
    // (snapshot range machinery), never entry-derived.
    final dayKey = RegExp(r'^\d{4}-\d{2}-\d{2}$');

    test('weekly generation: the stored Mon–Sun pair, exactly', () {
      final snap = ReportSnapshot(
        last30Days: false,
        weekStart: DateTime(2026, 11, 16),
        weekEnd: DateTime(2026, 11, 22),
        // Generation happens AFTER the closed week — the
        // endpoints must still be the week's own first/last days,
        // not days anchored on the generation day.
        generationTimestampMs:
            DateTime(2026, 11, 24, 9).millisecondsSinceEpoch,
        logEntries: const [],
        categoriesMap: const {},
      );
      final body = buildAiReportRequest(snap);
      expect(body['rangeStart'], '2026-11-16');
      expect(body['rangeEnd'], '2026-11-22');
      expect(dayKey.hasMatch(body['rangeStart'] as String), isTrue);
      expect(dayKey.hasMatch(body['rangeEnd'] as String), isTrue);
    });

    test('weekly generation without a stored weekEnd resolves '
        'start + 6, as the collector normalizes it', () {
      final snap = ReportSnapshot(
        last30Days: false,
        weekStart: DateTime(2026, 11, 16),
        generationTimestampMs:
            DateTime(2026, 11, 24, 9).millisecondsSinceEpoch,
        logEntries: const [],
        categoriesMap: const {},
      );
      final body = buildAiReportRequest(snap);
      expect(body['rangeStart'], '2026-11-16');
      expect(body['rangeEnd'], '2026-11-22');
    });

    test('30-day generation: the inclusive 30-day span ending on '
        'the generation day', () {
      final snap = ReportSnapshot(
        last30Days: true,
        generationTimestampMs:
            DateTime(2026, 11, 22, 15).millisecondsSinceEpoch,
        logEntries: const [],
        categoriesMap: const {},
      );
      final body = buildAiReportRequest(snap);
      expect(body['rangeStart'], '2026-10-24');
      expect(body['rangeEnd'], '2026-11-22');
    });

    test('Full (All Time) generation: the inclusive 180-day span '
        'ending on the generation day', () {
      final snap = ReportSnapshot(
        last30Days: false,
        generationTimestampMs:
            DateTime(2026, 11, 22, 15).millisecondsSinceEpoch,
        logEntries: const [],
        categoriesMap: const {},
      );
      final body = buildAiReportRequest(snap);
      expect(body['rangeStart'], '2026-05-27');
      expect(body['rangeEnd'], '2026-11-22');
    });
  });

  group('P2 — Daily Score (Juno Ruling 1 states)', () {
    test('present: success with the real in-range count, series '
        'in the snapshot, template line in the summary, retrieval '
        'sentence impossible', () async {
      final snap = await _collect(
        _Backend(),
        scoreLoader: () async => {
          '2026-11-10': 70,
          '2026-11-11': 80,
          '2026-11-12': 90,
          '2026-01-01': 50, // out of the 180-day range
        },
      );
      final meta = snap.sectionMetadata['dailyScore']!;
      expect(meta.status, DataSourceStatus.success);
      expect(meta.recordCount, 3);
      expect(snap.dailyScoreSeries.length, 3);
      expect(availabilityStatusText(meta), 'Available (3 records)');
      expect(buildDataAvailability(snap),
          contains('DailyScore: Available (3 records)'));
      final summary = buildHealthSummary(snap);
      expect(
          summary,
          contains('Daily Score: average 80.0 across 3 days '
              '· latest 90 on 2026-11-12 · range 70 to 90. '));
    });

    test('no scores in range: noData, Juno R9-1 §2 ruled line '
        'verbatim in the PDF list AND the payload, no score '
        'content anywhere', () async {
      final snap = await _collect(_Backend());
      final meta = snap.sectionMetadata['dailyScore']!;
      expect(meta.status, DataSourceStatus.noData);
      expect(meta.recordCount, 0);
      // Wave 2.5 (Vera A-C1): the generic 'No data recorded' is
      // replaced by R9-1 §2's exact genuine-zero form.
      expect(availabilityStatusText(meta),
          'Unavailable. No Daily Scores were recorded for this period.');
      expect(
          '${availabilityPdfLabel('dailyScore')}: '
          '${availabilityStatusText(meta)}',
          'Daily Score: Unavailable. '
          'No Daily Scores were recorded for this period.');
      // The payload segment carries the same distinction (A-C3
      // shape, applied to Daily Score as well): clean empty is
      // never phrased as a retrieval failure.
      expect(
          buildDataAvailability(snap),
          contains('DailyScore: Unavailable. '
              'No Daily Scores were recorded for this period.'));
      // Scoped to the DailyScore segment: this snapshot's BP
      // section is in error state, so BP's own segment DOES carry
      // the fetch-failure form — legitimately, and only there.
      expect(buildDataAvailability(snap),
          isNot(contains('DailyScore: Unavailable. '
              'Data could not be retrieved.')));
      expect(buildHealthSummary(snap), isNot(contains('Daily Score')));
      expect(buildDataAvailability(snap),
          isNot(contains('DailyScore: Available')));
    });

    test('score read failure: error, Juno\'s failure line, never '
        'softened to no-data', () async {
      final snap = await _collect(
        _Backend(),
        scoreLoader: () async => throw Exception('store read failed'),
      );
      final meta = snap.sectionMetadata['dailyScore']!;
      expect(meta.status, DataSourceStatus.error);
      expect(meta.recordCount, 0);
      expect(availabilityStatusText(meta),
          'Unavailable. Data could not be retrieved.');
      expect(
          buildDataAvailability(snap),
          contains('DailyScore: Unavailable. '
              'Data could not be retrieved.'));
    });

    test('count 1: singular `(1 record)` in the PDF list and '
        'the payload (Vera A-C1)', () async {
      final snap = await _collect(
        _Backend(),
        scoreLoader: () async => {'2026-11-12': 75},
      );
      final meta = snap.sectionMetadata['dailyScore']!;
      expect(meta.status, DataSourceStatus.success);
      expect(meta.recordCount, 1);
      expect(availabilityStatusText(meta), 'Available (1 record)');
      expect(buildDataAvailability(snap),
          contains('DailyScore: Available (1 record)'));
    });

    test('default loader (production wiring): scores seeded in '
        'the history store reach the snapshot with no injected '
        'scoreLoader', () async {
      // Bram verification addendum: every other P2 case injects a
      // loader; this one seeds the SAME store the collector's
      // history queries consult and lets the collector's default
      // _readStoredScores run — the exact production construction
      // (progress_reports_page's standard pipeline passes no
      // scoreLoader). Scores enter the store only via its
      // write-once score path (mergeRefresh strips score fields),
      // so seed a biometric day first, then persistScore.
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-11-10', sleepMinutes: 420),
        DailyBiometrics(date: '2026-11-11', sleepMinutes: 430),
        DailyBiometrics(date: '2026-11-12', sleepMinutes: 440),
      ]);
      await store.persistScore('2026-11-10',
          dailyScore: 70, scoreSleep: 70, scoreHrv: 70);
      await store.persistScore('2026-11-11',
          dailyScore: 80, scoreSleep: 80, scoreHrv: 80);
      await store.persistScore('2026-11-12',
          dailyScore: 90, scoreSleep: 90, scoreHrv: 90);

      final snap = await _collect(
        _Backend(),
        store: store,
        useDefaultScoreLoader: true,
      );
      final meta = snap.sectionMetadata['dailyScore']!;
      expect(meta.status, DataSourceStatus.success);
      expect(meta.recordCount, 3);
      expect(snap.dailyScoreSeries, [
        ('2026-11-10', 70),
        ('2026-11-11', 80),
        ('2026-11-12', 90),
      ]);
    });

    test('count 1: range clause suppressed (Ruling 1 template)',
        () async {
      final snap = await _collect(
        _Backend(),
        scoreLoader: () async => {'2026-11-12': 75},
      );
      expect(
          buildHealthSummary(snap),
          contains('Daily Score: average 75.0 across 1 day '
              '· latest 75 on 2026-11-12. '));
    });
  });

  group('P3 — blood pressure (Juno Ruling 2 states)', () {
    test('readings in range: success with the readings count; '
        'availability matches the chart series', () async {
      final backend = _Backend()
        ..bp = [
          BpRecord(
              systolic: 120,
              diastolic: 80,
              timeEpochMs: DateTime(2026, 11, 1).millisecondsSinceEpoch),
          BpRecord(
              systolic: 130,
              diastolic: 85,
              timeEpochMs: DateTime(2026, 11, 10).millisecondsSinceEpoch),
        ];
      final snap = await _collect(backend);
      final meta = snap.sectionMetadata['bloodPressure']!;
      expect(meta.status, DataSourceStatus.success);
      expect(meta.recordCount, 2);
      expect(snap.bloodPressureSeries.length, 2);
      expect(availabilityStatusText(meta), 'Available (2 records)');
      expect(buildDataAvailability(snap),
          contains('BloodPressure: Available (2 records)'));
    });

    test('empty + proven-clean source (R2-2 exit): noData — '
        'Juno R9-2 §3 ruled line in the PDF list AND the payload; '
        'the banned retrieval sentence cannot be produced '
        '(Vera A-C1 + A-C3 client half)', () async {
      final backend = _Backend()..bpSourceParsed = true;
      final snap = await _collect(backend);
      final meta = snap.sectionMetadata['bloodPressure']!;
      expect(meta.status, DataSourceStatus.noData);
      expect(availabilityStatusText(meta),
          'Unavailable. No manual Blood Pressure readings were '
          'recorded for this period.');
      expect(
          '${availabilityPdfLabel('bloodPressure')}: '
          '${availabilityStatusText(meta)}',
          'BloodPressure: Unavailable. '
          'No manual Blood Pressure readings were recorded for '
          'this period.');
      // A-C3 contract, as sent: the payload's BP segment is the
      // ruled clean-empty sentence, byte-exact, and no segment of
      // the payload phrases BP as a retrieval failure.
      final payload = buildDataAvailability(snap);
      expect(
          payload,
          contains('BloodPressure: Unavailable. '
              'No manual Blood Pressure readings were recorded for '
              'this period.'));
      expect(payload, isNot(contains('could not be retrieved')));
      // The request body the server actually receives agrees.
      expect(buildAiReportRequest(snap)['dataAvailability'],
          contains('BloodPressure: Unavailable. '
              'No manual Blood Pressure readings were recorded for '
              'this period.'));
    });

    test('empty + unproven source (R2-2 default): error — the '
        'payload sends the could-not-be-retrieved form, and ONLY '
        'here (Vera A-C3 client half)', () async {
      final snap = await _collect(_Backend());
      final meta = snap.sectionMetadata['bloodPressure']!;
      expect(meta.status, DataSourceStatus.error);
      expect(availabilityStatusText(meta),
          'Unavailable. Data could not be retrieved.');
      expect(
          buildDataAvailability(snap),
          contains('BloodPressure: Unavailable. '
              'Data could not be retrieved.'));
    });

    test('exactly one reading: singular `(1 record)` in the PDF '
        'list and the payload (Vera A-C1)', () async {
      final backend = _Backend()
        ..bp = [
          BpRecord(
              systolic: 120,
              diastolic: 80,
              timeEpochMs: DateTime(2026, 11, 1).millisecondsSinceEpoch),
        ];
      final snap = await _collect(backend);
      final meta = snap.sectionMetadata['bloodPressure']!;
      expect(meta.status, DataSourceStatus.success);
      expect(meta.recordCount, 1);
      expect(availabilityStatusText(meta), 'Available (1 record)');
      expect(buildDataAvailability(snap),
          contains('BloodPressure: Available (1 record)'));
    });

    test('failed pull (R2-3): error even with a parsed signal',
        () async {
      final backend = _Backend()
        ..pullFails = true
        ..bpSourceParsed = true;
      final snap = await _collect(backend);
      expect(snap.sectionMetadata['bloodPressure']!.status,
          DataSourceStatus.error);
    });
  });

  group('P4 — spikes coverage + framing', () {
    test('health summary scopes the total to the covered days',
        () {
      final snap = ReportSnapshot(
        last30Days: false,
        generationTimestampMs: _now.millisecondsSinceEpoch,
        logEntries: const [],
        categoriesMap: const {},
        heartRateSpikes: const [('2026-10-03', 20), ('2026-11-12', 30)],
      );
      expect(
          buildHealthSummary(snap),
          contains('Total HR Spikes: 50 recorded across 2 days '
              '(2026-10-03 to 2026-11-12). '));
    });

    // HEART RIDER 3 (Dec 5, 2026): the capture's spike leg is
    // the chunked day-walk now — the monolithic counts read is
    // never called, the walk's REACH (its earliest range read)
    // is the window observable, and the backfill flag is set by
    // the no-deep-due rule (A6). The captures below inject a
    // warmed coverage store so the walk's marks land.
    Future<({_SpikeHc hc, HealthHistoryStore store})> capture(
        _SpikeHc hc, HealthHistoryStore store,
        {HcCoverageStore? coverage}) async {
      final sync = HealthHistorySync.withDeps(
          hc: hc, store: store, now: () => _now, coverageStore: coverage);
      await sync.captureFromHealthConnect(force: true);
      return (hc: hc, store: store);
    }

    Future<HcCoverageStore> freshCoverage() async {
      final disk = <String, String>{};
      final store = HcCoverageStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      await store.warmFromDisk(currentEmail: 'a@b.c');
      return store;
    }

    /// How far back (in calendar days before [_now]) the walk
    /// reached: today minus the earliest range-read start.
    int walkReachDays(_SpikeHc hc) {
      var earliest = _now.millisecondsSinceEpoch;
      for (final startMs in hc.rangeStarts) {
        if (startMs < earliest) earliest = startMs;
      }
      final e = DateTime.fromMillisecondsSinceEpoch(earliest);
      return DateTime.utc(_now.year, _now.month, _now.day)
          .difference(DateTime.utc(e.year, e.month, e.day))
          .inDays;
    }

    HealthHistoryStore freshStore() {
      final disk = <String, String>{};
      final store = HealthHistoryStore.testInstance();
      store.debugSetStore(
        read: (k) async => disk[k],
        write: (k, v) async => disk[k] = v,
        delete: (k) async => disk.remove(k),
      );
      return store;
    }

    test('a non-empty store without a completed spike backfill '
        'still walks the full 180 days (the old isFirst collapse)',
        () async {
      final store = freshStore();
      // Sibling data lands first — under the old rule this alone
      // collapsed every later spike read to 31 days.
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-11-01', sleepMinutes: 420),
      ]);
      final hc = _SpikeHc();
      await capture(hc, store, coverage: await freshCoverage());
      // The counts read is never called; the WALK reaches the
      // full 180 days.
      expect(hc.spikeWindows, isEmpty);
      expect(walkReachDays(hc), 179);
      expect(store.spikeBackfillComplete, isTrue,
          reason: 'the clean full-window walk drained every '
              'deep due day, so the flag stamps (A6)');
    });

    test('after a clean backfill the routine walk window is 31',
        () async {
      final store = freshStore();
      final coverage = await freshCoverage();
      final hc = _SpikeHc();
      await capture(hc, store, coverage: coverage);
      expect(walkReachDays(hc), 179);
      hc.rangeStarts.clear();
      await capture(hc, store, coverage: coverage);
      expect(hc.spikeWindows, isEmpty);
      expect(walkReachDays(hc), 30,
          reason: 'the second walk reaches only the routine '
              '31-day window (today + 30 back)');
    });

    test('a failed spike walk leaves the flag unset and the '
        'next capture re-walks 180', () async {
      final store = freshStore();
      final coverage = await freshCoverage();
      final hc = _SpikeHc()..spikeFails = true;
      await capture(hc, store, coverage: coverage);
      expect(store.spikeBackfillComplete, isFalse);
      expect(walkReachDays(hc), 179);
      hc.spikeFails = false;
      hc.rangeStarts.clear();
      await capture(hc, store, coverage: coverage);
      expect(hc.spikeWindows, isEmpty);
      expect(walkReachDays(hc), 179,
          reason: 'the flag never set, so the walk still '
              'reaches the full window');
      expect(store.spikeBackfillComplete, isTrue);
    });
  });

  group('P1 correction delta — blank frequency is never fabricated '
      '(founder correction, Nov 13)', () {
    // The founder's live shapes: ivabradine's stored frequency is
    // BLANK ("" in the blob); BPC-157's true dose is 0.05 (the
    // founder's own Nov 11 dose_change corrected his October
    // entry mistake — the founder PDF's peptide doses were
    // correct, and acceptance pins 0.05 everywhere).
    final ivaBlank = MedicationEntry(
        name: 'Ivabradine', dose: '7.5mg', frequency: '',
        startDate: 'Apr 2026', endDate: 'Present');
    final bpc005 = MedicationEntry(
        name: 'BPC-157 Peptide', dose: '0.05', frequency: 'Once daily',
        startDate: 'Oct 6, 2026', endDate: 'Present');
    final ivaTwice = MedicationEntry(
        name: 'Ivabradine', dose: '7.5mg', frequency: 'Twice daily',
        startDate: 'Apr 2026', endDate: 'Present');

    test('the display getter still synthesizes for the UI — and '
        'the report path never reads it', () {
      // Getter behavior is pinned app-wide behavior (Tools card);
      // this package does NOT change it. The fabrication was the
      // report path READING it.
      expect(ivaBlank.frequency, 'Once daily');
      expect(ivaBlank.rawFrequency, '');
      expect(reportMedicationLabel(ivaBlank), 'Ivabradine 7.5mg');
    });

    test('blank-frequency med: payload frequency is "" and the '
        'report prose states NO frequency for it', () async {
      final snap = await _collect(
        _Backend(),
        profile: ReportProfileInput(
          activeMedications: [ivaBlank, bpc005],
          allMedications: [ivaBlank, bpc005],
        ),
      );
      final body = buildAiReportRequest(snap);
      final meds = body['medications'] as List<dynamic>;
      final byName = {
        for (final m in meds) (m as Map)['name'] as String: m,
      };
      expect(byName['Ivabradine']!['frequency'], '');
      expect(byName['Ivabradine']!['dose'], '7.5mg');
      // Founder-corrected truth passes through untouched.
      expect(byName['BPC-157 Peptide']!['dose'], '0.05');
      expect(byName['BPC-157 Peptide']!['frequency'], 'Once daily');

      final context = body['userContext'] as String;
      expect(
          context,
          contains('Active Medications: Ivabradine 7.5mg, '
              'BPC-157 Peptide 0.05 (Once daily)'));
      expect(context, isNot(contains('Ivabradine 7.5mg (')));
      expect(context, isNot(contains('Ivabradine 7.5mg (Once daily)')));
      // The standalone prose builder agrees with the payload path.
      expect(buildReportUserContext(snap), context);
    });

    test('non-blank frequencies pass through unchanged in both '
        'the payload and the prose', () async {
      final snap = await _collect(
        _Backend(),
        profile: ReportProfileInput(
          activeMedications: [ivaTwice],
          allMedications: [ivaTwice],
        ),
      );
      final meds = structuredProfileMedications(snap);
      expect(meds.single['frequency'], 'Twice daily');
      expect(reportMedicationLabel(ivaTwice),
          'Ivabradine 7.5mg (Twice daily)');
      expect(buildReportUserContext(snap),
          contains('Active Medications: Ivabradine 7.5mg (Twice daily)'));
    });

    test('clinician Z2 list: blank frequency prints no frequency '
        'phrase; stored frequency prints as before', () {
      List<String> z2(MedicationEntry m) {
        final data = ClinicianReportData(
          snapshot: ReportSnapshot(
            last30Days: false,
            generationTimestampMs: _now.millisecondsSinceEpoch,
            logEntries: const [],
            categoriesMap: const {},
            medications: [m],
          ),
          dailyScoreSeries: const [],
          medChanges: const [],
          medChangesCaptured: false,
          flareDays: 0,
          flareSeverityMix: const {},
          migraineCount: 0,
          topCategories: const [],
        );
        return [
          for (final l in clinicianPageLines(data))
            if (l.zone == 'Z2') l.text,
        ];
      }

      expect(z2(ivaBlank), ['Medications', 'Ivabradine 7.5mg']);
      expect(z2(ivaTwice),
          ['Medications', 'Ivabradine 7.5mg (Twice daily)']);
    });
  });

  group('Wave 2.5 — Vera A-C1 printed forms, unit pins', () {
    SectionMetadata m(String key, DataSourceStatus s, [int n = 0]) =>
        SectionMetadata(key, s, n);

    test('singular form at every count render: success and '
        'stored-only, ruled keys and generic keys alike', () {
      expect(availabilityStatusText(m('dailyScore', DataSourceStatus.success, 1)),
          'Available (1 record)');
      expect(
          availabilityStatusText(
              m('bloodPressure', DataSourceStatus.success, 1)),
          'Available (1 record)');
      expect(availabilityStatusText(m('sleep', DataSourceStatus.success, 1)),
          'Available (1 record)');
      expect(
          availabilityStatusText(m('sleep', DataSourceStatus.storedOnly, 1)),
          'Available from stored history (1 record)');
      expect(
          availabilityStatusText(m('sleep', DataSourceStatus.storedOnly, 7)),
          'Available from stored history (7 records)');
      expect(availabilityCountPhrase(0), '(0 records)');
      expect(availabilityCountPhrase(2), '(2 records)');
    });

    test('genuine-zero: only the two Juno-ruled keys get a '
        'section sentence; every other key keeps the generic form',
        () {
      expect(availabilityStatusText(m('sleep', DataSourceStatus.noData)),
          'No data recorded');
      expect(availabilityStatusText(m('hrv', DataSourceStatus.noData)),
          'No data recorded');
    });

    test('"could not be retrieved" appears ONLY on actual fetch '
        'failure for the ruled keys', () {
      for (final key in ['dailyScore', 'bloodPressure']) {
        for (final s in [
          DataSourceStatus.error,
          DataSourceStatus.unavailable,
          DataSourceStatus.timedOut,
        ]) {
          expect(availabilityStatusText(m(key, s)),
              'Unavailable. Data could not be retrieved.');
        }
        // Permission-class statuses borrow neither ruled sentence.
        expect(availabilityStatusText(m(key, DataSourceStatus.permissionDenied)),
            'Unavailable. Permission not granted.');
        expect(availabilityStatusText(m(key, DataSourceStatus.stale)),
            'Unavailable. Permission shown as granted, but read blocked.');
        expect(availabilityStatusText(m(key, DataSourceStatus.noData)),
            isNot(contains('could not be retrieved')));
      }
    });
  });

  // Vera B1 (Dec 16, 2026): the collector's default score read
  // must drop a legacy 1-leg row; a >= 2-leg row is unchanged.
  test('B1 default score read omits a legacy 1-leg row', () async {
    final disk = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    await store.mergeRefresh(const [
      DailyBiometrics(date: '2026-11-10', restingHrBpm: 72),
      DailyBiometrics(date: '2026-11-11', sleepMinutes: 430),
    ]);
    await store.persistScore('2026-11-10',
        dailyScore: 55, scoreRestingHr: 55);
    await store.persistScore('2026-11-11',
        dailyScore: 80, scoreSleep: 78, scoreHrv: 82);

    final snap = await _collect(
      _Backend(),
      store: store,
      useDefaultScoreLoader: true,
    );
    expect(snap.dailyScoreSeries, [('2026-11-11', 80)]);
    expect(snap.sectionMetadata['dailyScore']!.recordCount, 1);
  });
}

/// Spike backfill capture behaviour (P4, capture layer).
class _SpikeHc extends HealthConnectService {
  final List<int> spikeWindows = [];
  final List<int> rangeStarts = [];
  bool spikeFails = false;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];
  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      const [];
  @override
  Future<List<({String date, int count})>> readSpikeCounts(int days) async {
    spikeWindows.add(days);
    if (spikeFails) {
      lastReadErrorCode = 'SPIKE_COUNTS_READ_FAILED';
      lastReadErrorDetails = 'IOException';
      return const [];
    }
    return const [];
  }

  /// HEART RIDER 3: the walk's range read — records every
  /// window start (the walk-reach observable) and fails every
  /// window while [spikeFails] is set.
  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    rangeStarts.add(startMs);
    if (spikeFails) {
      return HcReadOutcome<List<HrSample>>(
        value: const [],
        errorCode: 'HR_SAMPLES_READ_FAILED',
        errorDetails: 'IOException',
      );
    }
    return const HcReadOutcome<List<HrSample>>(value: []);
  }
}
