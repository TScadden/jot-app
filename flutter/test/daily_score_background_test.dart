import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:workmanager/workmanager.dart'
    show ExistingPeriodicWorkPolicy;
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';

/// Daily Score background scoring (founder amendment #2, Oct 20,
/// 2026): a periodic background run snapshots Health Connect
/// (non-forced, throttle SHARED with the foreground), applies the
/// Amendment-#1 gate, falls back to past-day store-only scoring
/// when no snapshot ran, and posts exactly ONE notification per
/// run that created scores — for the most recent newly scored day,
/// and ONLY when the background grant is verified granted (MF-9):
/// an unverifiable grant scores silently, with no notification.
///
/// The HC channel reality (corrected Oct 22, 2026): the bridge
/// now lives in the health_connect_bridge plugin, registered on
/// every FlutterEngine (main + WorkManager background), so the
/// probe can answer true from a background isolate; when it does
/// not answer, the runner degrades to the store-only fallback.
/// These tests pin both shapes with fakes; on-device background
/// HC reads are NOT claimed (see daily_score_background.dart's
/// header).

class _FakeStore {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

List<String> _priorDates(String anchor, int count) {
  final a = DateTime.parse(anchor);
  return [
    for (var i = count; i >= 1; i--) _ds(a.subtract(Duration(days: i))),
  ];
}

HealthHistoryStore _fakeStore(_FakeStore fake) {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: fake.read, write: fake.write, delete: fake.delete);
  return store;
}

class _FakeNotifier implements DailyScoreReadyNotifier {
  final List<({String date, int? score})> calls = [];

  @override
  Future<void> showScoreReady(String date, {int? score}) async {
    calls.add((date: date, score: score));
  }
}

/// Mutable-window HC fake (the gate tests' pattern) + read
/// counting + availability/grant overrides for the runner probes.
class _BgFakeHc extends HealthConnectService {
  List<({String date, int bpm})> hr = const [];
  List<({String date, int mins, int deep})> sleep = const [];
  List<({int t, double ms, int tier})> hrvSamples = const [];
  int readCalls = 0;
  bool available = true;
  Set<String> granted = const {};

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<Set<String>> getGrantedPermissions() async => granted;

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
      int days) async {
    readCalls++;
    return hr;
  }

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
      int days) async {
    readCalls++;
    return const [];
  }

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    readCalls++;
    return sleep;
  }

  @override
  Future<List<({String date, int count})>> readSpikeCounts(
      int days) async {
    readCalls++;
    return const [];
  }

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
      int days) async {
    readCalls++;
    return hrvSamples;
  }
}

const _today = '2026-10-20';
final _now = DateTime(2026, 10, 20, 9);

/// Capture windows holding the 28 baseline days before today
/// (RHR 60, HRV 40, sleep 480) plus today's complete data when
/// [todayComplete] (sleep 480, RHR 54, HRV 40), or sleep-only
/// today otherwise.
void _fillWindows(_BgFakeHc hc,
    {required bool todayComplete, bool skipLastPrior = false}) {
  var priors = _priorDates(_today, 28);
  if (skipLastPrior) priors = priors.sublist(0, priors.length - 1);
  hc.hr = [
    for (final d in priors) (date: d, bpm: 60),
    if (todayComplete) (date: _today, bpm: 54),
  ];
  hc.sleep = [
    for (final d in priors) (date: d, mins: 480, deep: 90),
    (date: _today, mins: 480, deep: 90),
  ];
  hc.hrvSamples = [
    for (final d in priors)
      (
        t: DateTime.parse(d)
            .add(const Duration(hours: 12))
            .millisecondsSinceEpoch,
        ms: 40.0,
        tier: 1,
      ),
    if (todayComplete)
      (
        t: DateTime(2026, 10, 20, 3).millisecondsSinceEpoch,
        ms: 40.0,
        tier: 1,
      ),
  ];
}

