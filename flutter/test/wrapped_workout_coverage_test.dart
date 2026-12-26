import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_device_aggregates.dart';

import 'test_helpers.dart';

/// Workout-coverage regression for Wrapped (Dec 25, 2026).
///
/// The Health Connect bridge's `readWrappedYearAggregates` flags an
/// incomplete exercise read — exception (rows cleared) or deadline
/// (rows cut short) — through `partialError`, and (after the fix)
/// reports workout-specific completion as `exerciseComplete`. The
/// Dart seam used to drop both signals and upload numeric workout
/// totals anyway, so an incomplete read landed on the server as a
/// confident sessions/minutes figure — including a false zero.
///
/// Contract under test:
///   - incomplete exercise read → the upload OMITS `workouts`;
///   - complete read → `workouts` rides with `complete: true`,
///     including a genuine zero-session read;
///   - a bridge map without the completion marker is incomplete
///     (fail-closed);
///   - overlapping exercise records (the same workout written by
///     two sources, or split across midnight) count once, with
///     merged minutes.
const _channel = MethodChannel(HealthConnectService.channelName);

int _ms(int y, int mo, int d, int h, [int min = 0]) =>
    DateTime(y, mo, d, h, min).millisecondsSinceEpoch;

Map<String, dynamic> _sleepRow() => {
      'startMs': _ms(2026, 11, 5, 23),
      'endMs': _ms(2026, 11, 6, 7),
      'remMinutes': 95,
      'deepMinutes': 60,
      'awakeCount': 3,
      'asleepMinutes': 450,
    };

Map<String, dynamic> _exerciseRow(int sh, int sm, int eh, int em) => {
      'startMs': _ms(2026, 11, 5, sh, sm),
      'endMs': _ms(2026, 11, 5, eh, em),
    };

void _mockBridge(Map<String, dynamic> result) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
    if (call.method == 'readWrappedYearAggregates') return result;
    return null;
  });
}

