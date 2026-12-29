import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';
import 'package:tabs_lab/src/features/settings/heart_read_diagnostics.dart';

// HOTFIX wear-push-spikes-regression (Dec 11, 2026) — the
// founder's Dec 11 evidence: the 08:14 foreground push carried
// spikes=7 (day series) and the watch face at 11:46 showed a
// FRESH payload with spikes absent. The FOUNDER-SPIKES-WATCHSIDE
// diagnosis convicts the class: a background-isolate push in
// between built spikes=null and its whole-item put erased the
// count, and that push's outcome record is invisible to the
// foreground Developer Terminal card (the foreground store
// never re-adopts diagnostics). Two defects, two repro groups:
//
// FLOOR — a push whose sources all yield null for a date whose
// last SENT payload carried a count must skip the send entirely
// (the none-session precedent) and record the distinct outcome
// `none-regression` (Juno ruling, HOTFIX2-JUNO-RULING). The
// floor is persisted with the outcome record, so a push from a
// FRESH store instance (the background isolate's shape) honors
// it too.
//
// RECORD — the wear-push outcome record is isolate-global: a
// record written by one store instance must not be clobbered
// by another instance's older-stamped record, and the
// diagnostics card must render the true last push even when it
// was recorded by a different instance than the card's own.
//
// These tests use only the shipped code's public seams, so
// they run (and the defect tests fail) on the unmodified
// shipped head.

