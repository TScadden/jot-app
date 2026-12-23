import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Remembers which body zones a workout phrase resolved to when the
/// on-device table could not read it and the AI was asked instead
/// (founder call, Dec 23, 2026: table first, AI only as fallback).
///
/// The point of the cache is that the AI is asked ONCE per phrase.
/// After that the same words light the same zones instantly, with
/// no network, and the figure survives a reload offline — which an
/// AI-only design could never promise.
///
/// Keys are normalized by [normalizeWorkoutPhrase] so "Chest press
/// 3 sets" and "chest press 4 sets" share one entry.

/// Strips the parts of a workout line that don't change which
/// muscles it hits: counts, units, punctuation and casing.
String normalizeWorkoutPhrase(String text) {
  var s = text.toLowerCase();
  // "3x10", "3 x 10", "4 sets", "45 min", "20 reps", bare numbers.
  s = s.replaceAll(RegExp(r'\d+\s*x\s*\d+'), ' ');
  s = s.replaceAll(
    RegExp(r'\d+\s*(sets?|reps?|mins?|minutes?|hrs?|hours?|lbs?|kgs?)\b'),
    ' ',
  );
  s = s.replaceAll(RegExp(r'\d+'), ' ');
  s = s.replaceAll(RegExp(r'[^a-z\s]'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

class WorkoutZoneCache {
  static const storageKey = 'workout_zone_cache_v1';

  /// Past this many phrases the oldest entries are dropped. A
  /// person's own gym vocabulary is small; this only bounds a
  /// pathological case.
  static const maxEntries = 200;

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  /// Insertion-ordered: the first key is the oldest.
  Map<String, List<String>> _entries = <String, List<String>>{};
  bool _loaded = false;

  WorkoutZoneCache({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  }) : _read = read ?? ((key) => const FlutterSecureStorage().read(key: key)),
       _write =
           write ??
           ((key, value) =>
               const FlutterSecureStorage().write(key: key, value: value));

  /// Everything remembered so far, keyed by normalized phrase.
  /// Empty until [load] resolves — callers render from the table
  /// first and fold this in when it arrives.
  Map<String, List<String>> get entries => Map.unmodifiable(_entries);

  bool get isLoaded => _loaded;

  /// Reads the stored map. Never throws: unreadable or malformed
  /// storage simply means an empty cache, and the AI gets asked
  /// again rather than the figure going dark.
  Future<Map<String, List<String>>> load() async {
    try {
      final raw = await _read(storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final out = <String, List<String>>{};
          decoded.forEach((key, value) {
            if (key is! String || value is! List) return;
            final zones = <String>[
              for (final z in value)
                if (z is String && z.isNotEmpty) z,
            ];
            if (zones.isNotEmpty) out[key] = zones;
          });
          _entries = out;
        }
      }
    } catch (_) {
      _entries = <String, List<String>>{};
    }
    _loaded = true;
    return entries;
  }

  List<String>? lookup(String text) => _entries[normalizeWorkoutPhrase(text)];

  /// Remembers [zones] for [text]. Writing is best-effort: a failed
  /// write costs one more AI call later, nothing else.
  Future<void> remember(String text, List<String> zones) async {
    final key = normalizeWorkoutPhrase(text);
    if (key.isEmpty || zones.isEmpty) return;
    _entries.remove(key);
    _entries[key] = List<String>.unmodifiable(zones);
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    try {
      await _write(storageKey, jsonEncode(_entries));
    } catch (_) {
      // Kept in memory for this session either way.
    }
  }
}
