import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/runs_list_merge.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/runs_dashboard.dart';

AutoRunsRow _run({required String id, required int type, required DateTime when,
  required int seconds, double? distance}) => AutoRunsRow(
    dedupKey: id,
    summary: WorkoutSessionSummary(exerciseType: type,
      startMs: when.millisecondsSinceEpoch,
      endMs: when.millisecondsSinceEpoch + seconds * 1000,
      distanceMeters: distance, entryId: id, origin: WorkoutLinkOrigin.synced),
    link: WorkoutLink(state: WorkoutLinkState.linked, entryId: id),
  );

void main() {
  test('weekly dashboard excludes walks and old runs, distinguishes missing distance', () {
    final now = DateTime(2026, 12, 20, 19);
    final rows = [
      _run(id: 'first', type: 56, when: DateTime(2026,12,15,10), seconds: 3000, distance: 8046.72),
      _run(id: 'unknown', type: 57, when: DateTime(2026,12,18), seconds: 1500),
      _run(id: 'walk', type: 79, when: DateTime(2026,12,18), seconds: 1200, distance: 2200),
      _run(id: 'old', type: 56, when: DateTime(2026,12,13,23), seconds: 1800, distance: 3000),
    ];
    final summary = RunsWeekSummary.fromRows(rows, now);
    expect(summary.count, 2);
    expect(summary.recordedDistance, closeTo(8046.72, .01));
    expect(summary.elapsedSeconds, 4500);
    expect(summary.elapsedPace, closeTo(600, .01));
    expect(summary.partialDistance, isTrue);
    final empty = RunsWeekSummary.fromRows([], now);
    expect(empty.count, 0);
    expect(empty.recordedDistance, isNull);
    expect(empty.elapsedPace, isNull);
  });
}
