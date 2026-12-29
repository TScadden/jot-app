// RESUME round 4 (Dec 9, 2026 — VERA-RESUME3 finding 1): a
// disk value may replace a held value only when it is proven
// newer than THE HELD VALUE, not merely newer than the held
// field's coverage mark. The store tracks a per-(date, type)
// value write-time that every write path stamps; the resume
// adoption compares the disk mark against it.
//
// A1 / A1c are permanent versions of Vera's round-3 probes
// (the Home union lands a fresher read during the chain's
// history read; the older disk read must not replace it).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart' show hcIsDue;
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

/// Storage whose next read can be held (delivering the value
/// captured at call time) and whose writes can be failed.
class _Disk {
  _Disk([Map<String, String>? values]) : values = values ?? {};
  final Map<String, String> values;
  Completer<void>? gate;
  bool failWrites = false;

  Future<String?> read(String key) async {
    final snapshot = values[key];
    final g = gate;
    if (g != null) {
      gate = null;
      await g.future;
    }
    return snapshot;
  }

  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('write failed');
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _SleepHc extends HealthConnectService {
  _SleepHc(this.rows);
  final List<({String date, int mins, int deep})> rows;
  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) =>
          Future.value(HcReadOutcome(value: rows));
}

const _a = 'a@example.test';
const _d = '2026-12-07';

int _ms(int y, int mo, int d, [int h = 0, int mi = 0]) =>
    DateTime(y, mo, d, h, mi).millisecondsSinceEpoch;

HealthHistoryStore _hist(_Disk disk) {
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  s.debugReset();
  s.bindToAccount(_a);
  return s;
}

HcCoverageStore _cov(_Disk disk) {
  final c = HcCoverageStore.testInstance();
  c.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  c.debugReset();
  return c;
}

Map _diskDay(_Disk disk, String date) {
  final m = jsonDecode(disk.values[HealthHistoryStore.storageKeyFor(_a)]!) as Map;
  return ((m['days'] as Map)[date] as Map?) ?? const {};
}

final _t0 = _ms(2026, 12, 8, 9); // fg's own read, before threshold
final _t1 = _ms(2026, 12, 9, 1); // bg final read
final _resume = DateTime(2026, 12, 9, 10, 30);

/// The A1 world: fg read Dec 7 sleep at [_t0] (marked; the day
/// is due in fg); the background's final read at [_t1] put
/// [bgRow] on disk and marked it. Returns the foreground
/// stores on a gated disk.
Future<
    ({
      HealthHistoryStore fg,
      HcCoverageStore fgCov,
      _Disk hDisk,
      _Disk cDisk,
    })> _world(DailyBiometrics bgRow) async {
  final hDisk = _Disk();
  final cDisk = _Disk();
  final fg = _hist(hDisk);
  await fg.warmFromDisk(currentEmail: _a);
  await fg.mergeRefresh([DailyBiometrics(date: _d, sleepMinutes: 400)],
      obtainedAtMs: _t0);
  await fg.markCaptured(_t0);
  final fgCov = _cov(cDisk);
  await fgCov.warmFromDisk(currentEmail: _a);
  await fgCov.markRead(
      dates: [_d], type: 'sleep', readAtMs: _t0, now: DateTime(2026, 12, 8, 9));
  final bg = _hist(hDisk);
  await bg.warmFromDisk(currentEmail: _a);
  await bg.mergeRefresh([bgRow], obtainedAtMs: _t1);
  await bg.markCaptured(_t1);
  final bgCov = _cov(cDisk);
  await bgCov.warmFromDisk(currentEmail: _a);
  await bgCov.markRead(
      dates: [_d], type: 'sleep', readAtMs: _t1, now: DateTime(2026, 12, 9, 1));
  return (fg: fg, fgCov: fgCov, hDisk: hDisk, cDisk: cDisk);
}

