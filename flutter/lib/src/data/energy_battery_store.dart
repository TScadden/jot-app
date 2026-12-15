import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show IsolateNameServer;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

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
    this.aggregateDerived = false,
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
  final bool aggregateDerived;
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
    if (aggregateDerived) 'aggregateDerived': true,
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
      aggregateDerived: json['aggregateDerived'] as bool? ?? false,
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
  static const _epochKey = '${storageKey}_epoch';
  static const _writerLock = '${storageKey}_writer';
  static const _clearLock = '${storageKey}_clear';
  static const _memoryFence = '${storageKey}_memory_fence';
  static const _storage = FlutterSecureStorage();

  Future<String?> Function(String) _read = (key) => _storage.read(key: key);
  Future<void> Function(String, String) _write = (key, value) =>
      _storage.write(key: key, value: value);
  Future<void> Function(String) _delete = (key) => _storage.delete(key: key);
  late Future<String?> Function() _readEpoch = _readEpochFile;
  late Future<void> Function(String) _writeEpoch = _writeEpochFile;
  File? _epochFile;

  void debugSetStore({
    required Future<String?> Function(String) read,
    required Future<void> Function(String, String) write,
    required Future<void> Function(String) delete,
  }) {
    _read = read;
    _write = write;
    _delete = delete;
    _readEpoch = () => read(_epochKey);
    _writeEpoch = (epoch) => write(_epochKey, epoch);
  }

  Future<File> _resolveEpochFile() async => _epochFile ??= File(
    '${(await getApplicationSupportDirectory()).path}/$_epochKey',
  );

  Future<String?> _readEpochFile() async {
    final file = await _resolveEpochFile();
    try {
      return await file.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  Future<void> _writeEpochFile(String epoch) async {
    final file = await _resolveEpochFile();
    final pending = File('${file.path}.pending');
    // Flush the revocation separately from secure storage's async writes.
    await pending.writeAsString(epoch, flush: true);
    await pending.rename(file.path);
  }

  final _days = <String, BatteryDaySummary>{};
  final _live = <String, BatteryDaySummary>{};
  final _samples = <String, List<HrSample>>{};
  final _features = <String, BatteryFeatureDay>{};
  final _startOverrides = <String, int>{};
  BatteryCalibrationState? _calibration;
  String? _ownerEmail;
  int _generation = 0;
  int _loadedPersistedGeneration = 0;
  String? _epoch;
  SendPort? _loadedMemoryFence;
  bool _loaded = false;
  Future<void>? _disk;
  int _diskPending = 0;

  EnergyBatteryStoreStamp get ownerStamp {
    _forgetRevokedSession();
    return (email: _ownerEmail, generation: _generation);
  }

  bool stampIsCurrent(EnergyBatteryStoreStamp stamp) => stamp == ownerStamp;

  bool _accepts(EnergyBatteryStoreStamp stamp) =>
      isLoaded && stamp.email != null && stampIsCurrent(stamp);

  static SendPort? get _currentMemoryFence =>
      IsolateNameServer.lookupPortByName(_memoryFence);

  void _forgetRevokedSession() {
    if (_loaded && _loadedMemoryFence != _currentMemoryFence) _reset(null);
  }

  // Each Android WorkManager engine shares the app process's name server.
  // Keep the clear lock independent so revocation never queues behind a writer.
  static Future<T> _withLock<T>(String name, Future<T> Function() run) async {
    final ticket = RawReceivePort();
    try {
      while (!IsolateNameServer.registerPortWithName(ticket.sendPort, name)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      try {
        return await run();
      } finally {
        IsolateNameServer.removePortNameMapping(name);
      }
    } finally {
      ticket.close();
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    Future<T> body() async {
      try {
        return await operation();
      } finally {
        _diskPending--;
        if (_diskPending == 0) {
          _disk = null;
        }
      }
    }

    // Start an idle queue from a fresh microtask in the caller's zone rather
    // than chaining off a retained completed tail future from an earlier zone
    // (e.g., an earlier widget test's FakeAsync zone).
    final queued = _diskPending == 0
        ? Future<T>.microtask(body)
        : _disk!.then((_) => body());
    _diskPending++;
    _disk = queued.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return queued;
  }

  void _reset(String? owner) {
    _ownerEmail = owner;
    _generation++;
    _loadedPersistedGeneration = 0;
    _epoch = null;
    _loadedMemoryFence = null;
    _loaded = false;
    _days.clear();
    _live.clear();
    _samples.clear();
    _features.clear();
    _startOverrides.clear();
    _calibration = null;
  }

  Future<void> _clearDisk() => _withLock(_clearLock, () async {
    final token = RawReceivePort();
    IsolateNameServer.removePortNameMapping(_memoryFence);
    IsolateNameServer.registerPortWithName(token.sendPort, _memoryFence);
    token.close();

    final random = math.Random.secure();
    final epoch = base64UrlEncode(
      List.generate(16, (_) => random.nextInt(256)),
    );
    await _writeEpoch(epoch);
    await _delete(storageKey);
  });

  Future<void> clear() async {
    _reset(null);
    await _clearDisk();
  }

  Future<void> warmFromDisk({String? currentEmail}) {
    final expected = currentEmail?.trim().toLowerCase();
    if (expected == null || expected.isEmpty) return Future.value();
    _forgetRevokedSession();
    if (expected != _ownerEmail) _reset(expected);
    final stamp = ownerStamp;
    return _enqueue(
      () => _withLock(_writerLock, () async {
        while (stampIsCurrent(stamp) && !_loaded) {
          // Wait for a clear already in progress only long enough to sample its
          // fence. Holding this lock across a blob read would stall logout.
          final fence = await _withLock(
            _clearLock,
            () async => _currentMemoryFence,
          );
          var blob = _decodeBlob(await _read(storageKey));
          final epoch = await _readEpoch();
          if (!stampIsCurrent(stamp)) return;
          if (fence != _currentMemoryFence) continue;
          if (blob != null && blob['ownerEpoch'] != epoch) {
            // Serialized with persists so a scrub cannot erase a fresh write.
            await _delete(storageKey);
            blob = null;
          } else if (blob != null && blob['ownerEmail'] != expected) {
            await _clearDisk();
            continue;
          }
          if (!stampIsCurrent(stamp)) return;
          if (fence != _currentMemoryFence) continue;
          if (blob != null) _adopt(blob);
          _epoch = epoch;
          _loadedMemoryFence = fence;
          _loaded = true;
        }
      }),
    );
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

  static _BatteryBlobSnapshot _parseBlob(Map<String, dynamic> blob) {
    final days = <String, BatteryDaySummary>{};
    final live = <String, BatteryDaySummary>{};
    final samples = <String, List<HrSample>>{};
    final features = <String, BatteryFeatureDay>{};
    final startOverrides = <String, int>{};
    BatteryCalibrationState? calibrationState;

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

    restore('days', days, summary);
    restore('live', live, summary);
    restore('samples', samples, (date, data) {
      if (!days.containsKey(date) && !live.containsKey(date)) return null;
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
    restore('features', features, (date, data) {
      final day = days[date];
      return day == null
          ? null
          : BatteryFeatureDay.fromJson(_object(data), day);
    });
    restore('startOverrides', startOverrides, (_, data) => data as int);
    final calibration = _object(blob['calibration']);
    if (calibration['b0'] case final num b0 when b0.isFinite && b0 >= 15) {
      if (calibration['setOn'] is String &&
          (calibration['lastRefinementDate'] == null ||
              calibration['lastRefinementDate'] is String)) {
        calibrationState = BatteryCalibrationState._fromJson(calibration);
      }
    }
    final rawGen = blob['persistedGeneration'];
    final persistedGeneration = rawGen is int && rawGen > 0 ? rawGen : 1;
    return _BatteryBlobSnapshot(
      days: days,
      live: live,
      samples: samples,
      features: features,
      startOverrides: startOverrides,
      calibration: calibrationState,
      persistedGeneration: persistedGeneration,
    );
  }

  void _adopt(Map<String, dynamic> blob) {
    final snapshot = _parseBlob(blob);
    _days
      ..clear()
      ..addAll(snapshot.days);
    _live
      ..clear()
      ..addAll(snapshot.live);
    _samples
      ..clear()
      ..addAll(snapshot.samples);
    _features
      ..clear()
      ..addAll(snapshot.features);
    _startOverrides
      ..clear()
      ..addAll(snapshot.startOverrides);
    _calibration = snapshot.calibration;
    _loadedPersistedGeneration = snapshot.persistedGeneration;
  }

  void _mergeFromDisk(
    _BatteryBlobSnapshot disk, {
    required Set<String> touchedDates,
    required bool touchedCalibration,
    String? overrideDate,
  }) {
    final mergedDays = <String, BatteryDaySummary>{};
    final mergedLive = <String, BatteryDaySummary>{};
    final mergedSamples = <String, List<HrSample>>{};
    final mergedFeatures = <String, BatteryFeatureDay>{};

    final closedDates = <String>{...disk.days.keys, ..._days.keys};
    for (final date in closedDates) {
      final diskDay = disk.days[date];
      final localDay = _days[date];
      final bool useLocal;
      if (diskDay == null) {
        useLocal = true;
      } else if (localDay == null) {
        useLocal = false;
      } else if (diskDay.aggregateDerived != localDay.aggregateDerived) {
        useLocal = !localDay.aggregateDerived;
      } else if (localDay.computedAtMs > diskDay.computedAtMs) {
        useLocal = true;
      } else if (diskDay.computedAtMs > localDay.computedAtMs) {
        useLocal = false;
      } else {
        useLocal = touchedDates.contains(date);
      }
      mergedDays[date] = useLocal ? localDay! : diskDay!;
      final samples = useLocal
          ? (_samples[date] ?? disk.samples[date])
          : (disk.samples[date] ?? _samples[date]);
      if (samples != null) mergedSamples[date] = samples;
      final feature = useLocal
          ? (_features[date] ?? disk.features[date])
          : (disk.features[date] ?? _features[date]);
      if (feature != null) mergedFeatures[date] = feature;
    }

    final liveDates = <String>{...disk.live.keys, ..._live.keys}
      ..removeAll(closedDates);
    for (final date in liveDates) {
      final diskDay = disk.live[date];
      final localDay = _live[date];
      final bool useLocal;
      if (diskDay == null) {
        useLocal = true;
      } else if (localDay == null) {
        useLocal = false;
      } else if (diskDay.aggregateDerived != localDay.aggregateDerived) {
        useLocal = !localDay.aggregateDerived;
      } else if (localDay.computedAtMs > diskDay.computedAtMs) {
        useLocal = true;
      } else if (diskDay.computedAtMs > localDay.computedAtMs) {
        useLocal = false;
      } else {
        useLocal = touchedDates.contains(date);
      }
      mergedLive[date] = useLocal ? localDay! : diskDay!;
      final samples = useLocal
          ? (_samples[date] ?? disk.samples[date])
          : (disk.samples[date] ?? _samples[date]);
      if (samples != null) mergedSamples[date] = samples;
    }

    final mergedOverrides = Map<String, int>.of(disk.startOverrides);
    if (overrideDate != null) {
      if (_startOverrides.containsKey(overrideDate)) {
        mergedOverrides[overrideDate] = _startOverrides[overrideDate]!;
      } else {
        mergedOverrides.remove(overrideDate);
      }
    }
    mergedOverrides.removeWhere((date, _) => mergedDays.containsKey(date));

    final BatteryCalibrationState? mergedCalibration;
    if (disk.calibration == null) {
      mergedCalibration = _calibration;
    } else if (_calibration == null) {
      mergedCalibration = disk.calibration;
    } else if (touchedCalibration) {
      final diskDate =
          disk.calibration!.lastRefinementDate ?? disk.calibration!.setOn;
      final localDate = _calibration!.lastRefinementDate ?? _calibration!.setOn;
      mergedCalibration = localDate.compareTo(diskDate) >= 0
          ? _calibration
          : disk.calibration;
    } else {
      mergedCalibration = disk.calibration;
    }

    _days
      ..clear()
      ..addAll(mergedDays);
    _live
      ..clear()
      ..addAll(mergedLive);
    _samples
      ..clear()
      ..addAll(mergedSamples);
    _features
      ..clear()
      ..addAll(mergedFeatures);
    _startOverrides
      ..clear()
      ..addAll(mergedOverrides);
    _calibration = mergedCalibration;
  }

  /// A late write can land bytes, but it cannot change the separate owner epoch.
  Future<void> _persist(
    EnergyBatteryStoreStamp stamp, {
    Set<String> touchedDates = const {},
    bool touchedCalibration = false,
    String? overrideDate,
  }) async {
    if (!_accepts(stamp)) return;
    final raw = await _read(storageKey);
    final epoch = await _readEpoch();
    if (!_accepts(stamp)) return;
    if (_epoch != epoch) {
      _reset(null);
      return;
    }

    final int nextGeneration;
    if (raw == null) {
      if (_loadedPersistedGeneration > 0) {
        _reset(null);
        return;
      }
      nextGeneration = 1;
    } else {
      final diskBlob = _decodeBlob(raw);
      if (diskBlob == null ||
          diskBlob['ownerEmail'] != _ownerEmail ||
          diskBlob['ownerEpoch'] != epoch) {
        _reset(null);
        return;
      }
      final disk = _parseBlob(diskBlob);
      if (disk.persistedGeneration > _loadedPersistedGeneration) {
        _mergeFromDisk(
          disk,
          touchedDates: touchedDates,
          touchedCalibration: touchedCalibration,
          overrideDate: overrideDate,
        );
      }
      nextGeneration = disk.persistedGeneration + 1;
    }

    await _write(
      storageKey,
      jsonEncode({
        'ownerEmail': _ownerEmail,
        if (epoch != null) 'ownerEpoch': epoch,
        'persistedGeneration': nextGeneration,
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
    if (epoch != await _readEpoch()) {
      await _delete(storageKey);
      if (_accepts(stamp)) _reset(null);
      return;
    }
    if (_accepts(stamp)) {
      _loadedPersistedGeneration = nextGeneration;
    }
  }

  Future<BatteryDaySummary?> readSummary(String date) async =>
      isLoaded ? _days[date] : null;

  /// Read-only in-memory lookup of a day's persisted or live summary. Never
  /// recomputes from raw samples.
  BatteryDaySummary? peekDay(String date) =>
      isLoaded ? _days[date] ?? _live[date] : null;

  String? get ownerEmail => ownerStamp.email;

  bool get isLoaded {
    _forgetRevokedSession();
    return _loaded;
  }

  bool hasStoredSamples(String date) {
    final rows = isLoaded ? _samples[date] : null;
    return rows != null && rows.isNotEmpty;
  }

  int validCalibrationDayCount({String? beforeDate}) =>
      (isLoaded ? _days.values : const <BatteryDaySummary>[])
          .where(
            (day) =>
                day.calibrationValidFlag &&
                (beforeDate == null ||
                    isDateInBatteryTrailingWindow(day.date, beforeDate)),
          )
          .length;

  /// Returns live (not yet finalized) dates strictly earlier than [today],
  /// sorted ascending.
  List<String> unfinalizedPastDates(String today) => isLoaded
      ? (_live.keys.where((date) => date.compareTo(today) < 0).toList()..sort())
      : [];

  BatteryCalibrationState? get calibration => isLoaded ? _calibration : null;

  Future<BatteryFeatureDay?> readFeatureDay(String date) async =>
      isLoaded ? _features[date] : null;

  Future<BatteryDayView?> loadDay(
    String date, {
    required Future<List<HrSample>> Function(String) sampleProvider,
  }) async {
    if (!isLoaded) return null;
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

  Future<void> _mutate(
    EnergyBatteryStoreStamp stamp,
    void Function() change, {
    Set<String> touchedDates = const {},
    bool touchedCalibration = false,
    String? overrideDate,
  }) => _enqueue(
    () => _withLock(_writerLock, () async {
      if (!_accepts(stamp)) return;
      change();
      await _persist(
        stamp,
        touchedDates: touchedDates,
        touchedCalibration: touchedCalibration,
        overrideDate: overrideDate,
      );
    }),
  );

  /// Seeds aggregate-derived summaries for past dates that have neither a
  /// persisted/live summary nor stored sample pairs. Idempotent: never
  /// duplicates an existing summary or downgrades a walked summary.
  Future<void> seedAggregateSummaries(
    List<BatteryDaySummary> summaries, {
    required EnergyBatteryStoreStamp stamp,
  }) => _enqueue(
    () => _withLock(_writerLock, () async {
      if (!_accepts(stamp)) return;
      final touched = <String>{};
      for (final summary in summaries) {
        if (summary.version != BatteryDaySummary.currentVersion ||
            !summary.aggregateDerived) {
          continue;
        }
        final date = summary.date;
        if (_days.containsKey(date) ||
            _live.containsKey(date) ||
            hasStoredSamples(date)) {
          continue;
        }
        _days[date] = summary;
        touched.add(date);
      }
      if (touched.isEmpty) return;
      await _persist(stamp, touchedDates: touched);
    }),
  );

  Future<void> finalizeDay(
    BatteryDaySummary summary, {
    required EnergyBatteryStoreStamp stamp,
    int? spikeCount,
  }) => _mutate(stamp, () {
    final existing = _days[summary.date];
    if (summary.version != BatteryDaySummary.currentVersion ||
        (existing != null &&
            (!existing.aggregateDerived || summary.aggregateDerived))) {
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
  }, touchedDates: {summary.date});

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
    if (closed != null && closed.aggregateDerived && batch.isEmpty) return;
    if (closed != null &&
        !closed.aggregateDerived &&
        (closed._coverageMinutes > 0 || closed.euSpent > 0) &&
        retained == null &&
        !samplesAreComplete) {
      throw StateError('A complete HR series is required to revise $date.');
    }
    final merged = retained == null || samplesAreComplete
        ? batch
        : _mergeSamples(date, [...retained, ...batch]);
    final atMs = math.max(previous?.computedAtMs ?? computedAtMs, computedAtMs);
    final base = closed == null || closed.aggregateDerived ? daySeed : closed;
    final summary = base._withSamples(merged, atMs);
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
  }, touchedDates: {daySeed.date});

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
  }) {
    final previous = batteryDateKey(
      batteryCalendarDate(date).subtract(const Duration(days: 1)),
    );
    return _mutate(stamp, () {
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
    }, touchedDates: {previous});
  }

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
  }, overrideDate: date);

  /// Whether the finalized day immediately preceding [date] closed Over
  /// (remaining at or below zero, or persisted with [BatteryDaySummary.crashFlag]).
  bool previousDayCrashed(String date) {
    if (!isLoaded) return false;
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
    _forgetRevokedSession();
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
        : [row?.scoreSleep, row?.scoreHrv, row?.scoreRestingHr].nonNulls.length;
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
    final first = batteryTrailingWindowStart(asOfDate);
    final days = [
      for (final day in _days.values)
        if (day.calibrationValidFlag &&
            day.date.compareTo(first) >= 0 &&
            day.date.compareTo(asOfDate) < 0)
          BatteryCalibrationDay(
            date: day.date,
            hasData: true,
            wakingCoverageMinutes: math.max(480.0, day._coverageMinutes),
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
  }, touchedCalibration: true);
}

class _BatteryBlobSnapshot {
  const _BatteryBlobSnapshot({
    required this.days,
    required this.live,
    required this.samples,
    required this.features,
    required this.startOverrides,
    required this.calibration,
    required this.persistedGeneration,
  });

  final Map<String, BatteryDaySummary> days;
  final Map<String, BatteryDaySummary> live;
  final Map<String, List<HrSample>> samples;
  final Map<String, BatteryFeatureDay> features;
  final Map<String, int> startOverrides;
  final BatteryCalibrationState? calibration;
  final int persistedGeneration;
}
