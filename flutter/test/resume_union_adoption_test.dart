// VERA-RESUME revision, finding 4 (Dec 9, 2026): a union
// already in flight when the resume refresh adopts the
// background's newer field must not overwrite the adopted
// value with its older read. The protection rides the
// session-fence machinery: the resume path also adopts the
// background's coverage marks (adoptBackgroundCaptureFromDisk), so
// by merge time the adopted field is final + published
// and the union's mutation-time guard refuses the stale
// field — in the store and in the returned union.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart' show hcIsDue;
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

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

class _GatedSleepHc extends HealthConnectService {
  Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>?
      sleepGate;

  @override
  Future<HcReadOutcome<List<({String date, int mins, int deep})>>>
      readSleepHistoryWithOutcome(int days) {
    final gate = sleepGate;
    if (gate != null) return gate.future;
    return Future.value(HcReadOutcome(value: const []));
  }
}

const _a = 'a@example.test';
const _day = '2026-12-06';
const _d7 = '2026-12-07';

/// Storage whose next read can be held (delivering the value
/// captured at call time, like a slow platform channel) or
/// hung outright.
class _GatedStorage {
  _GatedStorage(this.values);
  final Map<String, String> values;
  Completer<void>? gate;
  bool hang = false;

  Future<String?> read(String key) async {
    final snapshot = values[key];
    if (hang) {
      hang = false;
      return Completer<String?>().future;
    }
    final g = gate;
    if (g != null) {
      gate = null;
      await g.future;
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

HealthHistoryStore _hist(dynamic disk) {
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  s.debugReset();
  s.bindToAccount(_a);
  return s;
}

HcCoverageStore _cov(dynamic disk) {
  final c = HcCoverageStore.testInstance();
  c.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  c.debugReset();
  return c;
}

int? _diskCalories(_MemStorage disk, String date) {
  final m = jsonDecode(disk.values[HealthHistoryStore.storageKeyFor(_a)]!) as Map;
  return ((m['days'] as Map)[date] as Map?)?['caloriesKcal'] as int?;
}

bool _diskHasDay(_MemStorage disk, String date) {
  final m = jsonDecode(disk.values[HealthHistoryStore.storageKeyFor(_a)]!) as Map;
  return (m['days'] as Map).containsKey(date);
}

void main() {
  test('R8: an in-flight union cannot overwrite a field '
      'the resume refresh adopted', () async {
    final now = DateTime(2026, 12, 9, 10, 30);
    final histDisk = _MemStorage();
    final covDisk = _MemStorage();

    // Foreground: d1 sleep 420 in memory; coverage warmed
    // with NO mark for the day (the union will find it due).
    final fg = HealthHistoryStore.testInstance();
    fg.debugSetStore(
        read: histDisk.read, write: histDisk.write, delete: histDisk.delete);
    fg.debugReset();
    fg.bindToAccount(_a);
    await fg.warmFromDisk(currentEmail: _a);
    // The foreground holds the day with a SIBLING field
    // only — no sleep value yet (the field the background
    // is about to fill is one the foreground lacks, which
    // is exactly what fill-only adoption supplies).
    await fg.mergeRefresh([
      DailyBiometrics(date: _day, restingHrBpm: 61),
    ]);
    await fg.markCaptured(1000);
    final cov = HcCoverageStore.testInstance();
    cov.debugSetStore(
        read: covDisk.read, write: covDisk.write, delete: covDisk.delete);
    cov.debugReset();
    await cov.warmFromDisk(currentEmail: _a);

    // Background: captures the day's corrected 446, marks
    // it final, persists both blobs.
    final bg = HealthHistoryStore.testInstance();
    bg.debugSetStore(
        read: histDisk.read, write: histDisk.write, delete: histDisk.delete);
    bg.debugReset();
    bg.bindToAccount(_a);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([
      DailyBiometrics(date: _day, sleepMinutes: 446),
    ]);
    await bg.markCaptured(2000);
    final bgCov = HcCoverageStore.testInstance();
    bgCov.debugSetStore(
        read: covDisk.read, write: covDisk.write, delete: covDisk.delete);
    bgCov.debugReset();
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
      dates: [_day],
      type: 'sleep',
      readAtMs: now.millisecondsSinceEpoch,
      now: now,
    );

    // The union starts with the OLD foreground state (day
    // due, no mark) and its read is gated.
    final hc = _GatedSleepHc();
    hc.sleepGate =
        Completer<HcReadOutcome<List<({String date, int mins, int deep})>>>();
    final queries = HealthHistoryQueries(
      hc: hc,
      store: fg,
      coverage: cov,
      clock: () => now,
    );
    final pending = queries.loadRange(
      startDate: _day,
      endDate: _day,
      metrics: {HistoryMetric.sleep},
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // The resume refresh lands while the union is in
    // flight: history adoption + coverage adoption (the
    // resume chain exactly as main.dart runs it).
    final adoption =
        await adoptBackgroundCaptureFromDisk(history: fg, coverage: cov);
    expect(adoption.historyChanged, isTrue);
    expect(fg.peekDay(_day)?.sleepMinutes, 446);
    expect(adoption.marksChanged, isTrue);
    expect(cov.markFor(_day, 'sleep'), isNotNull,
        reason: 'the background finality mark is now in '
            'foreground coverage');

    // The union's older read (420) finally lands.
    hc.sleepGate!.complete(HcReadOutcome(value: [
      (date: _day, mins: 420, deep: 40),
    ]));
    final union = await pending;
    expect(fg.peekDay(_day)?.sleepMinutes, 446,
        reason: 'the adopted field survives the in-flight '
            'union\'s merge');
    expect(union.sleepMinutes[_day], 446,
        reason: 'and the returned union serves the adopted '
            'value, not the stale read');
  });

  // ── RESUME round 3 (VERA-RESUME2, Dec 9, 2026) ─────────────

  test('V1: a background value whose mark is newer is adopted '
      '— a closed day never certifies the stale foreground value',
      () async {
    final hDisk = _MemStorage();
    final cDisk = _MemStorage();
    final partialAt = DateTime(2026, 12, 7, 10).millisecondsSinceEpoch;
    final finalAt = DateTime(2026, 12, 9, 1).millisecondsSinceEpoch;
    final resumeAt = DateTime(2026, 12, 9, 1, 10);

    // Foreground: partial 500 read at 10:00 Dec 7.
    final fg = _hist(hDisk);
    await fg.warmFromDisk(currentEmail: _a);
    await fg.mergeRefresh([DailyBiometrics(date: _d7, caloriesKcal: 500)]);
    await fg.markCaptured(partialAt);
    final fgCov = _cov(cDisk);
    await fgCov.warmFromDisk(currentEmail: _a);
    await fgCov.markRead(
        dates: [_d7],
        type: 'calories',
        readAtMs: partialAt,
        now: DateTime(2026, 12, 7, 10));

    // Background: the final re-read (2100) after the threshold.
    final bg = _hist(hDisk);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([DailyBiometrics(date: _d7, caloriesKcal: 2100)]);
    await bg.markCaptured(finalAt);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_d7],
        type: 'calories',
        readAtMs: finalAt,
        now: DateTime(2026, 12, 9, 1));

    await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);

    expect(fg.peekDay(_d7)?.caloriesKcal, 2100,
        reason: 'the disk mark is strictly newer — its value wins');
    expect(fgCov.markFor(_d7, 'calories'), finalAt,
        reason: 'the mark is adopted with the value it certifies');
    expect(
        hcIsDue(
            date: _d7, markMs: fgCov.markFor(_d7, 'calories'), now: resumeAt),
        isFalse);
    expect(fg.lastCaptureMs, finalAt);
    expect(
        HealthHistorySync.shouldSkipAppOpenCapture(
            nowMs: resumeAt.millisecondsSinceEpoch,
            lastCaptureMs: fg.lastCaptureMs,
            isFirst: false),
        isTrue);
    // The next foreground persist (another day's merge) writes
    // the adopted final value, never the stale one.
    await fg.mergeRefresh(
        [DailyBiometrics(date: '2026-12-09', restingHrBpm: 60)]);
    expect(_diskCalories(hDisk, _d7), 2100,
        reason: 'no rollback of the background final value');
  });