/// Starts the resume chain with its history read held, runs
/// Home's union (HC now says 446 / deep 60) inside that window,
/// then releases the read and returns the chain's result.
Future<ResumeDiskAdoption> _chainWithUnionInFlight(
  HealthHistoryStore fg,
  HcCoverageStore fgCov,
  _Disk hDisk,
  HealthHistoryQueries q,
) async {
  final hold = Completer<void>();
  hDisk.gate = hold;
  final chain = adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  final union = await q.loadRange(
      startDate: _d, endDate: _d, metrics: {HistoryMetric.sleep});
  expect(union.sleepMinutes[_d], 446);
  expect(fg.peekDay(_d)?.sleepMinutes, 446, reason: 'union merged');
  hold.complete();
  return chain;
}

HealthHistoryQueries _union(HealthHistoryStore fg, HcCoverageStore fgCov) =>
    HealthHistoryQueries(
      hc: _SleepHc([(date: _d, mins: 446, deep: 60)]),
      store: fg,
      coverage: fgCov,
      clock: () => _resume,
    );

/// One (day, sleep) pair: fg holds 446 written by [write];
/// the disk row holds 420 under disk mark [diskMark]; fg mark
/// [fgMark]. Runs the real chain.
Future<({int? value, int? mark, int? obtainedAt})> _pairRun({
  required Future<void> Function(HealthHistoryStore fg) write,
  required int? fgMark,
  required int? diskMark,
}) async {
  final hDisk = _Disk();
  final cDisk = _Disk();
  final fg = _hist(hDisk);
  await fg.warmFromDisk(currentEmail: _a);
  await write(fg);
  final fgCov = _cov(_Disk());
  await fgCov.warmFromDisk(currentEmail: _a);
  if (fgMark != null) {
    await fgCov.markRead(
        dates: [_d], type: 'sleep', readAtMs: fgMark, now: DateTime(2026, 12, 9, 1));
  }
  final m = jsonDecode(hDisk.values[HealthHistoryStore.storageKeyFor(_a)]!)
      as Map<String, dynamic>;
  (m['days'] as Map)[_d] = {'date': _d, 'sleepMinutes': 420};
  hDisk.values[HealthHistoryStore.storageKeyFor(_a)] = jsonEncode(m);
  cDisk.values[HcCoverageStore.storageKey] = jsonEncode({
    'ownerEmail': _a,
    'marks': {
      if (diskMark != null) _d: {'sleep': diskMark},
    },
  });
  fgCov.debugSetStore(read: cDisk.read, write: cDisk.write, delete: cDisk.delete);
  await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
  return (
    value: fg.peekDay(_d)?.sleepMinutes,
    mark: fgCov.markFor(_d, 'sleep'),
    obtainedAt: fg.valueObtainedAtFor(_d, 'sleep'),
  );
}