Future<Map<String, dynamic>> _uploadJsonFor(Map<String, dynamic> bridgeMap) async {
  _mockBridge(bridgeMap);
  final raw = await HealthConnectWrappedSource().readYear(2026);
  final payload = computeWrappedDeviceAggregates(
    year: 2026,
    raw: raw,
    computedAt: DateTime(2026, 12, 30),
  );
  return payload.toUploadJson();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  group('bridge completion contract', () {
    test('exercise exception (rows cleared, partialError set): '
        'workouts are omitted, sleep still uploads', () async {
      final json = await _uploadJsonFor({
        'sleepSessions': [_sleepRow()],
        'exerciseSessions': const [],
        'distanceMeters': null,
        'hourlyHr': [
          {'hourStartMs': _ms(2026, 11, 5, 9), 'maxBpm': 150},
        ],
        'partialError': 'java.lang.IllegalStateException: hc read failed',
      });
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload.containsKey('workouts'), isFalse,
          reason: 'an incomplete exercise read must not upload totals');
      expect(payload.containsKey('sleep'), isTrue);
    });

    test('deadline truncation (partial rows, partialError set): '
        'workouts are omitted', () async {
      final json = await _uploadJsonFor({
        'sleepSessions': [_sleepRow()],
        'exerciseSessions': [
          _exerciseRow(6, 0, 7, 0),
          _exerciseRow(8, 0, 9, 0),
          _exerciseRow(10, 0, 11, 0),
          _exerciseRow(12, 0, 13, 0),
          _exerciseRow(14, 0, 15, 0),
        ],
        'distanceMeters': null,
        'hourlyHr': const [],
        'partialError': 'readWrappedYearAggregates deadline exceeded',
      });
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload.containsKey('workouts'), isFalse,
          reason: 'a truncated count must not upload as a total');
    });

    test('complete read with zero sessions: workouts ride as a '
        'verified genuine zero', () async {
      final json = await _uploadJsonFor({
        'sleepSessions': [_sleepRow()],
        'exerciseSessions': const [],
        'exerciseComplete': true,
        'distanceMeters': null,
        'hourlyHr': const [],
        'partialError': null,
      });
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload['workouts'], {
        'sessions': 0,
        'minutes': 0,
        'complete': true,
      });
    });

    test('complete read with sessions: totals ride with the '
        'completion marker', () async {
      final json = await _uploadJsonFor({
        'sleepSessions': const [],
        'exerciseSessions': [_exerciseRow(6, 0, 7, 30)],
        'exerciseComplete': true,
        'distanceMeters': null,
        'hourlyHr': const [],
        'partialError': null,
      });
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload['workouts'], {
        'sessions': 1,
        'minutes': 90,
        'complete': true,
      });
    });

    test('no completion marker (legacy bridge shape): fail-closed, '
        'workouts omitted', () async {
      final json = await _uploadJsonFor({
        'sleepSessions': [_sleepRow()],
        'exerciseSessions': [_exerciseRow(6, 0, 7, 0)],
        'distanceMeters': null,
        'hourlyHr': const [],
        'partialError': null,
      });
      final payload = json['payload'] as Map<String, dynamic>;
      expect(payload.containsKey('workouts'), isFalse);
    });
  });

  group('seam-level contract', () {
    test('a fake seam reporting incomplete omits workouts even '
        'with rows present', () {
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: WrappedRawYearData(
          sleepSessions: [
            WrappedRawSleepSession(
              startMs: _ms(2026, 11, 5, 23),
              endMs: _ms(2026, 11, 6, 7),
              remMinutes: 95,
              deepMinutes: 60,
              awakeCount: 3,
              asleepMinutes: 450,
            ),
          ],
          exerciseSessions: [
            WrappedRawExerciseSession(
                startMs: _ms(2026, 11, 5, 6), endMs: _ms(2026, 11, 5, 7)),
          ],
          exerciseComplete: false,
        ),
        computedAt: DateTime(2026, 12, 30),
      );
      final payload = p.toUploadJson()['payload'] as Map<String, dynamic>;
      expect(payload.containsKey('workouts'), isFalse);
      expect(payload.containsKey('sleep'), isTrue);
      expect(p.workoutsComplete, isFalse);
    });
  });

  group('upload gating', () {
    test('an incomplete exercise-only read uploads nothing', () async {
      _mockBridge({
        'sleepSessions': const [],
        'exerciseSessions': [_exerciseRow(6, 0, 7, 0)],
        'distanceMeters': null,
        'hourlyHr': const [],
        'partialError': 'readWrappedYearAggregates deadline exceeded',
      });
      final requests = <http.Request>[];
      final mem = <String, String>{};
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      final sync = WrappedDeviceAggregateSync(
        backendFactory: () => TabsBackend(
          sessionStore: session,
          client: MockClient((request) async {
            requests.add(request);
            return http.Response('{}', 200);
          }),
        ),
        source: HealthConnectWrappedSource(),
        now: () => DateTime(2026, 12, 30, 10),
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
      );
      expect(await sync.maybeUpload(ownerEmail: 'a@x.com', year: 2026),
          isFalse);
      expect(requests, isEmpty,
          reason: 'partial exercise rows alone are not an upload');
    });
  });

  group('overlap dedup (pure reduction)', () {
    WrappedDeviceAggregatePayload reduce(
            List<WrappedRawExerciseSession> sessions) =>
        computeWrappedDeviceAggregates(
          year: 2026,
          raw: WrappedRawYearData(exerciseSessions: sessions),
          computedAt: DateTime(2026, 12, 30),
        );

    test('overlapping records of one workout count once, minutes merged',
        () {
      final p = reduce([
        WrappedRawExerciseSession(
            startMs: _ms(2026, 11, 5, 10), endMs: _ms(2026, 11, 5, 11)),
        WrappedRawExerciseSession(
            startMs: _ms(2026, 11, 5, 10, 30),
            endMs: _ms(2026, 11, 5, 11, 30)),
      ]);
      expect(p.workoutSessions, 1);
      expect(p.workoutMinutes, 90);
    });

    test('a session spanning midnight counts once', () {
      final p = reduce([
        WrappedRawExerciseSession(
            startMs: _ms(2026, 11, 5, 23, 30),
            endMs: _ms(2026, 11, 6, 0, 30)),
      ]);
      expect(p.workoutSessions, 1);
      expect(p.workoutMinutes, 60);
    });

    test('adjacent but separate sessions stay separate', () {
      final p = reduce([
        WrappedRawExerciseSession(
            startMs: _ms(2026, 11, 5, 10), endMs: _ms(2026, 11, 5, 11)),
        WrappedRawExerciseSession(
            startMs: _ms(2026, 11, 5, 11), endMs: _ms(2026, 11, 5, 12)),
      ]);
      expect(p.workoutSessions, 2);
      expect(p.workoutMinutes, 120);
    });
  });

  test('upload body is valid JSON end to end', () async {
    final json = await _uploadJsonFor({
      'sleepSessions': [_sleepRow()],
      'exerciseSessions': const [],
      'exerciseComplete': true,
      'distanceMeters': null,
      'hourlyHr': const [],
      'partialError': null,
    });
    expect(() => jsonEncode(json), returnsNormally);
  });
}
