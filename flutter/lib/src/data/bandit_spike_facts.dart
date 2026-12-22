import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/spike_capture_timing_store.dart';
import 'package:tabs_lab/src/data/spike_timing_trend.dart';

enum BanditSpikeQuestion { todayCount, todayTiming, usualTiming }

/// Narrow factual questions only. Symptoms, causal/medical advice, note
/// drafts, and requests involving other periods keep the ordinary chat path.
BanditSpikeQuestion? banditSpikeQuestion(String text, {String? previousUser}) {
  final value = text.toLowerCase().replaceAll('’', "'").trim();
  if (RegExp(r'\b(why|cause|migraine|medication|medicine|diagnos\w*|danger\w*|safe|help|log|save|note|remind|compare|yesterday|last night|last week|last month|last year|last [0-9]+|past [0-9]+|this morning)\b').hasMatch(value)) {
    return null;
  }
  final namesSpikes = RegExp(r'\bspikes?\b').hasMatch(value);
  final previousSpikes = RegExp(r'\bspikes?\b').hasMatch(previousUser?.toLowerCase() ?? '');
  if (!namesSpikes && !previousSpikes) return null;
  if (RegExp(r'\b(when|time|times|hour|hours)\b').hasMatch(value)) {
    if (RegExp(r'\b(usually|typical|typically|most|common|often)\b').hasMatch(value)) {
      return BanditSpikeQuestion.usualTiming;
    }
    if ((namesSpikes && RegExp(r'\btoday\b').hasMatch(value)) ||
        (previousSpikes && RegExp(r'\b(they|them|those|these)\b').hasMatch(value))) {
      return BanditSpikeQuestion.todayTiming;
    }
  }
  if (namesSpikes && RegExp(r'\btoday\b').hasMatch(value) &&
      RegExp(r'\b(how many|number of|count)\b').hasMatch(value) &&
      !RegExp(r'\b(last|past|week|month|year|all time)\b').hasMatch(value)) {
    return BanditSpikeQuestion.todayCount;
  }
  return null;
}

String _clock(int hour, [int minute = 0]) =>
    '${hour % 12 == 0 ? 12 : hour % 12}:${minute.toString().padLeft(2, '0')} ${hour < 12 ? 'AM' : 'PM'}';
String _date(DateTime d) => timingDayKey(d);

/// A deterministic answer based only on verified same-account device data;
/// no model is asked to infer a count/peak/time or turn observations into causes.
class BanditSpikeFacts {
  final DateTime now;
  final int? count;
  final bool canonical;
  final int? peak;
  final int? lastSampleMs;
  final List<int> starts;
  final SpikeTimingTrend? trend;
  final List<int> historicalHours;
  final int historicalDays;

  const BanditSpikeFacts({
    required this.now,
    this.count,
    this.canonical = false,
    this.peak,
    this.lastSampleMs,
    this.starts = const [],
    this.trend,
    this.historicalHours = const [],
    this.historicalDays = 0,
  });

  factory BanditSpikeFacts.fromSamples(DateTime now, List<HrSample> samples, {
    SpikeTimingTrend? trend, List<int> historicalHours = const [],
    int historicalDays = 0,
  }) {
    final valid = samples.where((s) => s.bpm > 0 &&
        _date(DateTime.fromMillisecondsSinceEpoch(s.timeMs)) == _date(now) &&
        s.timeMs <= now.millisecondsSinceEpoch).toList()
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    final summary = computeDailyHrSpikeSummary(valid);
    return BanditSpikeFacts(
      now: now, count: summary?.spikeCount, canonical: summary != null,
      peak: summary?.maxBpm,
      lastSampleMs: valid.isEmpty ? null : valid.last.timeMs,
      starts: summary?.allEventStarts ?? const [],
      trend: trend, historicalHours: historicalHours, historicalDays: historicalDays,
    );
  }