void main() {
  test('A1: a union value landed during the chain\'s read is not '
      'replaced by the older disk read; disk keeps it', () async {
    final w = await _world(DailyBiometrics(date: _d, sleepMinutes: 420));
    final r = await _chainWithUnionInFlight(
        w.fg, w.fgCov, w.hDisk, _union(w.fg, w.fgCov));
    expect(r.historyAccepted, isTrue);
    expect(w.fg.peekDay(_d)?.sleepMinutes, 446);
    expect(w.fg.valueObtainedAtFor(_d, 'sleep'),
        _resume.millisecondsSinceEpoch);
    expect(w.fgCov.markFor(_d, 'sleep'), _t0, reason: 'pair not certified');
    expect(hcIsDue(date: _d, markMs: w.fgCov.markFor(_d, 'sleep'), now: _resume),
        isTrue);
    await w.fg.mergeRefresh(
        [DailyBiometrics(date: '2026-12-09', restingHrBpm: 60)],
        obtainedAtMs: _resume.millisecondsSinceEpoch);
    expect(_diskDay(w.hDisk, _d)['sleepMinutes'], 446);
  });

  test('A1c: same race with a full sleep pair on disk — no rollback, '
      'no certification, the day stays due, the next union serves the '
      'fresh read and disk keeps it', () async {
    final w = await _world(
        DailyBiometrics(date: _d, sleepMinutes: 420, deepSleepMinutes: 60));
    final q = _union(w.fg, w.fgCov);
    final stampBefore = w.fg.lastCaptureMs;
    await _chainWithUnionInFlight(w.fg, w.fgCov, w.hDisk, q);
    expect(w.fg.peekDay(_d)?.sleepMinutes, 446);
    expect(w.fgCov.markFor(_d, 'sleep'), _t0);
    expect(hcIsDue(date: _d, markMs: w.fgCov.markFor(_d, 'sleep'), now: _resume),
        isTrue);
    expect(w.fg.lastCaptureMs, stampBefore,
        reason: 'refused disk value: stamp not adopted');
    final union2 = await q.loadRange(
        startDate: _d, endDate: _d, metrics: {HistoryMetric.sleep});
    expect(union2.sleepMinutes[_d], 446);
    await w.fg.mergeRefresh(
        [DailyBiometrics(date: '2026-12-09', restingHrBpm: 60)],
        obtainedAtMs: _resume.millisecondsSinceEpoch);
    expect(_diskDay(w.hDisk, _d)['sleepMinutes'], 446);
  });

  test('A1p: the union\'s persist fails — the value is memory-only and '
      'still protected by its in-memory write-time', () async {
    final w = await _world(
        DailyBiometrics(date: _d, sleepMinutes: 420, deepSleepMinutes: 60));
    w.hDisk.failWrites = true;
    await _chainWithUnionInFlight(
        w.fg, w.fgCov, w.hDisk, _union(w.fg, w.fgCov));
    expect(_diskDay(w.hDisk, _d)['sleepMinutes'], 420,
        reason: 'the union persist failed; disk still holds the bg read');
    expect(w.fg.peekDay(_d)?.sleepMinutes, 446);
    expect(w.fgCov.markFor(_d, 'sleep'), _t0);
    w.hDisk.failWrites = false;
    await w.fg.mergeRefresh(
        [DailyBiometrics(date: '2026-12-09', restingHrBpm: 60)],
        obtainedAtMs: _resume.millisecondsSinceEpoch);
    expect(_diskDay(w.hDisk, _d)['sleepMinutes'], 446);
  });

  test('U1: a union value written BEFORE the background read is '
      'legitimately replaced; the adopted value carries the disk mark '
      'as its write-time and the pair certifies', () async {
    final hDisk = _Disk();
    final cDisk = _Disk();
    final fg = _hist(hDisk);
    await fg.warmFromDisk(currentEmail: _a);
    final fgCov = _cov(cDisk);
    await fgCov.warmFromDisk(currentEmail: _a);
    // Union at Dec 8 12:00 (day due, unmarked in fg).
    final early = HealthHistoryQueries(
      hc: _SleepHc([(date: _d, mins: 400, deep: 50)]),
      store: fg,
      coverage: fgCov,
      clock: () => DateTime(2026, 12, 8, 12),
    );
    await early.loadRange(
        startDate: _d, endDate: _d, metrics: {HistoryMetric.sleep});
    expect(fg.peekDay(_d)?.sleepMinutes, 400);
    expect(fg.valueObtainedAtFor(_d, 'sleep'), _ms(2026, 12, 8, 12));
    // Background final read at _t1.
    final bg = _hist(hDisk);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh(
        [DailyBiometrics(date: _d, sleepMinutes: 446, deepSleepMinutes: 60)],
        obtainedAtMs: _t1);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_d], type: 'sleep', readAtMs: _t1, now: DateTime(2026, 12, 9, 1));
    await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
    expect(fg.peekDay(_d)?.sleepMinutes, 446);
    expect(fg.peekDay(_d)?.deepSleepMinutes, 60);
    expect(fg.valueObtainedAtFor(_d, 'sleep'), _t1);
    expect(fgCov.markFor(_d, 'sleep'), _t1);
  });

  test('U2: a held value with no write-time and no mark is kept and '
      'not certified (unknown age is never proven older)', () async {
    final res = await _pairRun(
      write: (fg) =>
          fg.mergeRefresh([DailyBiometrics(date: _d, sleepMinutes: 446)]),
      fgMark: null,
      diskMark: 5000000,
    );
    expect(res.value, 446);
    expect(res.mark, isNull);
    expect(res.obtainedAt, isNull);
  });

  test('U3: the disk mark must beat the held value\'s write-time, not '
      'just its (older) mark — strict at ±1 ms', () async {
    Future<void> timed(HealthHistoryStore fg, int at) => fg.mergeRefresh(
        [DailyBiometrics(date: _d, sleepMinutes: 446)],
        obtainedAtMs: at);
    // fg mark 1000, value written at 6000: a disk mark of 5000
    // is newer than the mark but older than the value.
    final older = await _pairRun(
        write: (fg) => timed(fg, 6000), fgMark: 1000, diskMark: 5000);
    final equal = await _pairRun(
        write: (fg) => timed(fg, 6000), fgMark: 1000, diskMark: 6000);
    final newer = await _pairRun(
        write: (fg) => timed(fg, 6000), fgMark: 1000, diskMark: 6001);
    // Write-time with no mark at all: same rule.
    final noMark = await _pairRun(
        write: (fg) => timed(fg, 6000), fgMark: null, diskMark: 5999);
    // The mark stays a floor above an older write-time.
    final markFloor = await _pairRun(
        write: (fg) => timed(fg, 1000), fgMark: 6000, diskMark: 5000);
    expect(older.value, 446);
    expect(older.mark, 1000);
    expect(equal.value, 446);
    expect(newer.value, 420);
    expect(newer.mark, 6001);
    expect(newer.obtainedAt, 6001);
    expect(noMark.value, 446);
    expect(markFloor.value, 446);
  });

  test('U4: a capture leg that lands data but marks nothing (partial) '
      'still protects its value through the write-time', () async {
    final res = await _pairRun(
      write: (fg) => fg.mergeRefresh(
          [DailyBiometrics(date: _d, sleepMinutes: 446)],
          obtainedAtMs: _ms(2026, 12, 9, 2)),
      fgMark: _t0,
      diskMark: _t1,
    );
    expect(res.value, 446);
    expect(res.mark, _t0);
  });

  test('U5: import and hydration fills are stamped with the store '
      'clock at the write', () async {
    Future<void> fill(HealthHistoryStore fg, int clock) {
      fg.debugSetClock(() => clock);
      return fg.mergeFillGaps([DailyBiometrics(date: _d, sleepMinutes: 446)]);
    }

    final filledLate = await _pairRun(
        write: (fg) => fill(fg, _ms(2026, 12, 9, 2)),
        fgMark: null,
        diskMark: _t1);
    final filledEarly = await _pairRun(
        write: (fg) => fill(fg, _ms(2026, 12, 8, 2)),
        fgMark: null,
        diskMark: _t1);
    expect(filledLate.value, 446);
    expect(filledEarly.value, 420);
    expect(filledEarly.obtainedAt, _t1);

    final hydrated = await _pairRun(
      write: (fg) async {
        fg.debugSetClock(() => _ms(2026, 12, 9, 2));
        await fg.applyHydratedScores([
          HydratedScore(
            date: _d,
            dailyScore: 70,
            source: 'auto',
            computedAt: 1,
            algorithmVersion: 1,
            asleepMinutes: 446,
          ),
        ]);
      },
      fgMark: null,
      diskMark: _t1,
    );
    expect(hydrated.value, 446);
    expect(hydrated.obtainedAt, _ms(2026, 12, 9, 2));
  });

  test('U6: an untimed merge clears the stamp of the types it changes; '
      'clear() drops every stamp', () async {
    final disk = _Disk();
    final fg = _hist(disk);
    await fg.warmFromDisk(currentEmail: _a);
    await fg.mergeRefresh(
        [DailyBiometrics(date: _d, sleepMinutes: 400, caloriesKcal: 900)],
        obtainedAtMs: 5000);
    expect(fg.valueObtainedAtFor(_d, 'sleep'), 5000);
    expect(fg.valueObtainedAtFor(_d, 'calories'), 5000);
    await fg.mergeRefresh([DailyBiometrics(date: _d, sleepMinutes: 410)]);
    expect(fg.valueObtainedAtFor(_d, 'sleep'), isNull);
    expect(fg.valueObtainedAtFor(_d, 'calories'), 5000);
    // A timed stamp never moves backwards.
    await fg.mergeRefresh([DailyBiometrics(date: _d, caloriesKcal: 900)],
        obtainedAtMs: 4000);
    expect(fg.valueObtainedAtFor(_d, 'calories'), 5000);
    await fg.clear();
    expect(fg.valueObtainedAtFor(_d, 'calories'), isNull);
  });
}