DailyScoreBackgroundRunner _runner({
  required HealthHistoryStore store,
  required _BgFakeHc hc,
  required _FakeNotifier notifier,
  bool grant = true,
  bool channel = true,
  HealthHistorySync? sync,
  Future<String?> Function()? readSessionEmail,
}) {
  final effectiveSync =
      sync ?? HealthHistorySync.withDeps(hc: hc, store: store, now: () => _now);
  return DailyScoreBackgroundRunner(
    store: store,
    hasBackgroundAccess: () async => grant,
    probeChannel: () async => channel,
    runCapture: () => effectiveSync.capture(),
    scorePastDays: (before) =>
        DailyScoreEngine(store: store).computeMissingScores(beforeDate: before),
    notifier: notifier,
    now: () => _now,
    // Periodic Background Sync (Dec 8, 2026): production always
    // wires SessionStore.readEmail here, and these groups model a
    // signed-in user's run — so the helper defaults to a session
    // email. Tests of the no-session shapes (H1-04, FIX L) pass
    // theirs explicitly.
    readSessionEmail: readSessionEmail ?? () async => 'runner@example.com',
  );
}

void main() {
  group('background runner', () {
    late _FakeStore fake;
    late HealthHistoryStore store;
    late _BgFakeHc hc;
    late _FakeNotifier notifier;

    setUp(() {
      fake = _FakeStore();
      store = _fakeStore(fake);
      // Periodic Background Sync (Dec 8, 2026): these groups model
      // a SIGNED-IN user's run (the _runner helper now resolves a
      // session email, as production wires it). A signed-in user's
      // on-disk blob carries their owner stamp — the foreground
      // binds the store at bootstrap — so the fixture binds too.
      // Without the stamp, the H1-04 warm rightly drops a populated
      // unowned blob in full when a session email is known.
      store.bindToAccount('runner@example.com');
      hc = _BgFakeHc();
      notifier = _FakeNotifier();
    });

    test(
        'complete today data: today is scored in the background and '
        'exactly one notification names today', () async {
      _fillWindows(hc, todayComplete: true);
      final outcome =
          await _runner(store: store, hc: hc, notifier: notifier).run();
      expect(outcome.captureRan, isTrue);
      expect((await store.readAll())[_today]!.dailyScore, isNotNull);
      // The run also first-scored the baseline days (multi-score
      // run) — still ONE notification, for the most recent day.
      expect(outcome.newlyScoredDates.length, greaterThan(1));
      expect(notifier.calls, hasLength(1));
      expect(notifier.calls.single.date, _today);
      expect(outcome.notifiedDate, _today);
    });

    test('incomplete today stays pending and nothing is notified',
        () async {
      // Pre-score the baseline so the run has nothing else to do.
      await store.mergeRefresh([
        for (final d in _priorDates(_today, 28))
          DailyBiometrics(
              date: d, sleepMinutes: 480, restingHrBpm: 60, hrvRmssdMs: 40),
      ]);
      await DailyScoreEngine(store: store).computeMissingScores();
      _fillWindows(hc, todayComplete: false);
      // This test pins the PRE-CUTOFF pending state, so its
      // capture clock is 07:00: the shared _now (09:00) is past
      // the provisional cutoff since the founder moved it to
      // 08:00 (Dec 11, 2026), and the post-capture engine now
      // reads the capture's own clock — at 09:00 this sleep-only
      // today would score provisionally, by design.
      final earlySync = HealthHistorySync.withDeps(
          hc: hc, store: store, now: () => DateTime(2026, 10, 20, 7));
      final outcome = await _runner(
              store: store, hc: hc, notifier: notifier, sync: earlySync)
          .run();
      expect(outcome.captureRan, isTrue);
      expect((await store.readAll())[_today]!.dailyScore, isNull);
      expect(outcome.newlyScoredDates, isEmpty);
      expect(notifier.calls, isEmpty);
    });

    test(
        'channel unreachable (background engine): no capture is '
        'attempted, past-day fallback scores from the store, and '
        'NO notification (MF-9: grant unverifiable)', () async {
      await store.mergeRefresh([
        for (final d in _priorDates('2026-10-19', 28))
          DailyBiometrics(
              date: d, sleepMinutes: 480, restingHrBpm: 60, hrvRmssdMs: 40),
        // Yesterday: sleep and resting HR, with HRV missing.
        const DailyBiometrics(
            date: '2026-10-19', sleepMinutes: 420, restingHrBpm: 60),
      ]);
      await DailyScoreEngine(store: store)
          .computeMissingScores(beforeDate: '2026-10-19');
      expect((await store.readAll())['2026-10-19']!.dailyScore, isNull);
      var grantChecked = false;
      final runner = DailyScoreBackgroundRunner(
        store: store,
        hasBackgroundAccess: () async {
          grantChecked = true;
          return true;
        },
        probeChannel: () async => false,
        runCapture: () async => throw StateError('must not capture'),
        scorePastDays: (before) => DailyScoreEngine(store: store)
            .computeMissingScores(beforeDate: before),
        notifier: notifier,
        now: () => _now,
        readSessionEmail: () async => 'runner@example.com',
      );
      final outcome = await runner.run();
      expect(outcome.captureAttempted, isFalse);
      expect(outcome.skippedReason, isNull);
      // No HC data is read in the store-only path, so the grant is
      // never even consulted.
      expect(grantChecked, isFalse);
      final row = (await store.readAll())['2026-10-19']!;
      // (40 × 76.5625 + 25 × 70) / 65 rounds to 74.
      expect(row.dailyScore, 74);
      expect(row.scoreHrv, isNull); // honestly not counted
      // MF-9: the scores stand, but with the channel unavailable
      // the grant cannot be verified, so NO notification posts.
      expect(outcome.newlyScoredDates, ['2026-10-19']);
      expect(outcome.notifiedDate, isNull);
      expect(notifier.calls, isEmpty);
      // Today is NOT scored without a snapshot.
      expect((await store.readAll())[_today], isNull);
    });

    test('pre-existing scores are never re-notified', () async {
      await store.mergeRefresh([
        for (final d in _priorDates(_today, 28))
          DailyBiometrics(
              date: d, sleepMinutes: 480, restingHrBpm: 60, hrvRmssdMs: 40),
        const DailyBiometrics(
            date: _today,
            sleepMinutes: 480,
            restingHrBpm: 54,
            hrvRmssdMs: 40),
      ]);
      await DailyScoreEngine(store: store).computeMissingScores();
      _fillWindows(hc, todayComplete: true);
      final outcome =
          await _runner(store: store, hc: hc, notifier: notifier).run();
      expect(outcome.newlyScoredDates, isEmpty);
      expect(notifier.calls, isEmpty);
    });

    test(
        'grant absent: the pipeline is off — no capture, no '
        'scoring, no notification', () async {
      await store.mergeRefresh([
        for (final d in _priorDates(_today, 28))
          DailyBiometrics(
              date: d, sleepMinutes: 480, restingHrBpm: 60, hrvRmssdMs: 40),
        const DailyBiometrics(date: '2026-10-19', sleepMinutes: 420),
      ]);
      await DailyScoreEngine(store: store)
          .computeMissingScores(beforeDate: '2026-10-19');
      _fillWindows(hc, todayComplete: true);
      final outcome = await _runner(
              store: store, hc: hc, notifier: notifier, grant: false)
          .run();
      expect(outcome.skippedReason, 'grant-absent');
      expect(outcome.captureAttempted, isFalse);
      expect(hc.readCalls, 0);
      expect((await store.readAll())['2026-10-19']!.dailyScore, isNull);
      expect(notifier.calls, isEmpty);
    });

    test(
        'long-gap catch-up with a VERIFIED grant: several past '
        'days score, ONE notification for the most recent',
        () async {
      await store.mergeRefresh([
        for (final d in _priorDates(_today, 28))
          DailyBiometrics(
              date: d, sleepMinutes: 480, restingHrBpm: 60, hrvRmssdMs: 40),
      ]);
      await DailyScoreEngine(store: store)
          .computeMissingScores(beforeDate: '2026-10-18');
      final outcome =
          await _runner(store: store, hc: hc, notifier: notifier).run();
      expect(outcome.newlyScoredDates,
          ['2026-10-18', '2026-10-19']);
      expect(notifier.calls, hasLength(1));
      expect(notifier.calls.single.date, '2026-10-19');
    });

    test(
        'MF-9: grant read fails with the channel available — the '
        'run still scores from the capture, but posts NO '
        'notification (grant unverifiable)', () async {
      _fillWindows(hc, todayComplete: true);
      final sync =
          HealthHistorySync.withDeps(hc: hc, store: store, now: () => _now);
      final runner = DailyScoreBackgroundRunner(
        store: store,
        hasBackgroundAccess: () async =>
            throw StateError('grant read failed'),
        probeChannel: () async => true,
        runCapture: () => sync.capture(),
        scorePastDays: (before) => DailyScoreEngine(store: store)
            .computeMissingScores(beforeDate: before),
        notifier: notifier,
        now: () => _now,
        readSessionEmail: () async => 'runner@example.com',
      );
      final outcome = await runner.run();
      expect(outcome.channelAvailable, isTrue);
      expect(outcome.grantPresent, isNull); // unverifiable
      expect(outcome.captureRan, isTrue);
      expect((await store.readAll())[_today]!.dailyScore, isNotNull);
      expect(outcome.newlyScoredDates, isNotEmpty);
      expect(outcome.notifiedDate, isNull);
      expect(notifier.calls, isEmpty);
    });

    test(
        'shared throttle: a foreground capture inside the window '
        'means the background run reads nothing again, but still '
        'falls back for past days', () async {
      final sync =
          HealthHistorySync.withDeps(hc: hc, store: store, now: () => _now);
      // The windows omit yesterday, so the foreground capture
      // never sees it.
      _fillWindows(hc, todayComplete: true, skipLastPrior: true);
      // Foreground capture runs and stamps the shared throttle.
      expect(await sync.capture(), isTrue);
      final callsAfterForeground = hc.readCalls;
      expect(callsAfterForeground, greaterThan(0));
      expect((await store.readAll())['2026-10-19'], isNull);
      // Data lands in the store OUTSIDE a capture (CSV import
      // shape): yesterday appears with sleep and resting HR, unscored.
      await store.mergeRefresh([
        const DailyBiometrics(
            date: '2026-10-19', sleepMinutes: 500, restingHrBpm: 60),
      ]);
      final outcome = await _runner(
              store: store, hc: hc, notifier: notifier, sync: sync)
          .run();
      // The background capture was throttled out by the SHARED
      // stamp — no second read of Health Connect.
      expect(outcome.captureAttempted, isTrue);
      expect(outcome.captureRan, isFalse);
      expect(hc.readCalls, callsAfterForeground);
      // The fallback scores the imported day: (40 × 100 + 25 × 70) / 65.
      expect((await store.readAll())['2026-10-19']!.dailyScore, 88);
      expect(notifier.calls.single.date, '2026-10-19');
    });

    test(
        'Juno C2: an APP-OPEN capture stamps the shared throttle '
        'and the background run stays governed by it — the '
        'foreground bypass never leaks into the background path',
        () async {
      final sync =
          HealthHistorySync.withDeps(hc: hc, store: store, now: () => _now);
      _fillWindows(hc, todayComplete: true, skipLastPrior: true);
      // Foreground app-open capture runs (bypassing the throttle
      // for ITSELF) and stamps the shared store.
      expect(await sync.captureOnAppOpen(), isTrue);
      final callsAfterOpen = hc.readCalls;
      expect(callsAfterOpen, greaterThan(0));
      await store.mergeRefresh([
        const DailyBiometrics(
            date: '2026-10-19', sleepMinutes: 500, restingHrBpm: 60),
      ]);
      final outcome = await _runner(
              store: store, hc: hc, notifier: notifier, sync: sync)
          .run();
      // The background capture was throttled out by the open
      // run's stamp: no fresh background reads (C1/C2), and the
      // wake did only its fallback work (C3) — yesterday scored
      // from stored data and the one notification still posted
      // under the verified grant (C4).
      expect(outcome.captureAttempted, isTrue);
      expect(outcome.captureRan, isFalse);
      expect(hc.readCalls, callsAfterOpen);
      expect((await store.readAll())['2026-10-19']!.dailyScore, 88);
      expect(notifier.calls.single.date, '2026-10-19');
    });

    test('empty store: the run is a silent no-op (no scores, no '
        'notification)', () async {
      final outcome =
          await _runner(store: store, hc: hc, notifier: notifier).run();
      expect(outcome.newlyScoredDates, isEmpty);
      expect(outcome.notifiedDate, isNull);
      expect(notifier.calls, isEmpty);
    });
  });

  // H1-04 part A — the background warm used to run WITHOUT the
  // session email: a populated blob loaded with ownerEmail null,
  // the run's persists re-stamped that null over the blob, and
  // the next foreground warm (with the session email) treated
  // the null-owner populated blob as foreign and CLEARED it —
  // the user's long history + Daily Scores wiped. The runner now
  // resolves the stored session email before warming, exactly
  // like the foreground bootstrap in main().
  group('background warm owner binding (H1-04)', () {
    late _FakeStore fake;
    late _BgFakeHc hc;
    late _FakeNotifier notifier;

    setUp(() {
      fake = _FakeStore();
      hc = _BgFakeHc();
      notifier = _FakeNotifier();
    });

    /// Seeds a populated blob on disk: 28 complete baseline days
    /// plus sleep and resting HR for yesterday, all unscored.
    /// When [owner] is non-null the blob is stamped with it;
    /// when null the blob carries ownerEmail: null (the legacy
    /// unowned shape).
    Future<void> seedPopulatedBlob({String? owner}) async {
      final seed = _fakeStore(fake);
      await seed.mergeRefresh([
        for (final d in _priorDates('2026-10-19', 28))
          DailyBiometrics(
              date: d, sleepMinutes: 480, restingHrBpm: 60, hrvRmssdMs: 40),
        const DailyBiometrics(
            date: '2026-10-19', sleepMinutes: 420, restingHrBpm: 60),
      ]);
      if (owner != null) seed.bindToAccount(owner);
      await seed.persist();
      final key = owner == null
          ? HealthHistoryStore.storageKey
          : HealthHistoryStore.storageKeyFor(owner);
      final blob = jsonDecode(fake.values[key]!) as Map<String, dynamic>;
      expect(blob['ownerEmail'], owner);
      expect((blob['days'] as Map).length, 29);
    }

    test(
        '(a) session email resolved before the warm: the run '
        'scores + persists under the owner stamp, and the '
        'populated blob survives the subsequent foreground warm '
        'with every record intact', () async {
      await seedPopulatedBlob(owner: 'bg@example.com');

      // Background isolate: a FRESH store over the same disk.
      final bgStore = _fakeStore(fake);
      final outcome = await _runner(
        store: bgStore,
        hc: hc,
        notifier: notifier,
        channel: false, // store-only fallback: scores past days
        readSessionEmail: () async => 'bg@example.com',
      ).run();
      expect(outcome.skippedReason, isNull);
      expect(outcome.newlyScoredDates, contains('2026-10-19'));
      expect((await bgStore.readAll())['2026-10-19']!.dailyScore, 74);

      // The run's persist kept the owner stamp — no null
      // re-stamp over the populated blob.
      final blob = jsonDecode(fake.values[
              HealthHistoryStore.storageKeyFor('bg@example.com')]!)
          as Map<String, dynamic>;
      expect(blob['ownerEmail'], 'bg@example.com');
      expect((blob['days'] as Map).length, 29);

      // Foreground cold start with the same session email: the
      // fail-closed warm must NOT drop the blob — all 29 records
      // survive, including the background-written score.
      final fg = _fakeStore(fake);
      await fg.warmFromDisk(currentEmail: 'bg@example.com');
      expect(fg.ownerEmail, 'bg@example.com');
      expect(await fg.dayCount(), 29);
      final all = await fg.readAll();
      expect(all['2026-10-19']!.dailyScore, 74);
      expect(all['2026-10-19']!.sleepMinutes, 420);
      expect(all['2026-09-21']!.restingHrBpm, 60);
    });

    test(
        '(d) unreadable session email + unowned populated blob: '
        'the run is owner-unverified and performs NO writes — '
        'the disk blob stays byte-identical', () async {
      await seedPopulatedBlob(owner: null);
      final blobBefore = fake.values[HealthHistoryStore.storageKey];

      final bgStore = _fakeStore(fake);
      final outcome = await _runner(
        store: bgStore,
        hc: hc,
        notifier: notifier,
        channel: false,
        readSessionEmail: () async =>
            throw StateError('keystore unavailable'),
      ).run();
      expect(outcome.skippedReason, 'owner-unverified');
      expect(outcome.newlyScoredDates, isEmpty);
      expect(outcome.captureAttempted, isFalse);
      expect(notifier.calls, isEmpty);
      // No owner-null re-stamp, no score persist, nothing: the
      // exact bytes the run found are the bytes it leaves.
      expect(fake.values[HealthHistoryStore.storageKey], blobBefore);
    });

    test(
        '(d2) NO session email + blob owned by a recorded owner: '
        'the owner comes from the blob itself, so the run '
        'proceeds and persists keep that stamp', () async {
      await seedPopulatedBlob(owner: 'bg@example.com');

      final bgStore = _fakeStore(fake);
      final outcome = await _runner(
        store: bgStore,
        hc: hc,
        notifier: notifier,
        channel: false,
        readSessionEmail: () async => null, // no stored session
      ).run();
      expect(outcome.skippedReason, isNull);
      expect(outcome.newlyScoredDates, contains('2026-10-19'));
      expect((await bgStore.readAll())['2026-10-19']!.dailyScore, 74);
      final blob = jsonDecode(fake.values[
              HealthHistoryStore.storageKeyFor('bg@example.com')]!)
          as Map<String, dynamic>;
      expect(blob['ownerEmail'], 'bg@example.com');
    });
  });

  // Periodic Background Sync (Dec 8, 2026, FIX L) — after an
  // explicit logout or account deletion, AccountActions clears
  // BOTH the session and this store, so a wake resolves no session
  // email and warms an EMPTY ownerless store. Before FIX L that
  // wake proceeded (the owner-unverified abort covers only
  // populated-unowned state): probe → grant (an app-level grant
  // survives logout) → capture → scoring → possibly a score
  // notification, with no account signed in. The run now aborts
  // as 'no-session' before any of that. The d2 shape above (no
  // session email + a blob owned by a recorded owner → proceeds)
  // is preserved by the same gate: it keys on the store carrying
  // no recorded owner either.
  group('no-session gate (Periodic Background Sync, FIX L)', () {
    late _FakeStore fake;
    late HealthHistoryStore store;
    late _FakeNotifier notifier;

    setUp(() {
      fake = _FakeStore();
      store = _fakeStore(fake);
      notifier = _FakeNotifier();
    });

    test(
        'no session email + empty ownerless store (the post-logout '
        'shape): the run aborts as no-session — no probe-driven '
        'capture, no scoring, no notification', () async {
      var captureCalls = 0;
      var scoreCalls = 0;
      final runner = DailyScoreBackgroundRunner(
        store: store,
        hasBackgroundAccess: () async => true,
        probeChannel: () async => true,
        runCapture: () async {
          captureCalls++;
          return true;
        },
        scorePastDays: (before) async {
          scoreCalls++;
          return 0;
        },
        notifier: notifier,
        now: () => _now,
        readSessionEmail: () async => null, // session cleared
      );
      final outcome = await runner.run();
      expect(outcome.skippedReason, 'no-session');
      expect(outcome.captureAttempted, isFalse);
      expect(captureCalls, 0);
      expect(scoreCalls, 0);
      expect(notifier.calls, isEmpty);
      expect(await store.dayCount(), 0);
    });

    test(
        'a resolved session email + empty store still runs (the '
        'fresh-install first-capture shape is untouched)', () async {
      var captureCalls = 0;
      final runner = DailyScoreBackgroundRunner(
        store: store,
        hasBackgroundAccess: () async => true,
        probeChannel: () async => true,
        runCapture: () async {
          captureCalls++;
          return true;
        },
        scorePastDays: (before) async => 0,
        notifier: notifier,
        now: () => _now,
        readSessionEmail: () async => 'runner@example.com',
      );
      final outcome = await runner.run();
      expect(outcome.skippedReason, isNull);
      expect(captureCalls, 1);
    });
  });

  group('grant gate (HealthConnectService)', () {
    test('background permission is NOT in the runtime request set',
        () {
      expect(
          HealthConnectService.requiredPermissions
              .contains(HealthConnectService.backgroundPermission),
          isFalse);
    });

    test('hasBackgroundAccess reads the live granted set', () async {
      final hc = _BgFakeHc();
      hc.granted = {HealthConnectService.backgroundPermission};
      expect(await hc.hasBackgroundAccess(), isTrue);
      hc.granted = const {};
      expect(await hc.hasBackgroundAccess(), isFalse);
    });
  });

  group('score-ready notification', () {
    test('payload is exactly a date; friendly date formats', () {
      expect(LocalDailyScoreReadyNotifier.isScorePayload('2026-10-20'),
          isTrue);
      expect(LocalDailyScoreReadyNotifier.isScorePayload('reminders'),
          isFalse);
      expect(LocalDailyScoreReadyNotifier.isScorePayload(null), isFalse);
      expect(LocalDailyScoreReadyNotifier.friendlyDate('2026-10-20'),
          'Oct 20');
      // MF-8 (Juno Ruling 1): there is NO number-bearing body
      // variant to flip — the notifier is tap-to-view only. The
      // posted title/body/visibility are pinned against the real
      // plugin in notification_bootstrap_test.dart.
    });

    test('scheduler registration fails soft without a platform',
        () async {
      expect(await DailyScoreBackgroundScheduler.register(), isFalse);
    });
  });

  group('scheduler registration (sync cadence, Oct 22, 2026)', () {
    tearDown(() {
      DailyScoreBackgroundScheduler.debugResetWorkmanagerBridge();
    });

    test('requested period is 30 minutes', () {
      expect(DailyScoreBackgroundScheduler.period,
          const Duration(minutes: 30));
    });

    test(
        'register() issues the 30-minute frequency with the '
        'UPDATE policy, so the new period replaces the old 8h '
        'schedule on existing installs (C6)', () async {
      var initializeCalls = 0;
      String? seenUniqueName;
      String? seenTaskName;
      Duration? seenFrequency;
      ExistingPeriodicWorkPolicy? seenPolicy;
      DailyScoreBackgroundScheduler.debugSetWorkmanagerBridge(
        initialize: () async {
          initializeCalls++;
        },
        registerPeriodic: (uniqueName, taskName,
            {frequency, existingWorkPolicy}) async {
          seenUniqueName = uniqueName;
          seenTaskName = taskName;
          seenFrequency = frequency;
          seenPolicy = existingWorkPolicy;
        },
      );
      expect(await DailyScoreBackgroundScheduler.register(), isTrue);
      expect(initializeCalls, 1);
      expect(seenUniqueName, DailyScoreBackgroundScheduler.uniqueName);
      expect(seenTaskName, DailyScoreBackgroundScheduler.taskName);
      expect(seenFrequency, const Duration(minutes: 30));
      expect(seenPolicy, ExistingPeriodicWorkPolicy.update);
      expect(seenPolicy, isNot(ExistingPeriodicWorkPolicy.keep));
    });

    test('register() stays best-effort: a bridge failure is '
        'swallowed into false', () async {
      DailyScoreBackgroundScheduler.debugSetWorkmanagerBridge(
        initialize: () async {},
        registerPeriodic: (uniqueName, taskName,
                {frequency, existingWorkPolicy}) async =>
            throw StateError('no platform'),
      );
      expect(await DailyScoreBackgroundScheduler.register(), isFalse);
    });
  });

  group('scheduler verify (HEART RIDER 3, F5)', () {
    tearDown(() {
      DailyScoreBackgroundScheduler.debugResetWorkmanagerBridge();
    });

    /// Wires the injectable bridges: registerPeriodic counts its
    /// calls, the state probe returns [state] (or throws), and
    /// the recorder captures the codes verify records.
    ({List<String> recorded, int Function() registerCalls}) wire(
      Future<String> Function() readState,
    ) {
      var registerCalls = 0;
      final recorded = <String>[];
      DailyScoreBackgroundScheduler.debugSetWorkmanagerBridge(
        initialize: () async {},
        registerPeriodic: (uniqueName, taskName,
            {frequency, existingWorkPolicy}) async {
          registerCalls++;
        },
      );
      DailyScoreBackgroundScheduler.debugSetWorkStateProbe(
        readState: readState,
        recordState: (code) async => recorded.add(code),
      );
      return (recorded: recorded, registerCalls: () => registerCalls);
    }

    test('NONE re-registers and the observed code is recorded',
        () async {
      final w = wire(() async => 'NONE');
      expect(await DailyScoreBackgroundScheduler.verifyRegistration(),
          'NONE');
      expect(w.registerCalls(), 1);
      expect(w.recorded, ['NONE']);
    });

    test('CANCELLED re-registers and is recorded', () async {
      final w = wire(() async => 'CANCELLED');
      expect(await DailyScoreBackgroundScheduler.verifyRegistration(),
          'CANCELLED');
      expect(w.registerCalls(), 1);
      expect(w.recorded, ['CANCELLED']);
    });

    test('ENQUEUED is recorded without re-registering', () async {
      final w = wire(() async => 'ENQUEUED');
      expect(await DailyScoreBackgroundScheduler.verifyRegistration(),
          'ENQUEUED');
      expect(w.registerCalls(), 0);
      expect(w.recorded, ['ENQUEUED']);
    });

    test('a read-back failure records UNKNOWN and never throws',
        () async {
      final w = wire(() async => throw StateError('no bridge'));
      expect(await DailyScoreBackgroundScheduler.verifyRegistration(),
          'UNKNOWN');
      expect(w.registerCalls(), 0);
      expect(w.recorded, ['UNKNOWN']);
    });

    test('an unrecognized code is recorded as UNKNOWN', () async {
      final w = wire(() async => 'SOMETHING_ELSE');
      expect(await DailyScoreBackgroundScheduler.verifyRegistration(),
          'UNKNOWN');
      expect(w.recorded, ['UNKNOWN']);
    });
  });

  group('background wear push piggyback (WATCH V2, WS1)', () {
    test('dispatcher piggybacks invoke the wear push after the '
        'existing piggybacks complete', () async {
      final order = <String>[];
      await runDailyScoreBackgroundPiggybacks(
        correlation: () async => order.add('correlation'),
        appointmentPrep: () async => order.add('appointmentPrep'),
        wearPush: () async => order.add('wearPush'),
      );
      // The weekly check left this chain on Dec 27, 2026 — it has
      // its own worker now (see WeeklyReportBackgroundScheduler).
      expect(order, ['correlation', 'appointmentPrep', 'wearPush']);
    });

    test('a throwing wear push never propagates and never fails '
        'the background task', () async {
      await expectLater(
        runDailyScoreBackgroundPiggybacks(
          correlation: () async {},
          appointmentPrep: () async {},
          wearPush: () async => throw StateError('channel dead'),
        ),
        completes,
      );
    });

    test('a throwing earlier piggyback does not skip the wear push',
        () async {
      var pushed = false;
      await runDailyScoreBackgroundPiggybacks(
        correlation: () async => throw StateError('corr failed'),
        appointmentPrep: () async {},
        wearPush: () async => pushed = true,
      );
      expect(pushed, isTrue);
    });
  });
}
