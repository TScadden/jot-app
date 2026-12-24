import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/spike_capture_v3_sync.dart';
import 'package:tabs_lab/src/data/spike_capture_v3_outbox.dart';
import 'package:tabs_lab/src/data/daily_biometrics_sync.dart';
import 'package:tabs_lab/src/data/daily_score_background.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';
import 'package:tabs_lab/src/data/spike_input.dart';

/// S2 — Spikes input send (phone side), T2 + wiring.
///
/// - T2 payload: `spikeHighMs` is OMITTED (key absent — not null,
///   not `[]`) on a no-data day and on a day with no valid ≥100
///   readings; a walked day carries the exact multiset, duplicates
///   preserved.
/// - Full-series path: the capture's clean day records its input
///   and `DailyBiometricsSync`'s POST carries it on that date's row;
///   an unclean day records nothing.
/// - Light today-only send: inherits the capture's per-day clean
///   gate and `DailyBiometricsSync`'s owner discipline.

const _day = '2026-11-20';
int _at(int minute) => DateTime(2026, 11, 20, 9).millisecondsSinceEpoch +
    minute * 60000;
HrSample _s(int minute, int bpm) =>
    HrSample(timeMs: _at(minute), bpm: bpm);

HealthHistoryStore _memStore([Map<String, String>? disk]) {
  final values = disk ?? <String, String>{};
  final store = HealthHistoryStore.testInstance();
  store.debugSetStore(
    read: (k) async => values[k],
    write: (k, v) async => values[k] = v,
    delete: (k) async => values.remove(k),
  );
  return store;
}

DailyBiometricsSync _capturePosts(
  HealthHistoryStore store,
  List<Map<String, dynamic>> rows,
) => DailyBiometricsSync.withDeps(
  store: store,
  rowPoster: (batch) async {
    rows.addAll(batch);
    return true;
  },
  fetcher: () async => const [],
  ownerProvider: () async => store.ownerEmail,
);

