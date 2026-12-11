import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';

// HOTFIX wear-push-spikes (Dec 10, 2026) — the founder convict
// sequence: on phone VC 100265 the watch still showed
// "Spikes ––" after the update, a cold open, and the full
// background → reopen → capture-settled sequence, while the
// phone held today's data (Heart screen: 31 spikes). The
// FOUNDER-SPIKES-V2 diagnosis names the fallback's silent
// on-device yield branches; the repro tests below drive the
// REAL stores through their in-memory IO seams — not the
// pre-warmed, owner-matched fakes of the S1–S4 harness — so the
// device states themselves are what is under test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.notel.notel.playground.flutter/wear');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final now = DateTime(2026, 12, 7, 0, 30);
  const today = '2026-12-07';
  const email = 'wear-test@example.com';
  const previousEmail = 'previous@example.com';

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

  group('founder repro — the silent yield branches', () {
    late HealthHistoryStore historyStore;
    late HeartDayDetailStore detailStore;
    late List<Map<String, dynamic>> sentPayloads;
    Map<String, String> historyValues = {};

    HealthHistoryStore historyWith() {
      historyValues = {};
      return HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (k) async => historyValues[k],
          write: (k, v) async => historyValues[k] = v,
          delete: (k) async => historyValues.remove(k),
        );
    }

    Future<void> seedHistory(HealthHistoryStore store,
        {int? todaySpikeCount}) async {
      // Seed through the store's own write path so the blob the
      // push reads is one the app itself could have written.
      await store.warmFromDisk(currentEmail: email);
      await store.mergeRefresh([
        DailyBiometrics(date: today, spikeCount: todaySpikeCount),
      ]);
    }

    setUp(() {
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
        'R1 the series store warmed under a previous owner yields '
        'null for a series this process persisted itself', () async {
      historyStore = historyWith();
      await seedHistory(historyStore);
      final files = <String, String>{};
      final series = seriesStoreWith(files);
      // A cold process warms the store under a previous account's
      // context (an early warm before the session settles, an
      // account switch mid-process) — warmFromDisk is a no-op
      // from here on.
      await series.warmFromDisk(currentEmail: previousEmail);
      // The Heart screen's own write path persists today's
      // series in this same process, under the live session.
      await series.writeDay(
        dateStr: today,
        samples: twoSpikeSamples(),
        coveredThroughMs: now.millisecondsSinceEpoch,
        complete: false,
        ownerEmail: email,
      );
      await series.pendingWrites;
      final sync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        null,
        series,
      );

      await sync.pushToday();

      // The count this process itself persisted must reach the
      // watch — directly, or by the binding healing so a
      // re-persisted series serves on the next push. On the
      // shipped code the push sends spikes null and nothing ever
      // heals: the store stands bound to the previous account
      // for the life of the process.
      if (sentPayloads.single['spikes'] != 2) {
        // The push must at least have healed the binding: after
        // the capture re-persists today's series (its normal
        // post-capture write), the next push serves the count.
        expect(series.ownerEmail, email,
            reason: 'the push must re-decide the series binding '
                'against the session account');
        // And the blocked push must have recorded its branch —
        // the diagnosability the shipped code lacked entirely.
        expect(
          historyStore.lastCaptureDiagnostics['wearPush']?.errorCode,
          wearPushOutcomeNoneOwner,
        );
        await series.writeDay(
          dateStr: today,
          samples: twoSpikeSamples(),
          coveredThroughMs: now.millisecondsSinceEpoch,
          complete: false,
          ownerEmail: email,
        );
        await series.pendingWrites;
        await sync.pushToday();
        expect(sentPayloads.last['spikes'], 2);
        expect(
          historyStore.lastCaptureDiagnostics['wearPush']?.errorCode,
          wearPushOutcomeSeries,
        );
        expect(
          historyStore.lastCaptureDiagnostics['wearPush']?.sampleCount,
          2,
        );
      }
    });

    test(
        'R2 an unreadable session email must not overwrite the '
        'watch with an all-null payload', () async {
      FlutterSecureStorage.setMockInitialValues({});
      historyStore = historyWith();
      await seedHistory(historyStore, todaySpikeCount: 9);
      final series =
          seriesStoreWith(seriesFiles(email, twoSpikeSamples()));
      final sync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        null,
        series,
      );

      await sync.pushToday();

      // The phone demonstrably holds today's heart data (a
      // persisted series and a captured spike count). A push
      // that cannot establish whose data it would send must not
      // land on the watch at all — on the shipped code it sends
      // a fresh all-null payload, erasing the watch's last good
      // one and resetting its freshness clock with empties.
      expect(sentPayloads, isEmpty,
          reason: 'no payload may be sent when the session email '
              'is unreadable');
      // The skipped push still records its branch, so the next
      // diagnostics screenshot names it instead of silence.
      expect(
        historyStore.lastCaptureDiagnostics['wearPush']?.errorCode,
        wearPushOutcomeNoneSession,
      );
    });

    test(
        'R3 control: a series written through the real write '
        'path reads back through a cold store', () async {
      historyStore = historyWith();
      await seedHistory(historyStore);
      final files = <String, String>{};
      final writer = seriesStoreWith(files);
      await writer.writeDay(
        dateStr: today,
        samples: twoSpikeSamples(),
        coveredThroughMs: now.millisecondsSinceEpoch,
        complete: false,
        ownerEmail: email,
      );
      await writer.pendingWrites;
      // A cold store over the same files (a fresh process).
      final coldReader = seriesStoreWith(files);
      final sync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        null,
        coldReader,
      );

      await sync.pushToday();

      expect(sentPayloads.single['spikes'], 2);
      expect(
        historyStore.lastCaptureDiagnostics['wearPush']?.errorCode,
        wearPushOutcomeSeries,
      );
    });

    test(
        'C1 the capture derivation supplies the count when the '
        'series store holds nothing', () async {
      historyStore = historyWith();
      await seedHistory(historyStore, todaySpikeCount: 9);
      // No series files at all (the walk's series persist lost,
      // the detail bundle absent as always for today).
      final series = seriesStoreWith(<String, String>{});
      final sync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        null,
        series,
      );

      await sync.pushToday();

      expect(sentPayloads.single['spikes'], 9);
      expect(
        historyStore.lastCaptureDiagnostics['wearPush']?.errorCode,
        wearPushOutcomeCapture,
      );
      expect(
        historyStore.lastCaptureDiagnostics['wearPush']?.sampleCount,
        9,
      );
    });

    test(
        'C3 a foreign-stamped day file is not served, and the '
        'capture derivation backstops it', () async {
      historyStore = historyWith();
      await seedHistory(historyStore, todaySpikeCount: 9);
      // The index stands bound to the session account, but
      // today's day FILE carries another account's stamp (a
      // background isolate or an older build wrote it): the
      // store deletes it on read rather than serving it.
      final files = seriesFiles(email, twoSpikeSamples());
      files[today] = seriesFile(previousEmail, twoSpikeSamples());
      final series = seriesStoreWith(files);
      final sync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        null,
        series,
      );

      await sync.pushToday();

      expect(sentPayloads.single['spikes'], 9);
      expect(
        historyStore.lastCaptureDiagnostics['wearPush']?.errorCode,
        wearPushOutcomeCapture,
      );
    });
  });
}