/// Construction-only stand-in for the card's probe service
/// (the probe never runs in these tests).
class FakeHc extends HealthConnectService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.notel.notel.playground.flutter/wear');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final now = DateTime(2026, 12, 7, 0, 30);
  const today = '2026-12-07';
  const email = 'wear-test@example.com';

  // Two ≥100 clusters separated by more than the derivation's
  // 5-minute event window: exactly 2 spikes.
  List<HrSample> twoSpikeSamples() {
    HrSample at(int minute, int bpm) => HrSample(
          timeMs: DateTime(2026, 12, 7, 0, minute).millisecondsSinceEpoch,
          bpm: bpm,
        );
    return [
      at(0, 62), at(1, 64),
      at(2, 148), at(3, 141), // first cluster
      at(4, 63), at(12, 61),
      at(13, 132), // second cluster
      at(14, 60),
    ];
  }

  // Three separated clusters: exactly 3 spikes.
  List<HrSample> threeSpikeSamples() {
    HrSample at(int minute, int bpm) => HrSample(
          timeMs: DateTime(2026, 12, 7, 0, minute).millisecondsSinceEpoch,
          bpm: bpm,
        );
    return [
      at(0, 62), at(1, 64),
      at(2, 148), at(3, 141), // first cluster
      at(4, 63), at(12, 61),
      at(13, 132), // second cluster
      at(14, 60), at(24, 62),
      at(25, 150), // third cluster
      at(26, 61),
    ];
  }

  HeartDaySeriesStore seriesStoreWith(Map<String, String> files) {
    return HeartDaySeriesStore.testInstance()
      ..debugSetIO(
        readDay: (date) async => files[date],
        writeDay: (date, json) async => files[date] = json,
        deleteDay: (date) async => files.remove(date),
        readIndex: () async => files['__index'],
        writeIndex: (json) async => files['__index'] = json,
      );
  }

  String seriesFile(String owner, List<HrSample> samples) => jsonEncode({
        'ownerEmail': owner,
        'date': today,
        'coveredThroughMs': now.millisecondsSinceEpoch,
        'complete': false,
        'samples': [
          for (final s in samples) {'t': s.timeMs, 'bpm': s.bpm},
        ],
      });

  Map<String, String> seriesFiles(String owner, List<HrSample> samples) => {
        '__index': jsonEncode({
          'ownerEmail': owner,
          'days': [today],
        }),
        today: seriesFile(owner, samples),
      };

  group('no-regression floor', () {
    late HeartDayDetailStore detailStore;
    late List<Map<String, dynamic>> sentPayloads;
    Map<String, String> historyValues = {};

    HealthHistoryStore historyWith() {
      return HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (k) async => historyValues[k],
          write: (k, v) async => historyValues[k] = v,
          delete: (k) async => historyValues.remove(k),
        );
    }

    Future<HealthHistoryStore> seededHistory() async {
      final store = historyWith();
      await store.warmFromDisk(currentEmail: email);
      await store.mergeRefresh([
        DailyBiometrics(date: today, spikeCount: null),
      ]);
      return store;
    }

    WearCompanionSync syncWith(
      HealthHistoryStore history,
      HeartDaySeriesStore series, {
      DateTime Function()? clock,
    }) {
      return WearCompanionSync(
        history,
        detailStore,
        SessionStore(),
        clock ?? () => now,
        null,
        series,
      );
    }

    setUp(() {
      historyValues = {};
      FlutterSecureStorage.setMockInitialValues({'user_email': email});
      detailStore = HeartDayDetailStore.testInstance()
        ..debugSetIO(
          readDay: (_) async => null, // no detail bundle, ever
          writeDay: (_, _) async {},
          deleteDay: (_) async {},
          readIndex: () async => null,
          writeIndex: (_) async {},
        );
      sentPayloads = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'putToday') {
          sentPayloads
              .add(jsonDecode(call.arguments as String) as Map<String, dynamic>);
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      FlutterSecureStorage.setMockInitialValues({});
    });

    test(
        'F1 a null-yielding push after a counted send for the same '
        'date sends nothing and records none-regression', () async {
      final history = await seededHistory();
      final counted = syncWith(
        history,
        seriesStoreWith(seriesFiles(email, twoSpikeSamples())),
      );
      await counted.pushToday();
      expect(sentPayloads.single['spikes'], 2,
          reason: 'the counted send itself must land');

      // A later push (the background isolate's shape: cold stores)
      // whose every source yields nothing for the same date.
      final empty = syncWith(history, seriesStoreWith(<String, String>{}));
      await empty.pushToday();

      expect(sentPayloads.length, 1,
          reason: 'a null-yielding push must not erase the count '
              'already sent for this date — the send is skipped');
      expect(
        history.lastCaptureDiagnostics['wearPush']?.errorCode,
        'none-regression',
      );
      expect(
        history.lastCaptureDiagnostics['wearPush']?.sampleCount,
        isNull,
        reason: 'nothing was sent, so the record carries no count',
      );
    });

    test(
        'F2 the floor is persisted: a fresh store instance over '
        'the same disk honors it', () async {
      final history = await seededHistory();
      final counted = syncWith(
        history,
        seriesStoreWith(seriesFiles(email, twoSpikeSamples())),
      );
      await counted.pushToday();
      expect(sentPayloads.single['spikes'], 2);

      // A completely fresh history store over the same disk —
      // the background process waking after the counted send.
      final freshHistory = historyWith();
      final background = syncWith(
        freshHistory,
        seriesStoreWith(<String, String>{}),
      );
      await background.pushToday();

      expect(sentPayloads.length, 1,
          reason: 'the persisted floor binds every isolate, not '
              'just the process that sent the count');
      expect(
        freshHistory.lastCaptureDiagnostics['wearPush']?.errorCode,
        'none-regression',
      );
    });

    test(
        'F3 a counted send for the same date still proceeds and '
        're-floors; a new date starts with no floor', () async {
      final history = await seededHistory();
      await syncWith(
        history,
        seriesStoreWith(seriesFiles(email, twoSpikeSamples())),
      ).pushToday();
      await syncWith(history, seriesStoreWith(<String, String>{}))
          .pushToday();
      expect(sentPayloads.length, 1);

      // The count moves: a push WITH a count for the same date
      // sends normally.
      await syncWith(
        history,
        seriesStoreWith(seriesFiles(email, threeSpikeSamples())),
      ).pushToday();
      expect(sentPayloads.length, 2);
      expect(sentPayloads.last['spikes'], 3);

      // And the floor now holds 3: another empty push skips.
      await syncWith(history, seriesStoreWith(<String, String>{}))
          .pushToday();
      expect(sentPayloads.length, 2);
      expect(
        history.lastCaptureDiagnostics['wearPush']?.errorCode,
        'none-regression',
      );

      // A new date has no floor: its first push sends even with
      // no count yet (the none-nodata shape, unchanged).
      final nextDay = DateTime(2026, 12, 8, 0, 30);
      await syncWith(
        history,
        seriesStoreWith(<String, String>{}),
        clock: () => nextDay,
      ).pushToday();
      expect(sentPayloads.length, 3);
      expect(sentPayloads.last['date'], '2026-12-08');
      expect(sentPayloads.last['spikes'], isNull);
    });
  });

  group('isolate-global outcome record', () {
    Map<String, String> historyValues = {};

    HealthHistoryStore storeOver(Map<String, String> values) {
      return HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (k) async => values[k],
          write: (k, v) async => values[k] = v,
          delete: (k) async => values.remove(k),
        );
    }

    setUp(() {
      historyValues = {};
    });

    test(
        'G1 an older-stamped record never clobbers a newer one '
        'already on disk', () async {
      final foreground = storeOver(historyValues);
      await foreground.warmFromDisk(currentEmail: email);
      await foreground.recordWearPushOutcome(
        outcomeCode: 'series',
        spikeCount: 7,
        atMs: 1765000000000,
      );

      // Another isolate records a NEWER outcome to the same disk.
      final background = storeOver(historyValues);
      await background.warmFromDisk(currentEmail: email);
      await background.recordWearPushOutcome(
        outcomeCode: 'none-nodata',
        spikeCount: null,
        atMs: 1765000002000,
      );

      // The foreground instance now records an outcome stamped
      // OLDER than the disk's (a push that started earlier and
      // finished later). Its persist must not regress the record.
      await foreground.recordWearPushOutcome(
        outcomeCode: 'capture',
        spikeCount: 5,
        atMs: 1765000001000,
      );

      final blob = jsonDecode(
              historyValues[HealthHistoryStore.storageKeyFor(email)]!)
          as Map<String, dynamic>;
      final diag = (blob['lastCaptureDiagnostics'] as Map)['wearPush'] as Map;
      expect(diag['code'], 'none-nodata',
          reason: 'the record is the TRUE last push, whichever '
              'isolate recorded it');
      expect(diag['atMs'], 1765000002000);
      // And the foreground's own memory adopts the newer entry,
      // so its next card render agrees with the disk.
      expect(
        foreground.lastCaptureDiagnostics['wearPush']?.errorCode,
        'none-nodata',
      );
      expect(
        foreground.lastCaptureDiagnostics['wearPush']?.atMs,
        1765000002000,
      );
    });

    testWidgets(
        'G2 the diagnostics card renders a push recorded by '
        'another isolate', (tester) async {
      final foreground = storeOver(historyValues);
      await foreground.warmFromDisk(currentEmail: email);
      await foreground.recordWearPushOutcome(
        outcomeCode: 'series',
        spikeCount: 7,
        atMs: 1765000000000,
      );
      // The background isolate records the true last push.
      final background = storeOver(historyValues);
      await background.warmFromDisk(currentEmail: email);
      await background.recordWearPushOutcome(
        outcomeCode: 'none-nodata',
        spikeCount: null,
        atMs: 1765000002000,
      );

      final covValues = <String, String>{};
      final coverage = HcCoverageStore.testInstance();
      coverage.debugSetStore(
        read: (k) async => covValues[k],
        write: (k, v) async => covValues[k] = v,
        delete: (k) async => covValues.remove(k),
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: HeartReadDiagnosticsCard(
              historyStore: foreground,
              coverageStore: coverage,
              healthConnectService: FakeHc(),
              clock: () => DateTime(2026, 12, 7, 12, 0),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('Watch push source: none, no data'),
          findsOneWidget,
          reason: 'the card shows the true last push, recorded by '
              'the background isolate');
      expect(find.textContaining('Watch push spikes: none'),
          findsOneWidget);
    });
  });
}
