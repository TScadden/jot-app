// VERA-COLDOPEN2 / VERA-VITALS2 revision (Dec 9, 2026) —
// fail-first for the owner-atomic history warm:
//  O1 while a B claim's warm is still reading, a concurrent
//     unbound warm (Home's readAll path) must not serve the
//     A blob's rows — one shared warm barrier, and the
//     owner decision is made against the REQUIRED owner
//     after the read, not against the caller's argument.
//  O2 after a claim whose first read FAILED (store left
//     unwarmed, bound to B), a later unbound warm must not
//     adopt A's blob and rebind the store to A.
//  O3 controls: with B required, B's own blob still adopts
//     through an unbound warm; with NO requirement ever
//     set, the standing no-account adoption contract is
//     unchanged (background path).
//  O4 the Heart cache carries the same requirement: once
//     B is bound, an unbound warm cannot adopt A's day.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_data_cache.dart';

class _FakeStorage {
  final Map<String, String> values = {};
  int reads = 0;
  bool gateFirstRead = false;
  bool failFirstRead = false;
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  Future<String?> read(String key) async {
    reads++;
    if (failFirstRead && reads == 1) {
      throw StateError('transient storage failure');
    }
    if (gateFirstRead && reads == 1) {
      await _gate.future;
    }
    return values[key];
  }

  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

const _a = 'a@example.test';
const _b = 'b@example.test';
const _d1 = '2026-12-08';

Future<HealthHistoryStore> _storeWithABlob(
    _FakeStorage disk, String owner, int sleep) async {
  final writer = HealthHistoryStore.testInstance();
  writer.debugSetStore(
      read: disk.read, write: disk.write, delete: disk.delete);
  writer.debugReset();
  writer.bindToAccount(owner);
  await writer.warmFromDisk(currentEmail: owner);
  await writer.mergeRefresh([
    DailyBiometrics(date: _d1, sleepMinutes: sleep),
  ]);
  return writer;
}

HealthHistoryStore _coldStore(_FakeStorage disk) {
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  s.debugReset();
  return s;
}

void main() {
  test('O1: a pending B claim bars a concurrent unbound '
      'warm from serving A rows', () async {
    final disk = _FakeStorage();
    await _storeWithABlob(disk, _a, 420);
    disk.reads = 0;
    disk.gateFirstRead = true;
    final store = _coldStore(disk);
    final claim = store.clearIfOwnerMismatch(_b);
    // Let the claim reach its gated warm.
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    // Home's unbound warm starts while the claim is pending.
    var homeWarmDone = false;
    final homeWarm = store.warmFromDisk().then((_) {
      homeWarmDone = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(store.peekDay(_d1), isNull,
        reason: 'while the B claim is pending, no read may '
            'serve the A blob\'s rows');
    disk.release();
    await claim;
    await homeWarm;
    expect(homeWarmDone, isTrue);
    expect(store.ownerEmail, _b);
    expect(store.peekDay(_d1), isNull,
        reason: 'the A blob is dropped under the required '
            'owner, never adopted');
  });

  test('O2: a failed first read does not reopen the door '
      'to a later unbound adoption', () async {
    final disk = _FakeStorage();
    await _storeWithABlob(disk, _a, 420);
    disk.reads = 0;
    disk.failFirstRead = true;
    final store = _coldStore(disk);
    // The claim's warm read throws; the claim binds B and
    // leaves the store unwarmed.
    await store.clearIfOwnerMismatch(_b);
    expect(store.ownerEmail, _b);
    // A later unbound warm (Home readAll / capture) reads
    // A's intact blob — it must be dropped, not adopted.
    await store.warmFromDisk();
    expect(store.ownerEmail, _b,
        reason: 'the store is never rebound to the blob\'s '
            'owner once B is required');
    expect(store.peekDay(_d1), isNull);
  });

  test('O3: controls — required owner adopts its own blob; '
      'no requirement keeps the standing contract', () async {
    // B required (via bind), B's blob, unbound warm: adopts.
    final diskB = _FakeStorage();
    await _storeWithABlob(diskB, _b, 500);
    final storeB = _coldStore(diskB);
    storeB.bindToAccount(_b);
    await storeB.warmFromDisk();
    expect(storeB.peekDay(_d1)?.sleepMinutes, 500);
    expect(storeB.ownerEmail, _b);
    // No requirement ever set: unbound warm adopts (the
    // H1-04 / background first-use contract).
    final diskA = _FakeStorage();
    await _storeWithABlob(diskA, _a, 420);
    final storeA = _coldStore(diskA);
    await storeA.warmFromDisk();
    expect(storeA.peekDay(_d1)?.sleepMinutes, 420);
    expect(storeA.ownerEmail, _a);
  });

  test('O4: the Heart cache honors its required owner on '
      'unbound warms', () async {
    final disk = _FakeStorage();
    final cache = HeartDataCache.instance;
    cache.debugSetStore(
        read: disk.read, write: disk.write, delete: disk.delete);
    cache.debugReset();
    // A's cached day, persisted to disk, memory then reset.
    cache.bindToAccount(_a);
    cache.apply(
      _d1,
      [
        for (var i = 0; i < 12; i++)
          HrSample(
            timeMs: DateTime(2026, 12, 8, 8).millisecondsSinceEpoch +
                i * 3600000,
            bpm: 100 + i,
          ),
      ],
      now: DateTime.now(),
      ownerEmail: _a,
    );
    await cache.persist();
    cache.debugReset();
    // B binds; an unbound warm must not adopt A's day.
    cache.bindToAccount(_b);
    await cache.warmFromDisk();
    expect(cache.snapshot(_d1), isNull,
        reason: 'once B is bound, an unbound warm cannot '
            'adopt A\'s cached day');
    expect(cache.ownerEmail, _b);
  });
}
