import 'dart:ui' show Offset;

import 'dart:convert';

import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/workout_table.dart';
import 'package:tabs_lab/src/data/workout_zone_cache.dart';

/// Workout layer for the Body Info & Impact Map (founder direction
/// Nov 20, 2026). A workout is a normal log entry carrying the
/// `Workout` chip; everything visual is RE-DERIVED on-device from
/// the entry text via the shipped [WorkoutTable] — no server state,
/// no AI. Only `Workout`-chip entries are parsed, so symptom logs
/// ("leg pain") never light workout zones.

/// Chip marking a log entry as a Body-screen workout.
const String kWorkoutChip = 'Workout';

bool isWorkoutEntry(QuickLogEntry entry) => entry.chips
    .split(',')
    .map((c) => c.trim().toLowerCase())
    .contains(kWorkoutChip.toLowerCase());

/// Chip token marking a log entry as synced from Health Connect
/// (workout sync, Nov 27, 2026). Synced entries write the plain
/// chips form `'Workout, Health Connect'` (DESIGN §1.5 R1), so
/// this token round-trips the server inside the opaque chips
/// string — the link store (WorkoutSyncStore) is the identity of
/// record; this token is the rendering marker.
const String kSyncedWorkoutChip = 'Health Connect';

/// Chip token marking a log entry as imported from a run file
/// via the Runs tool (Nov 29, 2026; Juno JUNO-PRIVACY.md §B —
/// chips exactly `Workout, Run Import`). Provenance must be
/// truthful: an imported run never carries the `Health Connect`
/// chip, which drives "Synced from Health Connect" UI.
const String kImportedRunChip = 'Run Import';

/// Tolerant imported-run marker reader, mirroring
/// [isSyncedWorkoutEntry]: plain comma form OR JSON-array form,
/// case-insensitive either way.
bool isImportedRunEntry(QuickLogEntry entry) {
  final raw = entry.chips.trim();
  if (raw.isEmpty) return false;
  const token = kImportedRunChip;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded
          .any((c) => '$c'.trim().toLowerCase() == token.toLowerCase());
    }
  } catch (_) {
    // Not JSON — fall through to the plain comma-token match.
  }
  return raw
      .split(',')
      .map((c) => c.trim().toLowerCase())
      .contains(token.toLowerCase());
}

/// History card marker for a synced workout entry (Juno-ruled
/// final string, JUNO-STRINGS.md §1.1 — ships byte-for-byte).
const String kSyncedWorkoutCardMarker = 'Synced from Health Connect';

/// Entry-detail provenance banner for a synced workout entry
/// (Juno-ruled final string, JUNO-STRINGS.md §1.2 — the banner
/// register of the LOGGED VIA MEDICATIONS TAB slot it sits
/// beside). Provenance only: a synced entry stays editable and
/// deletable like any log entry, so this banner is never paired
/// with a locked/non-editable treatment.
const String kSyncedWorkoutDetailBanner = 'SYNCED FROM HEALTH CONNECT';

/// Tolerant synced-marker reader (DESIGN §1.5 R1): chips have two
/// live encodings in the app (plain comma-joined and JSON array),
/// so membership is checked BOTH ways — JSON-array membership
/// first when the payload parses as a list, comma-token match
/// otherwise — case-insensitive either way, in the
/// `chipsContainFeelingTag` style. A future encoding change must
/// not be able to silently unmark entries.
bool isSyncedWorkoutEntry(QuickLogEntry entry) {
  final raw = entry.chips.trim();
  if (raw.isEmpty) return false;
  const token = kSyncedWorkoutChip;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded
          .any((c) => '$c'.trim().toLowerCase() == token.toLowerCase());
    }
  } catch (_) {
    // Not JSON — fall through to the plain comma-token match.
  }
  return raw
      .split(',')
      .map((c) => c.trim().toLowerCase())
      .contains(token.toLowerCase());
}

/// The workout-entry category chain, shared by the Body screen's
/// manual workout log and WorkoutSyncService (extracted from
/// Body's `_workoutCategoryId`, DESIGN §5 — the two workout
/// writers must never drift): Exercise → Workout → the
/// `isDefault` category → the first category → literal 7.
/// Category and workout-ness are orthogonal: workout identity is
/// the chip; this is filing only.
String workoutCategoryId(List<QuickLogCategory> categories) {
  for (final wanted in const ['exercise', 'workout']) {
    for (final c in categories) {
      if (c.name.trim().toLowerCase() == wanted) return c.id;
    }
  }
  for (final c in categories) {
    if (c.isDefault) return c.id;
  }
  if (categories.isNotEmpty) return categories.first.id;
  return '7';
}

