/// Push-Up View — the saved-session record (ACCEPTANCE D3).
///
/// A finished session with ≥1 rep saves ONE normal log entry
/// through the existing LogEntryOutbox path. Identity follows
/// the water-mirror precedent: the reserved chip tag
/// ([PushUpViewStrings.chipTag]) plus a strict JSON payload in
/// `manualText` — data, never display copy. The payload's `reps`
/// is the total AS THE USER CONFIRMED IT on the Done screen
/// (the −/+ steppers adjust the total only; Juno usage
/// condition 6), while `sets` is the per-set record exactly as
/// counted — so after a correction, `reps` can differ from the
/// sum of `sets`, by the user's own reviewed choice. The entry
/// body and this payload are always built from the same session
/// values (Juno usage condition 5).
library;

import 'dart:convert';

import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';

/// How a session's reps were produced. Recorded explicitly for
/// BOTH modes in the payload (Juno §12); the History body names
/// tap mode only.
enum PushUpSessionMode { camera, tap }

/// The strict payload carried in a saved entry's `manualText`:
/// `{v:1, reps, sets:[per-set counts], seconds, mode}`. Strict
/// parse (the water-mirror discipline): a present-but-invalid
/// field corrupts the payload; nothing is coerced.
class PushUpSessionPayload {
  /// The user-confirmed total (post-correction).
  final int reps;

  /// Per-set counts exactly as counted (never stepper-adjusted).
  final List<int> sets;

  /// Session elapsed seconds, timer-measured.
  final int seconds;

  final PushUpSessionMode mode;

  const PushUpSessionPayload({
    required this.reps,
    required this.sets,
    required this.seconds,
    required this.mode,
  });

  Map<String, dynamic> toJson() => {
    'v': 1,
    'reps': reps,
    'sets': sets,
    'seconds': seconds,
    'mode': mode.name,
  };

  String encode() => jsonEncode(toJson());

  static PushUpSessionPayload? tryParse(String manualText) {
    final raw = manualText.trim();
    if (raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['v'] != 1) return null;
      final reps = decoded['reps'];
      if (reps is! int || reps < 0) return null;
      final setsRaw = decoded['sets'];
      if (setsRaw is! List || setsRaw.isEmpty) return null;
      final sets = <int>[];
      for (final s in setsRaw) {
        if (s is! int || s < 0) return null;
        sets.add(s);
      }
      final seconds = decoded['seconds'];
      if (seconds is! int || seconds < 0) return null;
      final mode = PushUpSessionMode.values.asNameMap()[decoded['mode']];
      if (mode == null) return null;
      return PushUpSessionPayload(
        reps: reps,
        sets: sets,
        seconds: seconds,
        mode: mode,
      );
    } catch (_) {
      return null;
    }
  }
}

/// True when [entry] is a Push-Up View session entry: the
/// reserved tag AND a parseable payload (the water-mirror
/// identity shape).
bool isPushUpSessionEntry(QuickLogEntry entry) {
  if (PushUpSessionPayload.tryParse(entry.manualText) == null) {
    return false;
  }
  try {
    final decoded = jsonDecode(entry.chips);
    if (decoded is List) {
      return decoded.map((c) => '$c'.trim()).contains(
        PushUpViewStrings.chipTag,
      );
    }
  } catch (_) {
    // Fall through to the comma-joined shape.
  }
  return entry.chips
      .split(',')
      .map((c) => c.trim().replaceAll('"', ''))
      .contains(PushUpViewStrings.chipTag);
}

/// Builds the exact log entry a finished session writes
/// (ACCEPTANCE D3). [timestampMs] is the session's start time —
/// when the counted work happened.
QuickLogEntry buildPushUpSessionEntry({
  required String id,
  required String categoryId,
  required PushUpSessionPayload payload,
  required int timestampMs,
}) {
  return QuickLogEntry(
    id: id,
    categoryId: categoryId,
    body: PushUpViewStrings.savedEntryBody(
      reps: payload.reps,
      setCount: payload.sets.length,
      seconds: payload.seconds,
      tapMode: payload.mode == PushUpSessionMode.tap,
    ),
    chips: jsonEncode([PushUpViewStrings.chipTag]),
    manualText: payload.encode(),
    timestamp: timestampMs,
  );
}
