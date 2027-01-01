import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart' show compute;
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

/// The process-wide session authority a capture was admitted under.
///
/// A capture takes it once, before its first await, with
/// [EnergyBatteryStore.sessionFence] and hands it to
/// [EnergyBatteryStore.admitCapture]. Logout and account deletion rotate the
/// underlying fence, so work admitted before a clear can never bind to, or
/// mutate under, a later session.
class BatterySessionFence {
  const BatterySessionFence._(this._port);

  final SendPort? _port;

  @override
  bool operator ==(Object other) =>
      other is BatterySessionFence && other._port == _port;

  @override
  int get hashCode => _port.hashCode;
}
/// Owner-fenced episode state. A true zero is non-positive; missing or
/// invalid data never creates or changes an observation. The last HR sample
/// timestamp (not the time a cache was rebuilt) orders observations.
typedef _BatteryDepletionObservation = ({
  String date,
  int sampleAtMs,
  bool positive,
});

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

  /// Fail-closed revocation marker kept in secure storage, a channel that is
  /// independent of the epoch file. It names the epoch a clear could not
  /// replace, so that epoch stays unreadable until a later authorized session
  /// republishes a fresh one.
  static const _revokedKey = '${storageKey}_revoked';

  /// A clear waits this long for its blob delete, then completes. Durable
  /// revocation is already published; a delete queued behind a held native
  /// write stays dispatched, in order, and finishes in the background.
  static const _scrubGrace = Duration(milliseconds: 100);

  /// A contended lock is probed for a live holder after this long, and taken
  /// over after two consecutive failed probes of the same holder.
  static const _lockProbeAfter = Duration(milliseconds: 250);
  static const _lockProbeTimeout = Duration(milliseconds: 400);
  static const _storage = FlutterSecureStorage();

  Future<String?> Function(String) _read = (key) => _storage.read(key: key);
  Future<void> Function(String, String) _write = (key, value) =>
      _storage.write(key: key, value: value);
  Future<void> Function(String) _delete = (key) => _storage.delete(key: key);
  late Future<String?> Function() _readEpoch = _readEpochFile;
  late Future<void> Function(String) _writeEpoch = _writeEpochFile;
  File? _epochFile;

  bool _useWorkerIsolates = true;

  void debugSetStore({
    required Future<String?> Function(String) read,
    required Future<void> Function(String, String) write,
    required Future<void> Function(String) delete,
    bool useWorkerIsolates = false,
  }) {
    _useWorkerIsolates = useWorkerIsolates;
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
  _BatteryDepletionObservation? _depletionObservation;
  String? _firstBoundDate;
  String? _recentHistoryCheckedFor;
  bool _recentHistoryComplete = false;

  /// Null means no backfill pass has reached the Battery for this date and
  /// account yet; false means some recent days could not be assessed.
  bool? recentHistoryCompleteFor(String date) {
    if (!isLoaded || _recentHistoryCheckedFor != date) return null;
    return _recentHistoryComplete;
  }

  void noteRecentHistoryCheck({
    required EnergyBatteryStoreStamp stamp,
    required String date,
    required bool complete,
  }) {
    if (!_accepts(stamp)) return;
    if (_recentHistoryCheckedFor == date && _recentHistoryComplete) return;
    _recentHistoryCheckedFor = date;
    _recentHistoryComplete = complete;
  }
  String? _ownerEmail;
  int _generation = 0;
  int _loadedPersistedGeneration = 0;
  // Single committed snapshot cache. Compare the actual bytes, not merely
  // a version which could be reused by another isolate/account after clear.
  String? _lastCommittedRaw;
  ({Object? ownerEmail, Object? ownerEpoch, _BatteryBlobSnapshot snapshot})?
      _lastCommittedDecoded;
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

  /// The session authority a capture holds at admission. Sample it before the
  /// capture's first await and pass it to [admitCapture].
  static BatterySessionFence get sessionFence =>
      BatterySessionFence._(_currentMemoryFence);

  // Each Android WorkManager engine shares the app process's name server.
  // Keep the clear lock independent so revocation never queues behind a writer.
  //
  // A holder answers liveness probes on its ticket port. WorkManager can
  // destroy an engine without running the holder's `finally`, which leaves the
  // name mapped to a port nobody listens on. A waiter that has been contended
  // for a while probes the holder; two consecutive unanswered probes of the
  // same holder mean its engine is gone, and the waiter takes the name over.
  // A live holder always answers (its event loop is free while it awaits), so
  // exclusion for live holders is preserved.
  static Future<T> _withLock<T>(String name, Future<T> Function() run) async {
    final ticket = RawReceivePort((Object? message) {
      if (message is SendPort) message.send(true);
    });
    try {
      final contended = Stopwatch()..start();
      SendPort? suspect;
      var unanswered = 0;
      while (!IsolateNameServer.registerPortWithName(ticket.sendPort, name)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (contended.elapsed < _lockProbeAfter) continue;
        final holder = IsolateNameServer.lookupPortByName(name);
        if (holder == null) {
          suspect = null;
          unanswered = 0;
          continue;
        }
        if (holder != suspect) {
          suspect = holder;
          unanswered = 0;
        }
        if (await _holderAnswers(holder)) {
          unanswered = 0;
          contended.reset();
          continue;
        }
        if (++unanswered >= 2 &&
            _takeOver(name, dead: holder, mine: ticket.sendPort)) {
          break;
        }
      }
      try {
        return await run();
      } finally {
        // Only the current holder releases: a holder that was wrongly taken
        // over must not remove its successor's mapping.
        if (IsolateNameServer.lookupPortByName(name) == ticket.sendPort) {
          IsolateNameServer.removePortNameMapping(name);
        }
      }
    } finally {
      ticket.close();
    }
  }

  static Future<bool> _holderAnswers(SendPort holder) async {
    final answered = Completer<bool>();
    final reply = RawReceivePort((Object? _) {
      if (!answered.isCompleted) answered.complete(true);
    });
    try {
      holder.send(reply.sendPort);
      return await answered.future.timeout(
        _lockProbeTimeout,
        onTimeout: () => false,
      );
    } finally {
      reply.close();
    }
  }

  /// Replaces [dead] with [mine] as the holder of [name]. The check, removal
  /// and registration run with no await between them, under a short guard
  /// name, so two waiters cannot both take over the same orphan.
  static bool _takeOver(
    String name, {
    required SendPort dead,
    required SendPort mine,
  }) {
    final guardName = '${name}_takeover';
    final guard = RawReceivePort();
    try {
      if (!IsolateNameServer.registerPortWithName(guard.sendPort, guardName)) {
        return false;
      }
      try {
        if (IsolateNameServer.lookupPortByName(name) != dead) return false;
        IsolateNameServer.removePortNameMapping(name);
        return IsolateNameServer.registerPortWithName(mine, name);
      } finally {
        IsolateNameServer.removePortNameMapping(guardName);
      }
    } finally {
      guard.close();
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
    _lastCommittedRaw = null;
    _lastCommittedDecoded = null;
    _epoch = null;
    _loadedMemoryFence = null;
    _loaded = false;
    _days.clear();
    _live.clear();
    _samples.clear();
    _features.clear();
    _startOverrides.clear();
    _calibration = null;
    _depletionObservation = null;
    _firstBoundDate = null;
    _recentHistoryCheckedFor = null;
    _recentHistoryComplete = false;
  }

  /// Rotates the memory fence and publishes durable revocation of every blob
  /// written under the previous epoch. Returns the new fence, or null when
  /// [guarded] and the fence is no longer [admission] (the caller was revoked
  /// and must not clear a newer session's data).
  ///
  /// Durable revocation is the epoch file. When that cannot be written, the
  /// failed epoch is recorded in secure storage instead, so cold readers stay
  /// closed until an authorized session republishes. Only if neither channel
  /// takes the write does this throw (after a best-effort scrub).
  Future<SendPort?> _revokeOwnerData({
    bool guarded = false,
    SendPort? admission,
    bool deleteBlob = true,
  }) => _withLock(_clearLock, () async {
    if (guarded && admission != _currentMemoryFence) return null;
    final token = RawReceivePort();
    final fence = token.sendPort;
    IsolateNameServer.removePortNameMapping(_memoryFence);
    IsolateNameServer.registerPortWithName(fence, _memoryFence);
    token.close();

    final random = math.Random.secure();
    final epoch = base64UrlEncode(
      List.generate(16, (_) => random.nextInt(256)),
    );
    try {
      await _writeEpoch(epoch);
    } catch (error, stack) {
      var unpublished = '*';
      try {
        unpublished = (await _readEpoch()) ?? '';
      } catch (_) {}
      try {
        await _write(_revokedKey, unpublished);
      } catch (_) {
        // Neither durable channel took the revocation. Still dispatch the
        // delete so the bytes go, then report the failure.
        unawaited(_deleteBlobQuietly());
        Error.throwWithStackTrace(error, stack);
      }
    }
    if (deleteBlob) {
      // Dispatched now, so the plugin's FIFO worker runs it before any write a
      // later session dispatches. The clear is already durable: it does not
      // wait on a delete queued behind a held native write.
      await _deleteBlobQuietly().timeout(_scrubGrace, onTimeout: () {});
    }
    return fence;
  });

  static bool _revocationClosed(String? marker, String? epoch) =>
      marker != null && (marker == '*' || marker == (epoch ?? ''));

  Future<void> _deleteBlobQuietly() async {
    try {
      await _delete(storageKey);
    } catch (_) {
      // Stale bytes stay unreadable by epoch or marker; a later warm scrubs.
    }
  }

  /// Publishes a fresh epoch over a closed revocation marker. False leaves the
  /// store closed (storage still failing, or this caller was revoked).
  Future<bool> _recoverRevocation(SendPort? admission) =>
      _withLock(_clearLock, () async {
        if (admission != _currentMemoryFence) return false;
        try {
          final marker = await _read(_revokedKey);
          if (!_revocationClosed(marker, await _readEpoch())) return true;
          final random = math.Random.secure();
          await _writeEpoch(
            base64UrlEncode(List.generate(16, (_) => random.nextInt(256))),
          );
          await _delete(_revokedKey);
          return true;
        } catch (_) {
          return false;
        }
      });

  Future<void> clear() async {
    _reset(null);
    await _revokeOwnerData();
  }

  Future<void> warmFromDisk({String? currentEmail}) {
    final expected = currentEmail?.trim().toLowerCase();
    if (expected == null || expected.isEmpty) return Future.value();
    // The fence is sampled when the warm is requested, not when it finally
    // runs, so a warm queued or held across a clear aborts.
    return _warm(expected, _currentMemoryFence);
  }

  /// Binds a capture to the owner under the session authority it was admitted
  /// with, and returns the stamp for its battery mutations; null when the
  /// capture was revoked or could not bind. The stamp is only valid while this
  /// store stays loaded under [admission]: any later clear resets the store,
  /// so every mutation made with it aborts.
  Future<EnergyBatteryStoreStamp?> admitCapture({
    required String owner,
    required BatterySessionFence admission,
  }) async {
    final expected = owner.trim().toLowerCase();
    if (expected.isEmpty || admission._port != _currentMemoryFence) return null;
    if (!isLoaded || _ownerEmail != expected) {
      await _warm(expected, admission._port);
    }
    if (!isLoaded || _loadedMemoryFence != admission._port) return null;
    final stamp = ownerStamp;
    return stamp.email == expected ? stamp : null;
  }

  Future<void> _warm(String expected, SendPort? admission) {
    _forgetRevokedSession();
    if (expected != _ownerEmail) _reset(expected);
    final stamp = ownerStamp;
    return _enqueue(
      () => _withLock(_writerLock, () async {
        var admitted = admission;
        // Revoked work unbinds and stops; it never retries into a new epoch.
        void abort() {
          if (stampIsCurrent(stamp)) _reset(null);
        }

        while (stampIsCurrent(stamp) && !_loaded) {
          // Wait for a clear already in progress only long enough to sample its
          // fence. Holding this lock across a blob read would stall logout.
          final fence = await _withLock(
            _clearLock,
            () async => _currentMemoryFence,
          );
          if (fence != admitted) return abort();
          final raw = await _read(storageKey);
          final epoch = await _readEpoch();
          final marker = await _read(_revokedKey);
          var blob = await _decodeSnapshot(raw);
          if (!stampIsCurrent(stamp)) return;
          if (fence != _currentMemoryFence) return abort();
          if (marker != null && !_revocationClosed(marker, epoch)) {
            // An earlier failed clear was superseded by a published epoch.
            try {
              await _delete(_revokedKey);
            } catch (_) {}
          }
          if (_revocationClosed(marker, epoch)) {
            // A clear could not publish its epoch. Stay closed until storage
            // lets an authorized session publish a fresh one.
            if (!await _recoverRevocation(admitted) || !stampIsCurrent(stamp)) {
              return abort();
            }
            continue;
          }
          if (blob != null && blob.ownerEpoch != epoch) {
            // Serialized with persists so a scrub cannot erase a fresh write.
            await _delete(storageKey);
            blob = null;
          } else if (blob != null && blob.ownerEmail != expected) {
            final revoked = await _revokeOwnerData(
              guarded: true,
              admission: admitted,
              deleteBlob: false,
            );
            if (revoked == null) return abort();
            admitted = revoked;
            await _delete(storageKey);
            continue;
          }
          if (!stampIsCurrent(stamp)) return;
          if (fence != _currentMemoryFence) return abort();
          if (blob != null) {
            _adopt(blob.snapshot);
            _lastCommittedRaw = raw;
            _lastCommittedDecoded = blob;
          }
          // The day this battery first bound to its owner: the anchor the
          // calibration count runs forward from (Tyson's ruling,
          // Dec 17, 2026). Stamped once, at first warm; a blob written
          // before the field existed adopts the upgrade day the same way.
          _firstBoundDate ??= batteryDateKey(DateTime.now());
          _epoch = epoch;
          _loadedMemoryFence = fence;
          _loaded = true;
        }
      }),
    );
  }

  // JSON and model reconstruction both scale with retained raw HR history.
  // Never transfer the decoded dynamic JSON graph back to the UI isolate.
  Future<({Object? ownerEmail, Object? ownerEpoch, _BatteryBlobSnapshot snapshot})?>
      _decodeSnapshot(String? raw) async {
    if (raw == null) return null;
    if (raw == _lastCommittedRaw) return _lastCommittedDecoded;
    if (_useWorkerIsolates && raw.length >= 65536) {
      return compute(_decodeSnapshotWorker, raw);
    }
    return _decodeSnapshotWorker(raw);
  }

  static ({Object? ownerEmail, Object? ownerEpoch, _BatteryBlobSnapshot snapshot})?
      _decodeSnapshotWorker(String raw) {
    final blob = _decodeBlob(raw);
    if (blob == null) return null;
    return (ownerEmail: blob['ownerEmail'], ownerEpoch: blob['ownerEpoch'],
        snapshot: _parseBlob(blob));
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
    final rawBound = blob['firstBoundDate'];
    final observation = _object(blob['depletionObservation']);
    final date = observation['date'];
    final sampleAtMs = observation['sampleAtMs'];
    final positive = observation['positive'];
    final _BatteryDepletionObservation? depletion =
        date is String && sampleAtMs is int && sampleAtMs > 0 && positive is bool
            ? (date: date, sampleAtMs: sampleAtMs, positive: positive)
            : null;
    return _BatteryBlobSnapshot(
      days: days,
      live: live,
      samples: samples,
      features: features,
      startOverrides: startOverrides,
      calibration: calibrationState,
      depletionObservation: depletion,
      firstBoundDate: rawBound is String ? rawBound : null,
      persistedGeneration: persistedGeneration,
    );
  }

  void _adopt(_BatteryBlobSnapshot? snapshot) {
    _days
      ..clear()
      ..addAll(snapshot?.days ?? const {});
    _live
      ..clear()
      ..addAll(snapshot?.live ?? const {});
    _samples
      ..clear()
      ..addAll(snapshot?.samples ?? const {});
    _features
      ..clear()
      ..addAll(snapshot?.features ?? const {});
    _startOverrides
      ..clear()
      ..addAll(snapshot?.startOverrides ?? const {});
    _calibration = snapshot?.calibration;
    _depletionObservation = snapshot?.depletionObservation;
    // A snapshot from a blob written before the field existed carries no
    // bound date; keep the stamp this session already made rather than
    // losing the anchor to a rebase.
    _firstBoundDate = snapshot?.firstBoundDate ?? _firstBoundDate;
    _loadedPersistedGeneration = snapshot?.persistedGeneration ?? 0;
  }

  /// A late write can land bytes, but it cannot change the separate owner epoch.
  Future<void> _persist(EnergyBatteryStoreStamp stamp, String? epoch) async {
    if (!_accepts(stamp)) return;
    final nextGeneration = _loadedPersistedGeneration + 1;
    final request = (
      email: _ownerEmail, epoch: epoch, generation: nextGeneration,
      snapshot: _BatteryBlobSnapshot(
        days: Map.of(_days), live: Map.of(_live),
        samples: Map.of(_samples), features: Map.of(_features),
        startOverrides: Map.of(_startOverrides), calibration: _calibration,
        depletionObservation: _depletionObservation,
        firstBoundDate: _firstBoundDate, persistedGeneration: nextGeneration,
      ),
    );
    final large = _samples.values.fold<int>(
      0, (total, rows) => total + rows.length,
    ) >= 4096 || _features.length >= 7;
    final encoded = _useWorkerIsolates && large
        ? await compute(_encodeSnapshotWorker, request)
        : _encodeSnapshotWorker(request);
    if (!_accepts(stamp)) return;
    final currentEpoch = await _readEpoch();
    if (!_accepts(stamp)) return;
    if (epoch != currentEpoch) {
      _reset(null);
      return;
    }
    await _write(storageKey, encoded);
    if (epoch != await _readEpoch()) {
      await _delete(storageKey);
      if (_accepts(stamp)) _reset(null);
      return;
    }
    if (_accepts(stamp)) {
      _loadedPersistedGeneration = nextGeneration;
      _lastCommittedRaw = encoded;
      _lastCommittedDecoded = (ownerEmail: request.email,
          ownerEpoch: request.epoch, snapshot: request.snapshot);
    }
  }

  static String _encodeSnapshotWorker(({
    String? email, String? epoch, int generation, _BatteryBlobSnapshot snapshot,
  }) request) {
    final snapshot = request.snapshot;
    return jsonEncode({
      'ownerEmail': request.email,
      'ownerEpoch': ?request.epoch,
      'persistedGeneration': request.generation,
      'days': snapshot.days.map((date, day) => MapEntry(date, day.toJson())),
      'live': snapshot.live.map((date, day) => MapEntry(date, day.toJson())),
      'samples': snapshot.samples.map((date, rows) => MapEntry(date, [
        for (final row in rows) [row.timeMs, row.bpm],
      ])),
      'features': snapshot.features.map((date, day) => MapEntry(date, day.toJson())),
      'startOverrides': snapshot.startOverrides,
      'calibration': snapshot.calibration?._toJson(),
      if (snapshot.depletionObservation case final observation?)
        'depletionObservation': {
          'date': observation.date,
          'sampleAtMs': observation.sampleAtMs,
          'positive': observation.positive,
        },
      'firstBoundDate': ?snapshot.firstBoundDate,
    });
  }

  Future<BatteryDaySummary?> readSummary(String date) async =>
      isLoaded ? _days[date] : null;

  /// Read-only in-memory lookup of a day's persisted or live summary. Never
  /// recomputes from raw samples.
  BatteryDaySummary? peekDay(String date) =>
      isLoaded ? _days[date] ?? _live[date] : null;

  String? get ownerEmail => ownerStamp.email;

  /// The date this battery first bound to its current owner — the
  /// account-creation anchor the calibration count runs forward from.
  /// Null until the store has warmed for an owner.
  String? get firstBoundDate => isLoaded ? _firstBoundDate : null;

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
                    (isDateInBatteryTrailingWindow(day.date, beforeDate) &&
                        isBatteryCalibrationDayEligible(
                          date: day.date,
                          asOfDate: beforeDate,
                          firstBoundDate: _firstBoundDate,
                        ))),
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
    FutureOr<bool> Function() change,
  ) => _enqueue(
    () => _withLock(_writerLock, () async {
      if (!_accepts(stamp)) return;
      final raw = await _read(storageKey);
      final epoch = await _readEpoch();
      if (!_accepts(stamp)) return;
      final blob = await _decodeSnapshot(raw);
      if (!_accepts(stamp)) return;
      if (_epoch != epoch ||
          (blob == null && (raw != null || _loadedPersistedGeneration > 0)) ||
          (blob != null &&
              (blob.ownerEmail != stamp.email ||
                  blob.ownerEpoch != epoch))) {
        _reset(null);
        return;
      }

      // Rebase the operation on the committed state before applying its rules.
      final committed = blob?.snapshot;
      _adopt(committed);
      _lastCommittedRaw = raw;
      _lastCommittedDecoded = blob;
      try {
        if (await change() && _accepts(stamp)) await _persist(stamp, epoch);
      } catch (_) {
        if (_accepts(stamp)) _adopt(committed);
        rethrow;
      }
    }),
  );

  /// Adopt a background isolate's committed state without persisting anything.
  Future<void> adoptCommitted(EnergyBatteryStoreStamp stamp) =>
      _mutate(stamp, () => false);

  /// Seeds aggregate-derived summaries for past dates that have neither a
  /// persisted/live summary nor stored sample pairs. Idempotent: never
  /// duplicates an existing summary or downgrades a walked summary.
  Future<void> seedAggregateSummaries(
    List<BatteryDaySummary> summaries, {
    required EnergyBatteryStoreStamp stamp,
  }) => _mutate(stamp, () {
    var changed = false;
    for (final summary in summaries) {
      if (summary.version != BatteryDaySummary.currentVersion ||
          !summary.aggregateDerived) {
        continue;
      }
      final date = summary.date;
      if (_days.containsKey(date) ||
          _live.containsKey(date) ||
          _samples[date]?.isNotEmpty == true) {
        continue;
      }
      _days[date] = summary;
      changed = true;
    }
    return changed;
  });

  Future<void> finalizeDay(
    BatteryDaySummary summary, {
    required EnergyBatteryStoreStamp stamp,
    int? spikeCount,
  }) => _mutate(stamp, () async {
    final existing = _days[summary.date];
    if (summary.version != BatteryDaySummary.currentVersion ||
        (existing != null &&
            (!existing.aggregateDerived || summary.aggregateDerived))) {
      return false;
    }
    final date = summary.date;
    final live = _live[date];
    final samples = _samples[date];
    final finalized =
        live == null || samples == null || summary.aggregateDerived
        ? summary
        : await _summarizeSamples(
            summary, samples,
            math.max(summary.computedAtMs, live.computedAtMs),
          );
    if (!_accepts(stamp)) return false;
    final feature = await _buildFeature(finalized, samples ?? const [], spikeCount);
    if (!_accepts(stamp)) return false;
    _live.remove(date);
    _days[date] = finalized;
    _features[date] = feature;
    return true;
  });

  /// Capture-seam write entry point accepting engine-typed [BatteryHrSample]s.
  Future<void> writeBatterySamples({
    required BatteryDaySummary daySeed,
    required List<BatteryHrSample> samples,
    required int computedAtMs,
    required EnergyBatteryStoreStamp stamp,
    bool samplesAreComplete = false,
    int? spikeCount,
    DateTime? depletionObservationClock,
    Future<void> Function()? onDepleted,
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
    depletionObservationClock: depletionObservationClock,
    onDepleted: onDepleted,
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
    // Supplied only by the current-day capture path, never history
    // imports, aggregate backfills, or a UI-only cache recovery.
    DateTime? depletionObservationClock,
    Future<void> Function()? onDepleted,
  }) async {
    var claimedDepletion = false;
    await _mutate(stamp, () async {
      if (daySeed.version != BatteryDaySummary.currentVersion) return false;
      final date = daySeed.date;
      final closed = _days[date];
      final previous = closed ?? _live[date];
      final retained = _samples[date];
      final mergeRequest = (date: date, retained: const <HrSample>[], incoming: samples);
      final batch = _useWorkerIsolates && samples.length >= 4096
          ? await compute(_mergeSamplesWorker, mergeRequest)
          : _mergeSamplesWorker(mergeRequest);
      if (!_accepts(stamp)) return false;
      if (closed != null && batch.isEmpty && !samplesAreComplete) return false;
      if (closed != null && closed.aggregateDerived && batch.isEmpty) {
        return false;
      }
      if (closed != null &&
          !closed.aggregateDerived &&
          (closed._coverageMinutes > 0 || closed.euSpent > 0) &&
          retained == null &&
          !samplesAreComplete) {
        throw StateError('A complete HR series is required to revise $date.');
      }
      final mergedRequest = (date: date, retained: retained ?? const <HrSample>[], incoming: batch);
      final merged = retained == null || samplesAreComplete
          ? batch
          : _useWorkerIsolates && retained.length + batch.length >= 4096
              ? await compute(_mergeSamplesWorker, mergedRequest)
              : _mergeSamplesWorker(mergedRequest);
      if (!_accepts(stamp)) return false;
      final atMs = math.max(previous?.computedAtMs ?? computedAtMs, computedAtMs);
      final base = closed == null || closed.aggregateDerived ? daySeed : closed;
      final summary = await _summarizeSamples(base, merged, atMs);
      if (!_accepts(stamp)) return false;
      if (closed == null) {
        _live[date] = summary;
      } else {
        final feature = await _buildFeature(
          summary,
          merged,
          spikeCount ?? _features[date]?.labels.spikeCount,
        );
        if (!_accepts(stamp)) return false;
        _days[date] = summary;
        _features[date] = feature;
      }
      _samples[date] = merged;
      if (closed == null && depletionObservationClock != null) {
        claimedDepletion = _observeDepletion(
          summary, batch, merged, depletionObservationClock,
        );
      }
      return true;
    });
    // The marker was committed under the cross-isolate writer lock before
    // posting. Losing permission, a process dying before the post, or a
    // failed post consumes the episode rather than replaying a stale alert.
    if (claimedDepletion && _accepts(stamp) && onDepleted != null) {
      try {
        await onDepleted();
      } catch (_) {
        // Notifications never fail a health capture.
      }
    }
  }

  /// A live observation needs a recent real HR sample, a calibrated and
  /// started Battery, a nonzero measured coverage span, and an actual
  /// finite percentage. The newest sample must advance past the last
  /// observation: refreshing/rebuilding the same prefix cannot alert.
  bool _observeDepletion(
    BatteryDaySummary summary,
    List<HrSample> incoming,
    List<HrSample> retained,
    DateTime now,
  ) {
    final remaining = summary.endRemainingPercent;
    if (summary.date != batteryDateKey(now) ||
        summary.aggregateDerived ||
        _calibration == null ||
        summary.b0InForce == null || summary.b0InForce! <= 0 ||
        summary.rhrBaselineUsed == null || summary.rhrBaselineUsed! <= 0 ||
        summary.startPercent == null || summary.startPercent! <= 0 ||
        summary.scoreValue == null || summary.legsPresent < 2 ||
        summary._coverageMinutes <= 0 ||
        remaining == null || !remaining.isFinite ||
        incoming.isEmpty || retained.isEmpty) {
      return false;
    }
    final nowMs = now.millisecondsSinceEpoch;
    final newest = retained.map((s) => s.timeMs).reduce(math.max);
    // Existing capture is thirty-minute cadence; allow normal tracker
    // delivery lag without resurfacing historical depletion.
    const maxAge = Duration(minutes: 45);
    if (newest > nowMs ||
        nowMs - newest > maxAge.inMilliseconds ||
        !incoming.any((s) => s.timeMs == newest)) {
      return false;
    }
    final previous = _depletionObservation;
    if (previous != null && newest <= previous.sampleAtMs) return false;
    final positive = remaining > 0;
    _depletionObservation = (
      date: summary.date,
      sampleAtMs: newest,
      positive: positive,
    );
    return previous != null &&
        previous.date == summary.date && previous.positive && !positive;
  }

  static List<HrSample> _mergeSamplesWorker(({
    String date, List<HrSample> retained, List<HrSample> incoming,
  }) input) => _mergeSamples(input.date, [...input.retained, ...input.incoming]);

  Future<BatteryDaySummary> _summarizeSamples(
      BatteryDaySummary base, List<HrSample> samples, int atMs) async {
    final request = (base: base, samples: samples, atMs: atMs);
    return _useWorkerIsolates && samples.length >= 4096
        ? compute(_summarizeWorker, request)
        : _summarizeWorker(request);
  }

  static BatteryDaySummary _summarizeWorker(({
    BatteryDaySummary base, List<HrSample> samples, int atMs,
  }) input) => input.base._withSamples(input.samples, input.atMs);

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

  Future<BatteryFeatureDay> _buildFeature(
    BatteryDaySummary summary,
    List<HrSample> samples,
    int? spikeCount,
  ) async {
    final oldLabels = _features[summary.date]?.labels;
    final next = batteryDateKey(
      batteryCalendarDate(summary.date).add(const Duration(days: 1)),
    );
    final nextDay = _days[next] ?? _live[next];
    final request = (
      summary: summary,
      samples: samples,
      previousRowsByDate: _features.map(
        (date, day) => MapEntry(date, day.rows),
      ),
      scoresByDate: <String, BatteryScore>{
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
    return _useWorkerIsolates && (samples.length >= 4096 || _features.length >= 7)
        ? compute(_buildFeatureWorker, request)
        : _buildFeatureWorker(request);
  }

  static BatteryFeatureDay _buildFeatureWorker(({
    BatteryDaySummary summary, List<HrSample> samples,
    Map<String, List<BatteryMinuteRow>> previousRowsByDate,
    Map<String, BatteryScore> scoresByDate, int? spikeCount,
  }) request) => buildBatteryFeatureDay(
    summary: request.summary, samples: request.samples,
    previousRowsByDate: request.previousRowsByDate,
    scoresByDate: request.scoresByDate, spikeCount: request.spikeCount,
  );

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
      if (feature == null ||
          (feature.labels.nextDayScoreValue == score.scoreValue &&
              feature.labels.nextDayLegsPresent == score.legsPresent)) {
        return false;
      }
      _features[previous] = feature.withLabels(
        BatteryFeatureLabels(
          nextDayScoreValue: score.scoreValue,
          nextDayLegsPresent: score.legsPresent,
          spikeCount: feature.labels.spikeCount,
          finalSummary: feature.labels.finalSummary,
        ),
      );
      return true;
    });
  }

  Future<void> setStartOverride(
    String date,
    int tierSteps, {
    required EnergyBatteryStoreStamp stamp,
  }) => _mutate(stamp, () {
    if (_days.containsKey(date)) return false;
    if (tierSteps == 0) {
      _startOverrides.remove(date);
    } else {
      _startOverrides[date] = tierSteps;
    }
    return true;
  });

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
    final loaded = isLoaded;
    final closed = loaded ? _days[date] : null;
    if (closed != null) {
      return BatteryMorningStart(
        startPercent: closed.startPercent,
        hold: closed.hold,
      );
    }
    final previousDate = batteryDateKey(
      batteryCalendarDate(date).subtract(const Duration(days: 1)),
    );
    final previous = loaded ? _days[previousDate] : null;
    return computeBatteryMorningStart(
      scoreValue: inputs.scoreValue,
      legsPresent: inputs.legsPresent,
      rhrAboveBaseline: inputs.rhrAboveBaseline,
      previousStartPercent: previous?.startPercent,
      previousEndRemainingPercent:
          previous?.endRemainingPercent ??
          (previous?.crashFlag == true ? 0.0 : null),
      tierSteps: loaded ? _startOverrides[date] ?? 0 : 0,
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
      // The initial calibration counts only eligible days (Tyson's
      // ruling, Dec 17, 2026): fresh history inside the last
      // calibrationFreshDays days, or days counted forward from the
      // account's first-bound date. Stale history never calibrates.
      final eligible = [
        for (final day in days)
          if (isBatteryCalibrationDayEligible(
            date: day.date,
            asOfDate: asOfDate,
            firstBoundDate: _firstBoundDate,
          ))
            day,
      ];
      final b0 = calibrateBatteryB0(eligible, requiredDays: requiredDays);
      if (b0 != null) {
        _calibration = BatteryCalibrationState(b0: b0, setOn: asOfDate);
      }
      return b0 != null;
    }
    final prior = batteryCalendarDate(
      current.lastRefinementDate ?? current.setOn,
    );
    final elapsed = batteryCalendarDate(asOfDate).difference(prior);
    final weeks = elapsed.inDays ~/ DateTime.daysPerWeek;
    if (weeks <= 0) return false;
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
    return true;
  });
}

class _BatteryBlobSnapshot {
  const _BatteryBlobSnapshot({
    required this.days,
    required this.live,
    required this.samples,
    required this.features,
    required this.startOverrides,
    required this.calibration,
    required this.depletionObservation,
    required this.firstBoundDate,
    required this.persistedGeneration,
  });

  final Map<String, BatteryDaySummary> days;
  final Map<String, BatteryDaySummary> live;
  final Map<String, List<HrSample>> samples;
  final Map<String, BatteryFeatureDay> features;
  final Map<String, int> startOverrides;
  final BatteryCalibrationState? calibration;
  final _BatteryDepletionObservation? depletionObservation;
  final String? firstBoundDate;
  final int persistedGeneration;
}