  test('V1r: a disk value whose mark is NOT newer is refused, '
      'and neither its mark nor the capture stamp is adopted',
      () async {
    final hDisk = _MemStorage();
    final cDisk = _MemStorage();
    final olderAt = DateTime(2026, 12, 8, 9).millisecondsSinceEpoch;
    final fgAt = DateTime(2026, 12, 9, 1).millisecondsSinceEpoch;

    // Background wrote 1800 + mark 09:00 Dec 8 and a newer
    // capture stamp (it captured some other leg later).
    final bg = _hist(hDisk);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([DailyBiometrics(date: _d7, caloriesKcal: 1800)]);
    await bg.markCaptured(fgAt + 1000);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_d7],
        type: 'calories',
        readAtMs: olderAt,
        now: DateTime(2026, 12, 8, 9));

    // Foreground holds 2100 with a NEWER mark (memory only:
    // its persists are diverted away from the shared disk).
    final fg = _hist(_MemStorage()..values.addAll(hDisk.values));
    await fg.warmFromDisk(currentEmail: _a);
    await fg.mergeRefresh([DailyBiometrics(date: _d7, caloriesKcal: 2100)]);
    await fg.markCaptured(fgAt);
    final fgCov = _cov(_MemStorage()..values.addAll(cDisk.values));
    await fgCov.warmFromDisk(currentEmail: _a);
    await fgCov.markRead(
        dates: [_d7],
        type: 'calories',
        readAtMs: fgAt,
        now: DateTime(2026, 12, 9, 1));
    // Point both foreground stores back at the shared disk.
    fg.debugSetStore(
        read: hDisk.read, write: hDisk.write, delete: hDisk.delete);
    fgCov.debugSetStore(
        read: cDisk.read, write: cDisk.write, delete: cDisk.delete);

