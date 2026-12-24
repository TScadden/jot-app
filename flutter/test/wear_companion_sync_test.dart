import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.notel.notel.playground.flutter/wear');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final now = DateTime(2026, 12, 7, 0, 30);
  const today = '2026-12-07';
  const yesterday = '2026-12-06';
  // Pull-before-score provenance (WATCH V2, Dec 9, 2026): the pull
  // for 2026-12-07 landed at 00:10 Denver (1796627400000, after the
  // day's start at 1796626800000) and the score was computed from
  // it at 00:20 (1796628000000).
  const meta = DailyScoreMeta(
    source: 'manual_refresh',
    computedAt: 1796628000000,
    algorithmVersion: 1,
    pulledAtMs: 1796627400000,
  );

  // Coverage marks proving a completed pull of today for every
  // score-relevant type (sleep / hrv / restingHr), all from the
  // same 00:10 pull.
  const pullMarks = <String, int>{
    'sleep': 1796627400000,
    'hrv': 1796627400000,
    'restingHr': 1796627400000,
  };

  test(
    'T1 carries today’s score, its stamp, and the heart spikes card count',
    () {
      const detail = HeartDayDetail(
        dateStr: today,
        verdict: HeartDayVerdict.detail,
        spikesCard: HeartSpikesCardSummary(
          maxBpm: 146,
          spikeCount: 4,
          maxDelta: 52,
          baselineP10: 94,
        ),
      );

      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(
          date: today,
          dailyScore: 86,
          scoreSleep: 80,
          scoreHrv: 92,
          spikeCount: 9,
        ),
        scoreMeta: meta,
        dayDetail: detail,
        now: now.toUtc(),
      );

      expect(payload.score, 86);
      expect(payload.scoreComputedAtMs, meta.computedAt);
      expect(payload.spikes, detail.spikesCard.spikeCount);
      expect(payload.date, today);
      expect(payload.generatedAtMs, now.millisecondsSinceEpoch);
    },
  );

  test('T1 keeps a pending score and missing detail null', () {
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(date: today, spikeCount: 9),
      dayDetail: null,
      now: now,
    );

    expect(payload.score, isNull);
    expect(payload.scoreComputedAtMs, isNull);
    expect(payload.spikes, isNull);
  });

  // FOUNDER-WATCH-SPIKES fix (Dec 10, 2026): no code path writes
  // a detail bundle for the current day, so the payload's spike
  // count falls back to the count derived from today's persisted
  // day series (the same HeartDayData.fromSamples derivation the
  // bundle writer uses).
  test('T1 falls back to the series-derived spike count when no '
      'detail bundle exists', () {
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(date: today, spikeCount: 9),
      dayDetail: null,
      seriesSpikes: 7,
      now: now,
    );

    expect(payload.spikes, 7);
  });

  test('T1 the detail bundle wins over the series fallback', () {
    const detail = HeartDayDetail(
      dateStr: today,
      verdict: HeartDayVerdict.detail,
      spikesCard: HeartSpikesCardSummary(
        maxBpm: 146,
        spikeCount: 4,
        maxDelta: 52,
        baselineP10: 94,
      ),
    );
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(date: today, spikeCount: 9),
      dayDetail: detail,
      seriesSpikes: 7,
      now: now,
    );

    expect(payload.spikes, 4);
  });

  test('T1 a summary-only verdict carries no spikes card, so the '
      'series fallback supplies the count', () {
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(date: today, spikeCount: 9),
      dayDetail: HeartDayDetail.summaryOnly(dateStr: today, partial: false),
      seriesSpikes: 7,
      now: now,
    );

    expect(payload.spikes, 7);
  });

  test('summary-only unknown never becomes zero; examined zero remains zero', () {
    final detail = HeartDayDetail.summaryOnly(dateStr:today,partial:false);
    WearTodayPayload payload({int? series,int? capture}) => buildWearTodayPayload(
      scoreRow:null, dayDetail:detail, seriesSpikes:series, captureSpikes:capture, now:now);
    expect(payload().spikes,isNull);
    expect(payload(series:0).spikes,0);
    expect(payload(capture:0).spikes,0);
    expect(payload(capture:9).spikes,9);
    expect(payload(series:2,capture:9).spikes,2);
    final wrongDate = HeartDayDetail(dateStr:yesterday,verdict:HeartDayVerdict.detail,
      spikesCard:const HeartSpikesCardSummary(maxBpm:120,spikeCount:7,maxDelta:50,baselineP10:70));
    expect(buildWearTodayPayload(scoreRow:null,dayDetail:wrongDate,now:now).spikes,isNull);
  });

  test('T1 keeps a legacy score with no computation stamp', () {
    // WATCH V2 pull-before-score gate: a legacy score carries no
    // provenance at all, so the gate cannot prove a pull preceded
    // its computation — it ships as null, never as a vouched number.
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(date: today, dailyScore: 86),
      dayDetail: null,
      now: now,
    );

    expect(payload.score, isNull);
    expect(payload.scoreComputedAtMs, isNull);
  });

  group('pull-before-score gate (WATCH V2 founder data rule)', () {
    test('a score computed BEFORE the day\'s pull ships null even '
        'though a stale computation exists in the store', () {
      const staleMeta = DailyScoreMeta(
        source: 'auto',
        computedAt: 1796627400000, // computed at 00:10
        algorithmVersion: 1,
        pulledAtMs: 1796628000000, // the pull it would need: 00:20
      );
      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(date: today, dailyScore: 86),
        scoreMeta: staleMeta,
        dayDetail: null,
        now: now,
      );

      expect(payload.score, isNull);
      expect(payload.scoreComputedAtMs, isNull);
    });

    test('a score whose only pull predates the day ships null', () {
      const staleMeta = DailyScoreMeta(
        source: 'auto',
        computedAt: 1796628000000,
        algorithmVersion: 1,
        pulledAtMs: 1796500000000, // a pull from before this day began
      );
      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(date: today, dailyScore: 86),
        scoreMeta: staleMeta,
        dayDetail: null,
        now: now,
      );

      expect(payload.score, isNull);
      expect(payload.scoreComputedAtMs, isNull);
    });

    test('a score computed after the day\'s pull is carried', () {
      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(
          date: today,
          dailyScore: 86,
          scoreSleep: 80,
          scoreHrv: 92,
        ),
        scoreMeta: meta,
        dayDetail: null,
        now: now,
      );

      expect(payload.score, 86);
      expect(payload.scoreComputedAtMs, meta.computedAt);
    });
  });

  group('day-state (payload schema v2)', () {
    test('PENDING: no pull coverage for today yet, even with a '
        'carried score (inputs still arriving)', () {
      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(
          date: today,
          dailyScore: 86,
          scoreSleep: 80,
          scoreHrv: 92,
        ),
        scoreMeta: meta,
        dayDetail: null,
        now: now,
      );

      expect(payload.score, 86);
      expect(payload.dayState, wearDayStatePending);
    });

    test('PENDING: pull complete but the score is partial '
        '(a provisionally scored today before its inputs settle)',
        () {
      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(
          date: today,
          dailyScore: 86,
          scoreSleep: 80,
          scoreHrv: 70,
          // scoreRestingHr missing: the day has not settled.
        ),
        scoreMeta: meta,
        dayDetail: null,
        coverageMarks: pullMarks,
        now: now,
      );

      expect(payload.dayState, wearDayStatePending);
    });

    test('FINAL_WITH_DATA: pull complete and a complete score '
        'stands (the manual-refresh provisional today, complete '
        'after a real pull, maps here)', () {
      final payload = buildWearTodayPayload(
        scoreRow: const DailyBiometrics(
          date: today,
          dailyScore: 86,
          scoreSleep: 80,
          scoreHrv: 70,
          scoreRestingHr: 90,
          sleepMinutes: 480,
          hrvRmssdMs: 40,
          restingHrBpm: 60,
        ),
        scoreMeta: meta,
        dayDetail: null,
        coverageMarks: pullMarks,
        now: now,
      );

      expect(payload.score, 86);
      expect(payload.dayState, wearDayStateFinalData);
    });

    test('FINAL_NO_DATA: pull complete and the day genuinely has '
        'nothing recorded (settled empty)', () {
      final payload = buildWearTodayPayload(
        scoreRow: null,
        dayDetail: null,
        coverageMarks: pullMarks,
        now: now,
      );

      expect(payload.score, isNull);
      expect(payload.dayState, wearDayStateFinalNoData);
    });

    test('past day: coverage closed past the final threshold '
        'maps FINAL_WITH_DATA / FINAL_NO_DATA by data presence',
        () {
      final later = DateTime(2026, 12, 9, 9);
      // Marks at/after 2026-12-07's final threshold
      // (day end + 24h = 2026-12-09 00:00 local).
      final closedMarks = <String, int>{
        'sleep': DateTime(2026, 12, 9, 1).millisecondsSinceEpoch,
        'hrv': DateTime(2026, 12, 9, 1).millisecondsSinceEpoch,
        'restingHr': DateTime(2026, 12, 9, 1).millisecondsSinceEpoch,
      };
      expect(
        deriveWearDayState(
          date: today,
          scoreRow: const DailyBiometrics(
              date: today, sleepMinutes: 480),
          hasGatedScore: false,
          dayDetail: null,
          coverageMarks: closedMarks,
          now: later,
        ),
        wearDayStateFinalData,
      );
      expect(
        deriveWearDayState(
          date: today,
          scoreRow: null,
          hasGatedScore: false,
          dayDetail: null,
          coverageMarks: closedMarks,
          now: later,
        ),
        wearDayStateFinalNoData,
      );
      // A past day still owed its final re-read stays pending.
      expect(
        deriveWearDayState(
          date: today,
          scoreRow: const DailyBiometrics(
              date: today, sleepMinutes: 480),
          hasGatedScore: false,
          dayDetail: null,
          coverageMarks: pullMarks,
          now: later,
        ),
        wearDayStatePending,
      );
    });
  });

  test('T2 schema v2 JSON keeps the v1 keys, adds dayState, and '
      'round-trips', () {
    final payload = buildWearTodayPayload(
      scoreRow: null,
      dayDetail: null,
      now: now,
    );
    final encoded = jsonEncode(payload);
    final decoded = jsonDecode(encoded);

    expect(decoded, {
      'v': 2,
      'date': today,
      'score': null,
      'scoreComputedAtMs': null,
      'spikes': null,
      'generatedAtMs': now.millisecondsSinceEpoch,
      'generatedUtcOffsetMinutes': now.timeZoneOffset.inMinutes,
      'dayState': 'pending',
    });
    expect(jsonEncode(decoded), encoded);
  });

  group('score provenance recording', () {
    test('persistScore stamps the pull the computation followed, '
        'and the stamp survives a store round-trip', () async {
      final values = <String, String>{};
      HealthHistoryStore store() => HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (k) async => values[k],
          write: (k, v) async => values[k] = v,
          delete: (k) async => values.remove(k),
        );
      final s = store();
      await s.mergeRefresh([
        const DailyBiometrics(date: today, sleepMinutes: 480),
      ]);
      expect(
        await s.persistScore(
          today,
          dailyScore: 86,
          scoreSource: 'auto',
          scoreComputedAt: 1796628000000,
          scoreAlgorithmVersion: 3,
          scorePullAtMs: 1796627400000,
        ),
        isTrue,
      );
      expect(s.scoreMetaFor(today)?.pulledAtMs, 1796627400000);

      final secondStore = store();
      await secondStore.warmFromDisk();
      expect(secondStore.scoreMetaFor(today)?.pulledAtMs, 1796627400000);
    });

    test('the engine stamps each computed score with the capture '
        'in force at compute time', () async {
      final values = <String, String>{};
      final s = HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (k) async => values[k],
          write: (k, v) async => values[k] = v,
          delete: (k) async => values.remove(k),
        );
      final priors = [
        for (var i = 28; i >= 1; i--)
          DateTime(2026, 12, 7).subtract(Duration(days: i)),
      ];
      String ds(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
      await s.mergeRefresh([
        for (final d in priors)
          DailyBiometrics(
              date: ds(d),
              sleepMinutes: 480,
              restingHrBpm: 60,
              hrvRmssdMs: 40),
        const DailyBiometrics(
            date: today,
            sleepMinutes: 480,
            restingHrBpm: 54,
            hrvRmssdMs: 40),
      ]);
      await s.markCaptured(1796627400000);
      await DailyScoreEngine(store: s).computeMissingScores();
      final m = s.scoreMetaFor(today);
      expect(m, isNotNull);
      expect(m!.pulledAtMs, 1796627400000);
      expect(m.computedAt, greaterThanOrEqualTo(m.pulledAtMs!));
    });
  });

  group('pushToday', () {
    const email = 'wear-test@example.com';
    late WearCompanionSync sync;
    late HealthHistoryStore historyStore;
    late HeartDayDetailStore detailStore;
    late List<String> detailDates;
    String? detailFile;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({'user_email': email});
      historyStore = HealthHistoryStore.testInstance()
        ..debugSetStore(
          read: (_) async => jsonEncode({
            'ownerEmail': email,
            'days': {
              yesterday: const DailyBiometrics(date: yesterday, dailyScore: 92),
              today: const DailyBiometrics(date: today, spikeCount: 9),
            },
          }),
          write: (_, _) async {},
          delete: (_) async {},
        );
      detailDates = [];
      detailFile = null;
      detailStore = HeartDayDetailStore.testInstance()
        ..debugSetIO(
          readDay: (date) async {
            detailDates.add(date);
            return detailFile;
          },
          writeDay: (_, _) async {},
          deleteDay: (_) async {},
          readIndex: () async => null,
          writeIndex: (_) async {},
        );
      sync = WearCompanionSync(historyStore, detailStore, SessionStore(), () => now);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      FlutterSecureStorage.setMockInitialValues({});
    });

    test('T1 reads today’s persisted spikes for the active account', () async {
      final detail = {
        'date': today,
        'verdict': 'detail',
        'cardCount': 4,
        'ownerEmail': email,
      };
      detailFile = jsonEncode(detail);
      final sent = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final payload = jsonDecode(call.arguments as String) as Map;
        sent.add(payload['spikes']);
        return null;
      });

      await sync.pushToday();
      detailFile = jsonEncode({...detail, 'ownerEmail': 'other@example.com'});
      await sync.pushToday();

      // The foreign-owned bundle's 4 is never re-served. The
      // second push's 9 is the account's OWN captured count from
      // the history row (the HOTFIX wear-push-spikes capture
      // source) — a different value from a different store, so
      // the foreign bundle provably supplied nothing.
      expect(sent, [4, 9]);
      expect(detailDates, [today, today]);
    });

    // --- FOUNDER-WATCH-SPIKES fix (Dec 10, 2026) ---
    // Today's persisted day series (HeartDaySeriesStore) is the
    // fallback spike source when no detail bundle exists for
    // today — the shipped defect was that the bundle is never
    // written for the current day, so spikes shipped null always.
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
      'coveredThroughMs':
          DateTime(2026, 12, 7, 0, 30).millisecondsSinceEpoch,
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

    WearCompanionSync syncWithSeries(HeartDaySeriesStore series) =>
        WearCompanionSync(
          historyStore,
          detailStore,
          SessionStore(),
          () => now,
          null,
          series,
        );

    test('S1 pushToday derives today’s spikes from the persisted '
        'series when no detail bundle exists', () async {
      final samples = twoSpikeSamples();
      // The derivation the bundle writer uses — the fallback must
      // agree with it exactly.
      expect(HeartDayData.fromSamples(samples).spikesCard.spikeCount, 2);
      final seriesSync = syncWithSeries(
        seriesStoreWith(seriesFiles(email, samples)),
      );
      final sent = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final payload = jsonDecode(call.arguments as String) as Map;
        sent.add(payload['spikes']);
        return null;
      });

      await seriesSync.pushToday();

      expect(sent, [2]);
    });

    test('summary-only push without any spike evidence sends unknown, not an invented zero', () async {
      detailFile = jsonEncode({
        'date':today, 'verdict':'summaryOnly', 'ownerEmail':email,
      });
      historyStore = HealthHistoryStore.testInstance()
        ..debugSetStore(read:(_) async => jsonEncode({
          'ownerEmail':email, 'days':{
            today:const DailyBiometrics(date:today),
          },
        }),write:(_,_) async {},delete:(_) async {});
      final seriesSync = syncWithSeries(seriesStoreWith({}));
      final sent = <Object?>[];
      messenger.setMockMethodCallHandler(channel,(call) async {
        final payload=jsonDecode(call.arguments as String) as Map;
        sent.add(payload['spikes']);
        return null;
      });
      await seriesSync.pushToday();
      expect(sent,[null]);
    });

    test('S2 the detail bundle still wins over the series fallback '
        'at push time', () async {
      detailFile = jsonEncode({
        'date': today,
        'verdict': 'detail',
        'cardCount': 4,
        'ownerEmail': email,
      });
      final seriesSync = syncWithSeries(
        seriesStoreWith(seriesFiles(email, twoSpikeSamples())),
      );
      final sent = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final payload = jsonDecode(call.arguments as String) as Map;
        sent.add(payload['spikes']);
        return null;
      });

      await seriesSync.pushToday();

      expect(sent, [4]);
    });

    test('S3 a series owned by another account never supplies '
        'spikes', () async {
      final seriesSync = syncWithSeries(
        seriesStoreWith(seriesFiles('other@example.com', twoSpikeSamples())),
      );
      final sent = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final payload = jsonDecode(call.arguments as String) as Map;
        sent.add(payload['spikes']);
        return null;
      });

      await seriesSync.pushToday();

      // The foreign series holds a 2-spike day; the payload's 9
      // is the session account's own captured count from the
      // history row (the HOTFIX wear-push-spikes capture
      // source). 9 ≠ 2 is the proof the foreign series supplied
      // nothing — before the capture source existed this push
      // sent null.
      expect(sent, [9]);
    });

    test('S4 the background push carries the series fallback too',
        () async {
      final coverage = HcCoverageStore.testInstance()
        ..debugSetStore(
          read: (_) async => jsonEncode({
            'ownerEmail': email,
            'marks': {today: pullMarks},
          }),
          write: (_, _) async {},
          delete: (_) async {},
        );
      final bgSync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        coverage,
        seriesStoreWith(seriesFiles(email, twoSpikeSamples())),
      );
      MethodCall? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent = call;
        return null;
      });

      await bgSync.pushTodayFromBackground();

      expect(sent?.method, 'putToday');
      final payload = jsonDecode(sent?.arguments as String) as Map;
      expect(payload['spikes'], 2);
    });

    test('T3 swallows a platform error and only sends today’s data', () async {
      MethodCall? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent = call;
        throw PlatformException(code: 'wear_put_today_failed');
      });

      await expectLater(sync.pushToday(), completes);

      expect(detailDates, [today]);
      expect(sent?.method, 'putToday');
      expect(jsonDecode(sent?.arguments as String), {
        'v': 2,
        'date': today,
        'score': null,
        'scoreComputedAtMs': null,
        // The history row's captured count (9) rides the
        // HOTFIX wear-push-spikes capture source — before it,
        // this push carried null here.
        'spikes': 9,
        'generatedAtMs': now.millisecondsSinceEpoch,
        'generatedUtcOffsetMinutes': now.timeZoneOffset.inMinutes,
        'dayState': 'pending',
      });
    });

    test('background push warms its stores owner-bound, sends the '
        'fresh payload, and swallows a throwing channel', () async {
      final coverage = HcCoverageStore.testInstance()
        ..debugSetStore(
          read: (_) async => jsonEncode({
            'ownerEmail': email,
            'marks': {
              today: pullMarks,
            },
          }),
          write: (_, _) async {},
          delete: (_) async {},
        );
      final bgSync = WearCompanionSync(
        historyStore,
        detailStore,
        SessionStore(),
        () => now,
        coverage,
      );
      MethodCall? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent = call;
        throw PlatformException(code: 'wear_put_today_failed');
      });

      await expectLater(bgSync.pushTodayFromBackground(), completes);

      expect(sent?.method, 'putToday');
      final payload = jsonDecode(sent?.arguments as String) as Map;
      expect(payload['date'], today);
      expect(payload['v'], 2);
    });

    test('T3 swallows a missing plugin response', () async {
      MethodCall? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent = call;
        throw MissingPluginException();
      });

      await expectLater(sync.pushToday(), completes);

      expect(sent?.method, 'putToday');
    });
  });

  // Vera B1 (Dec 16, 2026): a legacy 1-leg row (old provisional
  // path) must ship as unscored — never the Dec 13 watch-face 0.
  test('B1 a legacy 1-leg row ships no score and no stamp', () {
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(
        date: today,
        restingHrBpm: 72,
        dailyScore: 0,
        scoreRestingHr: 0,
      ),
      scoreMeta: meta,
      coverageMarks: pullMarks,
      dayDetail: null,
      now: now.toUtc(),
    );
    expect(payload.score, isNull);
    expect(payload.scoreComputedAtMs, isNull);
  });

  test('B1 a 2-leg row still ships its score and stamp', () {
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(
        date: today,
        dailyScore: 74,
        scoreSleep: 70,
        scoreRestingHr: 78,
      ),
      scoreMeta: meta,
      coverageMarks: pullMarks,
      dayDetail: null,
      now: now.toUtc(),
    );
    expect(payload.score, 74);
    expect(payload.scoreComputedAtMs, meta.computedAt);
  });
}