/// Display names for the canonical zone ids.
const Map<String, String> bodyZoneLabels = {
  'head': 'Head',
  'chest': 'Chest',
  'shoulder_l': 'Left Shoulder',
  'shoulder_r': 'Right Shoulder',
  'bicep_l': 'Left Bicep',
  'bicep_r': 'Right Bicep',
  'tricep_l': 'Left Tricep',
  'tricep_r': 'Right Tricep',
  'forearm_l': 'Left Forearm',
  'forearm_r': 'Right Forearm',
  'core': 'Core',
  'traps': 'Traps',
  'back': 'Back',
  'glutes': 'Glutes',
  'quad_l': 'Left Quad',
  'quad_r': 'Right Quad',
  'hamstring_l': 'Left Hamstring',
  'hamstring_r': 'Right Hamstring',
  'calf_l': 'Left Calf',
  'calf_r': 'Right Calf',
  'shin_l': 'Left Shin',
  'shin_r': 'Right Shin',
};

/// Every canonical zone id (figure render order is by asset, this
/// is for SYSTEMIC expansion and tests).
const List<String> allBodyZones = [
  'head',
  'chest',
  'shoulder_l',
  'shoulder_r',
  'bicep_l',
  'bicep_r',
  'tricep_l',
  'tricep_r',
  'forearm_l',
  'forearm_r',
  'core',
  'traps',
  'back',
  'glutes',
  'quad_l',
  'quad_r',
  'hamstring_l',
  'hamstring_r',
  'calf_l',
  'calf_r',
  'shin_l',
  'shin_r',
];

/// Zones with a mask on the FRONT figure. The rest are back-only:
/// a hamstring workout shows its quads in front and its hamstrings
/// when the figure flips — anatomically where they live.
const Set<String> frontBodyZones = {
  'head',
  'chest',
  'shoulder_l',
  'shoulder_r',
  'bicep_l',
  'bicep_r',
  'forearm_l',
  'forearm_r',
  'core',
  'quad_l',
  'quad_r',
  'shin_l',
  'shin_r',
};

/// Zones with a mask on the BACK figure.
const Set<String> backBodyZones = {
  'head',
  'traps',
  'back',
  'shoulder_l',
  'shoulder_r',
  'tricep_l',
  'tricep_r',
  'forearm_l',
  'forearm_r',
  'glutes',
  'hamstring_l',
  'hamstring_r',
  'calf_l',
  'calf_r',
};

/// Impact-engine region ids → figure zones. LEFT_ARM impacts are
/// lab draws (engine rule 2), which sit in the forearm/vein zone.
const Map<String, List<String>> impactZonesForRegion = {
  'HEAD': ['head'],
  'EYES': ['head'],
  'LEFT_ARM': ['forearm_l'],
  'RIGHT_ARM': ['forearm_r'],
  'ABDOMEN': ['core'],
  'BACK': ['back'],
  'CHEST': ['chest'],
  'THIGHS': ['quad_l', 'quad_r', 'hamstring_l', 'hamstring_r'],
  'PEPTIDE': ['core'],
  'LEFT_SIDE': ['core'],
  'RIGHT_SIDE': ['core'],
};

/// One zone's workout light: figure [alpha] (0–0.85), whether any
/// contributing entry hit it as a primary zone, and the newest
/// contributing entry's timestamp.
class BodyWorkoutZone {
  final String zoneId;
  final double alpha;
  final bool primary;
  final int latestTimestampMs;

  const BodyWorkoutZone({
    required this.zoneId,
    required this.alpha,
    required this.primary,
    required this.latestTimestampMs,
  });
}

/// A workout entry still inside its fade window, for the zone rows.
class BodyWorkoutEntry {
  final QuickLogEntry entry;
  final ParsedWorkout parsed;

  const BodyWorkoutEntry({required this.entry, required this.parsed});

  /// Fade window for this entry: 48h × intensity, clamped 24–96h.
  double get windowHours => (48 * parsed.intensity).clamp(24.0, 96.0);
}

/// Derived workout state for the figure + rows.
class BodyWorkoutState {
  final Map<String, BodyWorkoutZone> zones;
  final List<BodyWorkoutEntry> recentEntries;

  const BodyWorkoutState({required this.zones, required this.recentEntries});

  static const empty = BodyWorkoutState(zones: {}, recentEntries: []);
}

