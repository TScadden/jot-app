import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../features/home/daily_score_vocabulary.dart'
    show chipNormalDeadbandPercent;
import 'daily_score.dart' show baselineMinDays, baselineWindowDays, medianOf;
import 'energy_battery.dart';
import 'energy_battery_features.dart';
import 'health_data.dart' show HrSample;
import 'health_history_store.dart' show DailyBiometrics, HealthHistoryStore;

typedef EnergyBatteryStoreStamp = ({String? email, int generation});
typedef BatteryScoreInputs = ({
  int? scoreValue,
  int legsPresent,
  double? rhrBaseline,
  bool rhrAboveBaseline,
});

class BatteryDaySummary {
  const BatteryDaySummary({
    required this.date,
    required this.rhrBaselineUsed,
    required this.tHigh,
    required this.tPeak,
    required this.b0InForce,
    required this.startPercent,
    required this.hold,
    required this.scoreValue,
    required this.legsPresent,
    required this.startTimestampMs,
    required this.euSpent,
    required this.zoneMinutesRest,
    required this.zoneMinutesSteady,
    required this.zoneMinutesHigh,
    required this.zoneMinutesPeak,
    required this.endRemainingPercent,
    required this.crashFlag,
    required this.calibrationValidFlag,
    required this.computedAtMs,
    this.version = currentVersion,
  });

  static const currentVersion = 'energy_battery_v1';

  final String date;
  final double? rhrBaselineUsed;
  final double? tHigh;
  final double? tPeak;
  final double? b0InForce;
  final int? startPercent;
  final BatteryHold hold;
  final int? scoreValue;
  final int legsPresent;
  final int? startTimestampMs;
  final double euSpent;
  final double zoneMinutesRest;
  final double zoneMinutesSteady;
  final double zoneMinutesHigh;
  final double zoneMinutesPeak;
  final double? endRemainingPercent;
  final bool crashFlag;
  final bool calibrationValidFlag;
  final int computedAtMs;
  final String version;

  double get _coverageMinutes =>
      zoneMinutesRest + zoneMinutesSteady + zoneMinutesHigh + zoneMinutesPeak;

  Map<String, Object?> toJson() => {
    'date': date,
    'rhrBaselineUsed': rhrBaselineUsed,
    'tHigh': tHigh,
    'tPeak': tPeak,
    'b0InForce': b0InForce,
    'startPercent': startPercent,
    'hold': hold.name,
    'scoreValue': scoreValue,
    'legsPresent': legsPresent,
    'startTimestampMs': startTimestampMs,
    'euSpent': euSpent,
    'zoneMinutesRest': zoneMinutesRest,
    'zoneMinutesSteady': zoneMinutesSteady,
    'zoneMinutesHigh': zoneMinutesHigh,
    'zoneMinutesPeak': zoneMinutesPeak,
    'endRemainingPercent': endRemainingPercent,
    'crashFlag': crashFlag,
    'calibrationValidFlag': calibrationValidFlag,
    'computedAtMs': computedAtMs,
    'version': version,
  };

  static BatteryDaySummary? fromJson(Map<String, dynamic> json) {
    if (json['version'] != currentVersion) return null;
    double? number(String key) => (json[key] as num?)?.toDouble();
    return BatteryDaySummary(
      date: json['date'] as String,
      rhrBaselineUsed: number('rhrBaselineUsed'),
      tHigh: number('tHigh'),
      tPeak: number('tPeak'),
      b0InForce: number('b0InForce'),
      startPercent: json['startPercent'] as int?,
      hold: BatteryHold.values.byName(json['hold'] as String),
      scoreValue: json['scoreValue'] as int?,
      legsPresent: json['legsPresent'] as int,
      startTimestampMs: json['startTimestampMs'] as int?,
      euSpent: number('euSpent')!,
      zoneMinutesRest: number('zoneMinutesRest')!,
      zoneMinutesSteady: number('zoneMinutesSteady')!,
      zoneMinutesHigh: number('zoneMinutesHigh')!,
      zoneMinutesPeak: number('zoneMinutesPeak')!,
      endRemainingPercent: number('endRemainingPercent'),
      crashFlag: json['crashFlag'] as bool,
      calibrationValidFlag: json['calibrationValidFlag'] as bool,
      computedAtMs: json['computedAtMs'] as int,
      version: json['version'] as String,
    );
  }

