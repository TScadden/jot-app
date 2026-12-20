import 'dart:math' as math;

import 'health_connect_service.dart';
import 'health_history_store.dart';

typedef SurfaceSdnn = ({
  Map<String, double> values,
  bool failed,
  bool partial,
});

String _key(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Apple Health reports SDNN, never RMSSD. Keep the series separate even
/// when a store contains historical Android values for the same dates.
SurfaceSdnn mergeSurfaceSdnn({
  required Map<String, DailyBiometrics> stored,
  required Set<String> dates,
  required HcReadOutcome<List<HrvSdnnSample>> outcome,
  Iterable<SleepSessionRaw> sleepSessions = const [],
}) {
  final values = <String, double>{};
  for (final d in dates) {
    final v = stored[d]?.hrvSdnnMs;
    if (v != null && v.isFinite && v > 0) values[d] = v;
  }
  if (outcome.errorCode == null) {
    final fresh = attributeDailySdnn(
      outcome.value.where((s) => s.ms.isFinite).toSet(),
      dates,
      sessions: sleepSessions,
    );
    if (outcome.partialCode == null) {
      values.addAll(fresh);
    } else {
      for (final e in fresh.entries) {
        values.putIfAbsent(e.key, () => e.value);
      }
    }
  }
  return (
    values: values,
    failed: outcome.errorCode != null,
    partial: outcome.partialCode != null,
  );
}

Future<SurfaceSdnn> loadSurfaceSdnn({
  required HealthConnectService hc,
  required HealthHistoryStore store,
  required DateTime first,
  required DateTime last,
  required DateTime now,
  Duration readTimeout = HealthConnectService.readTimeout,
}) async {
  final dates = <String>{};
  for (var d = first; !d.isAfter(last);
      d = DateTime(d.year, d.month, d.day + 1)) {
    dates.add(_key(d));
  }
  final stamp = store.ownerStamp;
  final owner = stamp.email;
  const unavailable = (
    values: <String, double>{},
    failed: true,
    partial: false,
  );
  if (owner == null || dates.isEmpty) return unavailable;
  final today = DateTime.utc(now.year, now.month, now.day);
  final start = DateTime.utc(first.year, first.month, first.day);
  final days = math.min(42, math.max(1, today.difference(start).inDays + 1));

  Future<HcReadOutcome<T>> bounded<T>(
    Future<HcReadOutcome<T>> Function() read,
    T empty,
  ) async {
    try {
      return await read().timeout(readTimeout);
    } catch (_) {
      return HcReadOutcome<T>(value: empty, errorCode: 'READ_FAILED');
    }
  }

  final samples = bounded(
    () => hc.readHrvSdnnSamplesWithOutcome(days),
    const <HrvSdnnSample>[],
  );
  final sleep = bounded(
    () => hc.readSleepHistoryWithOutcome(days),
    const <({String date, int mins, int deep})>[],
  );
  Map<String, DailyBiometrics>? stored;
  try {
    stored = await store.readAllForOwner(owner).timeout(readTimeout);
  } catch (_) {
    return unavailable;
  }
  final sampleOutcome = await samples;
  final sleepOutcome = await sleep;
  if (stored == null || !store.stampIsCurrent(stamp)) return unavailable;
  return mergeSurfaceSdnn(
    stored: stored,
    dates: dates,
    outcome: sampleOutcome,
    sleepSessions: sleepOutcome.sleepSessions ?? const [],
  );
}
