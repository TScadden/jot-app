import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/daily_score.dart';
import 'package:tabs_lab/src/data/daily_score_refresh.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/daily_score_screen.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';

import 'test_helpers.dart';

/// Daily Score server sync (founder direction, Oct 28, 2026) —
/// the APP half:
///
/// - Payload builder → the exact server contract JSON.
/// - Push: the engine's persistScore and the refresher's
///   replaceScore each enqueue (auto / manual_refresh); the
///   queue is durable, owner-stamped, deduped by the server's
///   own write rules, and flushed as ONE batched POST; failures
///   keep records for retry; another account's queue is dropped
///   UNSENT.
/// - Hydration: GET + merge under the exact conflict rule —
///   fill-missing; server manual_refresh newer wins; older
///   loses; auto vs auto → local stands; server manual vs legacy
///   local (no computedAt) → server wins; present local
///   biometrics are never overwritten.
/// - Round-trip through a fake backend implementing the server
///   contract's write rules into an EMPTY store renders
///   identically (score, subscores, inputs, source, computedAt,
///   algorithmVersion).
/// - Wipe discipline: the AccountActions funnel clears the
///   queue, and a hydration in flight during a wipe cannot
///   resurrect scores.

const _ownerA = 'a@example.com';
const _ownerB = 'b@example.com';

class _FakeDisk {
  final Map<String, String> values = {};

  /// C-03 — the pre-fix fake could never fail: reads always
  /// succeeded and the blob was always well-formed (or absent).
  /// A throwing read is now injectable, and a corrupt blob is
  /// seeded by writing garbage into [values] directly.
  bool throwOnRead = false;