  String get todayText {
    if (count == null) return 'I can’t verify today’s heart-rate spike count from Heart on this device right now. That does not mean zero spikes.';
    final time = lastSampleMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastSampleMs!);
    final source = canonical ? 'Heart on this device' : 'the recorded Health Connect count (live Heart count not verified)';
    return 'Today, ${_date(now)}, $source shows $count significant heart-rate ${count == 1 ? 'spike' : 'spikes'} (a reading of at least 100 bpm starts an event).'
        '${peak == null ? '' : ' Recorded peak: $peak bpm.'}'
        '${time == null ? '' : ' Readings through ${_clock(time.hour, time.minute)} local time.'}';
  }

  String answer(BanditSpikeQuestion question) {
    if (question == BanditSpikeQuestion.todayCount) return todayText;
    if (question == BanditSpikeQuestion.todayTiming) {
      if (count == null || !canonical || starts.length != count || lastSampleMs == null) {
        return '$todayText I don’t have a matching complete list of recorded event start times; I won’t guess.';
      }
      if (count == 0) return '$todayText No event starts were recorded in the readings available.';
      final hours = List.filled(24, 0);
      for (final start in starts) {
        hours[DateTime.fromMillisecondsSinceEpoch(start).hour]++;
      }
      final byHour = [
        for (var h = 0; h < 24; h++)
          if (hours[h] > 0) '${_clock(h)}–${_clock((h + 1) % 24)}: ${hours[h]}',
      ];
      final times = [
        for (final start in starts.take(50))
          _clock(DateTime.fromMillisecondsSinceEpoch(start).hour,
              DateTime.fromMillisecondsSinceEpoch(start).minute),
      ];
      return '$todayText\n\nRecorded starts by local hour: ${byHour.join('; ')}.'
          '\n\n${starts.length > 50 ? 'First 50 recorded starts' : 'Recorded start times'}: ${times.join(', ')}.'
          '\nThese are observed readings, not proof of continuous monitoring.';
    }
    if (historicalDays > 0 && historicalHours.length == 24) {
      final max = historicalHours.reduce((a, b) => a > b ? a : b);
      if (max > 0) {
        final windows = [
          for (var h = 0; h < 24; h++) if (historicalHours[h] == max)
            '${_clock(h)}–${_clock((h + 1) % 24)}',
        ];
        return 'Across $historicalDays of the previous 29 calendar days with matching complete capture timing, the most recorded spikes started ${windows.join(' or ')} local time ($max recorded starts per listed hour across those dates). Missing days or readings are not zero.\n\n$todayText';
      }
    }
    final t = trend;
    final h = t?.repeatedWindowStartHour;
    if (t != null && h != null) {
      return 'In the last 30 calendar days, a recorded spike start was observed on ${t.repeatedWindowDates} distinct dates between ${_clock(h)} and ${_clock((h + t.repeatedWindowHours) % 24)} local time. Timing is available for ${t.daysWithTiming} of 30 days. Some days retain only their highest peaks, so this is a recurring observed window, not proof it contains the most spikes overall.\n\n$todayText';
    }
    return 'I don’t have enough verified historical event timing to say when you usually have the most spikes. I won’t infer it from totals or the highest peaks alone.\n\n$todayText';
  }
}

/// Reuse Heart's account-bound live series, then its same count fallback.
/// History timing is derived by the same owner-fenced store as Trends;
/// capture bins only count when day, cutoff, and official count agree.
Future<BanditSpikeFacts> loadBanditSpikeFacts(
  String owner, DateTime now, bool includeTrend, HealthConnectService hc,
) async {
  final empty = BanditSpikeFacts(now: now);
  try {
    final grants = await hc.probeGrantState().timeout(const Duration(seconds: 2));
    if (!grants.serviceAvailable || !grants.grantKnown ||
        !grants.grantedPermissions!.contains('android.permission.health.READ_HEART_RATE')) {
      return empty;
    }
    final today = _date(now);
    final cache = HeartDataCache.instance;
    final repo = HealthRepository(hc: hc);
    int? fallbackCount;
    var canonical = false;
    if (cache.ownerEmail != owner || !cache.isFresh(today, now: now) ||
        cache.snapshot(today)?.samples.isNotEmpty != true) {
      try {
        final result = await repo.readTodayHomeSpikes(today, owner)
            .timeout(const Duration(seconds: 2));
        // The repository uses canonical null for known permission loss.
        if (result.canonical && result.value == null) return empty;
        fallbackCount = result.value;
        canonical = result.canonical;
      } catch (_) {}
    }
    final day = cache.ownerEmail == owner ? cache.snapshot(today) : null;
    final samples = day?.samples ?? const <HrSample>[];
    SpikeTimingTrend? trend;
    final hours = List.filled(24, 0);
    var days = 0;
    if (includeTrend) {
      try {
        final epoch = await PatternsCacheSession.capture().timeout(const Duration(seconds: 1));
        if (epoch?.owner == owner && epoch != null) {
          final history = await HealthHistoryStore.instance.readAllForOwner(owner)
              .timeout(const Duration(seconds: 1));
          final bins = await SpikeCaptureTimingStore.instance.readForEpoch(epoch)
              .timeout(const Duration(seconds: 1));
          if (history != null && await PatternsCacheSession.capture() == epoch) {
            trend = computeSpikeTimingTrend(history.values, now: now, cleanReads: bins ?? const {});
            for (var i = 1; i < 30; i++) {
              final date = DateTime(now.year, now.month, now.day - i);
              final key = _date(date);
              final row = bins?[key];
              if (row == null || !row.matchesLocalDay(date) ||
                  row.throughMs != row.dayEndMs ||
                  row.capturedAtMs > now.millisecondsSinceEpoch ||
                  history[key]?.spikeCount != row.eventCount) {
                continue;
              }
              days++;
              for (var h = 0; h < 24; h++) {
                hours[h] += row.hourStarts[h];
              }
            }
          }
        }
      } catch (_) {}
    }
    if (samples.isNotEmpty) {
      return BanditSpikeFacts.fromSamples(now, samples, trend: trend,
          historicalHours: hours, historicalDays: days);
    }
    return BanditSpikeFacts(now: now, count: fallbackCount, canonical: canonical,
        trend: trend, historicalHours: hours, historicalDays: days);
  } catch (_) {
    return empty;
  }
}
