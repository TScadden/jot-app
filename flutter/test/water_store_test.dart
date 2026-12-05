// Water / Liquid Intake — store, derivation, sync and reminder tests
// (SPEC "Test plan (app)").
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/water_derivation.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_parse.dart';
import 'package:tabs_lab/src/data/water_reminders.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/water_sync.dart';

class _Clock {
  DateTime now;
  _Clock(this.now);
  DateTime call() => now;
}

/// In-memory storage shared by a store under test.
class _Disk {
  final Map<String, String> data = {};
  Future<String?> read(String k) async => data[k];
  Future<void> write(String k, String v) async => data[k] = v;
  Future<void> delete(String k) async => data.remove(k);
}

Future<WaterStore> _store(_Clock clock, {_Disk? disk, String? owner}) async {
  final d = disk ?? _Disk();
  final s = WaterStore.testInstance(clock: clock.call, dayKeyOf: tabsDayFormat);
  s.debugSetStore(read: d.read, write: d.write, delete: d.delete);
  await s.warmFromDisk(currentEmail: owner ?? 'me@example.com');
  return s;
}

Future<WaterEntry> _add(
  WaterStore s,
  int ml, {
  DrinkType type = DrinkType.water,
  AmountSource src = AmountSource.stated,
  DateTime? at,
}) => s.addEntry(
  amountMl: ml,
  drinkType: type,
  amountSource: src,
  route: RouteSource.waterScreen,
  at: at,
);

class _FakeNotifs implements ReminderNotificationService {
  final List<(int, DateTime, String)> scheduled = [];
  final List<int> cancelled = [];
  Object? throwOnSchedule;

  @override
  Future<void> scheduleOnce({
    required int id,
    required String title,
    required String body,
    required String channelId,
    required String channelName,
    required DateTime when,
    required bool highImportance,
  }) async {
    if (throwOnSchedule != null) throw throwOnSchedule!;
    scheduled.add((id, when, body));
  }

  @override
  Future<void> cancel(int id) async => cancelled.add(id);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('totals derivation (D9: summed, never stored)', () {
    test('total sums entries per stored Tabs day; IV excluded (D6)', () async {
      final clock = _Clock(DateTime(2026, 12, 5, 10));
      final s = await _store(clock);
      await _add(s, 250);
      await _add(s, 500, type: DrinkType.coffeeTea);
      await _add(s, 1000, type: DrinkType.ivFluids);
      await _add(s, 300, at: DateTime(2026, 12, 4, 20));
      expect(s.totalForDay('2026-12-05'), 750);
      expect(s.totalForDay('2026-12-04'), 300);
      final t = s.dayTotal('2026-12-05');
      expect(t.entryCount, 2);
      expect(s.entriesForDay('2026-12-05'), hasLength(3)); // IV recorded
    });

    test(
      'edit and delete recompute the day immediately (fill can drop)',
      () async {
        final clock = _Clock(DateTime(2026, 12, 5, 10));
        final s = await _store(clock);
        await s.setGoal(1000);
        final a = await _add(s, 600);
        await _add(s, 600);
        expect(s.today.goalHit, isTrue);
        expect(s.today.fillFraction, 1.0);
        await s.updateEntry(a.id, amountMl: 100);
        expect(s.today.totalMl, 700);
        expect(s.today.goalHit, isFalse);
        expect(s.today.fillFraction, closeTo(0.7, 1e-9));
        final removed = await s.deleteEntry(a.id);
        expect(s.today.totalMl, 600);
        await s.restoreEntry(removed!);
        expect(s.today.totalMl, 700);
      },
    );

    test('a user-edited amount becomes stated (D1)', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      final e = await _add(s, 250, src: AmountSource.assumed);
      expect(s.today.assumedCount, 1);
      final u = await s.updateEntry(e.id, amountMl: 400);
      expect(u!.amountSource, AmountSource.stated);
      expect(s.today.assumedCount, 0);
      // A type-only edit keeps the source.
      final e2 = await _add(s, 250, src: AmountSource.assumed);
      final u2 = await s.updateEntry(e2.id, drinkType: DrinkType.milk);
      expect(u2!.amountSource, AmountSource.assumed);
    });

    test('backfill lands on its own Tabs day', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      final e = await _add(s, 250, at: DateTime(2026, 12, 1, 9));
      expect(e.tabsDay, '2026-12-01');
      expect(s.totalForDay('2026-12-01'), 250);
      expect(s.today.totalMl, 0);
    });