HcReadOutcome<List<HrSample>> _cleanDay(List<HrSample> samples) =>
    HcReadOutcome(
      value: samples,
      windowsTotal: 12,
      windowsLanded: 12,
      windowsMissing: 0,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual today sync queues verified zero from examined data but not partial read', () async {
    const owner='capture-hook@example.invalid';
    PatternsCacheSession.debugInProcessLocks=true;
    PatternsCacheSession.debugResetInProcessLocks();
    FlutterSecureStorage.setMockInitialValues({});
    addTearDown(() {
      FlutterSecureStorage.setMockInitialValues({});
      PatternsCacheSession.debugResetInProcessLocks();
      PatternsCacheSession.debugInProcessLocks=false;
    });
    await SessionStore().saveSession(token:'synthetic',refreshToken:'synthetic',email:owner);
    final epoch=(await PatternsCacheSession.capture())!;
    final store=_memStore();
    await store.warmFromDisk(currentEmail:owner);
    final now=DateTime(2026,11,20,12);
    final box=SpikeCaptureV3Outbox();
    final sidecar=SpikeCaptureV3Sync.withDeps(outbox:box,enabled:true,
      zoneReader:() async=>'UTC',clock:()=>now,
      post:(b,e) async => (acks:null,capability:false));
    final biometrics=DailyBiometricsSync.withDeps(store:store,
      rowPoster:(rows) async=>true,fetcher:() async=>const [],
      ownerProvider:() async=>owner,v3:sidecar);
    final end=DateTime(2026,11,21).millisecondsSinceEpoch;
    final hc=_DayHc({_day:HcReadOutcome(value:[_s(0,90),_s(1,92)],
      windowsTotal:12,windowsLanded:11,windowsMissing:1,coveredThroughMs:end)});
    final sync=HealthHistorySync.withDeps(hc:hc,store:store,now:()=>now,
      biometricsSync:biometrics);
    expect(await sync.sendTodaySpikeInput(),isFalse);
    expect(await box.pending(epoch,nowMs:now.millisecondsSinceEpoch),isNull);
    hc.days[_day]=HcReadOutcome(value:[_s(0,90),_s(1,92)],
      windowsTotal:12,windowsLanded:12,windowsMissing:0,coveredThroughMs:end);
    expect(await sync.sendTodaySpikeInput(),isFalse); // legacy omits no-high raw input
    final queued=(await box.pending(epoch,nowMs:now.millisecondsSinceEpoch))!;
    expect(queued.captures.single.spikeCount,0);
    expect(queued.captures.single.coverageMinutes,1);
    expect(queued.captures.single.toWire()['dailyPeakBpm'],92);
    expect(hc.reads,[_day,_day]);
  });

  group('T2 — extraction + payload absence semantics', () {
    test('no-data day: extraction is absent and the payload OMITS the '
        'key (not null, not [])', () {
      expect(extractSpikeHighMs(const []), isNull);
      final row = dailyBiometricsPayloadRow(
          const DailyBiometrics(date: _day, restingHrBpm: 61),
          spikeHighMs: extractSpikeHighMs(const []));
      expect(row.containsKey('spikeHighMs'), isFalse);
      // Even a caller handing an empty list never sends one.
      final fromEmpty = dailyBiometricsPayloadRow(
          const DailyBiometrics(date: _day), spikeHighMs: const []);
      expect(fromEmpty.containsKey('spikeHighMs'), isFalse);
      expect(fromEmpty, {'date': _day});
    });

    test('all sub-threshold / zero-filtered day: absent and OMITTED',
        () {
      final samples = [
        _s(0, 99),
        _s(1, 0),
        _s(2, -5),
        _s(3, 0),
        _s(4, 72),
      ];
      expect(extractSpikeHighMs(samples), isNull);
      final row = dailyBiometricsPayloadRow(
          const DailyBiometrics(date: _day, spikeCount: 0),
          spikeHighMs: extractSpikeHighMs(samples));
      expect(row.containsKey('spikeHighMs'), isFalse);
      // The existing fields are exactly the store's toJson.
      expect(row, const DailyBiometrics(date: _day, spikeCount: 0).toJson());
    });

    test('walked day INCLUDES the exact multiset, duplicates kept, '
        'threshold inclusive at 100', () {
      final samples = [
        _s(5, 120),
        _s(0, 100), // exactly the threshold — included
        _s(1, 99), // sub-threshold — excluded
        _s(5, 130), // duplicate timestamp — preserved
        _s(2, 0), // failed read — excluded
        _s(9, 101),
      ];
      final highMs = extractSpikeHighMs(samples);
      expect(highMs, [_at(0), _at(5), _at(5), _at(9)]);
      const stored = DailyBiometrics(date: _day, spikeCount: 2, maxHrBpm: 130);
      final row = dailyBiometricsPayloadRow(stored, spikeHighMs: highMs);
      expect(row['spikeHighMs'], [_at(0), _at(5), _at(5), _at(9)]);
      // Every other key is the store's own toJson, untouched.
      final rest = Map<String, dynamic>.of(row)..remove('spikeHighMs');
      expect(rest, stored.toJson());
    });
  });

  group('full-series path — DailyBiometricsSync POST', () {
    test('a recorded day rides its row; other rows omit the key; '
        'the sent input is released after the POST lands', () async {
      final store = _memStore();
      await store.mergeRefresh(const [
        DailyBiometrics(date: '2026-11-19', spikeCount: 0, restingHrBpm: 60),
        DailyBiometrics(date: _day, spikeCount: 2, maxHrBpm: 130),
      ]);
      final posted = <Map<String, dynamic>>[];
      final sync = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          posted.addAll(rows);
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      sync.spikeInputs
          .record(_day, [_at(0), _at(5), _at(5)], atMs: _at(30));
      expect(await sync.syncAfterCapture(), isTrue);
      expect(posted, hasLength(2));
      final byDate = {for (final r in posted) r['date']: r};
      expect(byDate['2026-11-19']!.containsKey('spikeHighMs'), isFalse);
      expect(byDate['2026-11-19'],
          const DailyBiometrics(
                  date: '2026-11-19', spikeCount: 0, restingHrBpm: 60)
              .toJson());
      expect(byDate[_day]!['spikeHighMs'], [_at(0), _at(5), _at(5)]);
      expect(byDate[_day]!['spikeCount'], 2); // count send unchanged
      expect(sync.spikeInputs.highMsFor(_day), isNull);
    });

    test('a failed POST keeps the input for the next run', () async {
      final store = _memStore();
      await store.mergeRefresh(
          const [DailyBiometrics(date: _day, spikeCount: 1)]);
      final sync = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async => false,
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      sync.spikeInputs.record(_day, [_at(0)], atMs: _at(30));
      expect(await sync.syncAfterCapture(), isFalse);
      expect(sync.spikeInputs.highMsFor(_day), [_at(0)]);
    });

    test('recording an absent input clears a pending one (absence is '
        'the only encoding of "no ≥100 readings")', () {
      final ledger = SpikeInputLedger();
      ledger.record(_day, [_at(0)], atMs: 1);
      ledger.record(_day, null, atMs: 2);
      expect(ledger.highMsFor(_day), isNull);
      ledger.record(_day, const [], atMs: 3);
      expect(ledger.highMsFor(_day), isNull);
      expect(ledger.recordedAtMs(_day), 3);
    });
  });

  group('full-series path — capture extraction at the summary point',
      () {
    test('a clean capture day records its spikeHighMs and the post-'
        'capture POST carries it; the count write is unchanged',
        () async {
      final store = _memStore();
      final posted = <Map<String, dynamic>>[];
      final biometrics = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          posted.addAll(rows);
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      final hc = _DayHc({
        _day: HcReadOutcome(
            value: [_s(0, 110), _s(1, 118), _s(2, 70), _s(20, 104)],
            windowsTotal: 12,
            windowsLanded: 12,
            windowsMissing: 0),
      });
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => DateTime(2026, 11, 20, 12),
        biometricsSync: biometrics,
      );
      HealthHistorySync.debugResetFlight();
      addTearDown(HealthHistorySync.debugResetFlight);
      expect(await sync.capture(force: true), isTrue);
      await biometrics.syncAfterCapture();
      final day = (await store.readAll())[_day]!;
      expect(day.spikeCount, 2); // the phone's own count, same walk
      final row = posted.lastWhere((r) => r['date'] == _day);
      expect(row['spikeHighMs'], [_at(0), _at(1), _at(20)]);
      expect(row['spikeCount'], 2);
    });

    // TODAY SALVAGE (Dec 23, 2026): this case pinned the
    // founder's watch bug. Today's chunked read comes back
    // window-missing on every pass of a day holding tens of
    // thousands of readings, and recording nothing meant the
    // watch read "Spikes --" while the phone's own screens
    // showed the day's count. A partial read of TODAY now
    // records what it read; the day stays due for a cleaner
    // pass, and a partial PAST day still records nothing
    // (heart_today_salvage_test.dart).
    test('an unclean (window-missing) TODAY records what it read',
        () async {
      final store = _memStore();
      final biometrics = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async => true,
        fetcher: () async => const [],
        ownerProvider: () async => null,
      );
      final hc = _DayHc({
        _day: HcReadOutcome(
            value: [_s(0, 110)],
            windowsTotal: 12,
            windowsLanded: 11,
            windowsMissing: 1),
      });
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => DateTime(2026, 11, 20, 12),
        biometricsSync: biometrics,
      );
      HealthHistorySync.debugResetFlight();
      addTearDown(HealthHistorySync.debugResetFlight);
      await sync.capture(force: true);
      expect(biometrics.spikeInputs.highMsFor(_day), isNotNull);
      expect(biometrics.spikeInputs.recordedAtMs(_day), isNotNull);
    });
  });

  group('light today-only send', () {
    ({HealthHistorySync sync, _DayHc hc, List<Map<String, dynamic>> posted,
        DailyBiometricsSync biometrics}) build(
      HcReadOutcome<List<HrSample>> today, {
      String? sessionOwner,
      String? storeOwner,
    }) {
      final store = _memStore();
      if (storeOwner != null) store.bindToAccount(storeOwner);
      final posted = <Map<String, dynamic>>[];
      final biometrics = DailyBiometricsSync.withDeps(
        store: store,
        rowPoster: (rows) async {
          posted.addAll(rows);
          return true;
        },
        fetcher: () async => const [],
        ownerProvider: () async => sessionOwner,
      );
      final hc = _DayHc({_day: today});
      final sync = HealthHistorySync.withDeps(
        hc: hc,
        store: store,
        now: () => DateTime(2026, 11, 20, 12),
        biometricsSync: biometrics,
      );
      HealthHistorySync.debugResetFlight();
      addTearDown(HealthHistorySync.debugResetFlight);
      return (sync: sync, hc: hc, posted: posted, biometrics: biometrics);
    }

    HcReadOutcome<List<HrSample>> clean(List<HrSample> v) => HcReadOutcome(
        value: v, windowsTotal: 12, windowsLanded: 12, windowsMissing: 0);

    test('fully landed today read → ONE single-day row: date + '
        'both Spikes fields', () async {
      final t = build(clean([_s(0, 110), _s(3, 101), _s(3, 101), _s(4, 80)]));
      expect(await t.sync.sendTodaySpikeInput(), isTrue);
      expect(t.hc.reads, [_day]);
      expect(t.posted, [
        {
          'date': _day,
          'spikeCount': 1,
          'spikeHighMs': [_at(0), _at(3), _at(3)],
        },
      ]);
    });

    test('partial today read → nothing sent (clean gate)', () async {
      final t = build(HcReadOutcome(
          value: [_s(0, 110)],
          partialCode: 'HR_SAMPLES_PARTIAL',
          windowsTotal: 12,
          windowsLanded: 12,
          windowsMissing: 0));
      expect(await t.sync.sendTodaySpikeInput(), isFalse);
      expect(t.posted, isEmpty);
      expect(t.biometrics.spikeInputs.highMsFor(_day), isNull);
    });

    test('a missing window → nothing sent (clean gate)', () async {
      final t = build(HcReadOutcome(
          value: [_s(0, 110)],
          windowsTotal: 12,
          windowsLanded: 11,
          windowsMissing: 1));
      expect(await t.sync.sendTodaySpikeInput(), isFalse);
      expect(t.posted, isEmpty);
    });

    test('a failed read → nothing sent', () async {
      final t = build(const HcReadOutcome(
          value: [], errorCode: 'HR_SAMPLES_READ_FAILED'));
      expect(await t.sync.sendTodaySpikeInput(), isFalse);
      expect(t.posted, isEmpty);
    });

    test('clean read with no ≥100 readings → nothing sent (absence)',
        () async {
      final t = build(clean([_s(0, 99), _s(1, 0), _s(2, 70)]));
      expect(await t.sync.sendTodaySpikeInput(), isFalse);
      expect(t.posted, isEmpty);
    });

    test('owner conflict → refused, nothing sent', () async {
      final t = build(clean([_s(0, 110)]),
          sessionOwner: 'someone-else@example.com',
          storeOwner: 'founder@example.com');
      expect(await t.sync.sendTodaySpikeInput(), isFalse);
      expect(t.posted, isEmpty);
    });

    test('waits for an in-flight capture, then skips the read when '
        'that capture already recorded today', () async {
      final t = build(clean([_s(0, 110)]));
      final gate = Completer<bool>();
      final send = t.sync.sendTodaySpikeInput(after: gate.future);
      await Future<void>.delayed(Duration.zero);
      expect(t.hc.reads, isEmpty); // never contends with the capture
      t.biometrics.spikeInputs.record(_day, [_at(0)],
          atMs: DateTime(2026, 11, 20, 12).millisecondsSinceEpoch);
      gate.complete(true);
      expect(await send, isFalse);
      expect(t.hc.reads, isEmpty);
      expect(t.posted, isEmpty);
    });

    test('a capture that did NOT record today → the light read runs',
        () async {
      final t = build(clean([_s(0, 110)]));
      expect(await t.sync.sendTodaySpikeInput(after: Future.value(false)),
          isTrue);
      expect(t.hc.reads, [_day]);
      expect(t.posted.single['spikeHighMs'], [_at(0)]);
    });

    test('no biometrics sync wired → no read, no send', () async {
      final sync = HealthHistorySync.withDeps(
        hc: _DayHc(const {}),
        store: _memStore(),
        now: () => DateTime(2026, 11, 20, 12),
      );
      expect(await sync.sendTodaySpikeInput(), isFalse);
    });
  });

  group('Spikes posting regression', () {
    final firstOpen = DateTime(2026, 11, 20, 12);

    setUp(HealthHistorySync.debugResetFlight);
    tearDown(HealthHistorySync.debugResetFlight);

    test(
      't1 fields: a fresh poster sends both fields from saved day data',
      () async {
        // The series store prunes against wall time. Yesterday is a complete
        // day whose fixture stays inside that window.
        final now = DateTime.now();
        final yesterday = DateTime(now.year, now.month, now.day - 1);
        final date = yesterday.toIso8601String().split('T').first;
        final start = yesterday.millisecondsSinceEpoch;
        final highMs = [start + 60000, start + 120000, start + 1200000];
        final files = <String, String>{};
        String? index;
        final series = HeartDaySeriesStore.instance
          ..debugSetIO(
            readDay: (day) async => files[day],
            writeDay: (day, json) async => files[day] = json,
            deleteDay: (day) async => files.remove(day),
            readIndex: () async => index,
            writeIndex: (json) async => index = json,
          );
        await series.writeDay(
          dateStr: date,
          samples: [
            HrSample(timeMs: highMs[0], bpm: 100),
            HrSample(timeMs: highMs[1], bpm: 115),
            HrSample(timeMs: start + 180000, bpm: 72),
            HrSample(timeMs: highMs[2], bpm: 108),
          ],
          coveredThroughMs: DateTime(
            now.year,
            now.month,
            now.day,
          ).millisecondsSinceEpoch,
          complete: true,
        );
        await series.pendingWrites;
        expect(files, contains(date));

        final store = _memStore();
        await store.mergeRefresh([
          DailyBiometrics(date: date, spikeCount: 2, maxHrBpm: 115),
        ]);
        final rows = <Map<String, dynamic>>[];
        final freshPoster = _capturePosts(store, rows);
        expect(await freshPoster.syncAfterCapture(), isTrue);
        final row = rows.singleWhere((row) => row['date'] == date);
        expect(row['spikeCount'], 2);
        expect(row['spikeHighMs'], highMs);
      },
    );

    test(
      't2 cadence: a later background tick posts the updated spike count',
      () async {
        final store = _memStore();
        final rows = <Map<String, dynamic>>[];
        final hc = _DayHc({
          _day: _cleanDay([_s(0, 110)]),
        });
        var now = firstOpen;
        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => now,
          biometricsSync: _capturePosts(store, rows),
        );

        final first = await DailyScoreBackgroundRunner.captureAndSendSpikeInput(
          sync,
        );
        expect(first.ran, isTrue);
        expect(await first.post, isTrue);
        expect(rows.lastWhere((row) => row['date'] == _day)['spikeCount'], 1);

        // A local recompute has landed since the first tick. The periodic
        // wake can skip a fresh capture, but today's changed row still needs
        // to reach the server on that wake.
        rows.clear();
        now = now.add(const Duration(minutes: 2));
        hc.days[_day] = _cleanDay([_s(0, 110), _s(20, 107)]);
        await store.mergeRefresh(const [
          DailyBiometrics(date: _day, spikeCount: 2),
        ]);
        final later = await DailyScoreBackgroundRunner.captureAndSendSpikeInput(
          sync,
          skipCapture: true,
        );
        if (later.post != null) await later.post;
        final todayRows = rows.where((row) => row['date'] == _day).toList();
        expect(todayRows, isNotEmpty);
        // Both fields must ride the same later-tick row, not split across rows.
        expect(
          todayRows,
          contains(
            allOf(
              containsPair('spikeCount', 2),
              containsPair('spikeHighMs', [_at(0), _at(20)]),
            ),
          ),
        );
      },
    );

    test(
      't3 absence: below-threshold and no-data days omit spike inputs',
      () async {
        const noDataDay = '2026-11-19';
        final store = _memStore();
        final rows = <Map<String, dynamic>>[];
        final hc = _DayHc({
          _day: _cleanDay([_s(0, 72), _s(5, 99)]),
        });
        final sync = HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => firstOpen,
          biometricsSync: _capturePosts(store, rows),
        );
        final flight = sync.captureInBackgroundWithPost();
        expect(await flight.capture, isTrue);
        expect(await flight.post, isTrue);
        expect(hc.reads, contains(noDataDay));
        final belowThreshold = rows.singleWhere((row) => row['date'] == _day);
        expect(belowThreshold.containsKey('spikeHighMs'), isFalse);
        final noData = rows.where((row) => row['date'] == noDataDay);
        expect(noData.any((row) => row.containsKey('spikeCount')), isFalse);
        expect(noData.any((row) => row.containsKey('spikeHighMs')), isFalse);
      },
    );

    test(
      't4 light send: reopening in a fresh process sends today again',
      () async {
        const owner = 'spikes-posting@example.test';
        final disk = <String, String>{};
        final firstStore = _memStore(disk);
        await firstStore.warmFromDisk(currentEmail: owner);
        await firstStore.mergeRefresh(const [
          DailyBiometrics(date: _day, spikeCount: 1),
        ]);
        await firstStore.markCaptured(
          firstOpen.millisecondsSinceEpoch,
          captureDate: _day,
        );

        final rows = <Map<String, dynamic>>[];
        final first = HealthHistorySync.withDeps(
          hc: _DayHc({
            _day: _cleanDay([_s(0, 110)]),
          }),
          store: firstStore,
          now: () => firstOpen,
          biometricsSync: _capturePosts(firstStore, rows),
        );
        expect(
          await first.sendTodaySpikeInput(after: first.captureOnAppOpen()),
          isTrue,
        );
        expect(rows.single['spikeHighMs'], [_at(0)]);

        // Reopen the saved history with new capture and posting instances.
        // Exercise AppFlow's capture-then-light-send wiring inside the harness.
        HealthHistorySync.debugResetFlight();
        rows.clear();
        final store = _memStore(disk);
        await store.warmFromDisk(currentEmail: owner);
        final hc = _DayHc({
          _day: _cleanDay([_s(0, 110), _s(20, 107)]),
        });
        final reopened = HealthHistorySync.withDeps(
          hc: hc,
          store: store,
          now: () => firstOpen.add(const Duration(minutes: 10)),
          biometricsSync: _capturePosts(store, rows),
        );
        final capture = reopened.captureOnAppOpen();
        final lightSend = reopened.sendTodaySpikeInput(after: capture);
        expect(await capture, isFalse);
        expect(await lightSend, isTrue);
        expect(hc.reads, [_day]);
        expect(rows.single['date'], _day);
        expect(rows.single['spikeHighMs'], [_at(0), _at(20)]);
        // The fresh read holds 2 spikes; the re-post carries today's current
        // count, not the stale 1 saved at firstOpen.
        expect(rows.single['spikeCount'], 2);
      },
    );
  });
}

