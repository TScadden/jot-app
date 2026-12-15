import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';
import 'package:tabs_lab/src/features/settings/heart_read_diagnostics.dart';

/// R1 (Dec 3, 2026) — Heart read diagnostics card pins: the
/// persisted heartRead + spikeSummary records render (with the
/// NEW partialCode on heartRead), the last-pass per-type counts
/// render, and the A–D probe prints each outcome on the card —
/// counts/codes only, never a health value (the fake's samples
/// carry bpm 999, which must never appear).

class FakeHc extends HealthConnectService {
  final List<String> calls = [];

  @override
  Future<HcReadOutcome<List<({String date, int bpm})>>>
      readRestingHrHistoryWithOutcome(int days) async {
    calls.add('A:$days');
    // The aggregate value (999) must be discarded by the probe.
    return HcReadOutcome(value: [(date: '2026-12-03', bpm: 999)]);
  }

  @override
  Future<HcReadOutcome<List<HrSample>>> readHeartRateSamplesWithOutcome(
      String dateStr) async {
    calls.add('B:$dateStr');
    return HcReadOutcome(
      value: const [
        HrSample(timeMs: 1, bpm: 999),
        HrSample(timeMs: 2, bpm: 999),
      ],
      errorCode: 'HR_SAMPLES_READ_FAILED',
      errorDetails: 'IllegalStateException',
    );
  }

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrSamplesRangeWithOutcome(
      {required int startMs, required int endMs}) async {
    calls.add('R:$startMs:$endMs');
    return HcReadOutcome(
      value: const [HrSample(timeMs: 1, bpm: 999)],
      partialCode: 'HR_SAMPLES_PARTIAL',
      errorDetails: 'IllegalStateException',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<HealthHistoryStore> seededHistory() async {
    final disk = <String, String>{};
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    await store.warmFromDisk(currentEmail: 'a@example.com');
    await store.recordCaptureDiagnostics(
      failures: const {},
      succeeded: const {},
      atMs: 1700000000000,
      heartReadErrorCode: 'HR_SAMPLES_READ_FAILED',
      heartReadSampleCount: 0,
      heartReadPartialCode: 'HR_SAMPLES_PARTIAL',
      spikeSummaryErrorCode: 'HR_SAMPLES_READ_FAILED',
      spikeSummaryPartialCode: 'SPIKE_SUMMARY_PARTIAL',
      spikeSummarySampleCount: 42,
      spikeSummaryDayCount: 3,
      backgroundScheduleStateCode: 'ENQUEUED',
    );
    // HOTFIX wear-push-spikes: the last watch push's outcome
    // record, in the shape pushToday writes it.
    await store.recordWearPushOutcome(
      outcomeCode: wearPushOutcomeSeries,
      spikeCount: 7,
      atMs: 1700000000000,
    );
    return store;
  }

  Future<HcCoverageStore> seededCoverage() async {
    final disk = <String, String>{};
    final store = HcCoverageStore.testInstance();
    store.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    await store.warmFromDisk(currentEmail: 'a@example.com');
    await store.recordPass(const HcPassDiagnostics(
      atMs: 1700000000000,
      perType: {
        'spikeCounts': HcPassTypeCounts(due: 5, read: 4, failed: 1),
        'spikeSummary': HcPassTypeCounts(due: 7, read: 2, failed: 5),
      },
    ));
    return store;
  }

  test('partialCode pin: recordCaptureDiagnostics persists it on '
      'the heartRead entry (R1 recording fix)', () async {
    final store = await seededHistory();
    final entry = store.lastCaptureDiagnostics['heartRead']!;
    expect(entry.errorCode, 'HR_SAMPLES_READ_FAILED');
    expect(entry.partialCode, 'HR_SAMPLES_PARTIAL');
    expect(entry.sampleCount, 0);
    final spike = store.lastCaptureDiagnostics['spikeSummary']!;
    expect(spike.partialCode, 'SPIKE_SUMMARY_PARTIAL');
    expect(spike.sampleCount, 42);
    expect(spike.dayCount, 3);
  });

  testWidgets('card renders the persisted records + last-pass counts',
      (tester) async {
    final history = await seededHistory();
    final coverage = await seededCoverage();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HeartReadDiagnosticsCard(
          historyStore: history,
          coverageStore: coverage,
          healthConnectService: FakeHc(),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();

    expect(find.text('Heart read diagnostics'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('heart_read_diagnostics_v1')),
        findsOneWidget);
    expect(find.textContaining('Heart read code: HR_SAMPLES_READ_FAILED'),
        findsOneWidget);
    expect(find.textContaining('Heart read partial code: HR_SAMPLES_PARTIAL'),
        findsOneWidget);
    expect(find.textContaining('Heart read samples: 0'), findsOneWidget);
    expect(
        find.textContaining('Spike summary code: HR_SAMPLES_READ_FAILED'),
        findsOneWidget);
    expect(
        find.textContaining(
            'Spike summary partial code: SPIKE_SUMMARY_PARTIAL'),
        findsOneWidget);
    expect(find.textContaining('Spike summary samples: 42'), findsOneWidget);
    expect(find.textContaining('Spike summary days: 3'), findsOneWidget);
    expect(
        find.textContaining(
            'spikeCounts: due=5 read=4 failed=1 deferred=0'),
        findsOneWidget);
    expect(
        find.textContaining(
            'spikeSummary: due=7 read=2 failed=5 deferred=0'),
        findsOneWidget);
    // HEART RIDER 3 (F5): the observed background-schedule state
    // code renders on the card.
    expect(find.textContaining('Background schedule: ENQUEUED'),
        findsOneWidget);
    // HOTFIX wear-push-spikes: the recorded push outcome renders
    // with its Juno-ruled lines (source phrase + count + time).
    expect(find.textContaining('Watch push at:'), findsOneWidget);
    expect(find.textContaining('Watch push spikes: 7'), findsOneWidget);
    expect(find.textContaining('Watch push source: day series'),
        findsOneWidget);
    expect(find.textContaining('999'), findsNothing,
        reason: 'no health values anywhere on the card');
  });

  testWidgets('probe runs A-D in sequence and prints each outcome',
      (tester) async {
    final history = await seededHistory();
    final coverage = await seededCoverage();
    final fake = FakeHc();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        // The card's production placement is the scrollable
        // settings page; the probe's added lines (and the
        // wear-push block) need the same scroll room here.
        body: SingleChildScrollView(
          child: HeartReadDiagnosticsCard(
            historyStore: history,
            coverageStore: coverage,
            healthConnectService: fake,
            clock: () => DateTime(2026, 12, 3, 18, 0),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('heartReadProbeButton')));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    // Sequence: A first, then B, then the two range reads C, D.
    expect(fake.calls.first, 'A:1');
    expect(fake.calls[1], 'B:2026-12-03');
    expect(fake.calls.length, 4);

    expect(
        find.textContaining(
            'A control (resting/aggregate path): ok code=none'),
        findsOneWidget);
    expect(
        find.textContaining('B today samples: samples=2 '
            'errorCode=HR_SAMPLES_READ_FAILED partialCode=none '
            'details=IllegalStateException'),
        findsOneWidget);
    expect(
        find.textContaining('C last 6h range: samples=1 errorCode=none '
            'partialCode=HR_SAMPLES_PARTIAL'),
        findsOneWidget);
    expect(
        find.textContaining('D yesterday range: samples=1 errorCode=none '
            'partialCode=HR_SAMPLES_PARTIAL'),
        findsOneWidget);
    // Elapsed prints on the sample steps; the aggregate value
    // (999) never prints anywhere.
    expect(find.textContaining('elapsed='), findsWidgets);
    expect(find.textContaining('999'), findsNothing);
  });

  testWidgets('card honestly reports when nothing is recorded',
      (tester) async {
    final disk = <String, String>{};
    final history = HealthHistoryStore.testInstance();
    history.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    final covDisk = <String, String>{};
    final coverage = HcCoverageStore.testInstance();
    coverage.debugSetStore(
      read: (k) async => covDisk[k],
      write: (k, v) async => covDisk[k] = v,
      delete: (k) async => covDisk.remove(k),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HeartReadDiagnosticsCard(
          historyStore: history,
          coverageStore: coverage,
          healthConnectService: FakeHc(),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Heart read: no record yet'), findsOneWidget);
    expect(find.textContaining('Spike summary: no record yet'),
        findsOneWidget);
    expect(find.textContaining('Last pass: no pass recorded yet'),
        findsOneWidget);
    expect(find.textContaining('Watch push: no record yet'), findsOneWidget);
  });
}
