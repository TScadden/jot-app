import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

/// Stage 1 (fail-first) unit tests for [mergeRunsList] and the Runs Auto
/// merge rules (type filter, entryId dedup, window + type-class dedup,
/// tombstone exclusion, and cross-source descending sort).

final _baseMs = DateTime.parse('2026-11-20T14:00:00Z').millisecondsSinceEpoch;
const _min = 60 * 1000;

RunRecord _runRecord({
  required String id,
  required int startMs,
  int durationMin = 30,
  String? sportLabel = 'Running',
  String? entryId,
  RunEntryLinkState? entryLinkState = RunEntryLinkState.linked,
}) =>
    RunRecord(
      id: id,
      sourceFormat: 'gpx',
      sourceFileName: '$id.gpx',
      fileSha256: 'sha-$id',
      fingerprint: 'fp-$id',
      title: 'Run $id',
      sportLabel: sportLabel,
      startMs: startMs,
      endMs: startMs + durationMin * _min,
      elapsedSec: durationMin * 60,
      movingSec: durationMin * 60,
      distanceMeters: 5000,
      paceSecPerMile: 540,
      avgHrBpm: 150,
      maxHrBpm: 175,
      calories: 320,
      elevationGainM: 25,
      hrSeries: const [],
      entryId: entryId,
      entryLinkState: entryLinkState,
      importedAtMs: startMs + durationMin * _min,
    );

WorkoutLink _liveLink(
  String entryId, {
  WorkoutLinkState state = WorkoutLinkState.linked,
  WorkoutLinkOrigin origin = WorkoutLinkOrigin.synced,
  String? hcId,
}) =>
    WorkoutLink(
      state: state,
      entryId: entryId,
      origin: origin,
      hcId: hcId,
    );

WorkoutSessionSummary _summary({
  required int exerciseType,
  required int startMs,
  int durationMin = 30,
  String? title,
  int? kcalActive,
  int? kcalTotal,
  int? hrAvg,
  int? hrMax,
  required String entryId,
  WorkoutLinkOrigin origin = WorkoutLinkOrigin.synced,
}) =>
    WorkoutSessionSummary(
      exerciseType: exerciseType,
      startMs: startMs,
      endMs: startMs + durationMin * _min,
      title: title,
      kcalActive: kcalActive,
      kcalTotal: kcalTotal,
      hrAvg: hrAvg,
      hrMax: hrMax,
      entryId: entryId,
      origin: origin,
    );

