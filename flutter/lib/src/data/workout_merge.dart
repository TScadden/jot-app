/// Workout dedup (Dec 8, 2026) — the Push-Up View × Health
/// Connect merge: pure gates + the combined display line.
///
/// A Push-Up View session and a Health Connect exercise session
/// that are the SAME workout present and count as ONE entry:
/// the Push-Up entry, adopted by the session's link in
/// [WorkoutSyncStore] (the reconciliation lives in workout
/// sync; this file holds the matcher's pure pieces and the
/// History composition so both are testable without the
/// service).
///
/// The founder's shape: Tabs contributes what it knows
/// (push-ups, reps, sets), Health Connect contributes what it
/// knows (how long) — "15 push ups · 20m". Neither source's
/// stored data is ever rewritten by the merge; the combined
/// line is composed at display time from the entry's payload
/// and the link's recorded session facts, and an un-merged
/// entry renders exactly as it did before.
library;

import 'package:tabs_lab/src/data/push_up_session.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

/// The Health Connect exercise types a push-up session can
/// plausibly be recognized as (raw `EXERCISE_TYPE_*` ints —
/// the label table lives in health_connect_service.dart):
/// 0 other/Workout, 13 Calisthenics, 70 Strength Training,
/// 81 Weightlifting. Every other type — Walking (79), Running
/// (56), Cycling (8), … — is a different workout and NEVER
/// merges with a Push-Up entry, however the windows sit.
const Set<int> kPushUpMergeExerciseTypes = {0, 13, 70, 81};

/// True when an HC session of [exerciseType] can be the same
/// workout as a Push-Up View session.
bool pushUpMergeTypeCompatible(int exerciseType) =>
    kPushUpMergeExerciseTypes.contains(exerciseType);

/// Strict window overlap: the two windows share at least one
/// instant. Windows that merely touch at an endpoint do NOT
/// overlap — a session that starts the moment the Push-Up
/// timer stopped is the next workout, not this one.
bool pushUpWindowsOverlap(int aStartMs, int aEndMs, int bStartMs, int bEndMs) =>
    aStartMs < bEndMs && aEndMs > bStartMs;

/// The Push-Up session's own window from its entry: the entry
/// timestamp is the session start (Push-Up ACCEPTANCE D3) and
/// the payload's `seconds` is the timer-measured length.
/// Null when the entry is not a Push-Up session entry.
({int startMs, int endMs})? pushUpEntryWindow(QuickLogEntry entry) {
  final payload = PushUpSessionPayload.tryParse(entry.manualText);
  if (payload == null) return null;
  return (
    startMs: entry.timestamp,
    endMs: entry.timestamp + payload.seconds * 1000,
  );
}

/// The combined History body for a merged Push-Up entry, or
/// null when the entry is not merged (not a Push-Up entry, or
/// no live adopted link carrying session facts).
///
/// Composition (no new copy — the two already-ruled shapes):
/// the reps/sets parts are byte-identical to
/// [PushUpViewStrings.savedEntryBody]'s parts, and the
/// duration part is the synced-workout `{n} min` shape over
/// the HC window's wall-clock minutes — Health Connect's
/// duration REPLACES the Tabs timer duration in the
/// displayed line only; the stored body keeps the timer
/// value. Tap-mode entries keep their ruled suffix. When
/// several adopted links carry facts (a split session), the
/// duration spans the union window: earliest start to
/// latest end.
String? mergedPushUpBody(QuickLogEntry entry, List<WorkoutSessionSummary> summaries) {
  if (!isPushUpSessionEntry(entry)) return null;
  final payload = PushUpSessionPayload.tryParse(entry.manualText);
  if (payload == null) return null;
  int? startMs;
  int? endMs;
  for (final summary in summaries) {
    if (summary.entryId != entry.id ||
        summary.origin != WorkoutLinkOrigin.manual ||
        !pushUpMergeTypeCompatible(summary.exerciseType)) {
      continue;
    }
    final s = summary.startMs;
    final e = summary.endMs;
    if (e <= s) continue;
    if (startMs == null || s < startMs) startMs = s;
    if (endMs == null || e > endMs) endMs = e;
  }
  if (startMs == null || endMs == null) return null;
  final minutes = ((endMs - startMs) / 60000).round();
  if (minutes <= 0) return null;
  final repsPart = payload.reps == 1 ? '1 push-up' : '${payload.reps} push-ups';
  final setCount = payload.sets.length;
  final setsPart = setCount == 1 ? '1 set' : '$setCount sets';
  final base = '$repsPart · $setsPart · $minutes min';
  return payload.mode == PushUpSessionMode.tap ? '$base · Tap mode' : base;
}