  BatteryDaySummary _withSamples(List<HrSample> samples, int atMs) {
    final baseline = rhrBaselineUsed;
    final day = DateTime.parse(date);
    final accrual = baseline == null || baseline <= 0
        ? null
        : accrueBatteryDay(
            samples: samples.map(
              (s) => BatteryHrSample(timeMs: s.timeMs, bpm: s.bpm),
            ),
            rhrBaseline: baseline,
            wakingStartMs: DateTime(
              day.year,
              day.month,
              day.day,
              7,
            ).millisecondsSinceEpoch,
            wakingEndMs: DateTime(
              day.year,
              day.month,
              day.day,
              23,
            ).millisecondsSinceEpoch,
          );
    final spent = accrual?.euSpent ?? euSpent;
    final start = startPercent;
    final b0 = b0InForce;
    final remaining = start == null || b0 == null
        ? null
        : batteryRemainingPercent(startPercent: start, euSpent: spent, b0: b0);
    return BatteryDaySummary(
      date: date,
      rhrBaselineUsed: accrual == null ? null : baseline,
      tHigh: accrual?.thresholds.tHigh,
      tPeak: accrual?.thresholds.tPeak,
      b0InForce: b0,
      startPercent: start,
      hold: hold,
      scoreValue: scoreValue,
      legsPresent: legsPresent,
      startTimestampMs: startTimestampMs,
      euSpent: spent,
      zoneMinutesRest: accrual?.zoneMinutesRest ?? 0,
      zoneMinutesSteady: accrual?.zoneMinutesSteady ?? 0,
      zoneMinutesHigh: accrual?.zoneMinutesHigh ?? 0,
      zoneMinutesPeak: accrual?.zoneMinutesPeak ?? 0,
      endRemainingPercent: remaining,
      crashFlag: remaining != null && batteryIsOver(remaining),
      calibrationValidFlag: accrual?.calibrationValid ?? false,
      computedAtMs: atMs,
    );
  }
}

class BatteryDayView {
  const BatteryDayView({required this.summary, required this.isClosed});

  final BatteryDaySummary summary;
  final bool isClosed;
}

class BatteryCalibrationState {
  const BatteryCalibrationState({
    required this.b0,
    required this.setOn,
    this.lastRefinementDate,
  });

  final double b0;
  final String setOn;
  final String? lastRefinementDate;

  factory BatteryCalibrationState._fromJson(Map<String, dynamic> json) =>
      BatteryCalibrationState(
        b0: (json['b0'] as num).toDouble(),
        setOn: json['setOn'] as String,
        lastRefinementDate: json['lastRefinementDate'] as String?,
      );

  Map<String, Object?> _toJson() => {
    'b0': b0,
    'setOn': setOn,
    'lastRefinementDate': lastRefinementDate,
  };
}

/// Owner-bound, device-local battery state. A caller binds the active account
/// before reading, and pins the owner stamp before starting an async capture.
class EnergyBatteryStore {
  EnergyBatteryStore._();

  static final instance = EnergyBatteryStore._();
  factory EnergyBatteryStore.testInstance() => EnergyBatteryStore._();

  static const storageKey = 'energy_battery_store_v1';
  static const _storage = FlutterSecureStorage();

  Future<String?> Function(String) _read = (key) => _storage.read(key: key);
  Future<void> Function(String, String) _write = (key, value) =>
      _storage.write(key: key, value: value);
  Future<void> Function(String) _delete = (key) => _storage.delete(key: key);

  void debugSetStore({
    required Future<String?> Function(String) read,
    required Future<void> Function(String, String) write,
    required Future<void> Function(String) delete,
  }) {
    _read = read;
    _write = write;
    _delete = delete;
  }

  final _days = <String, BatteryDaySummary>{};
  final _live = <String, BatteryDaySummary>{};
  final _samples = <String, List<HrSample>>{};
  final _features = <String, BatteryFeatureDay>{};
  final _startOverrides = <String, int>{};
  BatteryCalibrationState? _calibration;
  String? _ownerEmail;
  int _generation = 0;
  bool _loaded = false;
  bool _deletePending = false;
  Future<void> _disk = Future.value();