/// Fake HC: empty for every leg except the chunked day reader,
/// which answers per date from [days] and records each read.
class _DayHc extends HealthConnectService {
  _DayHc(this.days);
  final Map<String, HcReadOutcome<List<HrSample>>> days;
  final List<String> reads = [];

  static String _ds(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  @override
  Future<HcReadOutcome<List<HrSample>>> readHrDayChunked({
    required DateTime day,
    void Function(List<HrSample> accumulated, HrWindowLedger ledger)?
        onProgress,
    Duration windowTimeout = HealthConnectService.chunkedWindowTimeout,
    Duration budget = HealthConnectService.chunkedDayBudget,
    DateTime Function()? clock,
    int? fromMs,
    int? untilMs,
    bool runToCompletion = false,
  }) async {
    final key = _ds(day);
    reads.add(key);
    return days[key] ??
        const HcReadOutcome(
            value: [], windowsTotal: 12, windowsLanded: 12, windowsMissing: 0);
  }

  @override
  Future<List<({String date, int bpm})>> readRestingHrHistory(
          int days) async =>
      const [];

  @override
  Future<List<({String date, int kcal})>> readCaloriesHistory(
          int days) async =>
      const [];

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
          int days) async =>
      const [];

  @override
  Future<List<({int t, double ms, int tier})>> readHrvSamples(
          int days) async =>
      const [];
}
