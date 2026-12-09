// VERA-RESUME revision, finding 4 (Dec 9, 2026): a union
// already in flight when the resume refresh adopts the
// background's newer field must not overwrite the adopted
// value with its older read. The protection rides the
// session-fence machinery: the resume path also adopts the
// background's coverage marks (refreshMarksFromDisk), so
// by merge time the adopted field is final + published
// and the union's mutation-time guard refuses the stale
// field — in the store and in the returned union.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/hc_coverage.dart';
import 'package:tabs_lab/src/data/hc_coverage_store.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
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
    // flight: history adoption + coverage adoption.
    expect(await fg.refreshFromDiskIfChanged(), isTrue);
    expect(fg.peekDay(_day)?.sleepMinutes, 446);
    await cov.refreshMarksFromDisk();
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
}