void main() {
  group('mergeRunsList', () {
    test('two close but non-overlapping runs remain distinct', () {
      final record = _runRecord(id: 'first', startMs: _baseMs, durationMin: 30);
      final second = _summary(exerciseType: 56, startMs: _baseMs + 31 * _min,
        durationMin: 30, entryId: 'second');
      final rows = mergeRunsList(records: [record],
        links: {'second': _liveLink('second')}, summaries: {'second': second});
      expect(rows, hasLength(2));
    });
    test('t1: linked type-56 summary with enrichment yields one AutoRunsRow '
        'carrying exact fixture values', () {
      const key = 'hc:run-1';
      final summary = _summary(
        exerciseType: 56,
        startMs: _baseMs,
        durationMin: 35,
        title: 'Morning Run',
        kcalActive: 412,
        kcalTotal: 460,
        hrAvg: 154,
        hrMax: 181,
        entryId: 'e-run-1',
        origin: WorkoutLinkOrigin.synced,
      );
      final link = _liveLink('e-run-1', hcId: 'run-1');

      final rows = mergeRunsList(
        records: const [],
        links: {key: link},
        summaries: {key: summary},
      );

      expect(rows, hasLength(1));
      expect(rows.single, isA<AutoRunsRow>());
      final row = rows.single as AutoRunsRow;
      expect(row.dedupKey, key);
      expect(row.startMs, _baseMs);
      expect(row.link, link);
      expect(row.summary.exerciseType, 56);
      expect(row.summary.startMs, _baseMs);
      expect(row.summary.endMs, _baseMs + 35 * _min);
      expect(row.summary.title, 'Morning Run');
      expect(row.summary.kcalActive, 412);
      expect(row.summary.kcalTotal, 460);
      expect(row.summary.hrAvg, 154);
      expect(row.summary.hrMax, 181);
      expect(row.summary.entryId, 'e-run-1');
      expect(row.summary.origin, WorkoutLinkOrigin.synced);
    });

    test('t2: linked type-79 and type-57 summaries yield auto rows with '
        'expected exercise type labels', () {
      expect(workoutExerciseTypeLabel(79), 'Walking');
      expect(workoutExerciseTypeLabel(57), 'Treadmill Running');

      final walk = _summary(
        exerciseType: 79,
        startMs: _baseMs,
        entryId: 'e-walk',
      );
      final treadmill = _summary(
        exerciseType: 57,
        startMs: _baseMs + 60 * _min,
        entryId: 'e-treadmill',
      );

      final rows = mergeRunsList(
        records: const [],
        links: {
          'hc:walk': _liveLink('e-walk', hcId: 'walk'),
          'hc:treadmill': _liveLink('e-treadmill', hcId: 'treadmill'),
        },
        summaries: {
          'hc:walk': walk,
          'hc:treadmill': treadmill,
        },
      );

      expect(rows, hasLength(2));
      expect(rows.every((r) => r is AutoRunsRow), isTrue);
      final types = rows.map((r) => (r as AutoRunsRow).summary.exerciseType);
      expect(types, [57, 79]);
    });

    test('t3: linked type-8 (Cycling) and type-70 (Strength Training) '
        'summaries yield zero rows', () {
      final cycling = _summary(
        exerciseType: 8,
        startMs: _baseMs,
        entryId: 'e-cycle',
      );
      final strength = _summary(
        exerciseType: 70,
        startMs: _baseMs + 60 * _min,
        entryId: 'e-strength',
      );

      final rows = mergeRunsList(
        records: const [],
        links: {
          'hc:cycle': _liveLink('e-cycle', hcId: 'cycle'),
          'hc:strength': _liveLink('e-strength', hcId: 'strength'),
        },
        summaries: {
          'hc:cycle': cycling,
          'hc:strength': strength,
        },
      );

      expect(rows, isEmpty);
    });

    test('t4: summary and RunRecord sharing entryId e1 yield exactly one '
        'FileRunsRow', () {
      final record = _runRecord(
        id: 'rec-1',
        startMs: _baseMs,
        entryId: 'e1',
      );
      // Place summary on a different day so suppression is proved to be
      // driven by the shared entryId rather than window overlap.
      final summary = _summary(
        exerciseType: 56,
        startMs: _baseMs + 24 * 60 * _min,
        entryId: 'e1',
      );

      final rows = mergeRunsList(
        records: [record],
        links: {'hc:shared': _liveLink('e1', hcId: 'shared')},
        summaries: {'hc:shared': summary},
      );

      expect(rows, hasLength(1));
      expect(rows.single, isA<FileRunsRow>());
      expect((rows.single as FileRunsRow).record.id, 'rec-1');
    });

    test('t5: overlapping window suppresses auto row; summary starting 11 min '
        'after record endMs is not suppressed', () {
      // Record starts at T+5min and ends at T+30min (25 min duration).
      final record = _runRecord(
        id: 'rec-window',
        startMs: _baseMs + 5 * _min,
        durationMin: 25,
        sportLabel: 'Running',
        entryId: 'file-e1',
      );
      expect(record.endMs, _baseMs + 30 * _min);

      // Overlapping summary [T, T+30min] with a different entryId.
      final overlapping = _summary(
        exerciseType: 56,
        startMs: _baseMs,
        durationMin: 30,
        entryId: 'hc-overlap',
      );

      final suppressedRows = mergeRunsList(
        records: [record],
        links: {'hc:overlap': _liveLink('hc-overlap', hcId: 'overlap')},
        summaries: {'hc:overlap': overlapping},
      );
      expect(suppressedRows, hasLength(1));
      expect(suppressedRows.single, isA<FileRunsRow>());
      expect((suppressedRows.single as FileRunsRow).record.id, 'rec-window');

      // Non-overlapping summary starting 11 min after record.endMs
      // (T+41min, duration 20 min → [T+41min, T+61min]).
      final later = _summary(
        exerciseType: 56,
        startMs: _baseMs + 41 * _min,
        durationMin: 20,
        entryId: 'hc-later',
      );

      final combinedRows = mergeRunsList(
        records: [record],
        links: {
          'hc:overlap': _liveLink('hc-overlap', hcId: 'overlap'),
          'hc:later': _liveLink('hc-later', hcId: 'later'),
        },
        summaries: {
          'hc:overlap': overlapping,
          'hc:later': later,
        },
      );
      expect(combinedRows, hasLength(2));
      expect(combinedRows[0], isA<AutoRunsRow>());
      expect((combinedRows[0] as AutoRunsRow).dedupKey, 'hc:later');
      expect(combinedRows[1], isA<FileRunsRow>());
      expect((combinedRows[1] as FileRunsRow).record.id, 'rec-window');
    });

    test('t6: tombstoned WorkoutLink with summary present yields zero rows',
        () {
      final summary = _summary(
        exerciseType: 56,
        startMs: _baseMs,
        entryId: 'e-deleted',
      );

      final rows = mergeRunsList(
        records: const [],
        links: {
          'hc:deleted': const WorkoutLink(state: WorkoutLinkState.tombstoned),
        },
        summaries: {'hc:deleted': summary},
      );

      expect(rows, isEmpty);
    });

    test('t7: interleaved file records and auto summaries sort by startMs '
        'descending across sources', () {
      const hour = 60 * _min;
      final fileOld = _runRecord(
        id: 'file-old',
        startMs: _baseMs + 1 * hour,
        entryId: 'e-f1',
      );
      final autoMid = _summary(
        exerciseType: 79,
        startMs: _baseMs + 3 * hour,
        entryId: 'e-a1',
      );
      final fileNew = _runRecord(
        id: 'file-new',
        startMs: _baseMs + 5 * hour,
        entryId: 'e-f2',
      );
      final autoNewest = _summary(
        exerciseType: 56,
        startMs: _baseMs + 7 * hour,
        entryId: 'e-a2',
      );

      final rows = mergeRunsList(
        records: [fileOld, fileNew],
        links: {
          'hc:mid': _liveLink('e-a1', hcId: 'mid'),
          'hc:newest': _liveLink('e-a2', hcId: 'newest'),
        },
        summaries: {
          'hc:mid': autoMid,
          'hc:newest': autoNewest,
        },
      );

      expect(rows, hasLength(4));
      expect(rows.map((r) => r.startMs).toList(), [
        _baseMs + 7 * hour,
        _baseMs + 5 * hour,
        _baseMs + 3 * hour,
        _baseMs + 1 * hour,
      ]);
      expect(rows[0], isA<AutoRunsRow>());
      expect(rows[1], isA<FileRunsRow>());
      expect(rows[2], isA<AutoRunsRow>());
      expect(rows[3], isA<FileRunsRow>());
    });
  });
}