/// Derives workout zones from log [entries] at [nowMs]. Entries
/// whose text matches nothing contribute nothing (they stay plain
/// notes). Newest entries first in [BodyWorkoutState.recentEntries].
/// [zoneOverrides] maps a normalized phrase (see
/// `normalizeWorkoutPhrase`) to the zones the AI fallback resolved
/// it to. It is consulted ONLY for lines the table cannot read, so
/// the table always wins and a cached phrase keeps lighting its
/// zones offline, on every later load.
BodyWorkoutState evaluateBodyWorkouts(
  List<QuickLogEntry> entries,
  WorkoutTable table,
  int nowMs, {
  Map<String, List<String>> zoneOverrides = const {},
}) {
  final zones = <String, BodyWorkoutZone>{};
  final recent = <BodyWorkoutEntry>[];
  final workouts = entries.where(isWorkoutEntry).toList()
    ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

  for (final entry in workouts) {
    var parsed = table.parse(entry.body);
    if (!parsed.matched && zoneOverrides.isNotEmpty) {
      final cached = zoneOverrides[normalizeWorkoutPhrase(entry.body)];
      if (cached != null && cached.isNotEmpty) {
        parsed = ParsedWorkout(
          primaryZones: cached.toSet(),
          secondaryZones: const {},
          intensity: parsed.intensity,
          sets: parsed.sets,
          minutes: parsed.minutes,
          label: workoutLabelForZones(cached),
        );
      }
    }
    if (!parsed.matched) continue;
    final windowH = (48 * parsed.intensity).clamp(24.0, 96.0);
    final ageH = (nowMs - entry.timestamp) / (60 * 60 * 1000.0);
    if (ageH >= windowH) continue;
    final remaining = 1 - (ageH < 0 ? 0 : ageH) / windowH;
    recent.add(BodyWorkoutEntry(entry: entry, parsed: parsed));
    final brightness = (parsed.intensity / 1.3).clamp(0.35, 1.0).toDouble();
    void apply(Set<String> zoneIds, double base, bool primary) {
      for (final zoneId in zoneIds) {
        final alpha = base * brightness * remaining;
        final current = zones[zoneId];
        if (current == null || alpha > current.alpha) {
          zones[zoneId] = BodyWorkoutZone(
            zoneId: zoneId,
            alpha: alpha,
            primary: primary || (current?.primary ?? false),
            latestTimestampMs: entry.timestamp,
          );
        } else if (primary && !current.primary) {
          zones[zoneId] = BodyWorkoutZone(
            zoneId: zoneId,
            alpha: current.alpha,
            primary: true,
            latestTimestampMs: current.latestTimestampMs,
          );
        }
      }
    }

    apply(parsed.primaryZones, 0.85, true);
    apply(parsed.secondaryZones, 0.45, false);
  }
  return BodyWorkoutState(zones: zones, recentEntries: recent);
}

/// Where each zone sits on the figure, as a fraction of the art's
/// width and height. Used to hang a label beside the zone it
/// describes (Body Load hero, Dec 2026). Derived from the same
/// boxes as the zone masks (`tools/build_body_zone_masks.py`).
const Map<String, Offset> frontZoneAnchors = {
  'head': Offset(0.502, 0.082),
  'chest': Offset(0.502, 0.227),
  'core': Offset(0.502, 0.347),
  'shoulder_l': Offset(0.300, 0.230),
  'shoulder_r': Offset(0.704, 0.230),
  'bicep_l': Offset(0.273, 0.300),
  'bicep_r': Offset(0.730, 0.300),
  'forearm_l': Offset(0.238, 0.425),
  'forearm_r': Offset(0.766, 0.425),
  'quad_l': Offset(0.398, 0.577),
  'quad_r': Offset(0.604, 0.577),
  'shin_l': Offset(0.388, 0.821),
  'shin_r': Offset(0.616, 0.821),
};

const Map<String, Offset> backZoneAnchors = {
  'head': Offset(0.502, 0.082),
  'traps': Offset(0.500, 0.188),
  'back': Offset(0.502, 0.327),
  'glutes': Offset(0.504, 0.482),
  'shoulder_l': Offset(0.300, 0.230),
  'shoulder_r': Offset(0.704, 0.230),
  'tricep_l': Offset(0.273, 0.300),
  'tricep_r': Offset(0.730, 0.300),
  'forearm_l': Offset(0.238, 0.425),
  'forearm_r': Offset(0.766, 0.425),
  'hamstring_l': Offset(0.398, 0.621),
  'hamstring_r': Offset(0.604, 0.621),
  'calf_l': Offset(0.388, 0.821),
  'calf_r': Offset(0.616, 0.821),
};

/// A display label for zones that came from the AI fallback, so an
/// AI-resolved workout row reads like a table-matched one ("Chest",
/// "Chest & Legs", "Full body").
String workoutLabelForZones(List<String> zones) {
  final groups = <String>[];
  void add(String name, bool Function(String) test) {
    if (zones.any(test) && !groups.contains(name)) groups.add(name);
  }

  add('Chest', (z) => z == 'chest');
  add('Back', (z) => z == 'back' || z == 'traps');
  add('Shoulders', (z) => z.startsWith('shoulder'));
  add('Arms', (z) => z.startsWith('bicep') || z.startsWith('tricep') ||
      z.startsWith('forearm'));
  add('Core', (z) => z == 'core');
  add(
    'Legs',
    (z) =>
        z.startsWith('quad') ||
        z.startsWith('hamstring') ||
        z.startsWith('calf') ||
        z.startsWith('shin') ||
        z == 'glutes',
  );
  if (groups.isEmpty) return 'Workout';
  if (groups.length >= 4) return 'Full body';
  return groups.join(' & ');
}
