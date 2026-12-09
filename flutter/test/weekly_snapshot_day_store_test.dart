import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/health_history_sync.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_snapshot.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_cache.dart';
import 'package:tabs_lab/src/data/weekly_snapshot_day_store.dart';
import 'package:tabs_lab/src/features/home/vitals_strip.dart'
    show formatSleepMinutes;
import 'package:tabs_lab/src/features/home/weekly_snapshot_card.dart';

import 'test_helpers.dart';

/// Weekly Snapshot local rolling cache (founder bug package, Dec 8,
/// 2026) — the instant-paint / finalization / zero-value half of the
/// ACCEPTANCE's fail-first tests. The conviction half lives in
/// weekly_snapshot_divergence_conviction_test.dart.

const int _lastNight = 7 * 60 + 26; // the founder's pill: 7h26m

typedef _SleepOutcome =
    HcReadOutcome<List<({String date, int mins, int deep})>>;

String _ago(int n, [DateTime? from]) {
  final now = from ?? DateTime.now();
  return historyDateStr(DateTime(now.year, now.month, now.day - n));
}

class _Mem {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async => values[key] = value;
  Future<void> delete(String key) async => values.remove(key);
}

class _File {
  String? content;
  int deletes = 0;
  Future<String?> read() async => content;
  Future<void> write(String json) async => content = json;
  Future<void> delete() async {
    deletes++;
    content = null;
  }
}

HealthHistoryStore _historyStore() {
  final mem = _Mem();
  final s = HealthHistoryStore.testInstance();
  s.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
  s.debugReset();
  return s;
}

WeeklySnapshotDayStore _dayStore([_File? file]) {
  final f = file ?? _File();
  final s = WeeklySnapshotDayStore.testInstance();
  s.debugSetIO(read: f.read, write: f.write, delete: f.delete);
  return s;
}

class _NoopSync implements HealthHistorySync {
  int captures = 0;
  @override
  Future<bool> capture({bool force = false}) async {
    captures++;
    return false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Hc extends HealthConnectService {
  int? todaySleep = _lastNight;
  int sleepDayReads = 0;
  int sleepRangeReads = 0;
  final List<int> rangeDays = [];

  /// Each range read takes the next staged outcome; once staged
  /// outcomes run out, an empty clean outcome.
  final List<Future<_SleepOutcome>> staged = [];

  @override
  Future<HcAvailability> probeAvailability() async => HcAvailability(
    serviceAvailable: true,
    grantedPermissions: HealthConnectService.requiredPermissions,
    bridgeErrorCode: null,
    stepsProbe: HcReadProbeOutcome.ok,
    persistedConnected: true,
  );

  @override
  Future<int?> readSleepMinutes(String dateStr) async {
    sleepDayReads++;
    return dateStr == _ago(0) ? todaySleep : null;
  }

  @override
  Future<_SleepOutcome> readSleepHistoryWithOutcome(int days) {
    sleepRangeReads++;
    rangeDays.add(days);
    if (staged.isNotEmpty) return staged.removeAt(0);
    return Future.value(
      _SleepOutcome(value: const <({String date, int mins, int deep})>[]),
    );
  }
}

_SleepOutcome _clean(Map<String, int> minsByDate) => _SleepOutcome(
  value: [
    for (final e in minsByDate.entries) (date: e.key, mins: e.value, deep: 0),
  ],
);

class _Backend extends TabsBackend {
  _Backend() : super(sessionStore: FakeSessionStore());
}

({
  HealthRepository repo,
  _Hc hc,
  WeeklySnapshotDayStore store,
  HealthHistoryStore history,
})
_rig({WeeklySnapshotDayStore? store}) {
  final hc = _Hc();
  final history = _historyStore();
  final day = store ?? _dayStore();
  final repo = HealthRepository(
    hc: hc,
    backend: _Backend(),
    historySync: _NoopSync(),
    historyQueries: HealthHistoryQueries(hc: hc, store: history),
    weeklyStore: day,
  );
  return (repo: repo, hc: hc, store: day, history: history);
}

/// Finalizes the six past days (yesterday..6 days ago) at 420 min.
void _finalizePast(WeeklySnapshotDayStore s, {int mins = 420}) {
  for (var i = 1; i <= 6; i++) {
    expect(s.finalizeDay(SnapshotMetric.sleepHours, _ago(i), mins), isTrue);
  }
}

void main() {
  group('store — zero rule, finalization, window', () {
    test('a 0, a negative, or a missing value is never stored', () {
      final s = _dayStore();
      expect(s.recordLive(SnapshotMetric.sleepHours, _ago(0), 0), isFalse);
      expect(s.recordLive(SnapshotMetric.sleepHours, _ago(0), -5), isFalse);
      expect(s.recordLive(SnapshotMetric.sleepHours, _ago(0), null), isFalse);
      expect(s.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 0), isFalse);
      expect(s.finalizeDay(SnapshotMetric.hrSpikes, _ago(1), 0), isFalse);
      expect(s.finalizeDay(SnapshotMetric.calories, _ago(1), null), isFalse);
      expect(
        s.valuesFor(SnapshotMetric.sleepHours, [_ago(0), _ago(1)]),
        isEmpty,
      );
    });

    test('today never finalizes; a final day is never overwritten', () {
      final s = _dayStore();
      expect(s.finalizeDay(SnapshotMetric.sleepHours, _ago(0), 400), isFalse);
      expect(s.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 400), isTrue);
      expect(s.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 500), isFalse);
      expect(s.recordLive(SnapshotMetric.sleepHours, _ago(1), 500), isFalse);
      expect(s.peek(SnapshotMetric.sleepHours, _ago(1))!.value, 400);
    });

    test('server-backed metrics are not held', () {
      final s = _dayStore();
      expect(s.recordLive(SnapshotMetric.logs, _ago(0), 3), isFalse);
      expect(s.finalizeDay(SnapshotMetric.morningScore, _ago(1), 4), isFalse);
    });

    test('rolling seven days: days older than the window are pruned', () {
      final s = _dayStore();
      final now = DateTime.now();
      final eightDaysAgo = DateTime(now.year, now.month, now.day - 8);
      // Written when it was inside the window...
      expect(
        s.finalizeDay(
          SnapshotMetric.sleepHours,
          _ago(1, eightDaysAgo),
          400,
          now: eightDaysAgo,
        ),
        isTrue,
      );
      // ...pruned by the next write at today's date.
      s.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 410);
      expect(s.peek(SnapshotMetric.sleepHours, _ago(1, eightDaysAgo)), isNull);
      expect(s.peek(SnapshotMetric.sleepHours, _ago(1))!.value, 410);
    });

