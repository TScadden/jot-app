// Energy battery fix round 4, B1: fail-first revocation properties.
//
// These cases pin the four required changes of the round-3 NO SIGN
// (Finding 1) as executable properties. Cases r1..r4 must be RED at
// crew/energy-battery-fix3 @ 79b6bb96 and GREEN only when the change lands.
// Cases named "guard" must pass before and after. See FIX4-B1-RECORD.md for
// the case-to-change mapping, the injected seams and the missing production
// seams.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/energy_battery.dart';
import 'package:tabs_lab/src/data/energy_battery_store.dart';
import 'package:tabs_lab/src/data/health_data.dart' show HrSample;

const _owner = 'owner@example.com';
const _newOwner = 'next@example.com';
const _anchor = '2026-12-13';
const _d1 = '2026-12-14';
const _d2 = '2026-12-15';

const _batteryKey = EnergyBatteryStore.storageKey;
// Mirrors the private constants in energy_battery_store.dart.
const _epochKey = '${_batteryKey}_epoch';
const _writerLockName = '${_batteryKey}_writer';
const _clearLockName = '${_batteryKey}_clear';

const _settle = Duration(seconds: 5);
const _quiet = Duration(milliseconds: 400);

/// A hold point for a storage operation. [release] lets it return; [fail]
/// makes it throw, modelling an I/O error or an engine stop.
class _Gate {
  final _entered = Completer<void>();
  final _released = Completer<void>();

  Future<void> get entered => _entered.future;

  Future<void> hold() {
    if (!_entered.isCompleted) _entered.complete();
    return _released.future;
  }

  void release() {
    if (!_released.isCompleted) _released.complete();
  }

  void fail(Object error) {
    if (!_released.isCompleted) _released.completeError(error);
    // Mark handled for gates nobody awaits.
    _released.future.then<void>((_) {}, onError: (Object _) {});
  }
}

/// In-memory secure-storage + epoch-file fake with the injection points the
/// four conditions need:
///  * a held battery-key write (a dispatched write still in flight),
///  * a held battery-key read (a warm held on a read),
///  * a failing or held epoch write (epoch publication failure),
///  * an optional single-worker native queue for battery-key calls (the pinned
///    Android plugin posts every call for an engine onto one worker thread).
///    The epoch is a separate flushed file in production, so epoch calls
///    bypass that queue.
class _Disk {
  _Disk([Map<String, String>? disk]) : disk = disk ?? <String, String>{};

  final Map<String, String> disk;
  _Gate? _nextBatteryWrite;
  _Gate? _nextBatteryRead;
  _Gate? _epochWriteGate;
  Object? epochWriteError;

  /// Epoch writes that have entered publication (held or not).
  int epochWrites = 0;
  bool nativeQueue = false;
  Future<void> _nativeTail = Future<void>.value();

  _Gate holdNextBatteryWrite() => _nextBatteryWrite = _Gate();

  /// The held read returns the bytes that were on disk when it started, as a
  /// real read in flight would.
  _Gate holdNextBatteryRead() => _nextBatteryRead = _Gate();

  _Gate holdEpochWrite() => _epochWriteGate = _Gate();

