// PACKAGE RESUME (Dec 9, 2026) — fail-first: the foreground
// history store never re-reads the disk blob after its warm,
// so days the BACKGROUND isolate captured while the app was
// away stay invisible (and the stale lastCaptureMs makes the
// resume capture run again). refreshFromDiskIfChanged must:
//  R1 adopt a same-owner blob that moved (new days + stamp);
//  R2 no-op when the blob header matches memory;
//  R3 never adopt a foreign owner's blob;
//  R4 no-op (never throw) when unwarmed or the blob is gone.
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

const _a = 'a@example.test';
const _b = 'b@example.test';
const _d1 = '2026-12-07';
const _d2 = '2026-12-08';

HealthHistoryStore _storeOn(_MemStorage disk) {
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
    // The other account's store clears and writes its own blob
    // over the shared disk (a different device session shape).
    await other.clear();
    other.bindToAccount(_b);
    await other.mergeRefresh([
      DailyBiometrics(date: _d2, sleepMinutes: 999),
    ]);
    await other.markCaptured(3000);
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
}