  EnergyBatteryStoreStamp get ownerStamp =>
      (email: _ownerEmail, generation: _generation);

  bool stampIsCurrent(EnergyBatteryStoreStamp stamp) => stamp == ownerStamp;

  bool _accepts(EnergyBatteryStoreStamp stamp) =>
      _loaded && stamp.email != null && stampIsCurrent(stamp);

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final queued = _disk.then((_) => operation());
    _disk = queued.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return queued;
  }

  void _reset(String? owner) {
    _ownerEmail = owner;
    _generation++;
    _loaded = false;
    _days.clear();
    _live.clear();
    _samples.clear();
    _features.clear();
    _startOverrides.clear();
    _calibration = null;
  }

  Future<void> _deleteBlob() async {
    await _delete(storageKey);
    _deletePending = false;
  }

  Future<void> clear() {
    _reset(null);
    _deletePending = true;
    return _enqueue(_deleteBlob);
  }

  Future<void> warmFromDisk({String? currentEmail}) {
    final expected = currentEmail?.trim().toLowerCase();
    if (expected == null || expected.isEmpty) return Future.value();
    if (expected != _ownerEmail) _reset(expected);
    final stamp = ownerStamp;
    return _enqueue(() async {
      if (!stampIsCurrent(stamp) || _loaded) return;
      if (_deletePending) await _deleteBlob();
      final raw = await _read(storageKey);
      if (!stampIsCurrent(stamp)) return;
      final blob = _decodeBlob(raw);
      if (blob != null) {
        if (blob['ownerEmail'] == expected) {
          _adopt(blob);
        } else {
          _deletePending = true;
          await _deleteBlob();
          if (!stampIsCurrent(stamp)) return;
        }
      }
      _loaded = true;
    });
  }

  static Map<String, dynamic>? _decodeBlob(String? raw) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static Map<String, dynamic> _object(Object? value) =>
      value is Map<String, dynamic> ? value : const {};

  void _adopt(Map<String, dynamic> blob) {
    void restore<T>(
      String key,
      Map<String, T> destination,
      T? Function(String, dynamic) decode,
    ) {
      for (final entry in _object(blob[key]).entries) {
        try {
          final decoded = decode(entry.key, entry.value);
          if (decoded != null) destination[entry.key] = decoded;
        } on ArgumentError {
          continue;
        } on TypeError {
          continue;
        }
      }
    }

    BatteryDaySummary? summary(String date, dynamic data) {
      final decoded = BatteryDaySummary.fromJson(_object(data));
      return decoded?.date == date ? decoded : null;
    }

    restore('days', _days, summary);
    restore('live', _live, summary);
    restore('samples', _samples, (date, data) {
      if (!_days.containsKey(date) && !_live.containsKey(date)) return null;
      return [
        for (final pair in data as List<dynamic>)
          if (pair is List<dynamic> &&
              pair.length == 2 &&
              pair[0] is int &&
              pair[1] is int &&
              (pair[1] as int) > 0)
            HrSample(timeMs: pair[0] as int, bpm: pair[1] as int),
      ];
    });
    restore('features', _features, (date, data) {
      final day = _days[date];
      return day == null
          ? null
          : BatteryFeatureDay.fromJson(_object(data), day);
    });
    restore('startOverrides', _startOverrides, (_, data) => data as int);
    final calibration = _object(blob['calibration']);
    if (calibration['b0'] case final num b0 when b0.isFinite && b0 >= 15) {
      if (calibration['setOn'] is String &&
          (calibration['lastRefinementDate'] == null ||
              calibration['lastRefinementDate'] is String)) {
        _calibration = BatteryCalibrationState._fromJson(calibration);
      }
    }
  }

  Future<void> _persist() => _write(
    storageKey,
    jsonEncode({
      'ownerEmail': _ownerEmail,
      'days': _days.map((date, day) => MapEntry(date, day.toJson())),
      'live': _live.map((date, day) => MapEntry(date, day.toJson())),
      'samples': _samples.map(
        (date, rows) => MapEntry(date, [
          for (final row in rows) [row.timeMs, row.bpm],
        ]),
      ),
      'features': _features.map((date, day) => MapEntry(date, day.toJson())),
      'startOverrides': _startOverrides,
      'calibration': _calibration?._toJson(),
    }),
  );

  Future<BatteryDaySummary?> readSummary(String date) async => _days[date];

  /// Read-only in-memory lookup of a day's persisted or live summary. Never
  /// recomputes from raw samples.
  BatteryDaySummary? peekDay(String date) => _days[date] ?? _live[date];

  String? get ownerEmail => _ownerEmail;

  bool get isLoaded => _loaded;

  int validCalibrationDayCount({String? beforeDate}) => _days.values
      .where(
        (day) =>
            day.calibrationValidFlag &&
            (beforeDate == null || day.date.compareTo(beforeDate) < 0),
      )
      .length;

  /// Returns live (not yet finalized) dates strictly earlier than [today],
  /// sorted ascending.
  List<String> unfinalizedPastDates(String today) =>
      _live.keys.where((date) => date.compareTo(today) < 0).toList()..sort();

  BatteryCalibrationState? get calibration => _calibration;

  Future<BatteryFeatureDay?> readFeatureDay(String date) async =>
      _features[date];

  Future<BatteryDayView?> loadDay(
    String date, {
    required Future<List<HrSample>> Function(String) sampleProvider,
  }) async {
    final closed = _days[date];
    if (closed != null) return BatteryDayView(summary: closed, isClosed: true);
    if (!_live.containsKey(date)) return null;
    final stamp = ownerStamp;
    final samples = await sampleProvider(date);
    if (!_accepts(stamp)) return null;
    final justClosed = _days[date];
    if (justClosed != null) {
      return BatteryDayView(summary: justClosed, isClosed: true);
    }
    final live = _live[date]!;
    final summary = samples.isEmpty
        ? live
        : live._withSamples(
            _mergeSamples(date, [...?_samples[date], ...samples]),
            live.computedAtMs,
          );
    return BatteryDayView(summary: summary, isClosed: false);
  }

  Future<void> _mutate(EnergyBatteryStoreStamp stamp, void Function() change) =>
      _enqueue(() async {
        if (!_accepts(stamp)) return;
        change();
        await _persist();
      });

  Future<void> finalizeDay(
    BatteryDaySummary summary, {
    required EnergyBatteryStoreStamp stamp,
    int? spikeCount,
  }) => _mutate(stamp, () {
    if (summary.version != BatteryDaySummary.currentVersion ||
        _days.containsKey(summary.date)) {
      return;
    }
    final date = summary.date;
    final feature = _buildFeature(
      summary,
      _samples[date] ?? const [],
      spikeCount,
    );
    _live.remove(date);
    _days[date] = summary;
    _features[date] = feature;
  });

  /// Capture-seam write entry point accepting engine-typed [BatteryHrSample]s.
  Future<void> writeBatterySamples({
    required BatteryDaySummary daySeed,
    required List<BatteryHrSample> samples,
    required int computedAtMs,
    required EnergyBatteryStoreStamp stamp,
    bool samplesAreComplete = false,
    int? spikeCount,
  }) => writeSamples(
    daySeed: daySeed,
    samples: [
      for (final sample in samples)
        HrSample(timeMs: sample.timeMs, bpm: sample.bpm),
    ],
    computedAtMs: computedAtMs,
    stamp: stamp,
    samplesAreComplete: samplesAreComplete,
    spikeCount: spikeCount,
  );

  /// Ingests a delta, or replaces the retained series with an authoritative
  /// snapshot. A summary-only import requires a full series on its first repair.
  Future<void> writeSamples({
    required BatteryDaySummary daySeed,
    required List<HrSample> samples,
    required int computedAtMs,
    required EnergyBatteryStoreStamp stamp,
    bool samplesAreComplete = false,
    int? spikeCount,
  }) => _mutate(stamp, () {
    if (daySeed.version != BatteryDaySummary.currentVersion) return;
    final date = daySeed.date;
    final closed = _days[date];
    final previous = closed ?? _live[date];
    final retained = _samples[date];
    final batch = _mergeSamples(date, samples);
    if (closed != null && batch.isEmpty && !samplesAreComplete) return;
    if (closed != null &&
        (closed._coverageMinutes > 0 || closed.euSpent > 0) &&
        retained == null &&
        !samplesAreComplete) {
      throw StateError('A complete HR series is required to revise $date.');
    }
    final merged = retained == null || samplesAreComplete
        ? batch
        : _mergeSamples(date, [...retained, ...batch]);
    final atMs = math.max(previous?.computedAtMs ?? computedAtMs, computedAtMs);
    final summary = (closed ?? daySeed)._withSamples(merged, atMs);
    if (closed == null) {
      _live[date] = summary;
    } else {
      final feature = _buildFeature(
        summary,
        merged,
        spikeCount ?? _features[date]?.labels.spikeCount,
      );
      _days[date] = summary;
      _features[date] = feature;
    }
    _samples[date] = merged;
  });

  static List<HrSample> _mergeSamples(String date, Iterable<HrSample> samples) {
    final start = DateTime.parse(date);
    final end = DateTime(start.year, start.month, start.day + 1);
    final startMs = start.millisecondsSinceEpoch;
    final endMs = end.millisecondsSinceEpoch;
    return [
      for (final (timeMs, bpm) in {
        for (final sample in samples)
          if (sample.bpm > 0 &&
              sample.timeMs >= startMs &&
              sample.timeMs < endMs)
            (sample.timeMs, sample.bpm),
      })
        HrSample(timeMs: timeMs, bpm: bpm),
    ];
  }

  BatteryFeatureDay _buildFeature(
    BatteryDaySummary summary,
    List<HrSample> samples,
    int? spikeCount,
  ) {
    final oldLabels = _features[summary.date]?.labels;
    final next = batteryDateKey(
      batteryCalendarDate(summary.date).add(const Duration(days: 1)),
    );
    final nextDay = _days[next] ?? _live[next];
    return buildBatteryFeatureDay(
      summary: summary,
      samples: samples,
      previousRowsByDate: _features.map(
        (date, day) => MapEntry(date, day.rows),
      ),
      scoresByDate: {
        if (oldLabels?.nextDayLegsPresent case final legs?)
          next: (scoreValue: oldLabels?.nextDayScoreValue, legsPresent: legs)
        else if (nextDay != null)
          next: (
            scoreValue: nextDay.scoreValue,
            legsPresent: nextDay.legsPresent,
          ),
      },
      spikeCount: spikeCount,
    );
  }

  Future<void> recordMorningScore(
    String date,
    BatteryScore score, {
    required EnergyBatteryStoreStamp stamp,
  }) => _mutate(stamp, () {
    final previous = batteryDateKey(
      batteryCalendarDate(date).subtract(const Duration(days: 1)),
    );
    final feature = _features[previous];
    if (feature == null) return;
    _features[previous] = feature.withLabels(
      BatteryFeatureLabels(
        nextDayScoreValue: score.scoreValue,
        nextDayLegsPresent: score.legsPresent,
        spikeCount: feature.labels.spikeCount,
        finalSummary: feature.labels.finalSummary,
      ),
    );
  });

  Future<void> setStartOverride(
    String date,
    int tierSteps, {
    required EnergyBatteryStoreStamp stamp,
  }) => _mutate(stamp, () {
    if (_days.containsKey(date)) return;
    if (tierSteps == 0) {
      _startOverrides.remove(date);
    } else {
      _startOverrides[date] = tierSteps;
    }
  });

  /// Whether the finalized day immediately preceding [date] closed Over
  /// (remaining at or below zero, or persisted with [BatteryDaySummary.crashFlag]).
  bool previousDayCrashed(String date) {
    final previousDate = batteryDateKey(
      batteryCalendarDate(date).subtract(const Duration(days: 1)),
    );
    final previous = _days[previousDate];
    if (previous == null) return false;
    return previous.crashFlag ||
        (previous.endRemainingPercent != null &&
            batteryIsOver(previous.endRemainingPercent!));
  }

  BatteryMorningStart morningStartFor(String date, BatteryScoreInputs inputs) {
    final closed = _days[date];
    if (closed != null) {
      return BatteryMorningStart(
        startPercent: closed.startPercent,
        hold: closed.hold,
      );
    }
    final previousDate = batteryDateKey(
      batteryCalendarDate(date).subtract(const Duration(days: 1)),
    );
    final previous = _days[previousDate];
    return computeBatteryMorningStart(
      scoreValue: inputs.scoreValue,
      legsPresent: inputs.legsPresent,
      rhrAboveBaseline: inputs.rhrAboveBaseline,
      previousStartPercent: previous?.startPercent,
      previousEndRemainingPercent:
          previous?.endRemainingPercent ??
          (previous?.crashFlag == true ? 0.0 : null),
      tierSteps: _startOverrides[date] ?? 0,
    );
  }

  static double? _historicalRhrBaseline(
    Map<String, DailyBiometrics> rows,
    String date,
  ) {
    final dates = rows.keys.where((d) => d.compareTo(date) < 0).toList()
      ..sort((a, b) => b.compareTo(a));
    final values = <double>[];
    for (final d in dates) {
      final bpm = rows[d]?.restingHrBpm;
      if (bpm == null || bpm <= 0) continue;
      values.add(bpm.toDouble());
      if (values.length >= baselineWindowDays) break;
    }
    if (values.length < baselineMinDays) return null;
    final baseline = medianOf(values);
    return baseline > 0 ? baseline : null;
  }

  /// Extracts a day's battery score inputs from an already-loaded history map
  /// using the landed [DailyBiometrics.dailyScore] and its persisted leg
  /// components, plus the sanitized trailing historical RHR baseline.
  static BatteryScoreInputs scoreInputsFromHistory(
    Map<String, DailyBiometrics> rows,
    String date,
  ) {
    final row = rows[date];
    final landedScore = row?.dailyScore;
    final legsPresent = landedScore == null
        ? 0
        : [
            row?.scoreSleep,
            row?.scoreHrv,
            row?.scoreRestingHr,
          ].nonNulls.length;
    final baseline = _historicalRhrBaseline(rows, date);
    final rhr = row?.restingHrBpm;
    return (
      scoreValue: landedScore,
      legsPresent: legsPresent,
      rhrBaseline: baseline,
      rhrAboveBaseline:
          baseline != null &&
          rhr != null &&
          rhr > 0 &&
          (rhr - baseline) / baseline * 100 > chipNormalDeadbandPercent,
    );
  }

  /// Reads a day's landed Daily Score inputs and historical RHR baseline.
  Future<BatteryScoreInputs?> readScoreInputs(
    String date, {
    HealthHistoryStore? history,
  }) async {
    final stamp = ownerStamp;
    final source = history ?? HealthHistoryStore.instance;
    final historyStamp = source.ownerStamp;
    if (!_accepts(stamp) || historyStamp.email != stamp.email) return null;
    final rows = await source.readAll();
    if (!_accepts(stamp) || !source.stampIsCurrent(historyStamp)) return null;
    return scoreInputsFromHistory(rows, date);
  }

  Future<void> updateCalibration({
    required String asOfDate,
    required EnergyBatteryStoreStamp stamp,
    bool crashHold = false,
    int requiredDays = CALIBRATION_VALID_DAYS,
  }) => _mutate(stamp, () {
    final days = [
      for (final day in _days.values)
        if (day.calibrationValidFlag && day.date.compareTo(asOfDate) < 0)
          BatteryCalibrationDay(
            date: day.date,
            hasData: true,
            wakingCoverageMinutes: day._coverageMinutes,
            euSpent: day.euSpent,
          ),
    ];
    final current = _calibration;
    if (current == null) {
      final b0 = calibrateBatteryB0(days, requiredDays: requiredDays);
      if (b0 != null) {
        _calibration = BatteryCalibrationState(b0: b0, setOn: asOfDate);
      }
      return;
    }
    final prior = batteryCalendarDate(
      current.lastRefinementDate ?? current.setOn,
    );
    final elapsed = batteryCalendarDate(asOfDate).difference(prior);
    final weeks = elapsed.inDays ~/ DateTime.daysPerWeek;
    if (weeks <= 0) return;
    _calibration = BatteryCalibrationState(
      b0: refineBatteryB0(
        currentB0: current.b0,
        days: days,
        asOfDate: asOfDate,
        elapsed: elapsed,
        crashHold: crashHold || previousDayCrashed(asOfDate),
      ),
      setOn: current.setOn,
      lastRefinementDate: batteryDateKey(
        prior.add(Duration(days: weeks * DateTime.daysPerWeek)),
      ),
    );
  });
}