    test('persists, warms back, and never persists a zero', () async {
      final file = _File();
      final a = _dayStore(file);
      await a.warmFromDisk(currentEmail: 'me@tabs.app');
      a.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 420);
      a.recordLive(SnapshotMetric.sleepHours, _ago(0), _lastNight);
      a.recordLive(SnapshotMetric.calories, _ago(0), 0);
      await a.pendingWrites;
      final json = jsonDecode(file.content!) as Map;
      expect(json['ownerEmail'], 'me@tabs.app');
      final days = json['days'] as Map;
      expect(days.keys, ['sleep_hours']);
      expect(days['sleep_hours'][_ago(1)], [420, 1]);
      expect(days['sleep_hours'][_ago(0)], [_lastNight, 0]);

      final b = _dayStore(file);
      await b.warmFromDisk(currentEmail: 'me@tabs.app');
      expect(b.isFinal(SnapshotMetric.sleepHours, _ago(1)), isTrue);
      expect(b.isFinal(SnapshotMetric.sleepHours, _ago(0)), isFalse);
      expect(b.peek(SnapshotMetric.sleepHours, _ago(0))!.value, _lastNight);
    });

    test('a zero planted on disk is dropped at warm', () async {
      final file = _File()
        ..content = jsonEncode({
          'format': WeeklySnapshotDayStore.formatMarker,
          'ownerEmail': 'me@tabs.app',
          'days': {
            'sleep_hours': {
              _ago(1): [0, 1],
              _ago(2): [415, 1],
            },
          },
        });
      final s = _dayStore(file);
      await s.warmFromDisk(currentEmail: 'me@tabs.app');
      expect(s.peek(SnapshotMetric.sleepHours, _ago(1)), isNull);
      expect(s.peek(SnapshotMetric.sleepHours, _ago(2))!.value, 415);
    });

    test(
      'owner-bound: another account\'s week is dropped, never served',
      () async {
        final file = _File();
        final a = _dayStore(file);
        await a.warmFromDisk(currentEmail: 'a@tabs.app');
        a.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 420);
        await a.pendingWrites;

        final cold = _dayStore(file);
        await cold.warmFromDisk(currentEmail: 'b@tabs.app');
        expect(cold.peek(SnapshotMetric.sleepHours, _ago(1)), isNull);
        await cold.pendingWrites;
        expect(file.content, isNull);

        a.finalizeDay(SnapshotMetric.sleepHours, _ago(2), 430);
        await a.clearIfOwnerMismatch('b@tabs.app');
        expect(a.peek(SnapshotMetric.sleepHours, _ago(2)), isNull);
        expect(a.ownerEmail, 'b@tabs.app');
      },
    );

    test('clear drops memory and disk', () async {
      final file = _File();
      final s = _dayStore(file);
      await s.warmFromDisk(currentEmail: 'me@tabs.app');
      s.finalizeDay(SnapshotMetric.sleepHours, _ago(1), 420);
      await s.pendingWrites;
      await s.clear();
      expect(s.peek(SnapshotMetric.sleepHours, _ago(1)), isNull);
      expect(file.content, isNull);
    });
  });

  group('repository — store-first load', () {
    test('finalized days paint with NO Health Connect call; today is read '
        'live through the pill\'s own read', () async {
      final r = _rig();
      _finalizePast(r.store);

      // The paint source: synchronous, store only.
      final peek = r.repo.peekSnapshot(SnapshotMetric.sleepHours)!;
      expect(r.hc.sleepDayReads + r.hc.sleepRangeReads, 0);
      expect(peek.points.take(6).every((p) => p.value == 7.0), isTrue);
      expect(peek.points.last.value, isNull);

      final data = await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      expect(r.hc.sleepDayReads, 1, reason: 'today, live');
      expect(
        r.hc.sleepRangeReads,
        0,
        reason: 'every past day is final — never re-read',
      );
      expect(r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours), isNull);
      expect(data.points.last.value, _lastNight / 60.0);
      expect(
        r.store.peek(SnapshotMetric.sleepHours, _ago(0))!.finalized,
        isFalse,
        reason: 'today stays live',
      );
    });

    test('a missing day backfills in the background without blocking '
        'the load; the clean read finalizes it', () async {
      final r = _rig();
      final hang = Completer<_SleepOutcome>();
      r.hc.staged.add(hang.future);

      // The load completes while the backfill's range read hangs.
      final data = await r.repo
          .loadSnapshot(SnapshotMetric.sleepHours)
          .timeout(const Duration(seconds: 5));
      expect(data.points.last.value, _lastNight / 60.0);
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(3)), isFalse);
      final backfill = r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours);
      expect(backfill, isNotNull);

      var notified = 0;
      r.store.addListener(() => notified++);
      hang.complete(_clean({_ago(3): 400, _ago(1): 455}));
      await backfill;
      expect(r.store.peek(SnapshotMetric.sleepHours, _ago(3))!.value, 400);
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(3)), isTrue);
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(1)), isTrue);
      expect(notified, greaterThan(0));
      // Days the clean read had nothing for stay missing.
      expect(r.store.peek(SnapshotMetric.sleepHours, _ago(2)), isNull);
    });

    test('a 0 or failed read is never persisted as a day\'s value', () async {
      final file = _File();
      final r = _rig(store: _dayStore(file));
      r.hc.todaySleep = 0; // a biometric 0 is a failed read
      r.hc.staged.add(
        Future.value(
          _SleepOutcome(
            value: const <({String date, int mins, int deep})>[],
            errorCode: 'SLEEP_HISTORY_READ_FAILED',
          ),
        ),
      );
      await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      await r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours);
      await r.store.pendingWrites;
      expect(
        r.store.valuesFor(SnapshotMetric.sleepHours, [
          for (var i = 0; i < 7; i++) _ago(i),
        ]),
        isEmpty,
      );
      expect(file.content, isNull);

      // A partial read finalizes nothing either, even with rows.
      r.hc.staged.add(
        Future.value(
          _SleepOutcome(
            value: [(date: _ago(2), mins: 410, deep: 0)],
            partialCode: 'SLEEP_HISTORY_PARTIAL',
          ),
        ),
      );
      await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      await r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours);
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(2)), isFalse);

      // The missing days stay fillable: a later clean read lands.
      r.hc.todaySleep = _lastNight;
      r.hc.staged.add(Future.value(_clean({_ago(2): 410})));
      final data = await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      await r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours);
      expect(data.points.last.value, _lastNight / 60.0);
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(2)), isTrue);
    });

    test('rollover finalizes yesterday, then never re-reads it', () async {
      final r = _rig();
      final now = DateTime.now();
      final yesterday = DateTime(now.year, now.month, now.day - 1, 9);
      // Recorded LIVE yesterday morning (yesterday was "today").
      expect(
        r.store.recordLive(
          SnapshotMetric.sleepHours,
          _ago(1),
          300,
          now: yesterday,
        ),
        isTrue,
      );
      for (var i = 2; i <= 6; i++) {
        r.store.finalizeDay(SnapshotMetric.sleepHours, _ago(i), 420);
      }
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(1)), isFalse);

      // First load after the day ended: yesterday is re-read once.
      r.hc.staged.add(Future.value(_clean({_ago(1): 445})));
      await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      await r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours);
      expect(r.hc.sleepRangeReads, 1);
      expect(
        r.hc.rangeDays.single,
        2,
        reason: 'only the missing span: yesterday (+ today anchor)',
      );
      expect(r.store.isFinal(SnapshotMetric.sleepHours, _ago(1)), isTrue);
      expect(r.store.peek(SnapshotMetric.sleepHours, _ago(1))!.value, 445);

      // Next load: the week is final — no range read at all.
      await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      expect(r.hc.sleepRangeReads, 1);
    });

    test('a finalized day is never recomputed from Health Connect', () async {
      final r = _rig();
      r.store.finalizeDay(SnapshotMetric.sleepHours, _ago(2), 400);
      r.hc.staged.add(
        Future.value(_clean({for (var i = 1; i <= 6; i++) _ago(i): 500})),
      );
      final data = await r.repo.loadSnapshot(SnapshotMetric.sleepHours);
      await r.repo.snapshotBackfillFor(SnapshotMetric.sleepHours);
      expect(r.store.peek(SnapshotMetric.sleepHours, _ago(2))!.value, 400);
      expect(data.points[4].dateStr, _ago(2));
      expect(data.points[4].value, 400 / 60.0);
    });
  });

  group('card — instant paint from the store', () {
    Widget card(HealthRepository repo, {WeeklySnapshotCache? cache}) =>
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: WeeklySnapshotCard(
                loadData: repo.loadSnapshot,
                peekData: repo.peekSnapshot,
                storeChanges: repo.weeklyStore,
                cache: cache ?? WeeklySnapshotCache.testInstance(),
              ),
            ),
          ),
        );

    testWidgets('cold open paints the stored week on the FIRST frame — no '
        'loading state, no Health Connect wait', (tester) async {
      final r = _rig();
      _finalizePast(r.store);
      r.store.recordLive(SnapshotMetric.sleepHours, _ago(0), _lastNight);
      // Today's live read never answers: paint must not wait on it.
      final never = Completer<int?>();
      final hc = _HangingDayHc(never.future);
      final repo = HealthRepository(
        hc: hc,
        backend: _Backend(),
        historySync: _NoopSync(),
        historyQueries: HealthHistoryQueries(hc: hc, store: r.history),
        weeklyStore: r.store,
      );

      await tester.pumpWidget(card(repo));
      expect(find.text('Loading your week...'), findsNothing);
      expect(find.text('Not enough sleep data yet'), findsNothing);
      expect(find.textContaining('7-Day Avg'), findsOneWidget);
      // Drain the bounded live read so no timer outlives the test.
      await tester.pump(HealthRepository.snapshotLiveReadTimeout);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a backfilled day repaints the card when it lands', (
      tester,
    ) async {
      final r = _rig();
      // Only today is known; the past days backfill in the background.
      r.store.recordLive(SnapshotMetric.sleepHours, _ago(0), 360);
      final hang = Completer<_SleepOutcome>();
      r.hc.todaySleep = 360;
      r.hc.staged.add(hang.future);

      await tester.pumpWidget(card(r.repo));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.text('7-Day Avg: ${formatSleepMinutes(360)}'),
        findsOneWidget,
      );

      hang.complete(_clean({_ago(1): 480}));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.text('7-Day Avg: ${formatSleepMinutes(420)}'),
        findsOneWidget,
      );
    });

    testWidgets('an empty store keeps the founder-spec loading flow', (
      tester,
    ) async {
      final r = _rig();
      r.hc.todaySleep = null;
      final hang = Completer<int?>();
      final hc = _HangingDayHc(hang.future);
      final repo = HealthRepository(
        hc: hc,
        backend: _Backend(),
        historySync: _NoopSync(),
        historyQueries: HealthHistoryQueries(hc: hc, store: r.history),
        weeklyStore: r.store,
      );
      await tester.pumpWidget(card(repo));
      await tester.pump();
      expect(find.text('Loading your week...'), findsOneWidget);
      await tester.pump(HealthRepository.snapshotLiveReadTimeout);
      await tester.pump(const Duration(seconds: 1));
      // Genuinely nothing anywhere: the existing string keeps its
      // meaning.
      expect(find.text('Not enough sleep data yet'), findsOneWidget);
    });
  });
}

/// Today's single-day sleep read hangs (a contended bridge); every
/// range read is an empty clean outcome.
class _HangingDayHc extends _Hc {
  _HangingDayHc(this._day);
  final Future<int?> _day;

  @override
  Future<int?> readSleepMinutes(String dateStr) {
    sleepDayReads++;
    return _day;
  }
}
