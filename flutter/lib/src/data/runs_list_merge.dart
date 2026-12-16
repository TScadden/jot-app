import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

/// Ship marker for the Runs Auto feature.
const String kRunsAutoMarker = 'runs_auto_v1';

/// Source chip label for Health Connect auto-surfaced rows.
/// PROPOSED copy — Juno rules finally before the sign.
const String kRunSourceHealthConnectChip = 'Health Connect';

/// Source chip label for file-imported run rows.
/// PROPOSED copy — Juno rules finally before the sign.
const String kRunSourceFileChip = 'File import';

/// Health Connect exercise types eligible for Runs Auto:
/// 56 (Running), 57 (Treadmill Running), 79 (Walking).
const Set<int> kRunsAutoExerciseTypes = {56, 57, 79};

/// Tier-3 overlap window grace (+/- 10 minutes) for suppressing an auto row
/// that matches an already-imported file run.
const int kRunsAutoWindowGraceMs = 600000;

/// One row in the merged Runs list (either a file-imported run or a Health
/// Connect auto-surfaced summary).
abstract class RunsListRow {
  const RunsListRow();

  int get startMs;
}

/// A file-imported run row backed by [RunRecord].
class FileRunsRow extends RunsListRow {
  final RunRecord record;

  const FileRunsRow(this.record);

  @override
  int get startMs => record.startMs;
}

/// A Health Connect auto-surfaced row backed by [WorkoutSessionSummary] and
/// its live [WorkoutLink].
class AutoRunsRow extends RunsListRow {
  final String format = kRunsAutoMarker;
  final String dedupKey;
  final WorkoutSessionSummary summary;
  final WorkoutLink link;

  const AutoRunsRow({
    required this.dedupKey,
    required this.summary,
    required this.link,
  });

  @override
  int get startMs => summary.startMs;
}

bool _isWalkRecord(RunRecord record) =>
    (record.sportLabel ?? '').toLowerCase().contains('walk');

bool _isWalkSummary(WorkoutSessionSummary summary) =>
    summary.exerciseType == 79;

/// Pure merge of file-imported [records] and Health Connect [summaries]
/// gated by [links].
///
/// Rules:
/// - One [FileRunsRow] per record in [records].
/// - One [AutoRunsRow] per entry in [summaries] where:
///   1. `summary.exerciseType` is in [kRunsAutoExerciseTypes];
///   2. `links[key]` exists and is not tombstoned;
///   3. No record has `record.entryId != null` equal to `summary.entryId`;
///   4. No record has `record.startMs` within
///      `[summary.startMs - kRunsAutoWindowGraceMs, summary.endMs + kRunsAutoWindowGraceMs]`
///      with the same type class (walk vs. run).
/// - Sorted by [RunsListRow.startMs] descending, with [FileRunsRow] before
///   [AutoRunsRow] on equal timestamps, and deterministic input order beyond.
List<RunsListRow> mergeRunsList({
  required List<RunRecord> records,
  required Map<String, WorkoutLink> links,
  required Map<String, WorkoutSessionSummary> summaries,
}) {
  final recordEntryIds = <String>{
    for (final record in records)
      if (record.entryId != null) record.entryId!,
  };

  final indexed = <(RunsListRow, int)>[];
  var order = 0;

  for (final record in records) {
    indexed.add((FileRunsRow(record), order++));
  }

  for (final entry in summaries.entries) {
    final key = entry.key;
    final summary = entry.value;
    if (!kRunsAutoExerciseTypes.contains(summary.exerciseType)) continue;

    final link = links[key];
    if (link == null || link.isTombstoned) continue;

    // Rule 1: suppress when a file run already links to the same History entry.
    if (recordEntryIds.contains(summary.entryId)) continue;

    // Rule 2: suppress when a file run of the same type class starts within
    // the summary's window plus/minus grace.
    final windowStart = summary.startMs - kRunsAutoWindowGraceMs;
    final windowEnd = summary.endMs + kRunsAutoWindowGraceMs;
    final summaryIsWalk = _isWalkSummary(summary);
    final overlapped = records.any((record) =>
        record.startMs >= windowStart &&
        record.startMs <= windowEnd &&
        _isWalkRecord(record) == summaryIsWalk);
    if (overlapped) continue;

    indexed.add((
      AutoRunsRow(dedupKey: key, summary: summary, link: link),
      order++,
    ));
  }

  indexed.sort((a, b) {
    final byStart = b.$1.startMs.compareTo(a.$1.startMs);
    if (byStart != 0) return byStart;
    final aIsFile = a.$1 is FileRunsRow;
    final bIsFile = b.$1 is FileRunsRow;
    if (aIsFile != bIsFile) return aIsFile ? -1 : 1;
    return a.$2.compareTo(b.$2);
  });

  return [for (final item in indexed) item.$1];
}
