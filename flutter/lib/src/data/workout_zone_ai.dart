import 'package:tabs_lab/src/data/tabs_backend.dart';

/// The AI fallback for reading where a workout landed.
///
/// The on-device table (`workout_table.json`) is always tried
/// first: it is instant, offline and gives the same answer every
/// time. Only a line it cannot read at all comes here, and the
/// answer is cached by phrase, so each new way of writing a
/// workout costs one call, once.
///
/// The model is never free to invent anatomy: it may only answer
/// with ids from [allowedZones], and anything else it returns is
/// dropped. An empty or failed answer returns null, and the entry
/// stays a plain note — exactly what happened before this existed.
Future<List<String>?> fetchWorkoutZones({
  required TabsBackend backend,
  required String text,
  required List<String> allowedZones,
  Duration timeout = const Duration(seconds: 12),
}) async {
  if (text.trim().isEmpty) return null;
  try {
    final response = await backend
        .postAi('/api/ai/workout-zones', {
          'text': text,
          'allowedZones': allowedZones,
        })
        .timeout(timeout);
    return parseWorkoutZonesResponse(response, allowedZones);
  } catch (_) {
    return null;
  }
}

/// Pulls the zone ids out of the endpoint's answer, tolerating
/// `{zones: []}` and `{result: {zones: []}}`, and keeping only ids
/// the figure actually has a mask for.
List<String>? parseWorkoutZonesResponse(
  Map<String, dynamic>? response,
  List<String> allowedZones,
) {
  if (response == null) return null;
  dynamic raw = response['zones'];
  if (raw == null) {
    final result = response['result'];
    if (result is Map) raw = result['zones'];
  }
  if (raw is! List) return null;
  final allowed = allowedZones.toSet();
  final out = <String>[];
  for (final z in raw) {
    final id = '$z'.trim();
    if (allowed.contains(id) && !out.contains(id)) out.add(id);
  }
  return out.isEmpty ? null : out;
}