    test(
      'entries keep the Tabs day stored at write (never re-bucketed)',
      () async {
        final disk = _Disk();
        final clock = _Clock(DateTime(2026, 12, 5, 10));
        final s = await _store(clock, disk: disk);
        await _add(s, 250, at: DateTime(2026, 12, 5, 2)); // stored 12-05
        // A later reload whose day rule would bucket 02:00 to 12-04
        // (legacy 04:00) still reads the stored day.
        final s2 = WaterStore.testInstance(
          clock: clock.call,
          dayKeyOf: (t) => tabsDayFormat(t.subtract(const Duration(hours: 4))),
        );
        s2.debugSetStore(
          read: disk.read,
          write: disk.write,
          delete: disk.delete,
        );
        await s2.warmFromDisk(currentEmail: 'me@example.com');
        expect(s2.totalForDay('2026-12-05'), 250);
        expect(s2.totalForDay('2026-12-04'), 0);
      },
    );

    test('add rejects out-of-range amounts', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      expect(() => _add(s, 0), throwsArgumentError);
      expect(() => _add(s, 5001), throwsArgumentError);
    });
  });

  group('goal snapshots (D9)', () {
    test(
      'a goal change applies from today forward; history unchanged',
      () async {
        final clock = _Clock(DateTime(2026, 12, 1, 10));
        final s = await _store(clock);
        await s.setGoal(2000);
        await _add(s, 500);
        clock.now = DateTime(2026, 12, 3, 10);
        expect(s.goalForDay('2026-12-02'), 2000); // carried forward
        await s.setGoal(3000);
        expect(s.goalForDay('2026-12-01'), 2000);
        expect(s.goalForDay('2026-12-02'), 2000);
        expect(s.goalForDay('2026-12-03'), 3000);
        expect(s.goalForDay('2026-12-09'), 3000);
        expect(s.goalForDay('2026-11-30'), isNull); // before any goal
        expect(s.dayTotal('2026-12-01').percentOfGoal, 25);
      },
    );

    test(
      'clearing the goal is a snapshot too (history keeps its goal)',
      () async {
        final clock = _Clock(DateTime(2026, 12, 1, 10));
        final s = await _store(clock);
        await s.setGoal(2000);
        clock.now = DateTime(2026, 12, 2, 10);
        await s.setGoal(null);
        expect(s.goalForDay('2026-12-01'), 2000);
        expect(s.todayGoal, isNull);
        expect(s.today.fillFraction, 0);
        expect(s.today.percentOfGoal, isNull);
      },
    );

    test('goal snapshot persists and reloads', () async {
      final disk = _Disk();
      final clock = _Clock(DateTime(2026, 12, 1, 10));
      final s = await _store(clock, disk: disk);
      await s.setGoal(1800);
      final s2 = await _store(clock, disk: disk);
      expect(s2.todayGoal, 1800);
    });

    test('setGoal rejects zero / over ceiling', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 1, 10)));
      expect(() => s.setGoal(0), throwsArgumentError);
      expect(() => s.setGoal(kMaxGoalMl + 1), throwsArgumentError);
    });
  });

  group('history', () {
    test('history(n) runs oldest → today with each day\'s goal', () async {
      final clock = _Clock(DateTime(2026, 12, 5, 10));
      final s = await _store(clock);
      await _add(s, 400, at: DateTime(2026, 12, 3, 9));
      await s.setGoal(2000);
      final h = s.history(7);
      expect(h.map((d) => d.dayKey).toList(), [
        '2026-11-29',
        '2026-11-30',
        '2026-12-01',
        '2026-12-02',
        '2026-12-03',
        '2026-12-04',
        '2026-12-05',
      ]);
      expect(h[4].totalMl, 400);
      expect(h[4].goalMl, isNull);
      expect(h[6].goalMl, 2000);
    });

    test('history keys stay consecutive across the DST fall-back', () async {
      // America/Denver falls back on Nov 1, 2026.
      final s = await _store(_Clock(DateTime(2026, 11, 3, 10)));
      final keys = s.history(5).map((d) => d.dayKey).toList();
      expect(keys, [
        '2026-10-30',
        '2026-10-31',
        '2026-11-01',
        '2026-11-02',
        '2026-11-03',
      ]);
    });
  });

  group('unit display rounding (D8: ml canonical)', () {
    test('formatVolume', () {
      expect(formatVolume(750, WaterUnit.ml), '750 ml');
      expect(formatVolume(1000, WaterUnit.ml), '1.0 L');
      expect(formatVolume(1249, WaterUnit.ml), '1.2 L');
      expect(formatVolume(1250, WaterUnit.ml), '1.3 L');
      expect(formatVolume(2000, WaterUnit.ml), '2.0 L');
      expect(formatVolume(473, WaterUnit.oz), '16 fl oz');
      expect(formatVolume(250, WaterUnit.oz), '8 fl oz');
    });
    test('input conversion round-trips through ml', () {
      expect(fromInputUnit(16, WaterUnit.oz), 473);
      expect(toInputUnit(473, WaterUnit.oz), 16);
      expect(fromInputUnit(750, WaterUnit.ml), 750);
    });
    test('changing the display unit never rewrites stored ml', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      await _add(s, 333);
      await s.setDisplayUnit(WaterUnit.oz);
      expect(s.today.totalMl, 333);
    });
    test('default unit from locale', () {
      expect(defaultUnitForLocale('US'), WaterUnit.oz);
      expect(defaultUnitForLocale('GB'), WaterUnit.ml);
      expect(defaultUnitForLocale(''), WaterUnit.ml);
    });
  });

  group('feature off (D12)', () {
    test(
      'off keeps data; the switch is read through the marker decision',
      () async {
        final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
        await _add(s, 250);
        await s.setFeatureOn(false);
        expect(s.featureEnabled, isFalse);
        expect(s.today.totalMl, 250);
        expect(WaterFeatureGate.lastDecision?.marker, 'water_intake_v1');
        expect(
          WaterFeatureGate.lastDecision.toString(),
          contains('water_intake_v1'),
        );
        await s.setFeatureOn(true);
        expect(s.featureEnabled, isTrue);
      },
    );
  });

  group('owner binding (sibling-store contract)', () {
    test(
      'a different account drops the blob; the same account keeps it',
      () async {
        final disk = _Disk();
        final clock = _Clock(DateTime(2026, 12, 5, 10));
        final a = await _store(clock, disk: disk, owner: 'a@example.com');
        await _add(a, 250);
        final same = await _store(clock, disk: disk, owner: 'A@example.com');
        expect(same.today.totalMl, 250);
        final other = await _store(clock, disk: disk, owner: 'b@example.com');
        expect(other.today.totalMl, 0);
        expect(disk.data.containsKey(WaterStore.storageKey), isFalse);
      },
    );

    test('clearIfOwnerMismatch wipes memory for a new account', () async {
      final s = await _store(
        _Clock(DateTime(2026, 12, 5, 10)),
        owner: 'a@example.com',
      );
      await _add(s, 250);
      expect(await s.clearIfOwnerMismatch('a@example.com'), isFalse);
      expect(await s.clearIfOwnerMismatch('b@example.com'), isTrue);
      expect(s.today.totalMl, 0);
      expect(s.ownerEmail, 'b@example.com');
    });

    test('a corrupt blob warms empty', () async {
      final disk = _Disk()..data[WaterStore.storageKey] = '{not json';
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)), disk: disk);
      expect(s.isWarmed, isTrue);
      expect(s.allEntries, isEmpty);
    });

    test('a failed read stays unwarmed and never clobbers disk', () async {
      final disk = _Disk()..data[WaterStore.storageKey] = '{"v":1}';
      final s = WaterStore.testInstance(
        clock: () => DateTime(2026, 12, 5, 10),
        dayKeyOf: tabsDayFormat,
      );
      s.debugSetStore(
        read: (_) async => throw Exception('channel'),
        write: disk.write,
        delete: disk.delete,
      );
      await s.warmFromDisk(currentEmail: 'a@example.com');
      expect(s.isWarmed, isFalse);
      expect(disk.data[WaterStore.storageKey], '{"v":1}');
    });
  });

  group('derivation (Quick Log → derived drinks) against the outbox', () {
    late _Disk outboxDisk;
    late WaterStore store;
    late WaterDerivation derivation;
    final outbox = LogEntryOutbox.instance;
    const owner = 'me@example.com';

    QuickLogEntry entry(String id, String text, {int? ts}) => QuickLogEntry(
      id: id,
      categoryId: 'c1',
      body: text,
      chips: '',
      manualText: text,
      timestamp: ts ?? DateTime(2026, 12, 5, 9).millisecondsSinceEpoch,
    );

    setUp(() async {
      outboxDisk = _Disk();
      outbox.debugReset();
      outbox.debugSetStore(
        read: outboxDisk.read,
        write: outboxDisk.write,
        delete: outboxDisk.delete,
      );
      store = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      derivation = WaterDerivation(store: store, outbox: outbox)..attach();
    });

    tearDown(() {
      derivation.detach();
      outbox.debugReset();
    });

    Future<void> settle() async {
      await Future<void>.delayed(Duration.zero);
      await derivation.reconcileNow();
    }

    test('create: "drank a glass of water" derives a serving glass', () async {
      expect(
        await outbox.stage(
          entry('e1', 'drank a glass of water'),
          serverKnown: false,
          ownerEmail: owner,
        ),
        isTrue,
      );
      await settle();
      final drinks = store.entriesForDay('2026-12-05');
      expect(drinks, hasLength(1));
      expect(drinks.single.amountMl, 250);
      expect(drinks.single.amountSource, AmountSource.serving);
      expect(drinks.single.sourceRoute, RouteSource.logParse);
      expect(drinks.single.logEntryId, 'e1');
      // The log entry itself is never modified.
      expect(outbox.recordFor('e1')!.entry.body, 'drank a glass of water');
    });

    test('negation derives nothing', () async {
      await outbox.stage(
        entry('e1', "didn't drink any water"),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      expect(store.allEntries, isEmpty);
    });

    test('edit re-derives (replace, not add)', () async {
      await outbox.stage(
        entry('e1', 'drank a glass of water'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      await outbox.stage(
        entry('e1', 'drank 750 ml of water'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      final drinks = store.allEntries;
      expect(drinks, hasLength(1));
      expect(drinks.single.amountMl, 750);
      expect(drinks.single.amountSource, AmountSource.stated);
      // Edited to no longer mention a drink → removed.
      await outbox.stage(
        entry('e1', 'slept badly'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      expect(store.allEntries, isEmpty);
    });

    test('delete (outbox cancel) removes the derived drink', () async {
      await outbox.stage(
        entry('e1', 'had a glass of water'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      expect(store.allEntries, hasLength(1));
      expect(await outbox.cancel('e1', ownerEmail: owner), isNotNull);
      await settle();
      expect(store.allEntries, isEmpty);
    });

    test(
      'server delete (TabsBackend.deleteLogEntry signal) removes it',
      () async {
        await outbox.stage(
          entry('e1', 'had a glass of water'),
          serverKnown: true,
          ownerEmail: owner,
        );
        await settle();
        // The push confirmed (entry left the outbox); later the user
        // deletes the server row from History/Home.
        outbox.debugReset();
        await settle();
        expect(store.allEntries, hasLength(1));
        LogEntryOutbox.reportDeleted('e1');
        await settle();
        expect(store.allEntries, isEmpty);
      },
    );

    test('an entry leaving the outbox WITHOUT a delete (a confirmed push) '
        'keeps its drink', () async {
      await outbox.stage(
        entry('e1', 'had a glass of water'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      outbox.debugReset(); // records gone, no deletion signal
      await settle();
      expect(store.allEntries, hasLength(1));
    });

    test('a user edit of a derived amount survives re-notification', () async {
      await outbox.stage(
        entry('e1', 'drank water'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      final d = store.allEntries.single;
      expect(d.amountSource, AmountSource.assumed);
      await store.updateEntry(d.id, amountMl: 400);
      // Another entry staged → outbox notifies → reconcile pass.
      await outbox.stage(
        entry('e2', 'slept fine'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      expect(store.allEntries.single.amountMl, 400);
    });

    test(
      'a derived drink deleted in the Water screen is not resurrected',
      () async {
        await outbox.stage(
          entry('e1', 'drank water'),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        await store.deleteEntry(store.allEntries.single.id);
        await outbox.stage(
          entry('e2', 'slept fine'),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        expect(store.allEntries, isEmpty);
        // …but editing the log entry re-derives.
        await outbox.stage(
          entry('e1', 'drank 2 glasses of water'),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        expect(store.allEntries.single.amountMl, 500);
      },
    );

    test('backfilled log entry derives onto its own day', () async {
      await outbox.stage(
        entry(
          'e1',
          'had a glass of water',
          ts: DateTime(2026, 12, 2, 15).millisecondsSinceEpoch,
        ),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      expect(store.totalForDay('2026-12-02'), 250);
    });

    test('feature off → nothing derived', () async {
      await store.setFeatureOn(false);
      await outbox.stage(
        entry('e1', 'had a glass of water'),
        serverKnown: false,
        ownerEmail: owner,
      );
      await settle();
      expect(store.allEntries, isEmpty);
    });

    test(
      'Intake-card entries derive from their payload, never the JSON',
      () async {
        final intake = QuickLogEntry(
          id: 'i1',
          categoryId: 'hyd',
          body: 'Water · 16 fl oz',
          chips: jsonEncode(['Intake']),
          manualText: jsonEncode({'v': 1, 'kind': 'Water', 'fluidMl': 473}),
          timestamp: DateTime(2026, 12, 5, 9).millisecondsSinceEpoch,
        );
        final salt = QuickLogEntry(
          id: 'i2',
          categoryId: 'hyd',
          body: 'Salt · 1 g',
          chips: jsonEncode(['Intake']),
          manualText: jsonEncode({'v': 1, 'kind': 'Salt', 'saltMg': 1000}),
          timestamp: DateTime(2026, 12, 5, 9).millisecondsSinceEpoch,
        );
        expect(
          deriveDrink(intake, const WaterServings()),
          const WaterParseResult(
            amountMl: 473,
            amountSource: AmountSource.stated,
            drinkType: DrinkType.water,
          ),
        );
        expect(deriveDrink(salt, const WaterServings()), isNull);
      },
    );

    test('fingerprint changes with the text, not with re-reads', () {
      final a = entry('e1', 'drank water');
      expect(
        logEntryFingerprint(a),
        logEntryFingerprint(entry('e1', 'drank water')),
      );
      expect(
        logEntryFingerprint(a),
        isNot(logEntryFingerprint(entry('e1', 'drank tea'))),
      );
    });
  });

  group('sync (dirty days → POST rows)', () {
    test('pushes summed rows for changed days, then clears them', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      await s.setGoal(1000);
      await _add(s, 600, src: AmountSource.assumed);
      await _add(s, 600);
      await _add(s, 200, at: DateTime(2026, 12, 4, 9));
      final pushed = <List<Map<String, dynamic>>>[];
      final sync = WaterSync(
        store: s,
        push: (rows) async {
          pushed.add(rows);
          return true;
        },
      );
      expect(await sync.syncNow(), isTrue);
      expect(pushed, hasLength(1));
      final rows = {for (final r in pushed.single) r['day_key']: r};
      expect(rows['2026-12-05'], {
        'day_key': '2026-12-05',
        'total_ml': 1200,
        'goal_ml': 1000,
        'goal_hit': true,
        'entry_count': 2,
        'assumed_count': 1,
        'assumed_ml': 600,
      });
      expect(rows['2026-12-04']!['goal_ml'], isNull);
      expect(rows['2026-12-04']!['goal_hit'], isFalse);
      expect(s.hasDirtyDays, isFalse);
    });

    test('a failed push keeps the days dirty for retry', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      await _add(s, 250);
      final sync = WaterSync(store: s, push: (_) async => false);
      expect(await sync.syncNow(), isFalse);
      expect(s.hasDirtyDays, isTrue);
      final sync2 = WaterSync(store: s, push: (_) async => throw Exception());
      expect(await sync2.syncNow(), isFalse);
      expect(s.hasDirtyDays, isTrue);
    });

    test('a day changed mid-push stays dirty', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      await _add(s, 250);
      final sync = WaterSync(
        store: s,
        push: (rows) async {
          await _add(s, 100); // lands during the push
          return true;
        },
      );
      await sync.syncNow();
      expect(s.hasDirtyDays, isTrue);
    });

    test('feature off pushes nothing', () async {
      final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
      await _add(s, 250);
      await s.setFeatureOn(false);
      var calls = 0;
      final sync = WaterSync(
        store: s,
        push: (_) async {
          calls++;
          return true;
        },
      );
      await sync.syncNow();
      expect(calls, 0);
    });
  });

  group('reminders (D5)', () {
    Future<(WaterStore, WaterReminders, _FakeNotifs, _Clock)> setup({
      bool enabled = true,
    }) async {
      final clock = _Clock(DateTime(2026, 12, 5, 10));
      final s = await _store(clock);
      await s.setReminder(
        WaterReminderSettings(
          enabled: enabled,
          intervalHours: 3,
          windowStartMinutes: 9 * 60,
          windowEndMinutes: 21 * 60,
        ),
      );
      final n = _FakeNotifs();
      return (s, WaterReminders(store: s, notifications: n), n, clock);
    }

    test('off by default: nothing is armed', () async {
      final clock = _Clock(DateTime(2026, 12, 5, 10));
      final s = await _store(clock);
      final n = _FakeNotifs();
      expect(await WaterReminders(store: s, notifications: n).rearm(), isNull);
      expect(n.scheduled, isEmpty);
    });

    test('arms at last drink + interval with plain-fact copy', () async {
      final (s, r, n, clock) = await setup();
      await _add(s, 250, at: DateTime(2026, 12, 5, 9, 30));
      final fire = await r.rearm();
      expect(fire, DateTime(2026, 12, 5, 12, 30));
      expect(n.scheduled.single.$1, WaterReminders.notificationId);
      expect(n.scheduled.single.$3, 'No drinks logged in the last 3 hours.');
    });

    test(
      'nothing logged yet → counts from now; clamps into the window',
      () async {
        final (_, r, _, clock) = await setup();
        clock.now = DateTime(2026, 12, 5, 5);
        expect(await r.rearm(), DateTime(2026, 12, 5, 9)); // window start
        clock.now = DateTime(2026, 12, 5, 19);
        expect(await r.rearm(), isNull); // 22:00 is past the window end
      },
    );

    test('stops for the day once the goal is reached', () async {
      final (s, r, n, _) = await setup();
      await s.setGoal(500);
      await _add(s, 500);
      expect(await r.rearm(), isNull);
    });

    test('a re-arm cancels the pending one first', () async {
      final (s, r, n, _) = await setup();
      await r.rearm();
      await _add(s, 250);
      await r.rearm();
      expect(n.cancelled, contains(WaterReminders.notificationId));
    });

    test('at most 4 per day', () async {
      final (s, r, n, clock) = await setup();
      await s.setReminder(
        const WaterReminderSettings(
          enabled: true,
          intervalHours: 2,
          windowStartMinutes: 6 * 60,
          windowEndMinutes: 23 * 60,
        ),
      );
      // Each reminder fires (clock passes it) before the next arm:
      // 12:00, 14:01, 16:02, 18:03 — the fifth (20:04) is capped.
      for (var i = 0; i < 6; i++) {
        final fire = await r.rearm();
        if (fire == null) break;
        clock.now = fire.add(const Duration(minutes: 1));
      }
      expect(n.scheduled, hasLength(4));
    });

    test('feature off → nothing armed', () async {
      final (s, r, n, _) = await setup();
      await s.setFeatureOn(false);
      expect(await r.rearm(), isNull);
    });

    test(
      'a scheduling failure propagates its code (for a visible error)',
      () async {
        final (_, r, n, _) = await setup();
        n.throwOnSchedule = const NotificationServiceException(
          'SCHEDULE_FAILED',
        );
        expect(r.rearm(), throwsA(isA<NotificationServiceException>()));
      },
    );
  });
}
