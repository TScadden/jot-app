import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';

/// Packet E (watch-sync, Dec 17, 2026) — the full-series biometrics
/// POST must never let one failed batch starve the newest day.
///
/// Proven chain (packet §Diagnosis): the watch face renders the
/// SERVER summary; the server's per-date stamp advances on every
/// landed biometrics POST, and Tyson's stamp froze at 9:12 AM —
/// no POST landed for 11+ hours. The shipped post path sends the
/// whole series oldest-first in one batch (chunk size 1000) and
/// stops the run at the first failed batch: while that one call
/// keeps failing, NOTHING lands — not even today's row, the only
/// row the watch reads — and every later run repeats the identical
/// failure. These tests pin the fix: the newest day posts alone
/// FIRST, the bulk follows newest-first in small chunks, and a
/// failed chunk no longer stops the chunks behind it. The run's
/// return value stays honest: true only when every batch landed.

HealthHistoryStore _memStore() {
  final values = <String, String>{};
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => values[k],
    write: (k, v) async => values[k] = v,
    delete: (k) async => values.remove(k),
  );
  return store;
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {

  const owner = 'watch-test@example.com';
  const date = '2026-12-19';
  const samples = [1797670800000, 1797674400000];
  const refused = (ok: false, code: 'http_413', reason: null);
  const sent = (ok: true, code: 'sent', reason: null);

  Future<HealthHistoryStore> seed() async {
    final store = _memStore();
    await store.warmFromDisk(currentEmail: owner);
    await store.mergeRefresh(const [
      DailyBiometrics(date: date, sleepMinutes: 420, hrvRmssdMs: 40, spikeCount: 2),
    ]);
    return store;
  }

  test('413 salvages fresh aggregates without claiming or clearing samples',
      () async {
    final store = await seed();
    final requests = <List<Map<String, dynamic>>>[];
    var fetched = false;
    final sync = DailyBiometricsSync.withDeps(
      store: store,
      ownerProvider: () async => owner,
      fetcher: () async {
        fetched = true;
        return const [];
      },
      outcomePoster: (rows) async {
        requests.add(rows);
        return rows.single.containsKey('spikeHighMs') ? refused : sent;
      },
    );
    sync.spikeInputs.record(date, samples, atMs: samples.last, count: 2,
        owner: store.ownerStamp);
    expect(await sync.syncAfterCapture(), isFalse);
    expect(requests, hasLength(2));
    expect(requests.first.single['spikeHighMs'], samples);
    expect(requests.last.single, {
      'date': date, 'sleepMinutes': 420, 'hrvRmssdMs': 40,
    });
    expect(sync.spikeInputs.highMsFor(date), samples);
    expect(fetched, isFalse);
  });

  test('owner movement after 413 prevents compact fallback', () async {
    final store = await seed();
    var sessionOwner = owner;
    var postCount = 0;
    final sync = DailyBiometricsSync.withDeps(
      store: store,
      ownerProvider: () async => sessionOwner,
      fetcher: () async => const [],
      outcomePoster: (rows) async {
        postCount++;
        sessionOwner = 'other@example.com';
        return refused;
      },
    );
    sync.spikeInputs.record(date, samples, atMs: samples.last, count: 2,
        owner: store.ownerStamp);
    expect(await sync.syncAfterCapture(), isFalse);
    expect(postCount, 1);
    expect(sync.spikeInputs.highMsFor(date), samples);
  });

  test('a fresher local capture after 413 prevents stale compact fallback',
      () async {
    final store = await seed();
    var postCount = 0;
    final sync = DailyBiometricsSync.withDeps(
      store: store,
      ownerProvider: () async => owner,
      fetcher: () async => const [],
      outcomePoster: (rows) async {
        postCount++;
        await store.mergeRefresh(const [
          DailyBiometrics(date: date, sleepMinutes: 480, hrvRmssdMs: 45),
        ]);
        return refused;
      },
    );
    sync.spikeInputs.record(date, samples, atMs: samples.last, count: 2,
        owner: store.ownerStamp);
    expect(await sync.syncAfterCapture(), isFalse);
    expect(postCount, 1);
    expect(store.peekDay(date)?.sleepMinutes, 480);
  });

  test('an over-budget whole series is never transmitted partially', () async {
    final store = await seed();
    final high = List<int>.generate(70000, (i) => samples.first + i * 1000);
    final requests = <List<Map<String, dynamic>>>[];
    final sync = DailyBiometricsSync.withDeps(
      store: store,
      ownerProvider: () async => owner,
      fetcher: () async => const [],
      outcomePoster: (rows) async {
        requests.add(rows);
        expect(DailyBiometricsSync.payloadBytes(rows),
            lessThanOrEqualTo(DailyBiometricsSync.maxPostBytes));
        return sent;
      },
    );
    sync.spikeInputs.record(date, high, atMs: high.last, count: 2,
        owner: store.ownerStamp);
    expect(await sync.syncAfterCapture(), isFalse);
    expect(requests, hasLength(1));
    expect(requests.single.single.containsKey('spikeHighMs'), isFalse);
    expect(sync.spikeInputs.highMsFor(date), hasLength(high.length));
  });

  group('Packet E — newest day cannot be starved by a bulk failure', () {
    test('a poster that fails every multi-row batch still receives '
        'today as a single-row batch', () async {
      final store = _memStore();
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-12-15', spikeCount: 3),
        DailyBiometrics(date: '2026-12-16', spikeCount: 5),
        DailyBiometrics(date: '2026-12-17', spikeCount: 7),
      ]);
      final landed = <Map<String, dynamic>>[];
      final sync = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          if (rows.length > 1) return false; // the bulk call keeps failing
          landed.addAll(rows);
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      // The full series did NOT land — the run must say so.
      expect(await sync.syncAfterCapture(), isFalse);
      // But today's row reached the server on its own batch.
      expect(landed, hasLength(1));
      expect(landed.single['date'], '2026-12-17');
      expect(landed.single['spikeCount'], 7);
    });

    test('the priority batch is the newest day alone, posted first, '
        'carrying its recorded spike input', () async {
      final store = _memStore();
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-12-15', spikeCount: 3),
        DailyBiometrics(date: '2026-12-16', spikeCount: 5),
        DailyBiometrics(date: '2026-12-17', spikeCount: 7),
      ]);
      final batches = <List<Map<String, dynamic>>>[];
      final sync = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          batches.add(rows);
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      final highMs = [
        DateTime(2026, 12, 17, 9).millisecondsSinceEpoch,
        DateTime(2026, 12, 17, 10).millisecondsSinceEpoch,
      ];
      sync.spikeInputs.record('2026-12-17', highMs, atMs: highMs.first);
      expect(await sync.syncAfterCapture(), isTrue);
      expect(batches.first, hasLength(1));
      expect(batches.first.single['date'], '2026-12-17');
      expect(batches.first.single['spikeCount'], 7);
      expect(batches.first.single['spikeHighMs'], highMs);
    });

    test('a failed middle chunk does not stop the chunks behind it; '
        'the newest and oldest days both land', () async {
      final store = _memStore();
      final end = DateTime(2026, 12, 17);
      final dates = [
        for (var i = 119; i >= 0; i--) _ds(end.subtract(Duration(days: i))),
      ];
      await store.mergeRefresh([
        for (final d in dates) DailyBiometrics(date: d, spikeCount: 1),
      ]);
      const poisonDate = '2026-10-19'; // mid-series
      expect(dates, contains(poisonDate));
      final landedDates = <String>{};
      final sync = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          if (rows.any((r) => r['date'] == poisonDate)) return false;
          landedDates.addAll(rows.map((r) => r['date'] as String));
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      // One chunk failed — the run reports the series incomplete.
      expect(await sync.syncAfterCapture(), isFalse);
      // The newest day landed (priority batch + first chunk).
      expect(landedDates, contains('2026-12-17'));
      // The oldest day's chunk still ran after the failed chunk.
      expect(landedDates, contains(dates.first));
      // The poisoned chunk's days did not land.
      expect(landedDates, isNot(contains(poisonDate)));
    });

    test('a fully healthy run still posts every row and returns true',
        () async {
      final store = _memStore();
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-12-15', spikeCount: 3),
        DailyBiometrics(date: '2026-12-16', spikeCount: 5),
        DailyBiometrics(date: '2026-12-17', spikeCount: 7),
      ]);
      final landed = <String>{};
      final sync = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          landed.addAll(rows.map((r) => r['date'] as String));
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      expect(await sync.syncAfterCapture(), isTrue);
      expect(landed, {'2026-12-15', '2026-12-16', '2026-12-17'});
    });
  });
}