    final r =
        await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
    expect(r.historyAccepted, isTrue);
    expect(fg.peekDay(_d7)?.caloriesKcal, 2100,
        reason: 'foreground mark newer — held value kept '
            '(round-1 anti-rollback)');
    expect(fgCov.markFor(_d7, 'calories'), fgAt,
        reason: 'the foreground mark stands');
    expect(fg.lastCaptureMs, fgAt,
        reason: 'a stamp is never adopted over a refused disk value');
  });

  test('V1e: equal marks keep the held value; a disk row that '
      'lacks a held field never deletes it nor certifies its mark',
      () async {
    final hDisk = _MemStorage();
    final cDisk = _MemStorage();
    final at = DateTime(2026, 12, 9, 1).millisecondsSinceEpoch;
    final later = at + 60000;
    final now = DateTime(2026, 12, 9, 1, 1);

    final fg = _hist(hDisk);
    await fg.warmFromDisk(currentEmail: _a);
    // RESUME round 4: the held values carry their read time
    // (`at`) as their write-time — a held value of unknown age
    // (no write-time, no mark) is never replaced (see
    // resume_write_time_test.dart U2).
    await fg.mergeRefresh([
      DailyBiometrics(date: _d7, caloriesKcal: 900, sleepMinutes: 420),
      DailyBiometrics(date: _day, caloriesKcal: 700),
    ], obtainedAtMs: at);
    final fgCov = _cov(cDisk);
    await fgCov.warmFromDisk(currentEmail: _a);
    await fgCov.markRead(
        dates: [_d7], type: 'sleep', readAtMs: at, now: now);
    await fgCov.markRead(
        dates: [_day], type: 'calories', readAtMs: at, now: now);

    // The background's blob: _d7 calories 1200 and NO sleep;
    // _day calories 650. Marks: _d7 calories + sleep newer,
    // _day calories EQUAL to the foreground's.
    final m = jsonDecode(hDisk.values[HealthHistoryStore.storageKeyFor(_a)]!)
        as Map<String, dynamic>;
    (m['days'] as Map)[_d7] = {'date': _d7, 'caloriesKcal': 1200};
    (m['days'] as Map)[_day] = {'date': _day, 'caloriesKcal': 650};
    hDisk.values[HealthHistoryStore.storageKeyFor(_a)] = jsonEncode(m);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_d7], type: 'calories', readAtMs: later, now: now);
    await bgCov.markRead(
        dates: [_d7], type: 'sleep', readAtMs: later, now: now);

    await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
    expect(fg.peekDay(_d7)?.caloriesKcal, 1200,
        reason: 'calories: disk mark strictly newer — adopted');
    expect(fgCov.markFor(_d7, 'calories'), later);
    expect(fg.peekDay(_d7)?.sleepMinutes, 420,
        reason: 'an absent disk field never deletes a held value');
    expect(fgCov.markFor(_d7, 'sleep'), at,
        reason: 'the newer sleep mark certifies a value memory '
            'does not hold — not adopted');
    expect(fg.peekDay(_day)?.caloriesKcal, 700,
        reason: 'equal marks — the held value is kept');
    expect(fgCov.markFor(_day, 'calories'), at);
  });

  test('V2: a rejected history adoption adopts no marks', () async {
    final hDisk = _MemStorage();
    final cDisk = _MemStorage();
    final finalAt = DateTime(2026, 12, 9, 1).millisecondsSinceEpoch;
    final resumeAt = DateTime(2026, 12, 9, 1, 10);
    final fg = _hist(hDisk);
    await fg.warmFromDisk(currentEmail: _a);
    await fg.mergeRefresh([DailyBiometrics(date: _d7, caloriesKcal: 500)]);
    await fg.markCaptured(1000);
    final fgCov = _cov(cDisk);
    await fgCov.warmFromDisk(currentEmail: _a);

    final bg = _hist(hDisk);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([DailyBiometrics(date: _day, caloriesKcal: 1800)]);
    await bg.markCaptured(finalAt);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_day],
        type: 'calories',
        readAtMs: finalAt,
        now: DateTime(2026, 12, 9, 1));
    // One row in the blob fails validation -> the whole
    // history blob is rejected.
    final m = jsonDecode(hDisk.values[HealthHistoryStore.storageKeyFor(_a)]!)
        as Map<String, dynamic>;
    (m['days'] as Map)['2026-12-01'] = 'unparseable';
    hDisk.values[HealthHistoryStore.storageKeyFor(_a)] = jsonEncode(m);

    final r =
        await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
    expect(r.historyAccepted, isFalse);
    expect(r.marksChanged, isFalse);
    expect(fg.peekDay(_day), isNull);
    expect(fgCov.markFor(_day, 'calories'), isNull,
        reason: 'no mark for a day whose history was not adopted');
    expect(
        hcIsDue(
            date: _day, markMs: fgCov.markFor(_day, 'calories'), now: resumeAt),
        isTrue);
    await fg.mergeRefresh(
        [DailyBiometrics(date: '2026-12-09', restingHrBpm: 60)]);
    // The rejected blob is overwritten by the foreground image
    // (as before), but the day stays DUE, so the next capture
    // re-reads it — it is never closed while absent.
    expect(_diskHasDay(hDisk, _day), isFalse);
  });

  test('V2t: a timed-out history read adopts no marks', () async {
    final hDisk = _MemStorage();
    final cDisk = _MemStorage();
    final finalAt = DateTime(2026, 12, 9, 1).millisecondsSinceEpoch;
    // Foreground warmed BEFORE the background wrote anything.
    final gated = _GatedStorage(hDisk.values);
    final fg = _hist(gated);
    await fg.warmFromDisk(currentEmail: _a);
    final fgCov = _cov(cDisk);
    await fgCov.warmFromDisk(currentEmail: _a);

    final bg = _hist(hDisk);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([DailyBiometrics(date: _day, caloriesKcal: 1800)]);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_day],
        type: 'calories',
        readAtMs: finalAt,
        now: DateTime(2026, 12, 9, 1));

    gated.hang = true;
    final r =
        await adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
    expect(r.historyAccepted, isFalse);
    expect(fg.peekDay(_day), isNull);
    expect(fgCov.markFor(_day, 'calories'), isNull);
  });

  test('V3: a coverage read in flight across clear + same-account '
      'rebind applies nothing', () async {
    final cDisk = _MemStorage();
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_day],
        type: 'calories',
        readAtMs: DateTime(2026, 12, 9, 1).millisecondsSinceEpoch,
        now: DateTime(2026, 12, 9, 1));
    final gated = _GatedStorage(cDisk.values);
    final fgCov = _cov(gated);
    await fgCov.warmFromDisk(currentEmail: _a);
    final hold = Completer<void>();
    gated.gate = hold;
    final pending = fgCov.readMarksFromDisk();
    await Future<void>.delayed(Duration.zero);
    await fgCov.clear();
    fgCov.bindToAccount(_a);
    hold.complete();
    expect(await pending, isNull,
        reason: 'the read belongs to the dead generation');
    expect(fgCov.markFor(_day, 'calories'), isNull);
  });

  test('V3b: a snapshot taken before clear + rebind adopts nothing '
      '(adoptMarks re-validates the pin)', () async {
    final cDisk = _MemStorage();
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_day],
        type: 'calories',
        readAtMs: DateTime(2026, 12, 9, 1).millisecondsSinceEpoch,
        now: DateTime(2026, 12, 9, 1));
    final fgCov = _cov(_MemStorage()..values.addAll(cDisk.values));
    await fgCov.warmFromDisk(currentEmail: _a);
    // Fresh foreground memory without the mark.
    await fgCov.clear();
    fgCov.bindToAccount(_a);
    fgCov.debugSetStore(
        read: cDisk.read, write: cDisk.write, delete: cDisk.delete);
    final snap = await fgCov.readMarksFromDisk();
    expect(snap, isNotNull);
    await fgCov.clear();
    fgCov.bindToAccount(_a);
    expect(fgCov.adoptMarks(snap!, certified: (_, _) => true), isFalse);
    expect(fgCov.markFor(_day, 'calories'), isNull);
  });

  test('V3c: the resume chain across clear + rebind resurrects '
      'neither marks nor rows', () async {
    final hDisk = _MemStorage();
    final cDisk = _MemStorage();
    final at = DateTime(2026, 12, 9, 1).millisecondsSinceEpoch;
    final bg = _hist(hDisk);
    await bg.warmFromDisk(currentEmail: _a);
    await bg.mergeRefresh([DailyBiometrics(date: _day, caloriesKcal: 1800)]);
    final bgCov = _cov(cDisk);
    await bgCov.warmFromDisk(currentEmail: _a);
    await bgCov.markRead(
        dates: [_day],
        type: 'calories',
        readAtMs: at,
        now: DateTime(2026, 12, 9, 1));
    final cGated = _GatedStorage(cDisk.values);
    final fg = _hist(_MemStorage());
    await fg.warmFromDisk(currentEmail: _a);
    fg.debugSetStore(
        read: hDisk.read, write: hDisk.write, delete: hDisk.delete);
    final fgCov = _cov(_MemStorage());
    await fgCov.warmFromDisk(currentEmail: _a);
    fgCov.debugSetStore(
        read: cGated.read, write: cGated.write, delete: cGated.delete);
    final hold = Completer<void>();
    cGated.gate = hold;
    final pending =
        adoptBackgroundCaptureFromDisk(history: fg, coverage: fgCov);
    await Future<void>.delayed(Duration.zero);
    await fgCov.clear();
    fgCov.bindToAccount(_a);
    hold.complete();
    final r = await pending;
    expect(r.marksChanged, isFalse);
    expect(fgCov.markFor(_day, 'calories'), isNull);
  });

  test('V4c: a hung coverage read resolves at the 2 s bound',
      () async {
    final gated = _GatedStorage({});
    final cov = _cov(gated);
    await cov.warmFromDisk(currentEmail: _a);
    gated.hang = true;
    final sw = Stopwatch()..start();
    expect(await cov.readMarksFromDisk(), isNull);
    expect(sw.elapsedMilliseconds, inInclusiveRange(1900, 3000));
  });
}
