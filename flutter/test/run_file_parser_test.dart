import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fit_tool/fit_tool.dart' as fit;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_parser.dart';

/// Runs tool parser pins (SPEC.md / RECON §6 fixtures): GPX/TCX
/// values are hand-verifiable from the fixture files; malformed
/// input never throws, FIT is CRC-checked, and the cross-format pair shares one
/// fingerprint (dedupe tier 2).

Future<List<int>> _fixture(String name) =>
    File('test/fixtures/runs/$name').readAsBytes();

ParsedRun _ok(RunParseResult r) {
  expect(r, isA<RunParseSuccess>());
  return (r as RunParseSuccess).run;
}

void main() {
  group('GPX', () {
    test('route stays segmented and can be explicitly stripped', () async {
      final run = _ok(await parseRunFileInBackground(
        bytes: await _fixture('run_hr.gpx'),
        fileName: 'run_hr.gpx',
      ));
      expect(run.routeSegments.map((segment) => segment.length), [3, 2]);
      final stripped = run.withoutRoute();
      expect(stripped.routeSegments, isEmpty);
      expect(stripped.distanceMeters, run.distanceMeters);
      expect(stripped.fingerprint, run.fingerprint);
    });

    test('route bounds are enforced and retain both endpoints', () {
      final compact = compactRunRoute([
        List.generate(1000, (i) => RunRoutePoint(latitude: 42 + i / 10000, longitude: 14)),
      ]);
      expect(compact.single.length, kRunRoutePointCap);
      expect(compact.single.first.latitude, 42);
      expect(compact.single.last.latitude, closeTo(42.0999, 0.00001));
      expect(const RunRoutePoint(latitude: 91, longitude: 14).isValid, isFalse);
      expect(const RunRoutePoint(latitude: 42, longitude: double.nan).isValid, isFalse);
    });

    test('multiple tracks fail clearly instead of becoming one fake run', () {
      final result = parseRunFile(
        bytes: utf8.encode('<gpx><trk/><trk/></gpx>'),
        fileName: 'multi.gpx',
      ) as RunParseFailure;
      expect(result.code, RunParseFailureCode.multipleActivities);
    });

    test('run_basic.gpx: haversine distance, elapsed, moving, gain',
        () async {
      final run = _ok(parseRunFile(
        bytes: await _fixture('run_basic.gpx'),
        fileName: 'run_basic.gpx',
      ));
      expect(run.format, RunFileFormat.gpx);
      expect(run.title, 'Morning Run');
      expect(run.sportLabel, 'Running');
      expect(run.typeLabel, 'Running');
      // 9 steps of 0.001 deg latitude = 9 x 111.1949 m.
      expect(run.distanceMeters, closeTo(1000.75, 1.5));
      expect(run.elapsedSec, 540);
      expect(run.durationMinutes, 9);
      // Every interval moves at ~1.85 m/s: all 540 s are moving.
      expect(run.movingSec, 540);
      // 9 positive ele deltas of 10 m.
      expect(run.elevationGainM, closeTo(90, 0.001));
      expect(run.hrSeries, isEmpty);
      expect(run.avgHrBpm, isNull);
      expect(run.maxHrBpm, isNull);
      expect(run.calories, isNull);
      expect(run.startMs,
          DateTime.parse('2026-11-20T14:00:00Z').millisecondsSinceEpoch);
      expect(run.endMs,
          DateTime.parse('2026-11-20T14:09:00Z').millisecondsSinceEpoch);
      expect(run.paceSecPerMile, isNotNull);
    });

    test('run_hr.gpx: gpxtpx HR, hr=0 dropped, segments are one run',
        () async {
      final run = _ok(parseRunFile(
        bytes: await _fixture('run_hr.gpx'),
        fileName: 'run_hr.gpx',
      ));
      // The hr=0 point is a failed read and never stored.
      expect(run.hrSeries.map((s) => s.bpm), [140, 150, 160, 155]);
      expect(run.hrSeries.any((s) => s.bpm <= 0), isFalse);
      expect(run.avgHrBpm, 151); // (140+150+160+155)/4 = 151.25 -> 151
      expect(run.maxHrBpm, 160);
      // Multi-segment = one run: first point 15:00, last 15:06.
      expect(run.elapsedSec, 360);
      // Distance counts within segments only: 2 + 1 steps.
      expect(run.distanceMeters, closeTo(333.58, 1.0));
    });

    test('run_no_hr.gpx: stats without HR, empty series', () async {
      final run = _ok(parseRunFile(
        bytes: await _fixture('run_no_hr.gpx'),
        fileName: 'run_no_hr.gpx',
      ));
      expect(run.distanceMeters, closeTo(222.39, 1.0));
      expect(run.elapsedSec, 120);
      expect(run.hrSeries, isEmpty);
      expect(run.avgHrBpm, isNull);
      expect(run.maxHrBpm, isNull);
      expect(run.elevationGainM, isNull);
    });

    test('basename only: a path-carrying name is stripped', () async {
      final run = _ok(parseRunFile(
        bytes: await _fixture('run_basic.gpx'),
        fileName: '/storage/emulated/0/Download/run_basic.gpx',
      ));
      expect(run.fileName, 'run_basic.gpx');
    });
  });

  group('TCX', () {
    test('elapsed spans a pause, not just the lap timer total', () async {
      final source = utf8.decode(await _fixture('run_treadmill.tcx'));
      final run = _ok(parseRunFile(
        bytes: utf8.encode(source.replaceAll('T12:20:00Z', 'T12:25:00Z')),
        fileName: 'paused.tcx',
      ));
      expect(run.elapsedSec, 1500);
      expect(run.movingSec, 1200);
      expect(run.elapsedEstimated, isFalse);
      expect(run.routeSegments, isEmpty);
    });

    test('multiple activities are not silently dropped', () {
      final result = parseRunFile(
        bytes: utf8.encode('<TrainingCenterDatabase><Activities>'
            '<Activity Sport="Running"/><Activity Sport="Biking"/>'
            '</Activities></TrainingCenterDatabase>'),
        fileName: 'multi.tcx',
      ) as RunParseFailure;
      expect(result.code, RunParseFailureCode.multipleActivities);
    });

    test('run_basic.tcx: lap aggregates are authoritative', () async {
      final run = _ok(parseRunFile(
        bytes: await _fixture('run_basic.tcx'),
        fileName: 'run_basic.tcx',
      ));
      expect(run.format, RunFileFormat.tcx);
      expect(run.sportLabel, 'Running');
      // Lap sum 2500 + 2600 wins over the trackpoint maximum
      // (5000) and over position haversine.
      expect(run.distanceMeters, 5100);
      expect(run.elapsedSec, 1800);
      expect(run.calories, 305); // 150 + 155, file-only
      // Time-weighted lap averages: (145*900 + 155*900) / 1800.
      expect(run.avgHrBpm, 150);
      expect(run.maxHrBpm, 175);
      // HR series from trackpoints.
      expect(run.hrSeries.map((s) => s.bpm), [140, 150, 145, 160, 170]);
      // Altitude deltas: 4 x +10 m.
      expect(run.elevationGainM, closeTo(40, 0.001));
      expect(run.movingSec, 1800);
    });

    test('run_treadmill.tcx: distance never depends on Position',
        () async {
      final run = _ok(parseRunFile(
        bytes: await _fixture('run_treadmill.tcx'),
        fileName: 'run_treadmill.tcx',
      ));
      expect(run.distanceMeters, 3000);
      expect(run.elapsedSec, 1200);
      expect(run.calories, 200);
      expect(run.avgHrBpm, 130);
      expect(run.maxHrBpm, 145);
      expect(run.elevationGainM, isNull); // no altitude in file
      expect(run.hrSeries.map((s) => s.bpm), [120, 130, 140, 135]);
    });
  });

  group('failures never throw', () {
    test('truncated TCX is malformed with Juno D3 copy', () async {
      final r = parseRunFile(
        bytes: await _fixture('run_malformed.tcx'),
        fileName: 'run_malformed.tcx',
      );
      expect(r, isA<RunParseFailure>());
      final f = r as RunParseFailure;
      expect(f.code, RunParseFailureCode.malformed);
      expect(f.title, "Couldn't import this file");
      expect(
        f.body,
        "This file couldn't be read as a GPX, TCX or FIT run. It may be damaged or in a different format. No run was imported and no History entry was added.",
      );
    });

    test('non-XML bytes named .gpx are malformed, not a throw', () {
      final r = parseRunFile(
        bytes: utf8.encode('this is not xml at all'),
        fileName: 'broken.gpx',
      );
      expect(r, isA<RunParseFailure>());
      expect((r as RunParseFailure).code, RunParseFailureCode.malformed);
    });

    test('empty bytes are a failure, not a throw', () {
      final r = parseRunFile(bytes: const [], fileName: 'empty.gpx');
      expect(r, isA<RunParseFailure>());
    });

    test('partial FIT header and wrong extension are malformed', () {
      final bytes = Uint8List.fromList([
        14, 32, 0, 0, 0, 0, 0, 0, 0x2E, 0x46, 0x49, 0x54, 0, 0,
        ...List.filled(64, 0),
      ]);
      for (final payload in [bytes, utf8.encode('garbage')]) {
        final result = parseRunFile(bytes: payload, fileName: 'broken.fit');
        expect((result as RunParseFailure).code, RunParseFailureCode.malformed);
      }
    });

    test('an unrelated text file is unsupported', () {
      final r = parseRunFile(
        bytes: utf8.encode('hello world'),
        fileName: 'notes.txt',
      );
      expect((r as RunParseFailure).code, RunParseFailureCode.unsupported);
    });

    test('over the 25 MB cap is a failure, re-checked in parser', () {
      final big = Uint8List(kRunFileMaxBytes + 1);
      final r = parseRunFile(bytes: big, fileName: 'big.gpx');
      expect(r, isA<RunParseFailure>());
      expect((r as RunParseFailure).code, RunParseFailureCode.tooLarge);
    });
  });

  group('FIT activity', () {
    Uint8List fixture({bool multiple = false, bool course = false}) {
      final start = DateTime.utc(2026, 4, 1, 14).millisecondsSinceEpoch;
      final builder = fit.FitFileBuilder();
      builder.add(fit.FileIdMessage()
        ..type = course ? fit.FileType.course : fit.FileType.activity
        ..timeCreated = start);
      builder.add(fit.RecordMessage(localId: 1)
        ..timestamp = start
        ..positionLat = 32.2
        ..positionLong = -111.1
        ..distance = 0
        ..heartRate = 120);
      builder.add(fit.RecordMessage(localId: 1)
        ..timestamp = start + 60000
        ..positionLat = 32.201
        ..positionLong = -111.1
        ..distance = 150
        ..heartRate = 140);
      for (var i = 0; i < (multiple ? 2 : 1); i++) {
        builder.add(fit.SessionMessage(localId: 2)
          ..timestamp = start + 90000
          ..startTime = start
          ..sport = fit.Sport.running
          ..totalElapsedTime = 90
          ..totalTimerTime = 60
          ..totalDistance = 150
          ..totalAscent = 10
          ..avgHeartRate = 130
          ..maxHeartRate = 140
          ..totalCalories = 25);
      }
      return builder.build().toBytes();
    }

    test('decodes real binary, keeps recorded timer distinct from moving',
        () async {
      final run = _ok(await parseRunFileInBackground(
        bytes: fixture(),
        fileName: 'run.fit',
      ));
      expect(run.format, RunFileFormat.fit);
      expect(run.sportLabel, 'Running');
      expect(run.elapsedSec, 90);
      expect(run.timerSec, 60);
      expect(run.movingSec, isNull);
      expect(run.distanceMeters, 150);
      expect(run.avgHrBpm, 130);
      expect(run.maxHrBpm, 140);
      expect(run.calories, 25);
      expect(run.elevationGainM, 10);
      expect(run.routeSegments.single.last.latitude, closeTo(32.201, 0.00001));
    });

    test('bad CRC, multiple sessions and courses cannot yield a fake run', () {
      final corrupt = fixture();
      corrupt[corrupt.length - 1] ^= 1;
      final cases = [
        (corrupt, RunParseFailureCode.malformed),
        (fixture(multiple: true), RunParseFailureCode.multipleActivities),
        (fixture(course: true), RunParseFailureCode.unsupported),
      ];
      for (final (bytes, code) in cases) {
        final result = parseRunFile(bytes: bytes, fileName: 'not-run.fit');
        expect((result as RunParseFailure).code, code);
      }
    });
  });

  group('dedupe keys', () {
    test('GPX/TCX duplicate pair shares one fingerprint', () async {
      final gpx = _ok(parseRunFile(
        bytes: await _fixture('dup_run.gpx'),
        fileName: 'dup_run.gpx',
      ));
      final tcx = _ok(parseRunFile(
        bytes: await _fixture('dup_run.tcx'),
        fileName: 'dup_run.tcx',
      ));
      expect(gpx.startMs, tcx.startMs);
      expect(gpx.elapsedSec, 1800);
      expect(tcx.elapsedSec, 1800);
      expect(gpx.distanceMeters.round(), 5000);
      expect(tcx.distanceMeters, 5000);
      // Tier 2 fires cross-format; tier 1 does not.
      expect(gpx.fingerprint, tcx.fingerprint);
      expect(gpx.fileSha256, isNot(tcx.fileSha256));
    });

    test('same file re-parsed: identical sha and fingerprint', () async {
      final bytes = await _fixture('run_basic.gpx');
      final a = _ok(parseRunFile(bytes: bytes, fileName: 'run_basic.gpx'));
      final b = _ok(parseRunFile(bytes: bytes, fileName: 'run_basic.gpx'));
      expect(a.fileSha256, b.fileSha256);
      expect(a.fingerprint, b.fingerprint);
      expect(a.fileSha256.length, 64);
    });
  });

  group('HR series cap', () {
    test('a dense series is downsampled to at most 512 points', () {
      final start = DateTime.parse('2026-11-20T14:00:00Z');
      final buf = StringBuffer(
          '<?xml version="1.0"?><gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1"><trk><trkseg>');
      for (var i = 0; i < 2000; i++) {
        final t = start.add(Duration(seconds: i)).toIso8601String();
        buf.write(
            '<trkpt lat="40.0" lon="-111.0"><time>$t</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>${100 + (i % 80)}</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>');
      }
      buf.write('</trkseg></trk></gpx>');
      final run = _ok(parseRunFile(
        bytes: utf8.encode(buf.toString()),
        fileName: 'dense.gpx',
      ));
      expect(run.hrSeries.length, lessThanOrEqualTo(512));
      expect(run.hrSeries.any((s) => s.bpm <= 0), isFalse);
      // The peak survives the downsample exactly (Heart contract).
      expect(run.maxHrBpm, 179);
      expect(run.hrSeries.map((s) => s.bpm).reduce((a, b) => a > b ? a : b),
          179);
    });
  });

  group('formatting', () {
    test('distance / pace / duration forms', () {
      expect(formatRunDistance(8046.72), '5.00 mi');
      expect(formatRunDistance(1000), '0.62 mi');
      expect(formatRunPace(564), '9:24/mi');
      expect(formatRunPace(605), '10:05/mi');
      expect(formatRunDuration(2525), '42:05');
      expect(formatRunDuration(3723), '1:02:03');
      expect(formatRunDuration(540), '9:00');
    });
  });
}
