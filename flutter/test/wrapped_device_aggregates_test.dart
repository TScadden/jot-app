import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_device_aggregates.dart';

import 'test_helpers.dart';

/// Device aggregates (DESIGN §6): the pure reduction over a fake
/// HC seam — flagged-hours math from hourly BPM_MAX buckets, REM /
/// deep / awakening sums, workout totals — and the once-per-day
/// failure-silent upload discipline.

class _FakeSource implements WrappedHcSource {
  final WrappedRawYearData data;
  int reads = 0;

  _FakeSource(this.data);

  @override
  Future<WrappedRawYearData> readYear(int year) async {
    reads++;
    return data;
  }
}

class _ThrowingSource implements WrappedHcSource {
  @override
  Future<WrappedRawYearData> readYear(int year) async =>
      throw StateError('channel dead');
}

int _ms(int y, int mo, int d, int h) =>
    DateTime(y, mo, d, h).millisecondsSinceEpoch;

void main() {
  group('computeWrappedDeviceAggregates (pure reduction)', () {
    test('flagged hours: only buckets crossing 100 count, per local day',
        () {
      final raw = WrappedRawYearData(hourlyHr: [
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 9), maxBpm: 199),
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 10), maxBpm: 101),
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 11), maxBpm: 100),
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 12), maxBpm: 88),
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 6, 9), maxBpm: 150),
        // A 0 max is a failed read (founder zero rule): no
        // coverage, no flag.
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 7, 9), maxBpm: 0),
      ]);
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: raw,
        computedAt: DateTime(2026, 12, 31),
      );
      // 100 exactly does NOT cross 100; 88 does not; the 0 bucket
      // is not even coverage.
      expect(p.heartFlaggedHoursByDay, {'2026-11-05': 2, '2026-11-06': 1});
      expect(p.heartCoveredDays, {'2026-11-05', '2026-11-06'});
    });

    test('sleep: REM/deep/awakenings sum across sessions; 0 stages '
        'are failed reads and contribute nothing', () {
      final raw = WrappedRawYearData(sleepSessions: [
        WrappedRawSleepSession(
          startMs: _ms(2026, 11, 5, 23),
          endMs: _ms(2026, 11, 6, 7),
          remMinutes: 95,
          deepMinutes: 60,
          awakeCount: 3,
          asleepMinutes: 450,
        ),
        WrappedRawSleepSession(
          startMs: _ms(2026, 11, 6, 23),
          endMs: _ms(2026, 11, 7, 6),
          remMinutes: 0, // failed read — not a real zero
          deepMinutes: 45,
          awakeCount: 1,
          asleepMinutes: 400,
        ),
        WrappedRawSleepSession(
          startMs: _ms(2026, 11, 7, 23),
          endMs: _ms(2026, 11, 8, 5),
          remMinutes: 80,
          deepMinutes: 0,
          awakeCount: 0,
          asleepMinutes: 330,
        ),
      ]);
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: raw,
        computedAt: DateTime(2026, 12, 31),
      );
      expect(p.sleepSessions, 3);
      expect(p.sleepRemMinutes, 175);
      expect(p.sleepDeepMinutes, 105);
      expect(p.sleepAwakenings, 4);
    });

    test('workouts: sessions, minutes from spans, distance passes '
        'through only when present', () {
      final raw = WrappedRawYearData(
        exerciseSessions: [
          WrappedRawExerciseSession(
              startMs: _ms(2026, 11, 5, 8), endMs: _ms(2026, 11, 5, 9)),
          WrappedRawExerciseSession(
              startMs: _ms(2026, 11, 6, 8),
              endMs: _ms(2026, 11, 6, 8) + 30 * 60000),
        ],
        distanceMeters: 42195,
        exerciseComplete: true,
      );
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: raw,
        computedAt: DateTime(2026, 12, 31),
      );
      expect(p.workoutSessions, 2);
      expect(p.workoutMinutes, 90);
      expect(p.workoutDistanceMeters, 42195);

      final noDistance = computeWrappedDeviceAggregates(
        year: 2026,
        // A completed read with no sessions and no distance: the
        // workouts section exists (a verified zero) and distance
        // is simply absent from it.
        raw: const WrappedRawYearData(exerciseComplete: true),
        computedAt: DateTime(2026, 12, 31),
      );
      expect(noDistance.workoutDistanceMeters, isNull);
      // Absent distance is ABSENT in the upload — never a 0.
      expect(
        noDistance.toUploadJson()['payload']['workouts']
            .containsKey('distanceMeters'),
        isFalse,
      );
    });

    test('upload body carries the §6 envelope', () {
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: const WrappedRawYearData(),
        computedAt: DateTime(2026, 12, 31, 12),
      );
      final body = p.toUploadJson();
      expect(body['year'], 2026);
      // No data read → no window claim at all (C-A2: never an
      // unconditional full-year window).
      expect(body['sourceWindowStart'], isNull);
      expect(body['sourceWindowEnd'], isNull);
      expect(body['computedAt'],
          DateTime(2026, 12, 31, 12).millisecondsSinceEpoch);
    });

    test('source window is the ACTUAL data span, never the full '
        'year (C-A2 / B-5)', () {
      // Partial-window fake: every section's data lives in a
      // two-day November span — the claimed window must be that
      // span so the server's ≥90% coverage gate can do its job.
      final raw = WrappedRawYearData(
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
              startMs: _ms(2026, 11, 5, 8), endMs: _ms(2026, 11, 5, 9)),
        ],
        hourlyHr: [
          WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 6, 9), maxBpm: 150),
          // A failed (0) read carries no data — its day must not
          // extend the window.
          WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 9, 9), maxBpm: 0),
        ],
      );
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: raw,
        computedAt: DateTime(2026, 12, 31),
      );
      expect(p.sourceWindowStart, '2026-11-05');
      expect(p.sourceWindowEnd, '2026-11-06');
      final body = p.toUploadJson();
      expect(body['sourceWindowStart'], '2026-11-05');
      expect(body['sourceWindowEnd'], '2026-11-06');
    });

    test('upload payload matches the pinned contract fixture '
        'KEY BY KEY (F-A2)', () {
      // Fixture source: test/fixtures/
      // wrapped_device_aggregate_contract.json — the Dart copy of
      // the package-dir pin
      // ~/workspace/build-tabs-wrapped/CONTRACT-device-aggregate.json
      // (server lane). Ground truth for every key is the server
      // validator in wt-server src/routes/sync.js
      // (POST /wrapped-device-aggregates): flat heartCoverage
      // {date: hours 0–24}, sleep/workouts sections, top-level
      // window fields.
      final fixture = jsonDecode(
        File('test/fixtures/wrapped_device_aggregate_contract.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;

      final raw = WrappedRawYearData(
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
              startMs: _ms(2026, 11, 5, 8), endMs: _ms(2026, 11, 5, 9)),
        ],
        exerciseComplete: true,
        distanceMeters: 42195,
        hourlyHr: [
          WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 9), maxBpm: 199),
          WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 10), maxBpm: 101),
          WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 6, 9), maxBpm: 150),
        ],
      );
      final p = computeWrappedDeviceAggregates(
        year: 2026,
        raw: raw,
        computedAt: DateTime(2026, 12, 31, 12),
      );
      final encoded =
          WrappedDeviceAggregateSync.debugEncodeUpload(p);
      final body = jsonDecode(encoded) as Map<String, dynamic>;

      // computedAt is a wall-clock stamp: type-checked, not
      // value-matched against the fixture's placeholder.
      expect(body['computedAt'], isA<int>());
      final bodyNoStamp = {...body}..remove('computedAt');
      final fixtureNoStamp = {...fixture}..remove('computedAt');
      expect(bodyNoStamp, fixtureNoStamp);

      // The F-A2 regression shape must never come back: no nested
      // coverage object, no coveredDays list anywhere in the body.
      expect(encoded.contains('flaggedHoursByDay'), isFalse);
      expect(encoded.contains('coveredDays'), isFalse);

      // Server-validator discipline (J-8): heartCoverage is a
      // flat map, every key a yyyy-MM-dd date, every value an
      // integer hour count in 0–24.
      final coverage = body['payload']['heartCoverage'];
      expect(coverage, isA<Map<String, dynamic>>());
      final dateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
      for (final entry in (coverage as Map<String, dynamic>).entries) {
        expect(dateRe.hasMatch(entry.key), isTrue,
            reason: 'coverage key ${entry.key} is not a date');
        expect(entry.value, isA<int>());
        expect(entry.value as int, inInclusiveRange(0, 24));
      }
    });
  });

  group('WrappedDeviceAggregateSync (throttle + silence)', () {
    late List<http.Request> requests;
    late Map<String, String> mem;

    TabsBackend backend() {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@x.com';
      return TabsBackend(
        sessionStore: session,
        client: MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 200);
        }),
      );
    }

    setUp(() {
      requests = [];
      mem = {};
    });

    WrappedDeviceAggregateSync sync(WrappedHcSource source,
            {DateTime Function()? now}) =>
        WrappedDeviceAggregateSync(
          backendFactory: backend,
          source: source,
          now: now ?? () => DateTime(2026, 12, 30, 10),
          read: (k) async => mem[k],
          write: (k, v) async => mem[k] = v,
          ownerEmailReader: () async => 'a@x.com',
        );

    test('uploads once per day; a same-day second call is a no-op',
        () async {
      final source = _FakeSource(WrappedRawYearData(hourlyHr: [
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 9), maxBpm: 150),
      ]));
      final s = sync(source);
      expect(await s.maybeUpload(ownerEmail: 'a@x.com', year: 2026), isTrue);
      expect(requests, hasLength(1));
      expect(requests.single.url.path,
          '/api/sync/wrapped-device-aggregates');
      expect(await s.maybeUpload(ownerEmail: 'a@x.com', year: 2026), isFalse);
      expect(source.reads, 1);
      expect(requests, hasLength(1));
    });

    test('force bypasses the daily throttle (dev flow)', () async {
      final source = _FakeSource(WrappedRawYearData(hourlyHr: [
        WrappedRawHourlyHr(hourStartMs: _ms(2026, 11, 5, 9), maxBpm: 150),
      ]));
      final s = sync(source);
      expect(await s.maybeUpload(ownerEmail: 'a@x.com', year: 2026), isTrue);
      expect(
        await s.maybeUpload(ownerEmail: 'a@x.com', year: 2026, force: true),
        isTrue,
      );
      expect(requests, hasLength(2));
    });

    test('a dead channel is silent: no upload, no throw', () async {
      final s = sync(_ThrowingSource());
      expect(await s.maybeUpload(ownerEmail: 'a@x.com', year: 2026), isFalse);
      expect(requests, isEmpty);
    });

    test('no HC data at all: nothing uploads (absence degrades)', () async {
      final s = sync(_FakeSource(const WrappedRawYearData()));
      expect(await s.maybeUpload(ownerEmail: 'a@x.com', year: 2026), isFalse);
      expect(requests, isEmpty);
    });
  });
}
