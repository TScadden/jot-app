import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/heart_day_detail_store.dart';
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
  const meta = DailyScoreMeta(
    source: 'manual_refresh',
    computedAt: 1796628000000,
    algorithmVersion: 1,
  );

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

  test('T1 keeps a legacy score with no computation stamp', () {
    final payload = buildWearTodayPayload(
      scoreRow: const DailyBiometrics(date: today, dailyScore: 86),
      dayDetail: null,
      now: now,
    );

    expect(payload.score, 86);
    expect(payload.scoreComputedAtMs, isNull);
  });

  test('T2 schema v1 JSON includes the phone UTC offset and round-trips', () {
    final payload = buildWearTodayPayload(
      scoreRow: null,
      dayDetail: null,
      now: now,
    );
    final encoded = jsonEncode(payload);
    final decoded = jsonDecode(encoded);

    expect(decoded, {
      'v': 1,
      'date': today,
      'score': null,
      'scoreComputedAtMs': null,
      'spikes': null,
      'generatedAtMs': now.millisecondsSinceEpoch,
      'generatedUtcOffsetMinutes': now.timeZoneOffset.inMinutes,
    });
    expect(jsonEncode(decoded), encoded);
  });

  group('pushToday', () {
    const email = 'wear-test@example.com';
    late WearCompanionSync sync;
    late List<String> detailDates;
    String? detailFile;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({'user_email': email});
      final history = HealthHistoryStore.testInstance()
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
      final detail = HeartDayDetailStore.testInstance()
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
      sync = WearCompanionSync(history, detail, SessionStore(), () => now);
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

      expect(sent, [4, null]);
      expect(detailDates, [today, today]);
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
        'v': 1,
        'date': today,
        'score': null,
        'scoreComputedAtMs': null,
        'spikes': null,
        'generatedAtMs': now.millisecondsSinceEpoch,
        'generatedUtcOffsetMinutes': now.timeZoneOffset.inMinutes,
      });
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
}