  Future<String?> read(String key) async {
    if (throwOnRead) {
      throw StateError('transient storage read failure');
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

HealthHistoryStore _storeOn(_FakeDisk disk) {
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
  return store;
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

DailyScoreSyncRecord _record(
  String date, {
  int score = 70,
  int? sleepScore = 80,
  int? hrvScore = 60,
  int? restingHrScore = 70,
  int? asleepMinutes = 420,
  int? sleepNeedMinutes = 480,
  double? hrvMs = 40,
  double? hrvBaselineMs = 50,
  String? hrvSeries,
  int? restingHrBpm = 60,
  double? restingHrBaselineBpm = 62,
  String source = dailyScoreSourceAuto,
  int algorithmVersion = dailyScoreAlgorithmVersion,
  int computedAt = 1000,
}) =>
    DailyScoreSyncRecord(
      date: date,
      score: score,
      sleepScore: sleepScore,
      hrvScore: hrvScore,
      restingHrScore: restingHrScore,
      asleepMinutes: asleepMinutes,
      sleepNeedMinutes: sleepNeedMinutes,
      hrvMs: hrvMs,
      hrvBaselineMs: hrvBaselineMs,
      hrvSeries: hrvSeries,
      restingHrBpm: restingHrBpm,
      restingHrBaselineBpm: restingHrBaselineBpm,
      source: source,
      algorithmVersion: algorithmVersion,
      computedAt: computedAt,
    );

/// A fake implementing the SERVER contract's write rules: auto
/// inserts only when no row exists; manual_refresh replaces an
/// auto row or a manual_refresh row with an older computedAt.
/// GET returns rows date-ascending.
class _FakeScoreServer {
  final Map<String, DailyScoreSyncRecord> rows = {};
  final List<List<DailyScoreSyncRecord>> posts = [];
  bool failPosts = false;

  Future<bool> post(List<DailyScoreSyncRecord> batch) async {
    posts.add(batch);
    if (failPosts) return false;
    for (final record in batch) {
      final existing = rows[record.date];
      if (existing == null) {
        rows[record.date] = record;
      } else if (record.source == dailyScoreSourceManualRefresh &&
          (existing.source == dailyScoreSourceAuto ||
              record.computedAt > existing.computedAt)) {
        rows[record.date] = record;
      }
      // else ignored, per the contract.
    }
    return true;
  }

  Future<List<DailyScoreSyncRecord>> get() async {
    final out = rows.values.toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    return out;
  }
}

class _SyncRig {
  final _FakeDisk queueDisk = _FakeDisk();
  final _FakeDisk storeDisk = _FakeDisk();
  final _FakeScoreServer server = _FakeScoreServer();
  String? owner = _ownerA;
  late final HealthHistoryStore store = _storeOn(storeDisk);
  late final DailyScoreSync sync = _makeSync();

  DailyScoreSync _makeSync() => DailyScoreSync.withDeps(
        store: store,
        poster: server.post,
        fetcher: server.get,
        ownerProvider: () async => owner,
        read: queueDisk.read,
        write: queueDisk.write,
        delete: queueDisk.delete,
      );

  /// A fresh sync service over the SAME queue disk + store (a
  /// process restart, in miniature).
  DailyScoreSync restartedSync() => _makeSync();
}

void main() {
  group('algorithm version constant', () {
    test('v3 is the squared sleep curve over Sleep Need v2\'s '
        'TonightNeed; v2 was the squared curve over R70\'s need '
        '(VC 100110 combine C2); v1 was the linear curve and no '
        'v1-stamped squared score was ever pushed', () {
      expect(dailyScoreAlgorithmVersion, 3);
      // The squared map itself: 50% of need → 25 (the v1 linear
      // map gave 50).
      expect(scoreSleepComponent(0.5), 25);
      expect(scoreSleepComponent(1.5), 100);
    });
  });

  group('payload builder', () {
    test('full computation → exact contract JSON, all keys', () {
      const computation = DailyScoreComputation(
        date: '2026-10-16',
        sleepScore: 87.5,
        hrvScore: 35.2,
        restingHrScore: 100,
        dailyExact: 71.6,
        asleepMinutes: 420,
        sleepNeedMinutes: 480,
        hrvMs: 32,
        hrvBaselineMs: 40,
        restingHrBpm: 54,
        restingHrBaselineBpm: 60,
      );
      final record = buildDailyScoreRecord(
        computation,
        source: dailyScoreSourceAuto,
        computedAt: 1790000000000,
      );
      expect(record.score, 72);
      expect(record.toJson(), {
        'date': '2026-10-16',
        'score': 72,
        'sleepScore': 88,
        'hrvScore': 35,
        'restingHrScore': 100,
        'asleepMinutes': 420,
        'sleepNeedMinutes': 480,
        // Sleep Need v2 snapshot package: the two companion keys,
        // after sleepNeedMinutes. This computation carries no
        // snapshot values (the const fixture predates the fields'
        // use), so both serialize as explicit nulls — the
        // contract's always-present style. Disclosed pin change:
        // the exact-map and key-set expectations gain these two
        // keys.
        'sleepBaselineMinutes': null,
        'sleepNeedHalfRangeMinutes': null,
        'hrvMs': 32.0,
        'hrvBaselineMs': 40.0,
        // Series marker package: the new key, after
        // hrvBaselineMs. This computation is RMSSD-shaped
        // (hrvFromSdnn defaults false), so the marker is
        // 'rmssd'. Disclosed pin change: the exact-map and
        // key-set expectations gain this one key; the
        // algorithmVersion pin in the group above is untouched.
        'hrvSeries': 'rmssd',
        'restingHrBpm': 54,
        'restingHrBaselineBpm': 60.0,
        'source': 'auto',
        'algorithmVersion': dailyScoreAlgorithmVersion,
        'computedAt': 1790000000000,
      });
      expect(record.toJson().keys.toSet(), {
        'date',
        'score',
        'sleepScore',
        'hrvScore',
        'restingHrScore',
        'asleepMinutes',
        'sleepNeedMinutes',
        'sleepBaselineMinutes',
        'sleepNeedHalfRangeMinutes',
        'hrvMs',
        'hrvBaselineMs',
        'hrvSeries',
        'restingHrBpm',
        'restingHrBaselineBpm',
        'source',
        'algorithmVersion',
        'computedAt',
      });
    });

    test('partial computation → nulls carried explicitly', () {
      const computation = DailyScoreComputation(
        date: '2026-10-16',
        sleepScore: 87.5,
        hrvScore: null,
        restingHrScore: null,
        dailyExact: 87.5,
        asleepMinutes: 420,
        sleepNeedMinutes: 480,
      );
      final json = buildDailyScoreRecord(
        computation,
        source: dailyScoreSourceManualRefresh,
        computedAt: 42,
      ).toJson();
      expect(json['score'], 88);
      expect(json['sleepScore'], 88);
      expect(json['hrvScore'], isNull);
      expect(json['restingHrScore'], isNull);
      expect(json['hrvMs'], isNull);
      expect(json['hrvBaselineMs'], isNull);
      expect(json['restingHrBpm'], isNull);
      expect(json['restingHrBaselineBpm'], isNull);
      expect(json['source'], 'manual_refresh');
      expect(json['computedAt'], 42);
    });

    test('record JSON round-trips through fromJson; malformed '
        'records are refused', () {
      // Disclosed pin change (series marker package): the
      // fixture carries its EFFECTIVE marker explicitly —
      // fromJson resolves an absent/null marker on an
      // HRV-carrying record to 'rmssd' (the C2 rule), so a
      // verbatim round-trip fixture must state the resolved
      // series, exactly as every record the builder emits now
      // does.
      final record = _record('2026-10-16',
          computedAt: 777, hrvSeries: dailyScoreHrvSeriesRmssd);
      expect(DailyScoreSyncRecord.fromJson(record.toJson()), record);
      expect(DailyScoreSyncRecord.fromJson({'date': '2026-10-16'}),
          isNull);
      expect(
          DailyScoreSyncRecord.fromJson({
            ...record.toJson(),
            'source': 'carrier_pigeon',
          }),
          isNull);
      expect(DailyScoreSyncRecord.fromJson('nope'), isNull);
    });

    // ── Series marker (C1): the payload builder derives the
    // marker from the computation, at the exact point chunk 7
    // dropped it.
    test('C1: an SDNN computation builds an sdnn payload', () {
      const computation = DailyScoreComputation(
        date: '2026-10-16',
        sleepScore: 87.5,
        hrvScore: 35.2,
        restingHrScore: 100,
        dailyExact: 71.6,
        asleepMinutes: 420,
        sleepNeedMinutes: 480,
        hrvMs: 88,
        hrvBaselineMs: 80,
        hrvFromSdnn: true,
        restingHrBpm: 54,
        restingHrBaselineBpm: 60,
      );
      expect(computation.hrvSeries, dailyScoreHrvSeriesSdnn);
      final record = buildDailyScoreRecord(
        computation,
        source: dailyScoreSourceAuto,
        computedAt: 1790000000000,
      );
      expect(record.hrvSeries, dailyScoreHrvSeriesSdnn);
      expect(record.toJson()['hrvSeries'], 'sdnn');
      // Placement: immediately after hrvBaselineMs.
      final keys = record.toJson().keys.toList();
      expect(keys.indexOf('hrvSeries'),
          keys.indexOf('hrvBaselineMs') + 1);
    });

    test('C1: an RMSSD computation builds an rmssd payload; a '
        'no-HRV computation builds a null marker', () {
      const rmssdComputation = DailyScoreComputation(
        date: '2026-10-16',
        sleepScore: 87.5,
        hrvScore: 35.2,
        restingHrScore: 100,
        dailyExact: 71.6,
        hrvMs: 32,
        hrvBaselineMs: 40,
      );
      expect(rmssdComputation.hrvSeries, dailyScoreHrvSeriesRmssd);
      expect(
          buildDailyScoreRecord(rmssdComputation,
                  source: dailyScoreSourceAuto, computedAt: 1)
              .toJson()['hrvSeries'],
          'rmssd');

      const noHrvComputation = DailyScoreComputation(
        date: '2026-10-16',
        sleepScore: 87.5,
        hrvScore: null,
        restingHrScore: null,
        dailyExact: 87.5,
        asleepMinutes: 420,
        sleepNeedMinutes: 480,
      );
      expect(noHrvComputation.hrvSeries, isNull);
      final json = buildDailyScoreRecord(noHrvComputation,
              source: dailyScoreSourceAuto, computedAt: 1)
          .toJson();
      // The key is always present; the value is an explicit
      // null, exactly like the other nullable contract fields.
      expect(json.containsKey('hrvSeries'), isTrue);
      expect(json['hrvSeries'], isNull);
      expect(json['hrvMs'], isNull);
    });

    // ── Series marker (C2): the effective-series rule at the
    // parse boundary.
    test('C2: fromJson applies the effective-series rule', () {
      final base = _record('2026-10-16').toJson(); // hrvMs 40

      // Absent marker + HRV value → 'rmssd' (the pre-marker
      // corpus is entirely Android RMSSD).
      final absent = {...base}..remove('hrvSeries');
      expect(DailyScoreSyncRecord.fromJson(absent)!.hrvSeries,
          dailyScoreHrvSeriesRmssd);

      // Explicit null marker + HRV value → 'rmssd' (explicit
      // null = absent).
      final explicitNull = {...base, 'hrvSeries': null};
      expect(DailyScoreSyncRecord.fromJson(explicitNull)!.hrvSeries,
          dailyScoreHrvSeriesRmssd);

      // Absent marker + NO HRV value → null (no series to
      // describe).
      final noHrv = {...base, 'hrvMs': null, 'hrvBaselineMs': null}
        ..remove('hrvSeries');
      final parsedNoHrv = DailyScoreSyncRecord.fromJson(noHrv)!;
      expect(parsedNoHrv.hrvMs, isNull);
      expect(parsedNoHrv.hrvSeries, isNull);

      // An explicit 'sdnn' marker round-trips verbatim — the
      // default never overrides an explicit marker.
      final sdnn = _record('2026-10-16',
          hrvSeries: dailyScoreHrvSeriesSdnn);
      expect(DailyScoreSyncRecord.fromJson(sdnn.toJson()), sdnn);
      expect(DailyScoreSyncRecord.fromJson(sdnn.toJson())!.hrvSeries,
          dailyScoreHrvSeriesSdnn);

      // A present-but-invalid marker → the record is refused
      // (skipped), never guessed into a series.
      expect(
          DailyScoreSyncRecord.fromJson(
              {...base, 'hrvSeries': 'sdnn-ish'}),
          isNull);
      expect(
          DailyScoreSyncRecord.fromJson({...base, 'hrvSeries': 42}),
          isNull);

      // A marker accompanying a null HRV value is dropped, not
      // stored: the in-memory invariant (marker non-null ⇔
      // hrvMs non-null) holds for every parsed record.
      final orphan = DailyScoreSyncRecord.fromJson({
        ...base,
        'hrvMs': null,
        'hrvBaselineMs': null,
        'hrvSeries': 'sdnn',
      })!;
      expect(orphan.hrvSeries, isNull);
    });
  });

  group('TabsBackend contract wiring', () {
    TabsBackend backend(
      MockClientHandler handler, {
      required String token,
    }) =>
        TabsBackend(
          client: MockClient(handler),
          sessionStore: FakeSessionStore()..token = token,
        );

    test('postDailyScores posts {scores:[...]} and verifies the '
        'count triple', () async {
      http.Request? captured;
      final b = backend((request) async {
        captured = request;
        return http.Response(
            '{"success":true,"inserted":1,"replaced":0,"ignored":0}',
            200);
      }, token: 'tok-scoresync-1');
      final record = _record('2026-10-16');
      expect(await b.postDailyScores([record]), isTrue);
      expect(captured!.method, 'POST');
      expect(captured!.url.path, '/api/sync/daily-scores');
      final body = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(body.keys.toSet(), {'scores'});
      expect((body['scores'] as List).single, record.toJson());
    });

    test('postDailyScores fails closed on a partial count, a '
        'success:false body, and a non-200', () async {
      final partial = backend((request) async {
        return http.Response(
            '{"success":true,"inserted":0,"replaced":0,"ignored":0}',
            200);
      }, token: 'tok-scoresync-2');
      expect(await partial.postDailyScores([_record('2026-10-16')]),
          isFalse);

      final refused = backend((request) async {
        return http.Response('{"success":false}', 200);
      }, token: 'tok-scoresync-3');
      expect(await refused.postDailyScores([_record('2026-10-16')]),
          isFalse);

      final httpFail = backend((request) async {
        return http.Response('nope', 500);
      }, token: 'tok-scoresync-4');
      expect(await httpFail.postDailyScores([_record('2026-10-16')]),
          isFalse);
    });

    test('fetchDailyScores parses the GET shape and skips '
        'malformed rows; failure → empty', () async {
      // Disclosed pin change (series marker package): the
      // fixture states its effective marker — a GET row is
      // parsed through the same effective-series rule (see the
      // round-trip pin above).
      final record =
          _record('2026-10-16', hrvSeries: dailyScoreHrvSeriesRmssd);
      final b = backend((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/sync/daily-scores');
        return http.Response(
            jsonEncode({
              'success': true,
              'scores': [record.toJson(), {'bogus': true}],
            }),
            200);
      }, token: 'tok-scoresync-5');
      expect(await b.fetchDailyScores(), [record]);

      final failing = backend((request) async {
        return http.Response('nope', 503);
      }, token: 'tok-scoresync-6');
      expect(await failing.fetchDailyScores(), isEmpty);
    });
  });

  group('push after persist', () {
    Future<({_SyncRig rig, HealthHistoryStore store})> seededRig() async {
      final rig = _SyncRig();
      await rig.store.mergeRefresh([
        for (final d in _priorDates('2026-10-16', 28))
          DailyBiometrics(date: d, restingHrBpm: 60, hrvRmssdMs: 40),
        const DailyBiometrics(
            date: '2026-10-16', restingHrBpm: 54, hrvRmssdMs: 32),
      ]);
      return (rig: rig, store: rig.store);
    }

    test('engine scoring a new day enqueues an auto record and '
        'flushes it batched', () async {
      final (:rig, :store) = await seededRig();
      final fixedNow = DateTime(2026, 10, 17, 8);
      final written = await DailyScoreEngine(
        store: store,
        scoreSync: rig.sync,
        now: () => fixedNow,
      ).computeMissingScores();
      expect(written, greaterThan(0));
      await rig.sync.drain();

      // Every scored day went up in ONE batched POST per flush
      // run — the server now holds the target day as auto, with
      // the engine's computedAt + the constant's version.
      expect(rig.server.posts, isNotEmpty);
      final target = rig.server.rows['2026-10-16']!;
      expect(target.source, dailyScoreSourceAuto);
      expect(target.score, 62);
      expect(target.hrvScore, 35);
      expect(target.restingHrScore, 100);
      expect(target.computedAt, fixedNow.millisecondsSinceEpoch);
      expect(target.algorithmVersion, dailyScoreAlgorithmVersion);
      // The queue is empty after a successful flush, and the
      // store's metadata carries the same stamp as the payload.
      expect(await rig.sync.pendingRecords(), isEmpty);
      final meta = store.scoreMetaFor('2026-10-16')!;
      expect(meta.source, dailyScoreSourceAuto);
      expect(meta.computedAt, fixedNow.millisecondsSinceEpoch);
      expect(meta.algorithmVersion, dailyScoreAlgorithmVersion);
    });

    test('refresher replacing a score enqueues a manual_refresh '
        'record', () async {
      final (:rig, :store) = await seededRig();
      final engineNow = DateTime(2026, 10, 17, 8);
      await DailyScoreEngine(
        store: store,
        scoreSync: rig.sync,
        now: () => engineNow,
      ).computeMissingScores();
      await rig.sync.drain();
      expect(rig.server.rows['2026-10-16']!.source,
          dailyScoreSourceAuto);

      // Late HRV lands; the founder refreshes the day.
      final refreshNow = DateTime(2026, 10, 17, 20);
      final refresher = DailyScoreRefresher.withCapture(
        store: store,
        scoreSync: rig.sync,
        now: () => refreshNow,
        capture: ({bool force = false}) async {
          await store.mergeRefresh([
            const DailyBiometrics(date: '2026-10-16', hrvRmssdMs: 50),
          ]);
          return true;
        },
      );
      final outcome = await refresher.refresh('2026-10-16');
      expect(outcome.status, DailyScoreRefreshStatus.refreshed);
      await rig.sync.drain();

      final target = rig.server.rows['2026-10-16']!;
      expect(target.source, dailyScoreSourceManualRefresh);
      expect(target.score, 100);
      expect(target.computedAt, refreshNow.millisecondsSinceEpoch);
      // The local metadata moved to the manual record too.
      final meta = store.scoreMetaFor('2026-10-16')!;
      expect(meta.source, dailyScoreSourceManualRefresh);
      expect(meta.computedAt, refreshNow.millisecondsSinceEpoch);
    });

    test(
        'F1: unchanged-score manual refresh restamps store meta '
        'to the queued payload stamp; older server records do '
        'not displace the refreshed local record', () async {
      final (:rig, :store) = await seededRig();
      final engineNow = DateTime(2026, 10, 17, 8);
      await DailyScoreEngine(
        store: store,
        scoreSync: rig.sync,
        now: () => engineNow,
      ).computeMissingScores();
      await rig.sync.drain();
      expect(rig.server.rows['2026-10-16']!.source,
          dailyScoreSourceAuto);
      expect(store.scoreMetaFor('2026-10-16')!.source,
          dailyScoreSourceAuto);
      expect(store.scoreMetaFor('2026-10-16')!.computedAt,
          engineNow.millisecondsSinceEpoch);
      final scoreBefore =
          (await store.readAll())['2026-10-16']!.dailyScore;
      expect(scoreBefore, 62);

      // POST-fails window: the refresh's queued payload cannot
      // land, so it stays pending for inspection / retry.
      rig.server.failPosts = true;
      // A manual refresh whose capture lands NO new data: the
      // recomputation is numerically identical (still 62).
      final refreshNow = DateTime(2026, 10, 17, 20);
      final refresher = DailyScoreRefresher.withCapture(
        store: store,
        scoreSync: rig.sync,
        now: () => refreshNow,
        capture: ({bool force = false}) async => true,
      );
      final outcome = await refresher.refresh('2026-10-16');
      expect(outcome.status, DailyScoreRefreshStatus.refreshed);
      expect(outcome.computation!.dailyScore, scoreBefore);
      await rig.sync.drain();

      // THE F1 INVARIANT: store metadata stamp == queued
      // payload stamp (source + computedAt), even though the
      // four score values never changed.
      final meta = store.scoreMetaFor('2026-10-16')!;
      expect(meta.source, dailyScoreSourceManualRefresh);
      expect(meta.computedAt, refreshNow.millisecondsSinceEpoch);
      final pending = (await rig.sync.pendingRecords())
          .where((r) => r.date == '2026-10-16')
          .toList();
      expect(pending, hasLength(1));
      expect(pending.single.source, meta.source);
      expect(pending.single.computedAt, meta.computedAt);
      expect(pending.single.score, scoreBefore);

      // Downstream hydration consequence, part 1 (per Vera's
      // prescription): a server AUTO record for that day does
      // NOT displace the refreshed local record, however new
      // its stamp. Null raw inputs isolate the score decision
      // (no biometric fill can count as a change).
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 91,
          asleepMinutes: null,
          hrvMs: null,
          restingHrBpm: null,
          source: dailyScoreSourceAuto,
          computedAt: 9999999999999);
      expect(await rig.sync.hydrate(), 0);
      expect((await store.readAll())['2026-10-16']!.dailyScore,
          scoreBefore);
      expect(store.scoreMetaFor('2026-10-16')!.computedAt,
          refreshNow.millisecondsSinceEpoch);

      // Downstream consequence, part 2 (the discriminating
      // F1 case): a server manual_refresh stamped BETWEEN the
      // original auto stamp (T1) and this refresh (T2) must
      // also lose — local computedAt is now T2, so T_mid > T2
      // is false. Before the fix the local stamp stayed at T1
      // and this record was over-adopted.
      final midNow = DateTime(2026, 10, 17, 14);
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 91,
          asleepMinutes: null,
          hrvMs: null,
          restingHrBpm: null,
          source: dailyScoreSourceManualRefresh,
          computedAt: midNow.millisecondsSinceEpoch);
      expect(await rig.sync.hydrate(), 0);
      expect((await store.readAll())['2026-10-16']!.dailyScore,
          scoreBefore);
      final metaAfter = store.scoreMetaFor('2026-10-16')!;
      expect(metaAfter.source, dailyScoreSourceManualRefresh);
      expect(metaAfter.computedAt,
          refreshNow.millisecondsSinceEpoch);
    });

    test('an engine with NO sync wired scores exactly as before '
        '(no queue, but metadata is still stamped)', () async {
      final (:rig, :store) = await seededRig();
      await DailyScoreEngine(store: store).computeMissingScores();
      expect(rig.server.posts, isEmpty);
      expect((await store.readAll())['2026-10-16']!.dailyScore, 62);
      expect(store.scoreMetaFor('2026-10-16')!.source,
          dailyScoreSourceAuto);
    });

    // ── Series marker (C6): the meta marker and the queued
    // payload are stamped from the same computation.
    test('C6: the engine stamps an RMSSD day rmssd in meta and '
        'payload', () async {
      final (:rig, :store) = await seededRig();
      await DailyScoreEngine(
        store: store,
        scoreSync: rig.sync,
        now: () => DateTime(2026, 10, 17, 8),
      ).computeMissingScores();
      await rig.sync.drain();
      expect(rig.server.rows['2026-10-16']!.hrvSeries,
          dailyScoreHrvSeriesRmssd);
      expect(store.scoreMetaFor('2026-10-16')!.hrvSeries,
          dailyScoreHrvSeriesRmssd);
    });

    Future<({_SyncRig rig, HealthHistoryStore store})>
        seededSdnnRig() async {
      final rig = _SyncRig();
      await rig.store.mergeRefresh([
        for (final d in _priorDates('2026-10-16', 10))
          DailyBiometrics(
              date: d,
              sleepMinutes: 480,
              restingHrBpm: 60,
              hrvSdnnMs: 50),
        const DailyBiometrics(
            date: '2026-10-16',
            sleepMinutes: 480,
            restingHrBpm: 60,
            hrvSdnnMs: 50),
      ]);
      return (rig: rig, store: rig.store);
    }

    test('C6: the engine stamps an SDNN day sdnn in meta and '
        'payload', () async {
      final (:rig, :store) = await seededSdnnRig();
      await DailyScoreEngine(
        store: store,
        scoreSync: rig.sync,
        now: () => DateTime(2026, 10, 17, 8),
      ).computeMissingScores();
      await rig.sync.drain();
      final target = rig.server.rows['2026-10-16']!;
      expect(target.source, dailyScoreSourceAuto);
      expect(target.hrvMs, 50);
      expect(target.hrvSeries, dailyScoreHrvSeriesSdnn);
      expect(store.scoreMetaFor('2026-10-16')!.hrvSeries,
          dailyScoreHrvSeriesSdnn);
    });

    test('C6: the refresher restamps an SDNN day sdnn in meta '
        'and payload', () async {
      final (:rig, :store) = await seededSdnnRig();
      await DailyScoreEngine(
        store: store,
        scoreSync: rig.sync,
        now: () => DateTime(2026, 10, 17, 8),
      ).computeMissingScores();
      await rig.sync.drain();
      expect(rig.server.rows['2026-10-16']!.hrvSeries,
          dailyScoreHrvSeriesSdnn);

      // Late SDNN lands; the founder refreshes the day.
      final refresher = DailyScoreRefresher.withCapture(
        store: store,
        scoreSync: rig.sync,
        now: () => DateTime(2026, 10, 17, 20),
        capture: ({bool force = false}) async {
          await store.mergeRefresh([
            const DailyBiometrics(date: '2026-10-16', hrvSdnnMs: 65),
          ]);
          return true;
        },
      );
      final outcome = await refresher.refresh('2026-10-16');
      expect(outcome.status, DailyScoreRefreshStatus.refreshed);
      await rig.sync.drain();

      final target = rig.server.rows['2026-10-16']!;
      expect(target.source, dailyScoreSourceManualRefresh);
      expect(target.hrvMs, 65);
      expect(target.hrvSeries, dailyScoreHrvSeriesSdnn);
      final meta = store.scoreMetaFor('2026-10-16')!;
      expect(meta.source, dailyScoreSourceManualRefresh);
      expect(meta.hrvSeries, dailyScoreHrvSeriesSdnn);
    });
  });

  group('queue durability + dedup', () {
    test('pending records survive a service restart; flush '
        'success clears; the blob is owner-stamped', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true; // enqueue's flush cannot land
      await rig.sync.enqueueRecord(_record('2026-10-16'));
      await rig.sync.drain();
      expect(await rig.sync.pendingRecords(), hasLength(1));
      final blob = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      expect(blob['ownerEmail'], _ownerA);
      expect((blob['records'] as List), hasLength(1));

      // Restart: a fresh service over the same disk sees the
      // pending record and flushes it once posts succeed again.
      final restarted = rig.restartedSync();
      expect(await restarted.pendingRecords(), hasLength(1));
      rig.server.failPosts = false;
      expect(await restarted.flush(), isTrue);
      expect(await restarted.pendingRecords(), isEmpty);
      expect(rig.server.rows['2026-10-16']!.score, 70);
      final after = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      expect((after['records'] as List), isEmpty);
    });

    test('C3: an SDNN record survives queue persist → reload '
        'with its marker intact', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true; // enqueue's flush cannot land
      await rig.sync.enqueueRecord(_record('2026-10-16',
          hrvSeries: dailyScoreHrvSeriesSdnn));
      await rig.sync.drain();
      expect(await rig.sync.pendingRecords(), hasLength(1));
      // The durable blob itself carries the marker.
      final blob = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      expect((blob['records'] as List).single['hrvSeries'], 'sdnn');
      // Restart: a fresh service over the same disk reloads the
      // record with the marker intact — no re-derivation, no
      // RMSSD default applied to an explicit marker.
      final restarted = rig.restartedSync();
      final reloaded = await restarted.pendingRecords();
      expect(reloaded, hasLength(1));
      expect(reloaded.single.hrvSeries, dailyScoreHrvSeriesSdnn);
      expect(reloaded.single.hrvMs, 40);
      expect(reloaded.single,
          _record('2026-10-16', hrvSeries: dailyScoreHrvSeriesSdnn));
    });

    test('flush failure retains the records for retry', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true;
      await rig.sync.enqueueRecord(_record('2026-10-16'));
      expect(await rig.sync.flush(), isFalse);
      expect(await rig.sync.pendingRecords(), hasLength(1));
      rig.server.failPosts = false;
      expect(await rig.sync.flush(), isTrue);
      expect(await rig.sync.pendingRecords(), isEmpty);
    });

    test('dedup mirrors the server rules: stale auto never '
        'displaces a manual; older manual never displaces newer',
        () async {
      final rig = _SyncRig();
      rig.server.failPosts = true; // keep everything queued
      // Manual first (newer), then a stale auto: refused.
      expect(
          await rig.sync.enqueueRecord(_record('2026-10-16',
              source: dailyScoreSourceManualRefresh, computedAt: 2000)),
          isTrue);
      expect(
          await rig.sync.enqueueRecord(
              _record('2026-10-16', computedAt: 3000)),
          isFalse);
      var pending = await rig.sync.pendingRecords();
      expect(pending.single.source, dailyScoreSourceManualRefresh);
      expect(pending.single.computedAt, 2000);
      // An older manual: refused. A newer manual: replaces. An
      // auto over a manual: refused even when newer.
      expect(
          await rig.sync.enqueueRecord(_record('2026-10-16',
              source: dailyScoreSourceManualRefresh, computedAt: 1500)),
          isFalse);
      expect(
          await rig.sync.enqueueRecord(_record('2026-10-16',
              source: dailyScoreSourceManualRefresh, computedAt: 2500)),
          isTrue);
      expect(
          await rig.sync.enqueueRecord(
              _record('2026-10-16', computedAt: 9999)),
          isFalse);
      pending = await rig.sync.pendingRecords();
      expect(pending.single.computedAt, 2500);
      // Manual over a queued auto replaces regardless of stamp.
      expect(await rig.sync.enqueueRecord(_record('2026-10-17')),
          isTrue);
      expect(
          await rig.sync.enqueueRecord(_record('2026-10-17',
              source: dailyScoreSourceManualRefresh, computedAt: 10)),
          isTrue);
      final day17 = (await rig.sync.pendingRecords())
          .firstWhere((r) => r.date == '2026-10-17');
      expect(day17.source, dailyScoreSourceManualRefresh);
    });
  });

  group('C-03 load-conflation regression', () {
    /// Seeds two durable queued records (one of them a
    /// manual_refresh override, which no automatic recompute
    /// regenerates) over a healthy disk, then returns the blob
    /// exactly as it sits on disk.
    Future<String> seedTwoQueued(_SyncRig rig) async {
      rig.server.failPosts = true; // enqueues' flushes cannot land
      await rig.sync.enqueueRecord(_record('2026-10-14',
          source: dailyScoreSourceManualRefresh, computedAt: 2000));
      await rig.sync.enqueueRecord(_record('2026-10-15'));
      await rig.sync.drain();
      expect(await rig.sync.pendingRecords(), hasLength(2));
      final blob = rig.queueDisk.values[DailyScoreSync.storageKey];
      expect(blob, isNotNull);
      return blob!;
    }

    test('(a) a throwing read on load does NOT overwrite '
        'previously queued records on a subsequent enqueue',
        () async {
      final rig = _SyncRig();
      final blobBefore = await seedTwoQueued(rig);

      // Process restart over the same disk, but now the storage
      // READ throws (transient failure). Pre-fix, _doLoad treated
      // the throw exactly like an empty disk: it marked the
      // queue loaded-and-empty, and enqueueing a new record
      // persisted over the blob — both queued records (including
      // the manual_refresh override) were permanently destroyed.
      rig.queueDisk.throwOnRead = true;
      final restarted = rig.restartedSync();
      final enqueued =
          await restarted.enqueueRecord(_record('2026-10-16'));
      await restarted.drain();
      // The on-disk blob is byte-identical: the queued records
      // were NOT overwritten by a queue holding only the new one.
      expect(rig.queueDisk.values[DailyScoreSync.storageKey],
          blobBefore);
      // And the enqueue honestly reports it was not durably
      // queued (the persist is gated off while the load never
      // succeeded); the record is buffered in memory instead.
      expect(enqueued, isFalse);
    });

    test('(b) the load retries once reads recover and the merged '
        'queue (old + new) is what persists', () async {
      final rig = _SyncRig();
      await seedTwoQueued(rig);

      rig.queueDisk.throwOnRead = true;
      final restarted = rig.restartedSync();
      expect(await restarted.enqueueRecord(_record('2026-10-16')),
          isFalse);
      await restarted.drain();

      // The read recovers: the load RETRIES (it was never marked
      // loaded) and merges the disk blob around the buffered
      // record — all three records are now pending.
      rig.queueDisk.throwOnRead = false;
      final pending = await restarted.pendingRecords();
      expect(
        pending.map((r) => r.date),
        containsAll(['2026-10-14', '2026-10-15', '2026-10-16']),
      );
      expect(pending, hasLength(3));
      // The merged queue is what persisted at recovery: the blob
      // now carries old + new, still stamped to the owner, and
      // the manual_refresh override survived intact.
      final blob = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      expect(blob['ownerEmail'], _ownerA);
      final blobRecords = (blob['records'] as List)
          .map((r) => DailyScoreSyncRecord.fromJson(r)!)
          .toList();
      expect(
        blobRecords.map((r) => r.date),
        containsAll(['2026-10-14', '2026-10-15', '2026-10-16']),
      );
      expect(
          blobRecords
              .firstWhere((r) => r.date == '2026-10-14')
              .source,
          dailyScoreSourceManualRefresh);

      // A healthy flush then drains the merged queue whole.
      rig.server.failPosts = false;
      expect(await restarted.flush(), isTrue);
      expect(await restarted.pendingRecords(), isEmpty);
      expect(
        rig.server.rows.keys,
        containsAll(['2026-10-14', '2026-10-15', '2026-10-16']),
      );
    });

    test('(d)(i) recovery merge: a buffered auto NEVER displaces '
        'an unsent disk manual_refresh for the same date', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true; // the manual stays queued, unsent
      await rig.sync.enqueueRecord(_record('2026-10-14',
          score: 91,
          source: dailyScoreSourceManualRefresh,
          computedAt: 2000));
      await rig.sync.drain();
      expect(await rig.sync.pendingRecords(), hasLength(1));

      // Outage: the read throws, so enqueue-time dedup cannot
      // see the disk manual_refresh; a NEWER auto for the same
      // date is buffered. Pre-revision, the recovery merge used
      // putIfAbsent — the buffered auto won the collision and
      // the recovery persist erased the manual_refresh unsent.
      rig.queueDisk.throwOnRead = true;
      final restarted = rig.restartedSync();
      expect(
          await restarted.enqueueRecord(
              _record('2026-10-14', score: 70, computedAt: 3000)),
          isFalse);
      await restarted.drain();

      // Recovery: the manual_refresh survives — in the pending
      // queue AND in what persists.
      rig.queueDisk.throwOnRead = false;
      final pending = await restarted.pendingRecords();
      expect(pending, hasLength(1));
      expect(pending.single.source, dailyScoreSourceManualRefresh);
      expect(pending.single.score, 91);
      expect(pending.single.computedAt, 2000);
      final blob = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      final blobRecords = (blob['records'] as List)
          .map((r) => DailyScoreSyncRecord.fromJson(r)!)
          .toList();
      expect(blobRecords, hasLength(1));
      expect(blobRecords.single.source,
          dailyScoreSourceManualRefresh);
      expect(blobRecords.single.score, 91);
      expect(blobRecords.single.computedAt, 2000);

      // And it is the manual_refresh that flushes, not the auto.
      rig.server.failPosts = false;
      expect(await restarted.flush(), isTrue);
      expect(rig.server.rows['2026-10-14']!.source,
          dailyScoreSourceManualRefresh);
      expect(rig.server.rows['2026-10-14']!.score, 91);
    });

    test('(d)(ii) recovery merge mirror: a buffered manual_refresh '
        'still wins over a disk auto for the same date', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true;
      await rig.sync.enqueueRecord(_record('2026-10-14'));
      await rig.sync.drain();
      expect(await rig.sync.pendingRecords(), hasLength(1));

      // Same outage, opposite collision: the fix must not
      // overcorrect to disk-always-wins — a manual_refresh
      // replaces a queued auto under the queue rule regardless
      // of stamp, so the buffered manual wins at recovery.
      rig.queueDisk.throwOnRead = true;
      final restarted = rig.restartedSync();
      expect(
          await restarted.enqueueRecord(_record('2026-10-14',
              score: 95,
              source: dailyScoreSourceManualRefresh,
              computedAt: 500)),
          isFalse);
      await restarted.drain();

      rig.queueDisk.throwOnRead = false;
      final pending = await restarted.pendingRecords();
      expect(pending, hasLength(1));
      expect(pending.single.source, dailyScoreSourceManualRefresh);
      expect(pending.single.score, 95);
      expect(pending.single.computedAt, 500);
      final blob = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      final blobRecords = (blob['records'] as List)
          .map((r) => DailyScoreSyncRecord.fromJson(r)!)
          .toList();
      expect(blobRecords, hasLength(1));
      expect(blobRecords.single.source,
          dailyScoreSourceManualRefresh);
      expect(blobRecords.single.score, 95);

      rig.server.failPosts = false;
      expect(await restarted.flush(), isTrue);
      expect(rig.server.rows['2026-10-14']!.source,
          dailyScoreSourceManualRefresh);
      expect(rig.server.rows['2026-10-14']!.score, 95);
    });

    test('(c) C-03 semantics pin: a corrupt disk blob is the one '
        'read failure treated as empty — enqueue proceeds over it',
        () async {
      final rig = _SyncRig();
      rig.queueDisk.values[DailyScoreSync.storageKey] =
          'corrupt{{{not json';
      rig.server.failPosts = true; // keep the record queued
      expect(await rig.sync.enqueueRecord(_record('2026-10-16')),
          isTrue);
      await rig.sync.drain();
      final pending = await rig.sync.pendingRecords();
      expect(pending, hasLength(1));
      expect(pending.single.date, '2026-10-16');
      // The provably-unusable blob was replaced by a valid one
      // carrying the newly enqueued record (PR #44 corrupt ==
      // empty semantics; only a THROWING read is retryable).
      final blob = jsonDecode(rig.queueDisk
          .values[DailyScoreSync.storageKey]!) as Map<String, dynamic>;
      expect((blob['records'] as List), hasLength(1));
    });
  });

  group('daily score enqueue during a POST', () {
    const date = '2026-10-16';
    final original = _record(date, restingHrScore: null);
    final replacement = _record(date,
        source: dailyScoreSourceManualRefresh,
        computedAt: 2000,
        hrvSeries: dailyScoreHrvSeriesRmssd);

    Future<void> run({
      required bool firstAccepted,
      required bool changeOwner,
      DailyScoreSyncRecord? additional,
    }) async {
      final rig = _SyncRig();
      final firstStarted = Completer<void>();
      final firstReply = Completer<bool>();
      final batches = <List<DailyScoreSyncRecord>>[];
      final sync = DailyScoreSync.withDeps(
        store: rig.store,
        poster: (batch) async {
          batches.add(List.of(batch));
          if (batches.length == 1) {
            firstStarted.complete();
            return firstReply.future;
          }
          return true;
        },
        fetcher: rig.server.get,
        ownerProvider: () async => rig.owner,
        read: rig.queueDisk.read,
        write: rig.queueDisk.write,
        delete: rig.queueDisk.delete,
      );

      expect(await sync.enqueueRecord(original), isTrue);
      await firstStarted.future;
      if (changeOwner) {
        rig.owner = _ownerB;
        expect(await sync.clearIfOwnerMismatch(_ownerB), isTrue);
      }
      expect(await sync.enqueueRecord(replacement), isTrue);
      if (additional != null) {
        expect(await sync.enqueueRecord(additional), isTrue);
      }
      final joined = sync.flush();
      firstReply.complete(firstAccepted);
      await sync.drain();

      if (firstAccepted && !changeOwner) {
        expect(await joined, isTrue);
        expect(batches, [
          [original],
          [replacement, ?additional],
        ]);
        expect(await sync.pendingRecords(), isEmpty);
      } else {
        expect(await joined, isFalse);
        expect(batches, [[original]]);
        expect(await sync.pendingRecords(), [replacement]);
        final restarted = DailyScoreSync.withDeps(
          store: rig.store,
          poster: rig.server.post,
          fetcher: rig.server.get,
          ownerProvider: () async => rig.owner,
          read: rig.queueDisk.read,
          write: rig.queueDisk.write,
          delete: rig.queueDisk.delete,
        );
        expect(
          (await restarted.pendingRecords()).map((record) => record.toJson()),
          [replacement.toJson()],
        );
        expect(await sync.flush(), isTrue);
        expect(batches, [[original], [replacement]]);
      }
    }

    test('a replacement queued during a successful POST is sent without another trigger',
        () => run(firstAccepted: true, changeOwner: false,
            additional: _record('2026-10-17')));

    test('a failed POST does not trigger another POST or lose the replacement',
        () => run(firstAccepted: false, changeOwner: false));

    test('an owner switch prevents the old POST from draining the new queue',
        () => run(firstAccepted: true, changeOwner: true));
  });

  group('owner safety', () {
    test("account A's queue is dropped UNSENT when the session "
        'owner is B (flush path)', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true;
      await rig.sync.enqueueRecord(_record('2026-10-16'));
      await rig.sync.drain();
      expect(await rig.sync.pendingRecords(), hasLength(1));
      final postsBefore = rig.server.posts.length;

      // The session changes to B before any retry can land.
      rig.owner = _ownerB;
      rig.server.failPosts = false;
      expect(await rig.sync.flush(), isTrue); // empty after drop
      expect(rig.server.posts.length, postsBefore); // never sent
      expect(rig.server.rows, isEmpty);
      expect(await rig.sync.pendingRecords(), isEmpty);
      expect(rig.queueDisk.values.containsKey(DailyScoreSync.storageKey),
          isFalse);
      expect(rig.sync.boundOwner, _ownerB);
    });

    test("account A's queue is dropped UNSENT at B's login "
        'owner-mismatch hook; same-owner login keeps it', () async {
      final rig = _SyncRig();
      rig.server.failPosts = true;
      await rig.sync.enqueueRecord(_record('2026-10-16'));
      await rig.sync.drain();

      expect(await rig.sync.clearIfOwnerMismatch(_ownerA), isFalse);
      expect(await rig.sync.pendingRecords(), hasLength(1));

      final postsBefore = rig.server.posts.length;
      expect(await rig.sync.clearIfOwnerMismatch(_ownerB), isTrue);
      expect(await rig.sync.pendingRecords(), isEmpty);
      // No NEW post after the mismatch: the queue died unsent.
      expect(rig.server.posts.length, postsBefore);
      expect(rig.server.rows, isEmpty);
    });

    test('an unstamped queue carrying records is dropped unsent '
        'when a known owner arrives', () async {
      final rig = _SyncRig();
      rig.queueDisk.values[DailyScoreSync.storageKey] = jsonEncode({
        'ownerEmail': null,
        'records': [_record('2026-10-16').toJson()],
      });
      // Owner A is the session owner from the start here: the
      // unstamped records are unprovable, so load drops them.
      expect(await rig.sync.pendingRecords(), isEmpty);
      expect(rig.server.rows, isEmpty);
    });
  });

  group('hydration matrix', () {
    Future<_SyncRig> rigWithLocal({
      required String date,
      int? dailyScore,
      int? sleepMinutes,
      double? hrvRmssdMs,
      int? restingHrBpm,
      DailyScoreMeta? meta,
    }) async {
      final rig = _SyncRig();
      await rig.store.mergeRefresh([
        DailyBiometrics(
          date: date,
          sleepMinutes: sleepMinutes,
          hrvRmssdMs: hrvRmssdMs,
          // A day with NO biometric at all is skipped by the
          // merge (hasAnyValue), so the row always carries one.
          restingHrBpm: restingHrBpm ?? 60,
        ),
      ]);
      if (dailyScore != null) {
        await rig.store.persistScore(
          date,
          dailyScore: dailyScore,
          scoreSleep: 70,
          scoreHrv: 60,
          scoreRestingHr: 80,
          scoreSource: meta?.source,
          scoreComputedAt: meta?.computedAt,
          scoreAlgorithmVersion: meta?.algorithmVersion,
        );
      }
      return rig;
    }

    group('t10: hydration minimum legs', () {
      const date = '2026-10-16';

      test('one-leg record installs no score on an unscored day', () async {
        final rig = await rigWithLocal(date: date);
        rig.server.rows[date] = _record(date,
            score: 70, sleepScore: null, hrvScore: null,
            asleepMinutes: null, sleepNeedMinutes: null,
            hrvMs: null, hrvBaselineMs: null);

        await rig.sync.hydrate();

        final row = (await rig.store.readAll())[date]!;
        expect((row.dailyScore, row.scoreSleep, row.scoreHrv, row.scoreRestingHr),
            (null, null, null, null));
        expect(rig.store.scoreMetaFor(date), isNull);
      });

      test('two-leg record installs with the absent subscore null', () async {
        final rig = await rigWithLocal(date: date);
        rig.server.rows[date] = _record(date, score: 71, restingHrScore: null,
            restingHrBpm: null, restingHrBaselineBpm: null);

        expect(await rig.sync.hydrate(), 1);

        final row = (await rig.store.readAll())[date]!;
        expect((row.dailyScore, row.scoreSleep, row.scoreHrv, row.scoreRestingHr),
            (71, 80, 60, null));
      });

      test('three-leg record is final and a stale refresh cannot displace it',
          () async {
        final rig = await rigWithLocal(date: date);
        rig.server.rows[date] = _record(date, score: 71, computedAt: 3000);
        expect(await rig.sync.hydrate(), 1);

        final row = (await rig.store.readAll())[date]!;
        expect((row.dailyScore, row.scoreSleep, row.scoreHrv, row.scoreRestingHr),
            (71, 80, 60, 70));
        final meta = rig.store.scoreMetaFor(date)!;
        expect(meta.provisional, isFalse);
        expect(meta.computedAt, 3000);

        rig.server.rows[date] = _record(date, score: 90, sleepScore: 90,
            hrvScore: 90, restingHrScore: 90, computedAt: 2000,
            source: dailyScoreSourceManualRefresh);

        expect(await rig.sync.hydrate(), 0);
        expect((await rig.store.readAll())[date], row);
        expect(rig.store.scoreMetaFor(date)!.computedAt, 3000);
      });
    });

    test('fill-missing: an empty local day takes the server '
        'record whole (score, subscores, inputs, metadata)',
        () async {
      final rig = _SyncRig();
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 83,
          sleepScore: 90,
          hrvScore: 75,
          restingHrScore: 85,
          asleepMinutes: 432,
          hrvMs: 47.5,
          restingHrBpm: 57,
          computedAt: 5000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 83);
      expect(row.scoreSleep, 90);
      expect(row.scoreHrv, 75);
      expect(row.scoreRestingHr, 85);
      expect(row.sleepMinutes, 432);
      expect(row.hrvRmssdMs, 47.5);
      expect(row.restingHrBpm, 57);
      final meta = rig.store.scoreMetaFor('2026-10-16')!;
      expect(meta.source, dailyScoreSourceAuto);
      expect(meta.computedAt, 5000);
      expect(meta.algorithmVersion, dailyScoreAlgorithmVersion);
    });

    test('server manual_refresh NEWER than local wins', () async {
      final rig = await rigWithLocal(
        date: '2026-10-16',
        dailyScore: 62,
        meta: const DailyScoreMeta(
            source: dailyScoreSourceAuto,
            computedAt: 1000,
            algorithmVersion: 1),
      );
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 91,
          source: dailyScoreSourceManualRefresh,
          computedAt: 2000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 91);
      expect(rig.store.scoreMetaFor('2026-10-16')!.source,
          dailyScoreSourceManualRefresh);
      expect(rig.store.scoreMetaFor('2026-10-16')!.computedAt, 2000);
    });

    test('server manual_refresh OLDER than local loses', () async {
      // Local carries every biometric the server record carries,
      // so the ONLY possible change is the score decision itself.
      final rig = await rigWithLocal(
        date: '2026-10-16',
        dailyScore: 62,
        sleepMinutes: 420,
        hrvRmssdMs: 40,
        meta: const DailyScoreMeta(
            source: dailyScoreSourceManualRefresh,
            computedAt: 3000,
            algorithmVersion: 1),
      );
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 91,
          source: dailyScoreSourceManualRefresh,
          computedAt: 2000);
      expect(await rig.sync.hydrate(), 0);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 62);
      expect(rig.store.scoreMetaFor('2026-10-16')!.computedAt, 3000);
    });

    test('server auto vs local auto → the local record stands '
        'even when the server stamp is newer', () async {
      // Local carries every biometric the server record carries,
      // so the ONLY possible change is the score decision itself.
      final rig = await rigWithLocal(
        date: '2026-10-16',
        dailyScore: 62,
        sleepMinutes: 420,
        hrvRmssdMs: 40,
        meta: const DailyScoreMeta(
            source: dailyScoreSourceAuto,
            computedAt: 1000,
            algorithmVersion: 1),
      );
      rig.server.rows['2026-10-16'] =
          _record('2026-10-16', score: 91, computedAt: 9999);
      expect(await rig.sync.hydrate(), 0);
      expect((await rig.store.readAll())['2026-10-16']!.dailyScore,
          62);
    });

    test('local record stands on score, but a locally ABSENT '
        'biometric still fills from the server record', () async {
      final rig = await rigWithLocal(
        date: '2026-10-16',
        dailyScore: 62,
        sleepMinutes: 420,
        // hrv absent locally
        meta: const DailyScoreMeta(
            source: dailyScoreSourceAuto,
            computedAt: 1000,
            algorithmVersion: 1),
      );
      rig.server.rows['2026-10-16'] =
          _record('2026-10-16', score: 91, computedAt: 9999);
      // 1 change: the hrv fill only — score + metadata untouched.
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 62);
      expect(row.hrvRmssdMs, 40);
      expect(row.sleepMinutes, 420);
      expect(rig.store.scoreMetaFor('2026-10-16')!.computedAt, 1000);
    });

    test('server manual_refresh vs LEGACY local (no metadata → '
        'computedAt 0) → the server record wins', () async {
      final rig = _SyncRig();
      // A pre-sync blob shape: the day + score, no metadata.
      await rig.store.mergeRefresh([
        const DailyBiometrics(date: '2026-10-16', restingHrBpm: 60),
      ]);
      await rig.store.persistScore('2026-10-16', dailyScore: 55);
      expect(rig.store.scoreMetaFor('2026-10-16'), isNull);
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 77,
          source: dailyScoreSourceManualRefresh,
          computedAt: 5);
      expect(await rig.sync.hydrate(), 1);
      expect((await rig.store.readAll())['2026-10-16']!.dailyScore,
          77);
      expect(rig.store.scoreMetaFor('2026-10-16')!.computedAt, 5);
    });

    test('hydration NEVER overwrites a locally present biometric, '
        'but fills the absent ones', () async {
      final rig = await rigWithLocal(
        date: '2026-10-16',
        dailyScore: null,
        sleepMinutes: 400, // present locally — HC truth
        restingHrBpm: 61, // present locally
        // hrv absent locally
      );
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 83,
          asleepMinutes: 432, // must NOT replace the local 400
          hrvMs: 47.5, // absent locally → fills
          restingHrBpm: 57, // must NOT replace the local 61
          computedAt: 5000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 83); // score filled (was missing)
      expect(row.sleepMinutes, 400);
      expect(row.restingHrBpm, 61);
      expect(row.hrvRmssdMs, 47.5);
    });

    test('hydration does nothing on a store/session owner '
        'mismatch', () async {
      final rig = _SyncRig();
      await rig.store.mergeRefresh([
        const DailyBiometrics(date: '2026-10-16', restingHrBpm: 60),
      ]);
      rig.store.bindToAccount(_ownerA);
      rig.owner = _ownerB; // session is B; the store is A's
      rig.server.rows['2026-10-16'] = _record('2026-10-16');
      expect(await rig.sync.hydrate(), 0);
      expect((await rig.store.readAll())['2026-10-16']!.dailyScore,
          isNull);
    });

    test('metadata survives a store restart (sidecar in the '
        'blob) and legacy blobs load with no metadata', () async {
      final rig = _SyncRig();
      rig.server.rows['2026-10-16'] =
          _record('2026-10-16', computedAt: 4242);
      await rig.sync.hydrate();
      final cold = _storeOn(rig.storeDisk);
      expect((await cold.readAll())['2026-10-16']!.dailyScore, 70);
      expect(cold.scoreMetaFor('2026-10-16')!.computedAt, 4242);

      // Legacy blob: days only, no scoreMeta key at all.
      final legacyDisk = _FakeDisk();
      legacyDisk.values[HealthHistoryStore.storageKey] = jsonEncode({
        'ownerEmail': _ownerA,
        'days': {
          '2026-10-16': {'date': '2026-10-16', 'dailyScore': 66},
        },
      });
      final legacy = _storeOn(legacyDisk);
      expect((await legacy.readAll())['2026-10-16']!.dailyScore, 66);
      expect(legacy.scoreMetaFor('2026-10-16'), isNull);
    });
  });

  group('hydration series marker (C4)', () {
    /// Seeds a local day (optionally scored, with meta) in a
    /// fresh rig.
    Future<_SyncRig> rigWithLocalDay(
      DailyBiometrics row, {
      DailyScoreMeta? meta,
    }) async {
      final rig = _SyncRig();
      await rig.store.mergeRefresh([row]);
      if (meta != null) {
        await rig.store.persistScore(
          row.date,
          dailyScore: 62,
          scoreSleep: 70,
          scoreHrv: 60,
          scoreRestingHr: 80,
          scoreSource: meta.source,
          scoreComputedAt: meta.computedAt,
          scoreAlgorithmVersion: meta.algorithmVersion,
          scoreHrvSeries: meta.hrvSeries,
        );
      }
      return rig;
    }

    test('an SDNN server record hydrates into hrvSdnnMs, NOT '
        'hrvRmssdMs, and stamps the meta marker', () async {
      final rig = _SyncRig();
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          hrvMs: 88,
          hrvBaselineMs: 80,
          hrvSeries: dailyScoreHrvSeriesSdnn,
          computedAt: 5000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.hrvSdnnMs, 88);
      expect(row.hrvRmssdMs, isNull);
      expect(rig.store.scoreMetaFor('2026-10-16')!.hrvSeries,
          dailyScoreHrvSeriesSdnn);
    });

    test('an SDNN fill lands beside a locally present RMSSD '
        'value without touching it', () async {
      final rig = await rigWithLocalDay(const DailyBiometrics(
          date: '2026-10-16', restingHrBpm: 60, hrvRmssdMs: 40));
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          hrvMs: 88,
          hrvBaselineMs: 80,
          hrvSeries: dailyScoreHrvSeriesSdnn,
          computedAt: 5000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.hrvRmssdMs, 40); // local truth, untouched
      expect(row.hrvSdnnMs, 88); // filled, in its OWN field
      expect(rig.store.scoreMetaFor('2026-10-16')!.hrvSeries,
          dailyScoreHrvSeriesSdnn);
    });

    test('an RMSSD server record fills hrvRmssdMs only, beside '
        'a locally present SDNN value', () async {
      final rig = await rigWithLocalDay(const DailyBiometrics(
          date: '2026-10-16', restingHrBpm: 60, hrvSdnnMs: 70));
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          hrvMs: 45,
          hrvSeries: dailyScoreHrvSeriesRmssd,
          computedAt: 5000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.hrvRmssdMs, 45);
      expect(row.hrvSdnnMs, 70); // local truth, untouched
      expect(rig.store.scoreMetaFor('2026-10-16')!.hrvSeries,
          dailyScoreHrvSeriesRmssd);
    });

    test('a legacy marker-less HRV record hydrates into '
        'hrvRmssdMs (the historical corpus is Android RMSSD)',
        () async {
      final rig = _SyncRig();
      // No marker at all — the pre-marker server shape.
      rig.server.rows['2026-10-16'] =
          _record('2026-10-16', hrvMs: 47.5, computedAt: 5000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.hrvRmssdMs, 47.5);
      expect(row.hrvSdnnMs, isNull);
    });

    test('local-stands: an SDNN fill lands, but the standing '
        'local score meta marker is NOT overwritten', () async {
      final rig = await rigWithLocalDay(
        const DailyBiometrics(
            date: '2026-10-16',
            sleepMinutes: 420,
            restingHrBpm: 60,
            hrvRmssdMs: 40),
        meta: const DailyScoreMeta(
            source: dailyScoreSourceAuto,
            computedAt: 1000,
            algorithmVersion: 2,
            hrvSeries: dailyScoreHrvSeriesRmssd),
      );
      // Auto vs auto → the local score stands, however new the
      // server stamp; only the absent SDNN biometric may fill.
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 91,
          hrvMs: 88,
          hrvBaselineMs: 80,
          hrvSeries: dailyScoreHrvSeriesSdnn,
          computedAt: 9999);
      expect(await rig.sync.hydrate(), 1); // the SDNN fill only
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 62);
      expect(row.hrvSdnnMs, 88);
      expect(row.hrvRmssdMs, 40);
      // G4: the meta — marker included — still describes the
      // standing LOCAL (RMSSD) score.
      final meta = rig.store.scoreMetaFor('2026-10-16')!;
      expect(meta.computedAt, 1000);
      expect(meta.hrvSeries, dailyScoreHrvSeriesRmssd);
    });

    test('take-server: a newer manual_refresh SDNN record moves '
        'the meta marker to sdnn', () async {
      final rig = await rigWithLocalDay(
        const DailyBiometrics(
            date: '2026-10-16',
            sleepMinutes: 420,
            restingHrBpm: 60,
            hrvRmssdMs: 40),
        meta: const DailyScoreMeta(
            source: dailyScoreSourceAuto,
            computedAt: 1000,
            algorithmVersion: 2,
            hrvSeries: dailyScoreHrvSeriesRmssd),
      );
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 91,
          hrvMs: 88,
          hrvBaselineMs: 80,
          hrvSeries: dailyScoreHrvSeriesSdnn,
          source: dailyScoreSourceManualRefresh,
          computedAt: 2000);
      expect(await rig.sync.hydrate(), 1);
      final row = (await rig.store.readAll())['2026-10-16']!;
      expect(row.dailyScore, 91);
      expect(row.hrvSdnnMs, 88);
      expect(row.hrvRmssdMs, 40); // local value never overwritten
      final meta = rig.store.scoreMetaFor('2026-10-16')!;
      expect(meta.source, dailyScoreSourceManualRefresh);
      expect(meta.computedAt, 2000);
      expect(meta.hrvSeries, dailyScoreHrvSeriesSdnn);
    });

    test('the meta marker survives a store restart (sidecar in '
        'the blob)', () async {
      final rig = _SyncRig();
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          hrvMs: 88,
          hrvBaselineMs: 80,
          hrvSeries: dailyScoreHrvSeriesSdnn,
          computedAt: 4242);
      await rig.sync.hydrate();
      final cold = _storeOn(rig.storeDisk);
      expect((await cold.readAll())['2026-10-16']!.hrvSdnnMs, 88);
      expect(cold.scoreMetaFor('2026-10-16')!.hrvSeries,
          dailyScoreHrvSeriesSdnn);
    });
  });

  group('round-trip', () {
    test('payload → fake server → GET shape → hydrate into an '
        'EMPTY store renders identically', () async {
      // Device A: compute, persist, push.
      final a = _SyncRig();
      await a.store.mergeRefresh([
        for (final d in _priorDates('2026-10-16', 28))
          DailyBiometrics(
              date: d,
              sleepMinutes: 480,
              restingHrBpm: 60,
              hrvRmssdMs: 40),
        const DailyBiometrics(
            date: '2026-10-16',
            sleepMinutes: 420,
            restingHrBpm: 54,
            hrvRmssdMs: 32),
      ]);
      final fixedNow = DateTime(2026, 10, 17, 9);
      await DailyScoreEngine(
        store: a.store,
        scoreSync: a.sync,
        now: () => fixedNow,
      ).computeMissingScores();
      await a.sync.drain();
      final aRow = (await a.store.readAll())['2026-10-16']!;
      final aMeta = a.store.scoreMetaFor('2026-10-16')!;
      expect(aRow.dailyScore, isNotNull);

      // Device B: a different store + sync over the SAME server.
      final bDisk = _FakeDisk();
      final bStore = _storeOn(bDisk);
      final bSync = DailyScoreSync.withDeps(
        store: bStore,
        poster: a.server.post,
        fetcher: a.server.get,
        ownerProvider: () async => _ownerA,
        read: _FakeDisk().read,
        write: _FakeDisk().write,
        delete: _FakeDisk().delete,
      );
      final changed = await bSync.hydrate();
      expect(changed, greaterThan(0));

      final bRow = (await bStore.readAll())['2026-10-16']!;
      expect(bRow.dailyScore, aRow.dailyScore);
      expect(bRow.scoreSleep, aRow.scoreSleep);
      expect(bRow.scoreHrv, aRow.scoreHrv);
      expect(bRow.scoreRestingHr, aRow.scoreRestingHr);
      expect(bRow.sleepMinutes, aRow.sleepMinutes);
      expect(bRow.hrvRmssdMs, aRow.hrvRmssdMs);
      expect(bRow.restingHrBpm, aRow.restingHrBpm);
      final bMeta = bStore.scoreMetaFor('2026-10-16')!;
      expect(bMeta.source, aMeta.source);
      expect(bMeta.computedAt, aMeta.computedAt);
      expect(bMeta.algorithmVersion, aMeta.algorithmVersion);
      // And the server's record for the day IS the payload the
      // builder produced from A's computation.
      final serverRecord = a.server.rows['2026-10-16']!;
      expect(serverRecord.score, aRow.dailyScore);
      expect(serverRecord.asleepMinutes, 420);
      expect(serverRecord.sleepNeedMinutes, isNotNull);
      expect(serverRecord.hrvMs, 32);
      expect(serverRecord.hrvBaselineMs, 40);
      expect(serverRecord.restingHrBpm, 54);
      expect(serverRecord.restingHrBaselineBpm, 60);
    });

    test('C7: an SDNN day round-trips payload → fake server → '
        'hydrate with fields, meta marker and label all '
        'SDNN-true', () async {
      // Device A: an SDNN-only history (the iOS shape) — compute,
      // persist, push.
      final a = _SyncRig();
      await a.store.mergeRefresh([
        for (final d in _priorDates('2026-10-16', 28))
          DailyBiometrics(
              date: d,
              sleepMinutes: 480,
              restingHrBpm: 60,
              hrvSdnnMs: 40),
        const DailyBiometrics(
            date: '2026-10-16',
            sleepMinutes: 420,
            restingHrBpm: 54,
            hrvSdnnMs: 32),
      ]);
      final fixedNow = DateTime(2026, 10, 17, 9);
      await DailyScoreEngine(
        store: a.store,
        scoreSync: a.sync,
        now: () => fixedNow,
      ).computeMissingScores();
      await a.sync.drain();
      final aRow = (await a.store.readAll())['2026-10-16']!;
      final aMeta = a.store.scoreMetaFor('2026-10-16')!;
      expect(aRow.dailyScore, isNotNull);
      expect(aRow.scoreHrv, isNotNull);
      expect(aMeta.hrvSeries, dailyScoreHrvSeriesSdnn);

      // The server's record for the day carries the marker.
      final serverRecord = a.server.rows['2026-10-16']!;
      expect(serverRecord.hrvMs, 32);
      expect(serverRecord.hrvBaselineMs, 40);
      expect(serverRecord.hrvSeries, dailyScoreHrvSeriesSdnn);

      // Device B: a different store + sync over the SAME server.
      final bStore = _storeOn(_FakeDisk());
      final bSync = DailyScoreSync.withDeps(
        store: bStore,
        poster: a.server.post,
        fetcher: a.server.get,
        ownerProvider: () async => _ownerA,
        read: _FakeDisk().read,
        write: _FakeDisk().write,
        delete: _FakeDisk().delete,
      );
      final changed = await bSync.hydrate();
      expect(changed, greaterThan(0));

      final bRow = (await bStore.readAll())['2026-10-16']!;
      expect(bRow.dailyScore, aRow.dailyScore);
      expect(bRow.scoreSleep, aRow.scoreSleep);
      expect(bRow.scoreHrv, aRow.scoreHrv);
      expect(bRow.scoreRestingHr, aRow.scoreRestingHr);
      expect(bRow.sleepMinutes, aRow.sleepMinutes);
      expect(bRow.restingHrBpm, aRow.restingHrBpm);
      // THE headline assertions: the SDNN value hydrated into
      // the SDNN field — the RMSSD field stays empty, so the
      // value can never enter an RMSSD baseline pool.
      expect(bRow.hrvSdnnMs, 32);
      expect(bRow.hrvRmssdMs, isNull);
      final bMeta = bStore.scoreMetaFor('2026-10-16')!;
      expect(bMeta.source, aMeta.source);
      expect(bMeta.computedAt, aMeta.computedAt);
      expect(bMeta.algorithmVersion, aMeta.algorithmVersion);
      expect(bMeta.hrvSeries, dailyScoreHrvSeriesSdnn);
      // And the label reads off the persisted marker.
      expect(persistedScoreHrvSeries(bRow, bMeta),
          dailyScoreHrvSeriesSdnn);
      expect(contributedComponentNames(bRow, meta: bMeta),
          contains('HRV (SDNN)'));
    });
  });

  group('wipe discipline', () {
    test('the AccountActions funnel clears the singleton queue',
        () async {
      final sync = DailyScoreSync.instance;
      final queueDisk = _FakeDisk();
      sync.debugReset();
      sync.debugSetStore(
          read: queueDisk.read,
          write: queueDisk.write,
          delete: queueDisk.delete);
      // Seed a queued record directly in the blob (owner A, the
      // singleton's owner resolution may be null in tests — the
      // funnel clear must not depend on it).
      queueDisk.values[DailyScoreSync.storageKey] = jsonEncode({
        'ownerEmail': _ownerA,
        'records': [_record('2026-10-16').toJson()],
      });
      await AccountActions.clearDefaultCaches();
      expect(queueDisk.values.containsKey(DailyScoreSync.storageKey),
          isFalse);
      expect(await sync.pendingRecords(), isEmpty);
      sync.debugReset();
    });

    test('a hydration in flight during a wipe does NOT resurrect '
        'scores', () async {
      final rig = _SyncRig();
      await rig.store.mergeRefresh([
        const DailyBiometrics(date: '2026-10-16', restingHrBpm: 60),
      ]);
      await rig.store.persistScore('2026-10-16', dailyScore: 66);
      // A slow fetcher: the GET is on the wire when the wipe
      // lands (logout / expiry → clear() on the SAME service —
      // in production both are the singleton).
      late final DailyScoreSync slowSync;
      slowSync = DailyScoreSync.withDeps(
        store: rig.store,
        poster: rig.server.post,
        fetcher: () async {
          await slowSync.clear();
          return [_record('2026-10-16', score: 99)];
        },
        ownerProvider: () async => _ownerA,
        read: rig.queueDisk.read,
        write: rig.queueDisk.write,
        delete: rig.queueDisk.delete,
      );
      expect(await slowSync.hydrate(), 0);
      // The store was NOT wiped in this miniature (only the
      // queue was) — the point is the merge never landed: the
      // local 66 stands and no 99 appears.
      expect((await rig.store.readAll())['2026-10-16']!.dailyScore,
          66);
    });
  });

  group('score history screen trigger', () {
    testWidgets('opening the history with gaps hydrates silently '
        'and repaints; stored days paint first', (tester) async {
      final rig = _SyncRig();
      // The local store is EMPTY (fresh device); the server
      // holds the day.
      rig.server.rows['2026-10-16'] = _record('2026-10-16',
          score: 83, sleepScore: 90, computedAt: 5000);
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreScreen(
          store: rig.store,
          scoreSync: rig.sync,
          snapshotCapture: ({bool force = false}) async => true,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      // The C3-lengthened how-it-works paragraph pushes the
      // first history row below the ListView's initial build
      // window; scroll it into view before asserting on it
      // (same fix as the sibling history tests in PR #143).
      // This is a positive presence assertion only — a row
      // absent from the hydrated data could not be scrolled
      // into existence.
      await tester.scrollUntilVisible(find.text('Fri, Oct 16'), 200);
      await tester.pump();
      // The hydrated day renders in the history.
      expect(find.text('Fri, Oct 16'), findsOneWidget);
      expect(find.text('83'), findsWidgets);
      expect((await rig.store.readAll())['2026-10-16']!.dailyScore,
          83);
    });

    testWidgets('opening the history flushes the pending queue',
        (tester) async {
      final rig = _SyncRig();
      rig.server.failPosts = true;
      await rig.sync.enqueueRecord(_record('2026-10-15'));
      await rig.sync.drain();
      expect(rig.server.rows, isEmpty);
      rig.server.failPosts = false;
      await rig.store.mergeRefresh([
        const DailyBiometrics(date: '2026-10-15', restingHrBpm: 60),
      ]);
      await tester.pumpWidget(MaterialApp(
        home: DailyScoreScreen(
          store: rig.store,
          scoreSync: rig.sync,
          snapshotCapture: ({bool force = false}) async => true,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(rig.server.rows['2026-10-15']!.score, 70);
      expect(await rig.sync.pendingRecords(), isEmpty);
    });
  });
}