  Future<T> _native<T>(String key, Future<T> Function() op) {
    if (!nativeQueue || key != _batteryKey) return op();
    final run = _nativeTail.then((_) => op());
    _nativeTail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> drainNativeQueue() => _nativeTail;

  Future<String?> read(String key) => _native(key, () async {
    final gate = _nextBatteryRead;
    if (key == _batteryKey && gate != null) {
      _nextBatteryRead = null;
      final snapshot = disk[key];
      await gate.hold();
      return snapshot;
    }
    return disk[key];
  });

  Future<void> write(String key, String value) => _native(key, () async {
    if (key == _epochKey) {
      epochWrites++;
      final gate = _epochWriteGate;
      if (gate != null) {
        _epochWriteGate = null;
        await gate.hold();
      }
      final error = epochWriteError;
      if (error != null) throw error;
    }
    final gate = _nextBatteryWrite;
    if (key == _batteryKey && gate != null) {
      _nextBatteryWrite = null;
      await gate.hold();
    }
    disk[key] = value;
  });

  Future<void> delete(String key) => _native(key, () async => disk.remove(key));

  bool get hasOwnerData {
    final raw = disk[_batteryKey];
    if (raw == null) return false;
    final blob = jsonDecode(raw) as Map<String, dynamic>;
    const dataFields = [
      'days',
      'live',
      'samples',
      'features',
      'startOverrides',
    ];
    return blob['calibration'] != null ||
        dataFields.any((field) {
          final data = blob[field];
          return data is Map<String, dynamic> && data.isNotEmpty;
        });
  }
}

EnergyBatteryStore _wire(_Disk disk, [EnergyBatteryStore? store]) {
  final target = store ?? EnergyBatteryStore.testInstance();
  target.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  return target;
}

Future<EnergyBatteryStore> _open(_Disk disk, {String owner = _owner}) async {
  final store = _wire(disk);
  await store.warmFromDisk(currentEmail: owner);
  return store;
}

int _time(String date, int minute) =>
    DateTime.parse(date)
        .add(Duration(hours: 11, minutes: minute))
        .millisecondsSinceEpoch;

BatteryDaySummary _summary(String date) => BatteryDaySummary(
  date: date,
  rhrBaselineUsed: 62,
  tHigh: 92,
  tPeak: 112,
  b0InForce: 50,
  startPercent: 75,
  hold: BatteryHold.overnightHr,
  scoreValue: 49,
  legsPresent: 3,
  startTimestampMs: _time(date, 0),
  euSpent: 0,
  zoneMinutesRest: 0,
  zoneMinutesSteady: 0,
  zoneMinutesHigh: 0,
  zoneMinutesPeak: 0,
  endRemainingPercent: 75,
  crashFlag: false,
  calibrationValidFlag: false,
  computedAtMs: _time(date, 1),
);

Future<void> _finalize(EnergyBatteryStore store, String date) =>
    store.finalizeDay(_summary(date), stamp: store.ownerStamp);

Future<void> _captureWith(
  EnergyBatteryStore store,
  String date,
  EnergyBatteryStoreStamp stamp,
) => store.writeSamples(
  daySeed: _summary(date),
  samples: [
    HrSample(timeMs: _time(date, 0), bpm: 92),
    HrSample(timeMs: _time(date, 1), bpm: 94),
  ],
  computedAtMs: _time(date, 1),
  stamp: stamp,
);

/// The session fence the capture holds at admission: the process-wide
/// authority the store rotates on clear (`EnergyBatteryStore.sessionFence`).
BatterySessionFence _sessionFenceNow() => EnergyBatteryStore.sessionFence;

/// Mirrors the production capture seam in
/// `health_history_sync.dart` (`_updateBatteryForDay`,
/// `_backfillBatteryFromHistory`, `_finalizePendingBatteryDays`), followed by
/// the first battery write that each of them performs with the stamp:
///
///     final admission = EnergyBatteryStore.sessionFence;   // before awaits
///     final batteryStamp = await batteryStore.admitCapture(
///         owner: owner, admission: admission);
///     if (batteryStamp == null) return;
///     ... await batteryStore.writeSamples(..., stamp: batteryStamp);
///
/// [admission] is the session fence the capture was admitted under (B2 wired
/// it through `admitCapture`; at base 79b6bb96 the production code only
/// warmed and took a fresh stamp, so this mirror ignored it).
Future<void> _productionCaptureSeam(
  EnergyBatteryStore store,
  String owner,
  String date, {
  required BatterySessionFence admission,
}) async {
  final batteryStamp = await store.admitCapture(
    owner: owner,
    admission: admission,
  );
  if (batteryStamp == null) return;
  await _captureWith(store, date, batteryStamp);
}

Future<T> _within<T>(Future<T> future, String what) => future.timeout(
  _settle,
  onTimeout: () => throw TestFailure('$what did not complete in $_settle'),
);

Future<bool> _completesWithin(Future<void> future, Duration window) async {
  var done = false;
  unawaited(future.then<void>((_) => done = true, onError: (Object _) {}));
  await Future<void>.delayed(window);
  return done;
}

/// Registers [name] to a port nobody listens on, the state an engine that was
/// destroyed without unwinding its `finally` leaves behind in the process-wide
/// name server (a real second engine cannot be spawned in flutter_test).
void _orphan(String name) {
  final dead = RawReceivePort();
  expect(IsolateNameServer.registerPortWithName(dead.sendPort, name), isTrue);
  dead.close();
}

/// Entry point of a separate Dart isolate that plays a lock holder: it listens
/// on a real receive port and answers the store's liveness probes, as a
/// healthy engine's ticket port does.
void _remoteHolderMain(SendPort ready) {
  final ticket = RawReceivePort((Object? message) {
    if (message is SendPort) message.send(true);
  });
  ready.send(ticket.sendPort);
}

/// Spawns a real isolate and registers its live port as the holder of [name].
/// Killing the isolate afterwards leaves the name mapped to a dead port, which
/// is what an engine destroyed without unwinding its `finally` leaves behind.
Future<Isolate> _spawnRemoteHolder(String name) async {
  final ready = ReceivePort();
  final isolate = await Isolate.spawn(_remoteHolderMain, ready.sendPort);
  final ticket = await ready.first.timeout(_settle) as SendPort;
  ready.close();
  expect(IsolateNameServer.registerPortWithName(ticket, name), isTrue);
  return isolate;
}

/// A blob exactly as a persisting owner session writes it.
String _blob({
  required String owner,
  required String epoch,
  required List<String> days,
}) => jsonEncode({
  'ownerEmail': owner,
  'ownerEpoch': epoch,
  'persistedGeneration': 1,
  'days': {for (final d in days) d: _summary(d).toJson()},
  'live': <String, Object?>{},
  'samples': <String, Object?>{},
  'features': <String, Object?>{},
  'startOverrides': <String, Object?>{},
  'calibration': null,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Disk disk;
  setUp(() {
    disk = _Disk();
    IsolateNameServer.removePortNameMapping(_writerLockName);
    IsolateNameServer.removePortNameMapping(_clearLockName);
  });
  tearDown(() async {
    // Free anything a red case orphaned or left spinning, then let leaked
    // waiters drain against their own fake disk.
    IsolateNameServer.removePortNameMapping(_writerLockName);
    IsolateNameServer.removePortNameMapping(_clearLockName);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    IsolateNameServer.removePortNameMapping(_writerLockName);
    IsolateNameServer.removePortNameMapping(_clearLockName);
  });

  group('r1 revoked warm/capture binding (Vera change 1)', () {
    test(
      'r1a warm queued behind the writer lock cannot bind after clear',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final holder = await _open(disk);

        final gate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await gate.entered.timeout(_settle);

        // The capture's warm is admitted before the clear and queues behind the
        // writer lock.
        final bg = _wire(disk);
        final warm = bg.warmFromDisk(currentEmail: _owner);
        await _within(fg.clear(), 'clear');
        gate.release();
        await _within(held, 'held write');
        await _within(warm, 'queued warm');

        expect(
          bg.isLoaded,
          isFalse,
          reason:
              'A warm admitted before clear must abort, not bind the cleared '
              "owner's email to the new epoch.",
        );
        await _captureWith(bg, _d1, bg.ownerStamp);
        final cold = await _open(disk);
        expect(
          (
            hasD1: cold.peekDay(_d1) != null,
            hasAnchor: cold.peekDay(_anchor) != null,
            hasOwnerData: disk.hasOwnerData,
          ),
          (hasD1: false, hasAnchor: false, hasOwnerData: false),
          reason: 'No pre-clear owner work may land under the new epoch.',
        );
      },
    );

    test(
      'r1b warm held on a read across a clear aborts, not rebinds',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);

        final bg = _wire(disk);
        final gate = disk.holdNextBatteryRead();
        final warm = bg.warmFromDisk(currentEmail: _owner);
        await gate.entered.timeout(_settle);
        await _within(fg.clear(), 'clear');
        gate.release();
        await _within(warm, 'held warm');

        expect(
          (loaded: bg.isLoaded, anchor: bg.peekDay(_anchor) != null),
          (loaded: false, anchor: false),
          reason:
              'A warm held on a read across clear must abort rather than '
              'adopt pre-clear data or retry into the new epoch.',
        );
        await _captureWith(bg, _d1, bg.ownerStamp);
        expect(
          disk.hasOwnerData,
          isFalse,
          reason: 'The aborted warm cannot admit a later capture write.',
        );
      },
    );

    test(
      'r1c capture seam after clear does not admit pre-clear work',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);

        // The capture worker warmed before the clear and was admitted with the
        // session fence it held then.
        final worker = await _open(disk);
        final admission = _sessionFenceNow();
        await _within(fg.clear(), 'clear');

        await _within(
          _productionCaptureSeam(worker, _owner, _d1, admission: admission),
          'capture seam',
        );

        final cold = await _open(disk);
        expect(
          (
            hasD1: cold.peekDay(_d1) != null,
            hasAnchor: cold.peekDay(_anchor) != null,
            hasOwnerData: disk.hasOwnerData,
          ),
          (hasD1: false, hasAnchor: false, hasOwnerData: false),
          reason:
              'warm then a fresh stamp (health_history_sync.dart:2402-2404) '
              'must not admit work under the new epoch.',
        );
      },
    );

    test('r1c-guard a capture admitted after the clear is accepted', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      await _within(fg.clear(), 'clear');

      final worker = _wire(disk);
      final admission = _sessionFenceNow();
      await _within(
        _productionCaptureSeam(worker, _owner, _d1, admission: admission),
        'capture seam',
      );

      final cold = await _open(disk);
      expect(
        (
          hasD1: cold.peekDay(_d1) != null,
          hasAnchor: cold.peekDay(_anchor) != null,
        ),
        (hasD1: true, hasAnchor: false),
        reason: 'A new binding with current session authority must work.',
      );
    });

    test(
      'r1d stale warm after a new owner wrote does not clear them',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);

        // The stale warm is admitted before the clear and is held on a read.
        final stale = _wire(disk);
        final gate = disk.holdNextBatteryRead();
        final warm = stale.warmFromDisk(currentEmail: _owner);
        await gate.entered.timeout(_settle);

        await _within(fg.clear(), 'clear');
        // The new owner's session persists under the freshly published epoch
        // (the blob shape a persisting session writes).
        final epoch = disk.disk[_epochKey]!;
        disk.disk[_batteryKey] = _blob(
          owner: _newOwner,
          epoch: epoch,
          days: [_d2],
        );

        gate.release();
        await _within(warm, 'stale warm');

        final next = await _open(disk, owner: _newOwner);
        expect(
          next.peekDay(_d2) != null,
          isTrue,
          reason:
              "A revoked warm must not enter the owner-mismatch branch and "
              "clear the new owner's data.",
        );
      },
    );

    test(
      'r1d2 stale capture resumed after a new owner persisted spares them',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);

        // Old-owner capture work admitted (warmed, fence held) before clear.
        final worker = await _open(disk);
        final admission = _sessionFenceNow();
        await _within(fg.clear(), 'clear');

        // The new owner genuinely persists through a real store.
        final next = await _open(disk, owner: _newOwner);
        await _within(_finalize(next, _d2), 'new owner write');
        final epochBefore = disk.disk[_epochKey];
        expect(epochBefore, isNotNull);

        // The stale capture resumes through the admission-fence mirror.
        await _within(
          _productionCaptureSeam(worker, _owner, _d1, admission: admission),
          'stale capture seam',
        );

        final cold = await _open(disk, owner: _newOwner);
        expect(
          (
            newOwnerDay: cold.peekDay(_d2) != null,
            staleDay: cold.peekDay(_d1) != null,
            epoch: disk.disk[_epochKey],
          ),
          (newOwnerDay: true, staleDay: false, epoch: epochBefore),
          reason:
              'A capture admitted before the clear must abort at the '
              "admission fence; it must not wipe the new owner's data or "
              'rotate their epoch via the owner-mismatch branch.',
        );
      },
    );

    test('r1e interrupted warm then capture seam does not admit', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);

      final worker = _wire(disk);
      final admission = _sessionFenceNow();
      final gate = disk.holdNextBatteryRead();
      final warm = worker.warmFromDisk(currentEmail: _owner);
      await gate.entered.timeout(_settle);
      await _within(fg.clear(), 'clear');
      gate.fail(StateError('engine stopped mid-read'));
      try {
        await _within(warm, 'interrupted warm');
      } on StateError {
        // An interrupted warm may surface its error.
      }

      await _within(
        _productionCaptureSeam(worker, _owner, _d1, admission: admission),
        'capture seam',
      );

      final cold = await _open(disk);
      expect(
        (
          hasD1: cold.peekDay(_d1) != null,
          hasAnchor: cold.peekDay(_anchor) != null,
          hasOwnerData: disk.hasOwnerData,
        ),
        (hasD1: false, hasAnchor: false, hasOwnerData: false),
        reason:
            'An interrupted pre-clear warm must not let the capture seam '
            'rebind the cleared owner under the new epoch.',
      );
    });
  });

  group('r2 lock recovery after an engine stops (Vera change 2)', () {
    test('r2a orphaned writer lock does not stall a cold warm', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      _orphan(_writerLockName);

      final cold = _wire(disk);
      await _within(cold.warmFromDisk(currentEmail: _owner), 'cold warm');
      expect(cold.peekDay(_anchor), isNotNull);
    });

    test('r2a2 orphaned writer lock does not stall a mutation', () async {
      final warmed = await _open(disk);
      _orphan(_writerLockName);

      await _within(_finalize(warmed, _d1), 'mutation');
      final reopened = await _open(disk);
      expect(reopened.peekDay(_d1), isNotNull);
    });

    test('r2b orphaned clear lock does not stall clear', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      final before = disk.disk[_epochKey];
      _orphan(_clearLockName);

      await _within(fg.clear(), 'clear');
      expect(
        disk.disk[_epochKey],
        allOf(isNotNull, isNot(before)),
        reason: 'Clear must still rotate and publish the epoch.',
      );
      final cold = await _open(disk);
      expect(cold.peekDay(_anchor), isNull);
    });

    test('r2c orphaned clear lock does not stall a warm', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      _orphan(_clearLockName);

      final cold = _wire(disk);
      await _within(cold.warmFromDisk(currentEmail: _owner), 'cold warm');
      expect(cold.peekDay(_anchor), isNotNull);
    });

    test(
      'r2g writer lock held by a live remote isolate excludes, then recovers '
      'when that isolate is killed',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final remote = await _spawnRemoteHolder(_writerLockName);

        final cold = _wire(disk);
        final warm = cold.warmFromDisk(currentEmail: _owner);
        // Several probe rounds pass: a live holder in another isolate answers
        // every one, so it keeps its lock.
        expect(
          await _completesWithin(warm, const Duration(milliseconds: 1800)),
          isFalse,
          reason: 'A live remote holder must keep excluding.',
        );
        remote.kill(priority: Isolate.immediate);
        await _within(warm, 'warm after the holder isolate died');
        expect(cold.peekDay(_anchor), isNotNull);
      },
    );

    test(
      'r2h clear lock held by a live remote isolate excludes, then recovers '
      'when that isolate is killed',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final before = disk.disk[_epochKey];
        final remote = await _spawnRemoteHolder(_clearLockName);

        final clear = fg.clear();
        expect(
          await _completesWithin(clear, const Duration(milliseconds: 1800)),
          isFalse,
          reason: 'A live remote clear holder must keep excluding.',
        );
        expect(disk.disk[_epochKey], before, reason: 'No epoch rotation yet.');
        remote.kill(priority: Isolate.immediate);
        await _within(clear, 'clear after the holder isolate died');
        expect(disk.disk[_epochKey], allOf(isNotNull, isNot(before)));
        final cold = await _open(disk);
        expect(cold.peekDay(_anchor), isNull);
      },
    );

    test('r2d-guard a live writer holder still excludes', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      final holder = await _open(disk);

      final gate = disk.holdNextBatteryWrite();
      final held = _finalize(holder, _d1);
      await gate.entered.timeout(_settle);

      final second = _wire(disk);
      final warm = second.warmFromDisk(currentEmail: _owner);
      expect(
        await _completesWithin(warm, _quiet),
        isFalse,
        reason: 'A live holder must exclude a second acquirer.',
      );
      gate.release();
      await _within(held, 'held write');
      await _within(warm, 'second warm');
      expect(second.peekDay(_d1), isNotNull);
    });

    test(
      'r2f-guard a live clear holder still excludes a second clear',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);

        final epochGate = disk.holdEpochWrite();
        final first = fg.clear();
        await epochGate.entered.timeout(_settle);
        expect(disk.epochWrites, 1);

        final second = _wire(disk).clear();
        expect(
          await _completesWithin(second, _quiet),
          isFalse,
          reason: 'A live clear holder must exclude a second clear.',
        );
        expect(
          disk.epochWrites,
          1,
          reason: 'The second clear must not enter epoch publication yet.',
        );

        epochGate.release();
        await _within(first, 'first clear');
        await _within(second, 'second clear');
        expect(disk.epochWrites, 2);
        expect(disk.hasOwnerData, isFalse);
      },
    );

    test('r2e-guard clear finishes independently of a held writer', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      final holder = await _open(disk);

      final gate = disk.holdNextBatteryWrite();
      final held = _finalize(holder, _d1);
      await gate.entered.timeout(_settle);
      try {
        await _within(fg.clear(), 'clear');
      } finally {
        gate.release();
      }
      await _within(held, 'held write');
      final cold = await _open(disk);
      expect(cold.peekDay(_d1), isNull);
      expect(disk.hasOwnerData, isFalse);
    });
  });

  group('r3 clear fails closed when epoch publication fails (Vera change 3)', () {
    Future<void> failingClear(EnergyBatteryStore store) async {
      try {
        await _within(store.clear(), 'clear');
      } on StateError {
        // The failure may surface; the account wipe swallows it.
      }
    }

    test(
      'r3a cached and cold readers reject cleared data after a failed publish',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final cached = await _open(disk);
        final holder = await _open(disk);

        final gate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await gate.entered.timeout(_settle);

        disk.epochWriteError = StateError('epoch rename failed');
        await failingClear(fg);
        gate.release();
        await _within(held, 'dispatched write');

        final cold = _wire(disk);
        await _within(cold.warmFromDisk(currentEmail: _owner), 'cold warm');
        expect(
          (
            cachedAnchor: cached.peekDay(_anchor) != null,
            coldAnchor: cold.peekDay(_anchor) != null,
            coldD1: cold.peekDay(_d1) != null,
          ),
          (cachedAnchor: false, coldAnchor: false, coldD1: false),
          reason:
              'Logout must leave a fail-closed revocation even when the '
              'epoch cannot be published and a dispatched write finishes.',
        );
      },
    );

    test('r3b failure after the bounded wait expires still fails closed', () async {
      final fg = await _open(disk);
      await _finalize(fg, _anchor);
      final holder = await _open(disk);

      final gate = disk.holdNextBatteryWrite();
      final held = _finalize(holder, _d1);
      await gate.entered.timeout(_settle);

      // account_actions.dart:238 bounds clear and swallows the outcome.
      final epochGate = disk.holdEpochWrite();
      disk.epochWriteError = StateError('epoch rename failed late');
      final clearing = fg.clear();
      unawaited(clearing.then<void>((_) {}, onError: (Object _) {}));
      await epochGate.entered.timeout(_settle);
      try {
        await clearing.timeout(const Duration(milliseconds: 200));
      } on TimeoutException {
        // The bounded wait expired; the clear keeps running in the background.
      } on StateError {
        // Also acceptable: it already failed.
      }
      epochGate.release();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      gate.release();
      await _within(held, 'dispatched write');

      final cold = _wire(disk);
      await _within(cold.warmFromDisk(currentEmail: _owner), 'cold warm');
      expect(
        (anchor: cold.peekDay(_anchor) != null, d1: cold.peekDay(_d1) != null),
        (anchor: false, d1: false),
        reason:
            'A clear that fails after the wipe wait expired must still '
            'leave the cleared owner unreadable.',
      );
    });

    test(
      'r3c a later authorized session recovers after a failed publish',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final holder = await _open(disk);

        final gate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await gate.entered.timeout(_settle);
        disk.epochWriteError = StateError('epoch rename failed');
        await failingClear(fg);
        gate.release();
        await _within(held, 'dispatched write');

        // Storage heals; the owner signs in again.
        disk.epochWriteError = null;
        final recovered = _wire(disk);
        await _within(recovered.warmFromDisk(currentEmail: _owner), 'warm');
        expect(
          (
            anchor: recovered.peekDay(_anchor) != null,
            d1: recovered.peekDay(_d1) != null,
          ),
          (anchor: false, d1: false),
          reason: 'The recovered session starts empty, not with cleared data.',
        );
        await _within(_finalize(recovered, _d2), 'recovered write');
        final cold = await _open(disk);
        expect(
          (
            d2: cold.peekDay(_d2) != null,
            anchor: cold.peekDay(_anchor) != null,
          ),
          (d2: true, anchor: false),
          reason: 'An authorized session must be able to use the store again.',
        );
      },
    );
  });

  group('r4 clear independent of a held native write (Vera change 4)', () {
    test(
      'r4a clear completes while a dispatched write holds the native queue',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final holder = await _open(disk);

        disk.nativeQueue = true;
        final gate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await gate.entered.timeout(_settle);

        var cleared = false;
        try {
          await _within(fg.clear(), 'clear');
          cleared = true;
        } on TestFailure {
          // fall through to the assertion with the reason below
        } finally {
          gate.release();
        }
        await _within(held, 'held write');
        await _within(disk.drainNativeQueue(), 'native queue drain');

        expect(
          cleared,
          isTrue,
          reason:
              'The clear future must complete once durable revocation is '
              'published, not after the held native write drains.',
        );
        final cold = await _open(disk);
        expect(
          (
            anchor: cold.peekDay(_anchor) != null,
            d1: cold.peekDay(_d1) != null,
            hasOwnerData: disk.hasOwnerData,
          ),
          (anchor: false, d1: false, hasOwnerData: false),
          reason:
              'Stale bytes stay unreadable and the serialized scrub still '
              'removes them.',
        );
      },
    );

    test(
      'r4b stale bytes are unreadable while the write is still held',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final holder = await _open(disk);
        final cached = await _open(disk);

        disk.nativeQueue = true;
        final gate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await gate.entered.timeout(_settle);

        final clear = fg.clear();
        unawaited(clear.then<void>((_) {}, onError: (Object _) {}));
        final completed = await _completesWithin(clear, _quiet);
        try {
          expect(
            (
              completed: completed,
              cachedAnchor: cached.peekDay(_anchor) != null,
            ),
            (completed: true, cachedAnchor: false),
            reason:
                'Clear completes after durable revocation while the write '
                'still holds the native queue, and cached readers reject.',
          );
        } finally {
          gate.release();
        }
        await _within(held, 'held write');
        await _within(clear, 'clear');
      },
    );

    test(
      'r4c durable epoch precedes held-write release and clear success',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final holder = await _open(disk);
        final epochBefore = disk.disk[_epochKey];

        disk.nativeQueue = true;
        final gate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await gate.entered.timeout(_settle);

        var released = false;
        String? epochAtSuccess;
        bool? releasedAtSuccess;
        final clear = fg.clear().then<void>((_) {
          epochAtSuccess = disk.disk[_epochKey];
          releasedAtSuccess = released;
        });
        unawaited(clear.then<void>((_) {}, onError: (Object _) {}));
        final completed = await _completesWithin(clear, _quiet);
        try {
          expect(
            (
              completed: completed,
              epochChanged:
                  epochAtSuccess != null && epochAtSuccess != epochBefore,
              releasedAtSuccess: releasedAtSuccess,
            ),
            (completed: true, epochChanged: true, releasedAtSuccess: false),
            reason:
                'Clear reports success only after the durable epoch changed, '
                'and before the held native write is released.',
          );
        } finally {
          released = true;
          gate.release();
        }
        await _within(held, 'held write');
        await _within(clear, 'clear');
      },
    );

    test(
      'r4d clear cannot report success while epoch publication is held',
      () async {
        final fg = await _open(disk);
        await _finalize(fg, _anchor);
        final holder = await _open(disk);
        final epochBefore = disk.disk[_epochKey];

        disk.nativeQueue = true;
        final writeGate = disk.holdNextBatteryWrite();
        final held = _finalize(holder, _d1);
        await writeGate.entered.timeout(_settle);

        final epochGate = disk.holdEpochWrite();
        var done = false;
        final clear = fg.clear().then<void>((_) => done = true);
        unawaited(clear.then<void>((_) {}, onError: (Object _) {}));
        await epochGate.entered.timeout(_settle);
        await Future<void>.delayed(_quiet);
        final prematurely = done;
        final epochWhileHeld = disk.disk[_epochKey];

        epochGate.release();
        final completedAfterEpoch = await _completesWithin(clear, _quiet);
        final epochAtSuccess = disk.disk[_epochKey];
        writeGate.release();
        await _within(held, 'held write');
        await _within(clear, 'clear');

        expect(
          (
            prematurely: prematurely,
            epochWhileHeld: epochWhileHeld,
            completedAfterEpoch: completedAfterEpoch,
            epochChanged: epochAtSuccess != epochBefore,
          ),
          (
            prematurely: false,
            epochWhileHeld: epochBefore,
            completedAfterEpoch: true,
            epochChanged: true,
          ),
          reason:
              'Clear must not report success until the epoch is durable, and '
              'must then report it without waiting for the held native write.',
        );
      },
    );
  });
}
