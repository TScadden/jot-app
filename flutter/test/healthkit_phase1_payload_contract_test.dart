import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_device_aggregates.dart';

/// In-memory SecureStore fake — no platform channels, no real storage.
/// (Same shape as the fake in healthkit_payload_contract_test.dart.)
class MemorySecureStore implements SecureStore {
  final Map<String, String> _map = {};

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async {
    _map[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _map.remove(key);
  }
}

/// Apple Push Phase 1 payload-contract pins for the iOS
/// `healthkit_bridge` plugin's three new methods —
/// readHrMinuteAggregates, readWrappedYearAggregates,
/// readExerciseSessionsRich — plus the SpO2 percent rule. The
/// Swift side ships the SAME (Android/Kotlin-shaped) payloads; these
/// tests feed the iOS-shaped maps the Swift code emits through the
/// EXISTING Dart parsers and pin what comes out, and pin the Swift
/// source so the method names / query kinds / error codes the
/// contract depends on cannot silently drift. No Dart production
/// code changes.
const _channelName = 'com.notel.notel.playground.flutter/health_connect';

const _swiftPath = 'plugins/healthkit_bridge/ios/healthkit_bridge/Sources/'
    'healthkit_bridge/HealthkitBridgePlugin.swift';

String _swift() => File(_swiftPath).readAsStringSync();

int _ms(DateTime d) => d.millisecondsSinceEpoch;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(_channelName);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  void mockResponses(Map<String, dynamic> responses) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (responses.containsKey(call.method)) return responses[call.method];
      return null;
    });
  }

  HealthConnectService serviceReturning(Map<String, dynamic> responses) {
    mockResponses(responses);
    return HealthConnectService(channel: channel, store: MemorySecureStore());
  }

  // ── 1. HR minute aggregates ──────────────────────────────────────
  group('readHrMinuteAggregates (iOS HKStatisticsCollectionQuery buckets)',
      () {
    test('unsorted buckets incl. a zero bucket → sorted, zero dropped',
        () async {
      final t0 = _ms(DateTime.utc(2026, 12, 8, 14, 0));
      final service = serviceReturning({
        'readHrMinuteAggregates': [
          {'t': t0 + 120000, 'avg': 80.5, 'min': 77, 'max': 84},
          {'t': t0, 'avg': 72.0, 'min': 70, 'max': 75},
          // Failed-read artifact: never charted (biometric zero rule).
          {'t': t0 + 60000, 'avg': 0.0, 'min': 0, 'max': 0},
          {'t': t0 + 180000, 'avg': 90.25, 'min': 88, 'max': 93},
        ],
      });
      final outcome = await service.readHrMinuteAggregates(
          startMs: t0, endMs: t0 + 240000);
      expect(outcome.failed, isFalse);
      final buckets = outcome.value;
      expect(buckets.map((b) => b.timeMs).toList(),
          [t0, t0 + 120000, t0 + 180000]);
      expect(buckets[0].avgBpm, 72.0);
      expect(buckets[0].minBpm, 70);
      expect(buckets[0].maxBpm, 75);
      expect(buckets[1].avgBpm, 80.5);
      expect(buckets[2].maxBpm, 93);
    });

    test('DST fall-back 2026-11-01 America/Denver: the repeated 01:00 wall '
        'hour yields 120 DISTINCT buckets, none deduped', () async {
      // 07:00Z = 01:00 MDT (first 01:00); 08:00Z = 01:00 MST (second
      // 01:00); 08:59Z = 01:59 MST. Calendar-anchored 1-minute buckets
      // over absolute time: 120 consecutive minutes.
      final first = _ms(DateTime.utc(2026, 11, 1, 7, 0));
      final last = _ms(DateTime.utc(2026, 11, 1, 8, 59));
      final shipped = [
        for (var i = 0; i < 120; i++)
          {'t': first + i * 60000, 'avg': 60.0 + (i % 7), 'min': 58, 'max': 70},
      ];
      expect(shipped.last['t'], last);
      // Ship them out of order (reversed) to pin the sort too.
      final service = serviceReturning(
          {'readHrMinuteAggregates': shipped.reversed.toList()});
      final outcome = await service.readHrMinuteAggregates(
          startMs: first, endMs: last + 60000);
      final ts = outcome.value.map((b) => b.timeMs).toList();
      expect(ts, hasLength(120));
      expect(ts.toSet(), hasLength(120)); // distinct — nothing deduped
      expect(ts.first, first);
      expect(ts.last, last);
      for (var i = 1; i < ts.length; i++) {
        expect(ts[i], greaterThan(ts[i - 1]));
      }
    });

    test('DST spring-forward 2026-03-08: the skipped 02:00 wall hour '
        'fabricates nothing — exactly the shipped set, no gap', () async {
      // 08:00Z = 01:00 MST; 09:00Z = 03:00 MDT; 09:59Z = 03:59 MDT.
      final first = _ms(DateTime.utc(2026, 3, 8, 8, 0));
      final last = _ms(DateTime.utc(2026, 3, 8, 9, 59));
      final shipped = [
        for (var i = 0; i < 120; i++)
          {'t': first + i * 60000, 'avg': 55.5, 'min': 52, 'max': 61},
      ];
      expect(shipped.last['t'], last);
      final service = serviceReturning({'readHrMinuteAggregates': shipped});
      final outcome = await service.readHrMinuteAggregates(
          startMs: first, endMs: last + 60000);
      final ts = outcome.value.map((b) => b.timeMs).toList();
      expect(ts, [for (final b in shipped) b['t']]);
      for (var i = 1; i < ts.length; i++) {
        // Strictly increasing, one absolute minute apart: no gap.
        expect(ts[i] - ts[i - 1], 60000);
      }
    });

    test('Swift source pins: collection query, discrete stats, error code',
        () {
      final swift = _swift();
      expect(swift, contains('case "readHrMinuteAggregates"'));
      expect(swift, contains('HKStatisticsCollectionQuery'));
      expect(swift, contains('.discreteAverage'));
      expect(swift, contains('.discreteMinimum'));
      expect(swift, contains('.discreteMaximum'));
      expect(swift, contains('enumerateStatistics'));
      expect(swift, contains('HR_AGGREGATES_READ_FAILED'));
      // DST rule: Calendar-anchored minute interval, anchored at the
      // window start.
      expect(swift, contains('DateComponents(minute: 1)'));
      expect(swift, contains('anchorDate: start'));
    });
  });

  // ── 2. Wrapped year aggregates ───────────────────────────────────
  group('readWrappedYearAggregates (HealthConnectWrappedSource parser)', () {
    test('full map parses every section; distance int → double', () async {
      final s0 = _ms(DateTime.utc(2026, 3, 1, 5, 0));
      final h0 = _ms(DateTime.utc(2026, 6, 1, 15, 0));
      mockResponses({
        'readWrappedYearAggregates': {
          'sleepSessions': [
            {
              'startMs': s0,
              'endMs': s0 + 8 * 3600000,
              'remMinutes': 95,
              'deepMinutes': 62,
              'awakeCount': 3,
              'asleepMinutes': 451,
            },
          ],
          'exerciseSessions': [
            {'startMs': h0, 'endMs': h0 + 1800000},
          ],
          'distanceMeters': 42137,
          'hourlyHr': [
            {'hourStartMs': h0, 'maxBpm': 141},
            {'hourStartMs': h0 + 3600000, 'maxBpm': 88},
          ],
          'partialError': null,
        },
      });
      final raw =
          await HealthConnectWrappedSource(channel: channel).readYear(2026);
      expect(raw.sleepSessions, hasLength(1));
      final s = raw.sleepSessions.single;
      expect(s.startMs, s0);
      expect(s.endMs, s0 + 8 * 3600000);
      expect(s.remMinutes, 95);
      expect(s.deepMinutes, 62);
      expect(s.awakeCount, 3);
      expect(s.asleepMinutes, 451);
      expect(raw.exerciseSessions.single.startMs, h0);
      expect(raw.exerciseSessions.single.endMs, h0 + 1800000);
      expect(raw.distanceMeters, 42137.0);
      expect(raw.hourlyHr, hasLength(2));
      expect(raw.hourlyHr[0].hourStartMs, h0);
      expect(raw.hourlyHr[0].maxBpm, 141);
      expect(raw.hourlyHr[1].maxBpm, 88);
    });

    test('partial map: distance null + partialError + an empty section '
        'still parses; the reduction keeps the other sections', () async {
      final h0 = _ms(DateTime.utc(2026, 7, 4, 16, 0));
      mockResponses({
        'readWrappedYearAggregates': {
          'sleepSessions': [], // the failed section ships empty
          'exerciseSessions': [
            {'startMs': h0, 'endMs': h0 + 45 * 60000},
          ],
          'distanceMeters': null,
          'hourlyHr': [
            {'hourStartMs': h0, 'maxBpm': 132},
            {'hourStartMs': h0 + 3600000, 'maxBpm': 101},
            {'hourStartMs': h0 + 2 * 3600000, 'maxBpm': 100},
            {'hourStartMs': h0 + 3 * 3600000, 'maxBpm': 76},
          ],
          'partialError': 'HKError',
        },
      });
      final raw =
          await HealthConnectWrappedSource(channel: channel).readYear(2026);
      expect(raw.sleepSessions, isEmpty);
      expect(raw.distanceMeters, isNull);
      expect(raw.exerciseSessions, hasLength(1));
      expect(raw.hourlyHr, hasLength(4));

      final payload = computeWrappedDeviceAggregates(
        year: 2026,
        raw: raw,
        computedAt: DateTime.utc(2026, 12, 9),
      );
      expect(payload.workoutDistanceMeters, isNull);
      expect(payload.workoutSessions, 1);
      expect(payload.workoutMinutes, 45);
      expect(payload.sleepSessions, 0);
      // Only maxBpm > 100 buckets flag (132, 101) — 100 and 76 don't.
      final flaggedTotal =
          payload.heartFlaggedHoursByDay.values.fold<int>(0, (a, b) => a + b);
      expect(flaggedTotal, 2);
      expect(payload.toUploadJson()['payload']['workouts'],
          isNot(contains('distanceMeters')));
    });

    test('Swift source pins: method, distance type, partialError', () {
      final swift = _swift();
      expect(swift, contains('case "readWrappedYearAggregates"'));
      expect(swift, contains('distanceWalkingRunning'));
      expect(swift, contains('partialError'));
      expect(swift, contains('DateComponents(hour: 1)'));
    });
  });

  // ── 3. Rich exercise sessions ────────────────────────────────────
  group('readExerciseSessionsRich (iOS-shaped rows → WorkoutSession)', () {
    const uuid = '6F1C2A4E-9B3D-4C77-8E21-0A5B7D3C9F10';

    Map<String, dynamic> iosRow({
      required int exerciseType,
      int? kcalActive,
      int? kcalTotal,
      int? hrAvg,
      int? hrMax,
    }) =>
        {
          'startMs': 1767225600000,
          'endMs': 1767225600000 + 40 * 60000,
          'exerciseType': exerciseType,
          'title': null,
          'notes': null,
          'hcId': uuid,
          'clientRecordId': null,
          'clientRecordVersion': null,
          'dataOrigin': 'com.apple.health',
          'lastModifiedMs': null,
          'recordingMethod': null,
          'startZoneOffsetSec': null,
          'endZoneOffsetSec': null,
          'kcalActive': kcalActive,
          'kcalTotal': kcalTotal,
          'hrAvg': hrAvg,
          'hrMax': hrMax,
        };

    test('bare list, one full 17-key iOS row → parsed, not partial',
        () async {
      final row = iosRow(
          exerciseType: 56,
          kcalActive: 210,
          kcalTotal: 260,
          hrAvg: 138,
          hrMax: 171);
      expect(row.keys, hasLength(17));
      final service = serviceReturning({
        'readExerciseSessionsRich': [row],
      });
      final outcome = await service.readExerciseSessionsRich(30);
      expect(outcome.failed, isFalse);
      expect(outcome.partial, isFalse);
      final s = outcome.value.single;
      expect(s.exerciseType, 56);
      expect(s.typeLabel, 'Running');
      expect(s.title, isNull);
      expect(s.notes, isNull);
      expect(s.hcId, uuid);
      expect(s.clientRecordId, isNull);
      expect(s.clientRecordVersion, 0);
      expect(s.lastModifiedMs, 0); // never substituted with endDate
      expect(s.recordingMethod, 0);
      expect(s.startZoneOffsetSec, isNull);
      expect(s.endZoneOffsetSec, isNull);
      expect(s.dataOrigin, 'com.apple.health');
      expect(s.kcalActive, 210);
      expect(s.kcalTotal, 260);
      expect(s.hrAvg, 138);
      expect(s.hrMax, 171);
      expect(s.durationMinutes, 40);
      expect(s.dedupKey, 'hc:$uuid');
    });

    test('partial envelope: unmapped type, null enrichment → partial, '
        'not failed', () async {
      final service = serviceReturning({
        'readExerciseSessionsRich': {
          'items': [iosRow(exerciseType: 0)],
          'partialError': 'HKError',
        },
      });
      final outcome = await service.readExerciseSessionsRich(30);
      expect(outcome.failed, isFalse);
      expect(outcome.partial, isTrue);
      expect(outcome.partialCode, 'EXERCISE_SESSIONS_RICH_PARTIAL');
      expect(outcome.errorDetails, 'HKError');
      final s = outcome.value.single;
      expect(s.typeLabel, 'Workout');
      expect(s.kcalActive, isNull);
      expect(s.kcalTotal, isNull);
      expect(s.hrAvg, isNull);
      expect(s.hrMax, isNull);
      expect(s.dedupKey, 'hc:$uuid');
    });

    test('Swift source pins: method + whole-read error code', () {
      final swift = _swift();
      expect(swift, contains('case "readExerciseSessionsRich"'));
      expect(swift, contains('EXERCISE_SESSIONS_RICH_READ_FAILED'));
      // lastModifiedMs ships null — never the workout's endDate.
      expect(swift, contains('"lastModifiedMs": NSNull()'));
    });
  });

  // ── 4. SpO2 percent ──────────────────────────────────────────────
  group('readOxygenSaturation percent rule', () {
    test('bridge percent 98.0 parses as 98.0, never a 0.98 fraction',
        () async {
      final service = serviceReturning({'readOxygenSaturation': 98.0});
      final v = await service.readOxygenSaturation('2026-12-08');
      expect(v, 98.0);
    });

    test('Swift source pins: SpO2 read scales HealthKit fraction to percent',
        () {
      final swift = _swift();
      expect(swift, contains('readOxygenSaturation'));
      expect(swift, contains('* 100.0'));
    });
  });
}
