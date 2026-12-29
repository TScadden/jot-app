// PACKAGE RESUME (Dec 9, 2026) — fail-first: the foreground
// history store never re-reads the disk blob after its warm,
// so days the BACKGROUND isolate captured while the app was
// away stay invisible (and the stale lastCaptureMs makes the
// resume capture run again). refreshFromDiskIfChanged must:
//  R1 adopt a same-owner blob that moved (new days + stamp);
//  R2 no-op when the blob header matches memory;
//  R3 never adopt a foreign owner's blob;
//  R4 no-op (never throw) when unwarmed or the blob is gone.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

class _MemStorage {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// Storage whose next read can be held (delivering the
/// value captured at call time, like a slow platform
/// channel) or hung outright.
class _GatedStorage {
  _GatedStorage(this.values);
  final Map<String, String> values;
  Completer<void>? _gate;
  bool _hang = false;

  void armNextRead() => _gate = Completer<void>();
  void hangNextRead() => _hang = true;
  void releaseReads() {
    _gate?.complete();
    _gate = null;
  }

  Future<String?> read(String key) async {
    final snapshot = values[key];
    if (_hang) {
      _hang = false;
      return Completer<String?>().future;
    }
    final gate = _gate;
    if (gate != null) {
      _gate = null;
      await gate.future;
    }
    return snapshot;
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
const _d1 = '2026-12-07';
const _d2 = '2026-12-08';

HealthHistoryStore _storeOn(dynamic disk) {
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  return s;
}

void main() {
  late _MemStorage disk;
  late HealthHistoryStore fg;

  setUp(() async {
    disk = _MemStorage();
    fg = _storeOn(disk);
    fg.debugReset();
    fg.bindToAccount(_a);
    await fg.warmFromDisk(currentEmail: _a);
    await fg.mergeRefresh([
      DailyBiometrics(date: _d1, sleepMinutes: 420),
    ]);
    await fg.markCaptured(1000);
  });

  /// Simulates the background isolate: a second store over the
  /// same disk, same account, which captures a new day and
  /// persists (exactly what the background capture does).
  Future<void> backgroundCapture() async {
    final bg = _storeOn(disk);
    bg.debugReset();
    bg.bindToAccount(_a);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([
      DailyBiometrics(date: _d2, sleepMinutes: 446),
    ]);
    await bg.markCaptured(2000);
  }

  test('R1: a same-owner blob moved by the background is '
      'adopted (days + capture stamp)', () async {
    await backgroundCapture();
    final stampBefore = fg.ownerStamp;
    final changed = await fg.refreshFromDiskIfChanged();
    expect(changed, isTrue);
    expect(fg.peekDay(_d2)?.sleepMinutes, 446,
        reason: 'the background-written day is now in memory');
    expect(fg.lastCaptureMs, 2000,
        reason: 'the cadence guard now judges the fresh stamp');
    expect(fg.ownerStamp, stampBefore,
        reason: 'a same-session refresh is not an ownership '
            'transition — in-flight pins stay valid');
  });

  test('R2: an unmoved blob is a no-op', () async {
    await backgroundCapture();
    expect(await fg.refreshFromDiskIfChanged(), isTrue);
    expect(await fg.refreshFromDiskIfChanged(), isFalse,
        reason: 'the header now matches memory — no re-adopt');
    expect(fg.peekDay(_d2)?.sleepMinutes, 446);
  });

  test('R3: a foreign owner\'s blob is never adopted', () async {
    final other = _storeOn(disk);
    other.debugReset();
    other.bindToAccount(_b);
    await other.clear();
    other.bindToAccount(_b);
    await other.mergeRefresh([
      DailyBiometrics(date: _d2, sleepMinutes: 999),
    ]);
    await other.markCaptured(3000);
    // The other account has its own key, so put its blob where this
    // account reads: the recorded owner alone must reject it.
    disk.values[HealthHistoryStore.storageKeyFor(_a)] =
        disk.values[HealthHistoryStore.storageKeyFor(_b)]!;
    final changed = await fg.refreshFromDiskIfChanged();
    expect(changed, isFalse);
    expect(fg.peekDay(_d2), isNull,
        reason: 'the foreign day never enters this memory');
    expect(fg.peekDay(_d1)?.sleepMinutes, 420,
        reason: 'this session\'s own data is untouched');
    expect(fg.lastCaptureMs, 1000);
  });

  test('R4: unwarmed store and missing blob are quiet no-ops',
      () async {
    final cold = _storeOn(disk);
    cold.debugReset();
    expect(await cold.refreshFromDiskIfChanged(), isFalse);
    disk.values.clear();
    expect(await fg.refreshFromDiskIfChanged(), isFalse);
    expect(fg.peekDay(_d1)?.sleepMinutes, 420,
        reason: 'a vanished blob never wipes memory');
  });

  // ── VERA-RESUME revision (Dec 9, 2026) ─────────────────────

  test('R5: a read that lands after a clear + rebind is '
      'dropped whole (generation pin)', () async {
    await backgroundCapture(); // disk now holds d2 @ stamp 2000
    final gated = _GatedStorage(disk.values);
    final fg2 = _storeOn(gated);
    fg2.debugReset();
    fg2.bindToAccount(_a);
    await fg2.warmFromDisk(currentEmail: _a);
    gated.armNextRead();
    final pending = fg2.refreshFromDiskIfChanged();
    await Future<void>.delayed(Duration.zero);
    // Logout + the same account signs back in while the
    // refresh's read is still in flight.
    await fg2.clear();
    fg2.bindToAccount(_a);
    gated.releaseReads();
    expect(await pending, isFalse,
        reason: 'the session turned over during the read — '
            'the snapshot belongs to the dead generation');
    expect(fg2.peekDay(_d2), isNull,
        reason: 'rows cleared in the meantime are never '
            'resurrected by a delayed adoption');
  });

  test('R6: adoption is fill-only — a stale snapshot cannot '
      'roll back a newer foreground value', () async {
    // Foreground moves ahead: d1 corrected to 446, stamp 2000.
    await fg.mergeRefresh([
      DailyBiometrics(date: _d1, sleepMinutes: 446),
    ]);
    await fg.markCaptured(2000);
    // An OLDER background snapshot (d1 = 420, stamp 1000)
    // plus one day the foreground lacks (d2 = 300).
    final older = _MemStorage();
    final bgOld = _storeOn(older);
    bgOld.debugReset();
    bgOld.bindToAccount(_a);
    await bgOld.warmFromDisk(currentEmail: _a);
    await bgOld.mergeRefresh([
      DailyBiometrics(date: _d1, sleepMinutes: 420),
      DailyBiometrics(date: _d2, sleepMinutes: 300),
    ]);
    await bgOld.markCaptured(1000);
    disk.values[HealthHistoryStore.storageKeyFor(_a)] =
        older.values[HealthHistoryStore.storageKeyFor(_a)]!;
    final changed = await fg.refreshFromDiskIfChanged();
    expect(changed, isTrue, reason: 'd2 was filled');
    expect(fg.peekDay(_d1)?.sleepMinutes, 446,
        reason: 'the foreground value wins — adoption never '
            'overwrites a held field');
    expect(fg.peekDay(_d2)?.sleepMinutes, 300,
        reason: 'the missing day is adopted');
    expect(fg.lastCaptureMs, 2000,
        reason: 'the capture stamp only ever moves forward');
  });

  test('R7: a valid-JSON blob with an invalid body adopts '
      'nothing (all-or-nothing validation)', () async {
    await backgroundCapture();
    final good = disk.values[HealthHistoryStore.storageKeyFor(_a)]!;
    Map<String, dynamic> mutate(
        void Function(Map<String, dynamic>) f) {
      final m = jsonDecode(good) as Map<String, dynamic>;
      f(m);
      return m;
    }

    Future<void> expectRejected(
        Map<String, dynamic> blob, String why) async {
      disk.values[HealthHistoryStore.storageKeyFor(_a)] =
          jsonEncode(blob);
      expect(await fg.refreshFromDiskIfChanged(), isFalse,
          reason: why);
      expect(fg.peekDay(_d2), isNull, reason: why);
      expect(fg.peekDay(_d1)?.sleepMinutes, 420, reason: why);
      expect(fg.lastCaptureMs, 1000, reason: why);
    }

    await expectRejected(
        mutate((m) => m['days'] = ['not', 'a', 'map']),
        'non-map days');
    await expectRejected(
        mutate((m) => (m['days'] as Map)[_d2] = 'garbage-row'),
        'one invalid row poisons the blob');
    await expectRejected(
        mutate((m) => m['lastCaptureMs'] = 'two-thousand'),
        'a string capture stamp is rejected, never thrown');
    await expectRejected(
        mutate((m) => m['scoreMeta'] = {_d1: 'garbage-meta'}),
        'invalid score metadata poisons the blob');
  });

  test('R9: a storage read that never resolves cannot stall '
      'the refresh (bounded read)', () async {
    final hanging = _GatedStorage(disk.values);
    final fg3 = _storeOn(hanging);
    fg3.debugReset();
    fg3.bindToAccount(_a);
    await fg3.warmFromDisk(currentEmail: _a);
    hanging.hangNextRead();
    final sw = Stopwatch()..start();
    final changed = await fg3.refreshFromDiskIfChanged();
    expect(changed, isFalse);
    expect(sw.elapsed, lessThan(const Duration(seconds: 10)),
        reason: 'the refresh gives up on a wedged read '
            'instead of stalling the resume chain');
  });
}
