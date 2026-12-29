// VERA-OWNERATOMIC round 2 (Dec 10, 2026) — fail-first for
// the two owner gaps Vera found on add57885:
//  A1 the shared warm barrier dropped a BOUND joiner's owner:
//     warmFromDisk(currentEmail: B) joining an in-flight
//     unbound warm returned with A's rows resident and the
//     store bound to A (Vera VP-H4).
//     R1a  unbound warm in flight, bound B joins (no claim,
//          no bind) → A rejected, A's blob kept.
//     R1b  a warm that decides for A in flight, bound B joins
//          → B re-decides after the join; A's blob is kept.
// Each account's blob has its own key, so a claim drops A from
// memory only; "wipe" below means that memory drop.
//  A2 a wiping claim erased the requirement it had just set
//     (clear() nulls it; the claim restored only the owner).
//     R2a  Heart cache: B claim wipes resident A, the disk
//          delete fails, an unbound warm re-reads A's blob
//          → not adopted (Vera VP-C2).
//     R2b  history store: same wipe with a failed delete, the
//          memory then reset in-isolate → the requirement
//          survives and an unbound re-warm rejects A
//          (H5-style; VP-H5 itself passes on add57885 only
//          because of the warmed latch).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';

class _Disk {
  final Map<String, String> values = {};
  int reads = 0;
  int gateReadNo = 0; // 1-based read number to gate; 0 = none
  bool failDeletes = false;
  final Completer<void> gate = Completer<void>();

  Future<String?> read(String key) async {
    reads++;
    final n = reads;
    final snapshot = values[key];
    if (gateReadNo == n) await gate.future;
    return snapshot;
  }

  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    if (failDeletes) throw StateError('transient delete failure');
    values.remove(key);
  }
}

const _a = 'a@example.test';
const _b = 'b@example.test';
const _d = '2026-12-08';

Future<void> _seedHistoryBlob(_Disk disk, String owner, int sleep) async {
  final w = HealthHistoryStore.testInstance();
  w.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  w.debugReset();
  w.bindToAccount(owner);
  await w.warmFromDisk(currentEmail: owner);
  await w.mergeRefresh([DailyBiometrics(date: _d, sleepMinutes: sleep)]);
  disk.reads = 0;
}

HealthHistoryStore _cold(_Disk disk) {
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  s.debugReset();
  return s;
}

Future<void> _pumpMicro() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

List<HrSample> _aSeries() => [
      for (var i = 0; i < 12; i++)
        HrSample(
          timeMs: DateTime(2026, 12, 8, 8).millisecondsSinceEpoch +
              i * 3600000,
          bpm: 100 + i,
        ),
    ];

void main() {
  group('A1 bound joiner keeps its owner', () {
    test('R1a: bound B joins an in-flight unbound warm — A rejected, '
        'and A\'s blob kept', () async {
      final disk = _Disk();
      await _seedHistoryBlob(disk, _a, 420);
      final aBlob = disk.values[HealthHistoryStore.storageKeyFor(_a)];
      expect(aBlob, isNotNull);
      final s = _cold(disk);
      disk.gateReadNo = 1;
      final unbound = s.warmFromDisk();
      await _pumpMicro();
      final bound = s.warmFromDisk(currentEmail: _b);
      await _pumpMicro();
      disk.gate.complete();
      await Future.wait([unbound, bound]);
      expect(s.peekDay(_d), isNull,
          reason: 'bound B warm returned with A rows resident');
      expect(s.ownerEmail, _b);
      expect(disk.values[HealthHistoryStore.storageKeyFor(_a)], aBlob);
    });

    test('R1b: bound B joins a warm that decides for A — B re-decides '
        'after the join', () async {
      final disk = _Disk();
      await _seedHistoryBlob(disk, _a, 420);
      final aBlob = disk.values[HealthHistoryStore.storageKeyFor(_a)];
      expect(aBlob, isNotNull);
      final s = _cold(disk);
      disk.gateReadNo = 1;
      // A warm bound to A (its own argument governs its decision).
      final warmA = s.warmFromDisk(currentEmail: _a);
      await _pumpMicro();
      final warmB = s.warmFromDisk(currentEmail: _b);
      await _pumpMicro();
      disk.gate.complete();
      await Future.wait([warmA, warmB]);
      expect(s.peekDay(_d), isNull,
          reason: 'bound B warm returned with A rows resident');
      expect(s.ownerEmail, _b);
      expect(disk.values[HealthHistoryStore.storageKeyFor(_a)], aBlob);
    });

    test('R1c: control — bound B joining an in-flight warm over B\'s own '
        'blob adopts it', () async {
      final disk = _Disk();
      await _seedHistoryBlob(disk, _b, 500);
      final s = _cold(disk);
      disk.gateReadNo = 1;
      final unbound = s.warmFromDisk();
      await _pumpMicro();
      final bound = s.warmFromDisk(currentEmail: _b);
      await _pumpMicro();
      disk.gate.complete();
      await Future.wait([unbound, bound]);
      expect(s.peekDay(_d)?.sleepMinutes, 500);
      expect(s.ownerEmail, _b);
    });
  });

  group('A2 a wiping claim keeps its requirement', () {
    late _Disk disk;
    final cache = HeartDataCache.instance;

    setUp(() {
      disk = _Disk();
      cache.debugSetStore(
          read: disk.read, write: disk.write, delete: disk.delete);
    });

    tearDown(() async {
      disk.failDeletes = false;
      await cache.clear();
    });

    test('R2a: Heart cache — after a B claim wipes A (delete fails), an '
        'unbound warm does not re-adopt A', () async {
      await cache.clear();
      cache.apply(_d, _aSeries(),
          now: DateTime(2026, 12, 8, 20), ownerEmail: _a);
      await cache.persist();
      expect(cache.ownerEmail, _a);
      disk.failDeletes = true;
      final wiped = await cache.clearIfOwnerMismatch(_b);
      expect(wiped, isTrue);
      expect(cache.ownerEmail, _b);
      expect(disk.values, isNotEmpty, reason: 'A blob survives on disk');
      await cache.warmFromDisk();
      expect(cache.snapshot(_d), isNull,
          reason: 'unbound warm adopted A after the B claim wiped');
      expect(cache.ownerEmail, _b);
    });

    test('R2b: history store — the requirement survives a wiping claim '
        'whose delete fails', () async {
      final hDisk = _Disk();
      await _seedHistoryBlob(hDisk, _a, 420);
      final s = _cold(hDisk);
      await s.warmFromDisk(); // no requirement: standing adoption of A
      expect(s.ownerEmail, _a);
      hDisk.failDeletes = true;
      final wiped = await s.clearIfOwnerMismatch(_b);
      expect(wiped, isTrue);
      expect(s.ownerEmail, _b);
      expect(hDisk.values, isNotEmpty, reason: 'A blob survives on disk');
      // Memory reset in-isolate (warmed latch dropped); the
      // session requirement is not memory and must survive.
      s.debugReset();
      await s.warmFromDisk();
      expect(s.peekDay(_d), isNull,
          reason: 'unbound re-warm adopted A after the B claim wiped');
      expect(s.ownerEmail, _b);
    });
  });
}
