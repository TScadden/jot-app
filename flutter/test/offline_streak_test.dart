import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/today_plan_store.dart';
import 'package:tabs_lab/src/data/today_summary.dart';

import 'test_helpers.dart';

/// Offline-streak package (founder ask, Dec 19, 2026): a Daily
/// Summary completed with no connection keeps the streak when it was
/// completed before the reset, a freeze spent covering that day comes
/// back, and the summary + History keep working offline.
class _Mem {
  final Map<String, String> map = {};
  Future<String?> read(String k) async => map[k];
  Future<void> write(String k, String v) async => map[k] = v;
  Future<void> delete(String k) async => map.remove(k);
}

const _owner = 'a@x.com';

void main() {
  // Calendar-midnight Tabs days for every case here.
  setUpAll(() {
    TabsDayBoundary.instance.debugCutoverAt = DateTime(2020);
  });
  tearDownAll(() {
    TabsDayBoundary.instance.debugCutoverAt = null;
  });

  DateTime noon(int d) => DateTime(2026, 12, d, 12);

  /// Dec 10–14 counted, the streak alive this month.
  StreakState base({int purchased = 0, int earned = 0}) => StreakState(
        seeded: true,
        countedDays: {
          for (var d = 10; d <= 14; d++) '2026-12-$d',
        },
        summaryCompletedDays: {
          for (var d = 10; d <= 14; d++) '2026-12-$d',
        },
        lastEvaluatedDay: '2026-12-14',
        accrualMonth: '2026-12',
        purchasedFreezes: purchased,
        earnedFreezes: earned,
      );

  group('engine: late completions', () {
    test('settlement records which freeze kind bridged a missed day', () {
      final s = settle(base(purchased: 1), noon(16));
      expect(s.restoredDays, {'2026-12-15'});
      expect(s.freezeKinds, {'2026-12-15': 'purchased'});
      expect(s.purchasedFreezes, 0);
    });

    test('a completion made before the reset refunds the purchased freeze '
        'that covered the day (returned as an earned freeze)', () {
      final settled = settle(base(purchased: 1), noon(16));
      final r = recordLateCompletion(
        settled,
        summaryTabsDay: '2026-12-15',
        completedAt: DateTime(2026, 12, 15, 23, 40),
      );
      expect(r.changed, isTrue);
      expect(r.refundedKind, 'purchased');
      expect(r.state.restoredDays, isEmpty);
      expect(r.state.summaryCompletedDays, contains('2026-12-15'));
      expect(r.state.countedDays, contains('2026-12-15'));
      expect(r.state.earnedFreezes, 1);
      expect(r.state.spoiledMonths, isNot(contains('2026-12')));
      expect(r.state.refundedDays, {'2026-12-15': 'purchased'});
      expect(streakCurrent(r.state, noon(16)), 6);
    });

    test('a monthly grant comes back by un-using the month', () {
      final settled = settle(base(), noon(16));
      expect(settled.consumedSaveMonths, {'2026-12'});
      final r = recordLateCompletion(
        settled,
        summaryTabsDay: '2026-12-15',
        completedAt: DateTime(2026, 12, 15, 21),
      );
      expect(r.refundedKind, 'monthly');
      expect(r.state.consumedSaveMonths, isEmpty);
      expect(r.state.earnedFreezes, 0);
      expect(streakSavesLeft(r.state, noon(16)), 1);
    });

    test('a completion made AFTER the reset does not count', () {
      final settled = settle(base(purchased: 1), noon(16));
      final r = recordLateCompletion(
        settled,
        summaryTabsDay: '2026-12-15',
        completedAt: DateTime(2026, 12, 16, 0, 5),
      );
      expect(r.changed, isFalse);
      expect(r.state, settled);
    });

    test('a missed day with no freeze left is counted and re-joins the run',
        () {
      // Month grant already used, nothing held: the gap breaks.
      final noCover = base().copyWith(consumedSaveMonths: {'2026-12'});
      final settled = settle(noCover, noon(16));
      expect(streakCurrent(settled, noon(16)), 0);
      final r = recordLateCompletion(
        settled,
        summaryTabsDay: '2026-12-15',
        completedAt: DateTime(2026, 12, 15, 22),
      );
      expect(r.changed, isTrue);
      expect(r.refundedKind, isNull);
      expect(streakCurrent(r.state, noon(16)), 6);
    });

    test('an already-completed day is left alone', () {
      final r = recordLateCompletion(
        base(),
        summaryTabsDay: '2026-12-14',
        completedAt: DateTime(2026, 12, 14, 20),
      );
      expect(r.changed, isFalse);
    });

    test('freezeKinds and refundedDays survive a JSON round trip', () {
      final settled = settle(base(purchased: 1), noon(16));
      final refunded = recordLateCompletion(
        settled,
        summaryTabsDay: '2026-12-15',
        completedAt: DateTime(2026, 12, 15, 23),
      ).state;
      final back = StreakState.fromJson(
          jsonDecode(jsonEncode(refunded.toJson())) as Map<String, dynamic>);
      expect(back, refunded);
    });
  });

  group('merge: a refund is applied exactly once', () {
    test('counters that predate the refund get it; counters that already '
        'carry it are not refunded twice', () {
      final stale = settle(base(purchased: 1), noon(16));
      final refunded = recordLateCompletion(
        stale,
        summaryTabsDay: '2026-12-15',
        completedAt: DateTime(2026, 12, 15, 23),
      ).state;

      // Stale counters + the union bringing the restored mark back.
      final unionStale = stale.copyWith(
        restoredDays: {...stale.restoredDays},
        refundedDays: refunded.refundedDays,
      );
      final fixed = applyRefundTombstones(unionStale, counterSource: stale);
      expect(fixed.restoredDays, isEmpty);
      expect(fixed.earnedFreezes, 1);

      // Post-refund counters + a stale device's restored mark.
      final unionFresh = refunded.copyWith(
        restoredDays: {...refunded.restoredDays, '2026-12-15'},
      );
      final again =
          applyRefundTombstones(unionFresh, counterSource: refunded);
      expect(again.restoredDays, isEmpty);
      expect(again.earnedFreezes, 1);
    });
  });

  group('StreakStore.recordLateCompletions', () {
    late Map<String, String> disk;
    late List<String> pushes;

    Future<bool> push(int c, int b, String json,
        {int? purchasedFreezes}) async {
      pushes.add(json);
      return true;
    }

    setUp(() {
      disk = {};
      pushes = [];
      StreakStore.instance
        ..debugReset()
        ..debugSetStore(
          read: (k) async => disk[k],
          write: (k, v) async => disk[k] = v,
          delete: (k) async => disk.remove(k),
        );
    });

    test('another device spent a freeze on the day; the offline completion '
        'refunds it and the next app-open keeps the refund', () async {
      // The server record: another device settled Dec 16, spending the
      // purchased freeze on Dec 15.
      final serverState = settle(base(purchased: 1), noon(16));
      final serverJson = jsonEncode(serverState.toJson());

      final out = await StreakStore.instance.recordLateCompletions(
        completions: [
          (day: '2026-12-15', completedAt: DateTime(2026, 12, 15, 23, 50)),
        ],
        pullSucceeded: true,
        seedCurrent: 6,
        seedBest: 6,
        seedStateJson: serverJson,
        seedPurchasedFreezes: 0,
        now: noon(16),
        push: push,
      );
      expect(out.changed, {'2026-12-15': 'purchased'});
      expect(out.state.restoredDays, isEmpty);
      expect(out.state.earnedFreezes, 1);
      expect(pushes, hasLength(1));

      // The app-open settle right after still carries the pre-push
      // server blob (same stamp). The refund must hold.
      final open = await StreakStore.instance.recordOpen(
        pullSucceeded: true,
        seedCurrent: 6,
        seedBest: 6,
        seedStateJson: serverJson,
        seedPurchasedFreezes: 0,
        now: noon(16),
        push: push,
      );
      expect(open.restoredDays, isEmpty);
      expect(open.earnedFreezes, 1);
      expect(open.summaryCompletedDays, contains('2026-12-15'));
      expect(streakCurrent(open, noon(16)), 6);
    });

    test('offline (no pull) still counts against the local record',
        () async {
      await StreakStore.instance.recordOpen(
        pullSucceeded: true,
        seedCurrent: 5,
        seedBest: 5,
        seedStateJson: jsonEncode(base().toJson()),
        now: noon(15),
        push: push,
      );
      final out = await StreakStore.instance.recordLateCompletions(
        completions: [
          (day: '2026-12-15', completedAt: DateTime(2026, 12, 15, 23)),
        ],
        pullSucceeded: false,
        seedCurrent: null,
        seedBest: null,
        seedStateJson: null,
        now: noon(16),
        push: push,
      );
      expect(out.changed.keys, ['2026-12-15']);
      expect(streakCurrent(out.state, noon(16)), 6);
    });

    test('today is left to the live completion path', () async {
      await StreakStore.instance.recordOpen(
        pullSucceeded: true,
        seedCurrent: 5,
        seedBest: 5,
        seedStateJson: jsonEncode(base().toJson()),
        now: noon(15),
        push: push,
      );
      final out = await StreakStore.instance.recordLateCompletions(
        completions: [
          (day: '2026-12-15', completedAt: DateTime(2026, 12, 15, 9)),
        ],
        pullSucceeded: false,
        seedCurrent: null,
        seedBest: null,
        seedStateJson: null,
        now: noon(15),
      );
      expect(out.changed, isEmpty);
    });
  });

  group('SummaryCompletionJournal', () {
    test('keeps the earliest moment, reconciles, and is account-bound',
        () async {
      final mem = _Mem();
      final j = SummaryCompletionJournal.testInstance()
        ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
      final now = DateTime.fromMillisecondsSinceEpoch(
          DateTime.now().millisecondsSinceEpoch);
      final day = tabsDayStr(now);
      await j.record(day, now, owner: _owner);
      await j.record(day, now.add(const Duration(minutes: 5)),
          owner: _owner);
      var pending = await j.unreconciled(owner: _owner);
      expect(pending, hasLength(1));
      expect(pending.single.completedAt, now);

      await j.markReconciled([day], owner: _owner);
      expect(await j.unreconciled(owner: _owner), isEmpty);

      // A fresh instance reading the same disk for another account
      // wipes it.
      final other = SummaryCompletionJournal.testInstance()
        ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
      expect(await other.unreconciled(owner: 'b@x.com'), isEmpty);
      expect(mem.map, isEmpty);
      // No readable account: nothing served.
      expect(await other.unreconciled(owner: null), isEmpty);
    });
  });

  group('offline habit check-ins', () {
    const item = TodayPlanItem(
      kind: PlanItemKind.habit,
      id: 'habit_h1',
      title: 'Stretch',
      timeDisplay: 'Anytime',
      isCompleted: false,
      habitId: 'h1',
    );

    ({TodaySummaryLoader loader, HabitLogOutbox outbox, _Mem mem}) setup(
        http.Client client) {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = _owner;
      final mem = _Mem();
      final outbox = HabitLogOutbox.testInstance()
        ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
      final snap = OfflineSyncSnapshot.testInstance()
        ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
      final plan = TodayPlanStore.testInstance()
        ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
      final cache = TodaySummaryCache.testInstance()
        ..debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
      return (
        loader: TodaySummaryLoader(
          backend: TabsBackend(client: client, sessionStore: session),
          planStore: plan,
          cache: cache,
          sessionStore: session,
          outbox: outbox,
          offlineSnapshot: snap,
        ),
        outbox: outbox,
        mem: mem,
      );
    }

    setUp(TabsBackend.debugResetSharedCaches);

    test('no connection: the check-in is queued with its time and stands',
        () async {
      final h = setup(MockClient((_) async =>
          throw const SocketException('offline')));
      final at = DateTime(2026, 12, 15, 23, 30);
      expect(await h.loader.setHabitCompleted(item, true, now: at), isTrue);
      final queued = await h.outbox.pending(owner: _owner);
      expect(queued, hasLength(1));
      expect(queued.single.date, '2026-12-15');
      expect(queued.single.at, at);

      final overlaid = await h.outbox.overlay(
          [const HabitDto(id: 'h1', title: 'Stretch', logs: [])],
          owner: _owner);
      expect(overlaid.single.logs, ['2026-12-15']);
    });

    test('a server refusal is still a failed check-in, not queued',
        () async {
      final h = setup(MockClient((request) async {
        if (request.url.path == '/api/habits/log') {
          return http.Response('{"error":"down"}', 500);
        }
        return http.Response('{}', 404);
      }));
      expect(await h.loader.setHabitCompleted(item, true), isFalse);
      expect(await h.outbox.pending(owner: _owner), isEmpty);
    });

    test('back online: the queued check-in lands on its own day and its '
        'History row keeps the original time', () async {
      var online = false;
      final logBodies = <Map<String, dynamic>>[];
      final entryPosts = <Map<String, dynamic>>[];
      final h = setup(MockClient((request) async {
        if (!online) throw const SocketException('offline');
        switch (request.url.path) {
          case '/api/habits/log':
            logBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response('{"ok":true}', 200);
          case '/api/sync/pull':
            return http.Response(
                jsonEncode({
                  'entries': <Object>[],
                  'categories': [
                    {'id': 4, 'name': 'Goals & Habits'},
                  ],
                  'profile': <String, Object>{},
                }),
                200);
          case '/api/sync/entries':
            entryPosts.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response('{"ok":true}', 200);
          case '/api/habits':
            return http.Response(jsonEncode({'habits': <Object>[]}), 200);
        }
        return http.Response('{}', 404);
      }));
      final at = DateTime(2026, 12, 15, 23, 30);
      await h.loader.setHabitCompleted(item, true, now: at);

      online = true;
      expect(await h.loader.flushOfflineHabitLogs(), 1);
      expect(await h.outbox.pending(owner: _owner), isEmpty);
      expect(logBodies.single['completed_date'], '2026-12-15');
      final entry = (entryPosts.single['entries'] as List).single as Map;
      expect(entry['timestamp'], at.millisecondsSinceEpoch);
    });

    test('server-confirmed final tap publishes before held History mirror',
        () async {
      final primary = Completer<void>();
      final mirrorStarted = Completer<void>();
      final releaseMirror = Completer<http.Response>();
      final h = setup(MockClient((request) async {
        switch (request.url.path) {
          case '/api/habits/log':
            return http.Response('{"ok":true}', 200);
          case '/api/sync/pull':
            if (!mirrorStarted.isCompleted) mirrorStarted.complete();
            return releaseMirror.future;
          case '/api/sync/entries':
            return http.Response('{"ok":true}', 200);
          case '/api/habits':
            return http.Response(jsonEncode({'habits': [
              {'id': 'h1', 'title': 'Stretch', 'logs': ['2026-12-30']}
            ]}), 200);
        }
        return http.Response('{}', 404);
      }));
      final snap = h.loader.offlineSnapshot;
      final legacy = jsonEncode({
        'ownerEmail': _owner,
        'entries': [
          for (var i = 0; i < 2000; i++)
            {'id': i, 'body': List.filled(300, 'x').join(),
              'timestamp': 1796000000000 + i * 1000},
        ],
        'categories': [{'id': 4, 'name': 'Goals & Habits'}],
        'habits': [{'id': 'h1', 'title': 'Stretch', 'logs': <String>[]}],
      });
      h.mem.map['offline_sync_snapshot_v1'] = legacy;
      await snap.warmFromDisk(currentEmail: _owner);
      final stopwatch = Stopwatch()..start();
      final work = h.loader.setHabitCompleted(item, true,
          now: DateTime(2026, 12, 30, 12), onPrimaryLanded: () {
        stopwatch.stop();
        primary.complete();
      });
      try {
        await primary.future.timeout(const Duration(seconds: 2));
        await mirrorStarted.future.timeout(const Duration(seconds: 2));
        expect(snap.peekSnapshotHabits(_owner)?.single.logs, ['2026-12-30']);
        expect(h.mem.map['offline_sync_snapshot_v1'], legacy);
        final roster = h.mem.map['offline_sync_habits_v2'];
        expect(roster, isNotNull);
        expect(utf8.encode(roster!).length, lessThan(1024));
        debugPrint('Synthetic final-tap primary elapsed us: '
            '${stopwatch.elapsedMicroseconds}');
      } finally {
        releaseMirror.complete(http.Response(jsonEncode({
          'entries': <Object>[],
          'categories': [{'id': 4, 'name': 'Goals & Habits'}],
          'profile': <String, Object>{},
        }), 200));
      }
      expect(await work, isTrue);
    });

    test('offline Daily Summary is rebuilt from the saved pull', () async {
      final h = setup(MockClient((_) async =>
          throw const SocketException('offline')));
      final snap = h.loader.offlineSnapshot;
      await snap.savePull({
        'entries': <Object>[],
        'categories': <Object>[],
        'profile': {'medications': '[]', 'reminders': '[]'},
      }, owner: _owner);
      await snap.saveHabits([
        {'id': 'h1', 'title': 'Stretch', 'logs': <String>[]},
        {'id': 'h2', 'title': 'Walk', 'logs': <String>[]},
      ], owner: _owner);
      final at = DateTime.now();
      await h.loader.setHabitCompleted(item, true, now: at);
      final data = await h.loader.loadPlan(now: at);
      expect(data.fromCache, isTrue);
      expect(data.plan.plannedCount, 2);
      expect(data.plan.items.where((i) => !i.isCompleted).map((i) => i.title),
          ['Walk']);
    });
  });
}
