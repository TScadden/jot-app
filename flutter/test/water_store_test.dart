// Water / Liquid Intake — store, derivation, sync and reminder tests
// (SPEC "Test plan (app)").
import 'dart:async';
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

/// A notification fake whose scheduleOnce can be held open on a gate,
/// to prove rearms never overlap (M9).
class _GatedNotifs implements ReminderNotificationService {
  final List<(int, DateTime, String)> scheduled = [];
  final List<int> cancelled = [];
  int inFlight = 0;
  int maxInFlight = 0;
  Completer<void>? gate;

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
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    final g = gate;
    if (g != null) await g.future;
    inFlight--;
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

    test(
      'M12: a stale pass snapshot does not resurrect a Quick Log delete',
      () async {
        await outbox.stage(
          entry('e1', 'drank a glass of water'),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        expect(store.allEntries, hasLength(1));
        final staleSnapshot = entry('e1', 'drank a glass of water');
        await outbox.cancel('e1', ownerEmail: owner);
        await settle();
        expect(store.allEntries, isEmpty);
        // The in-flight pass finally reaches its write, still holding
        // the pre-delete snapshot: the delete must win.
        await derivation.reconcile([staleSnapshot]);
        expect(store.allEntries, isEmpty);
        // An Undo re-stages the entry: it derives again.
        await outbox.stage(
          entry('e1', 'drank a glass of water'),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        expect(store.allEntries, hasLength(1));
      },
    );

    test(
      'M14: an edit made while tracking is off replays on re-enable',
      () async {
        await outbox.stage(
          entry('e1', 'drank a glass of water'),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        expect(store.totalForDay('2026-12-05'), 250);
        await store.setFeatureOn(false);
        // Edit the drink into a negation while tracking is off.
        await outbox.stage(
          entry('e1', "didn't drink any water"),
          serverKnown: false,
          ownerEmail: owner,
        );
        await settle();
        expect(store.allEntries, hasLength(1)); // not yet replayed
        // The edited entry syncs and leaves the outbox entirely.
        outbox.debugReset();
        await store.setFeatureOn(true);
        await settle();
        // The replay removed the old derived drink.
        expect(store.allEntries, isEmpty);
      },
    );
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

    test(
      'B3: a session-owner change mid-sync aborts before the next batch',
      () async {
        final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
        // 367 dirty days → two batches at the 366-row ceiling.
        for (var i = 0; i < 367; i++) {
          await _add(s, 100, at: DateTime(2025, 1, 1).add(Duration(days: i)));
        }
        expect(s.hasDirtyDays, isTrue);
        var owner = 'a@example.com';
        var pushes = 0;
        final sync = WaterSync(
          store: s,
          sessionOwner: () => owner,
          push: (rows) async {
            pushes++;
            // The account switches while the first batch is in
            // flight (the backend 401-retry hazard).
            owner = 'b@example.com';
            return true;
          },
        );
        expect(await sync.syncNow(), isFalse);
        expect(pushes, 1); // the second batch was never sent
        expect(s.hasDirtyDays, isTrue); // unsent days stay dirty
      },
    );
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

    test(
      'M9: logging a drink cancels the pending reminder synchronously',
      () async {
        final (s, r, n, _) = await setup();
        r.attach();
        addTearDown(r.detach);
        await r.rearm();
        expect(n.scheduled, hasLength(1));
        final cancelsAfterArm = n.cancelled.length;
        // The drink log must issue the cancel NOW — before the
        // debounce timer could possibly run.
        await _add(s, 250);
        expect(n.cancelled.length, greaterThan(cancelsAfterArm));
        expect(n.cancelled.last, WaterReminders.notificationId);
      },
    );

    test('M9: concurrent rearms never overlap scheduleOnce calls', () async {
      final (s, _, _, _) = await setup();
      final n = _GatedNotifs();
      final r = WaterReminders(store: s, notifications: n);
      n.gate = Completer<void>();
      final first = r.rearm();
      // Wait until the first scheduleOnce is actually in flight.
      while (n.inFlight == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final second = r.rearm();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(n.maxInFlight, 1); // the second rearm is still queued
      n.gate!.complete();
      await first;
      await second;
      expect(n.maxInFlight, 1);
      expect(n.scheduled, hasLength(2));
    });

    test(
      'M10: the goal-reached stop latches for the rest of the day (D5)',
      () async {
        final disk = _Disk();
        final clock = _Clock(DateTime(2026, 12, 5, 10));
        final s = await _store(clock, disk: disk);
        await s.setReminder(
          const WaterReminderSettings(
            enabled: true,
            intervalHours: 3,
            windowStartMinutes: 9 * 60,
            windowEndMinutes: 21 * 60,
          ),
        );
        await s.setGoal(500);
        final e = await _add(s, 500);
        final n = _FakeNotifs();
        final r = WaterReminders(store: s, notifications: n);
        expect(await r.rearm(), isNull); // goal reached
        // Deleting the drink drops the total below the goal — the
        // day stays stopped anyway.
        await s.deleteEntry(e.id);
        expect(s.today.goalHit, isFalse);
        expect(await r.rearm(), isNull);
        // Raising the goal does not re-arm either.
        await s.setGoal(5000);
        await _add(s, 250);
        expect(await r.rearm(), isNull);
        // The latch persists across a reload.
        final s2 = await _store(clock, disk: disk);
        expect(s2.goalHitLatched('2026-12-05'), isTrue);
      },
    );

    test('M17: overnight windows (22:00–06:00) arm correctly', () async {
      final (s, r, _, clock) = await setup();
      await s.setReminder(
        const WaterReminderSettings(
          enabled: true,
          intervalHours: 3,
          windowStartMinutes: 22 * 60,
          windowEndMinutes: 6 * 60,
        ),
      );
      // Evening: now + interval lands inside tonight's window.
      clock.now = DateTime(2026, 12, 5, 20);
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 23));
      // Early hours: the 05:00 candidate sits inside quiet hours
      // (founder rule, Dec 6, 2026 — see the quiet-hours group
      // below), so it moves to 07:00, past this window's 06:00
      // close; the next opening is tonight's 22:00 start.
      clock.now = DateTime(2026, 12, 5, 2);
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 22));
      // After last night's window closed: tonight's start is next.
      clock.now = DateTime(2026, 12, 5, 4);
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 22));
    });
  });

  group('quiet hours (founder rule, Dec 6, 2026)', () {
    // No water reminder ever fires in [00:00, 07:00) local,
    // whatever the user's active window says. A candidate inside
    // the quiet window moves to 07:00 the same morning and then
    // flows through the active-window clamps unchanged
    // (build-water-reminder-quiet-hours/ACCEPTANCE.md §3).
    Future<(WaterStore, WaterReminders, _FakeNotifs, _Clock)> setupQ({
      required int startMinutes,
      required int endMinutes,
    }) async {
      final clock = _Clock(DateTime(2026, 12, 5, 10));
      final s = await _store(clock);
      await s.setReminder(
        WaterReminderSettings(
          enabled: true,
          intervalHours: 3,
          windowStartMinutes: startMinutes,
          windowEndMinutes: endMinutes,
        ),
      );
      final n = _FakeNotifs();
      return (s, WaterReminders(store: s, notifications: n), n, clock);
    }

    test('23:59 still fires at 23:59', () async {
      final (s, r, _, clock) = await setupQ(
        startMinutes: 0,
        endMinutes: 23 * 60 + 59,
      );
      clock.now = DateTime(2026, 12, 5, 20, 59);
      await _add(s, 250, at: DateTime(2026, 12, 5, 20, 59));
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 23, 59));
    });

    test('a 00:00 candidate arms nothing (overnight window)', () async {
      final (s, r, _, clock) = await setupQ(
        startMinutes: 22 * 60,
        endMinutes: 6 * 60,
      );
      clock.now = DateTime(2026, 12, 5, 21);
      await _add(s, 250, at: DateTime(2026, 12, 5, 21));
      // Drink + 3 h is 00:00 — inside quiet hours. The 07:00
      // resume point falls after this window's 06:00 close, so
      // nothing arms (the standing past-window-end rule).
      expect(r.nextFireAt(clock.now), isNull);
    });

    test('a 03:30 candidate moves to 07:00', () async {
      final (s, r, _, clock) = await setupQ(
        startMinutes: 0,
        endMinutes: 23 * 60 + 59,
      );
      clock.now = DateTime(2026, 12, 5, 1);
      await _add(s, 250, at: DateTime(2026, 12, 5, 0, 30));
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 7));
    });

    test('a 06:59 candidate moves to 07:00', () async {
      final (s, r, _, clock) = await setupQ(
        startMinutes: 0,
        endMinutes: 23 * 60 + 59,
      );
      clock.now = DateTime(2026, 12, 5, 4);
      await _add(s, 250, at: DateTime(2026, 12, 5, 3, 59));
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 7));
    });

    test('07:00 fires at 07:00', () async {
      final (s, r, _, clock) = await setupQ(
        startMinutes: 0,
        endMinutes: 23 * 60 + 59,
      );
      clock.now = DateTime(2026, 12, 5, 4);
      await _add(s, 250, at: DateTime(2026, 12, 5, 4));
      expect(r.nextFireAt(clock.now), DateTime(2026, 12, 5, 7));
    });

    test('a re-sync inside the window schedules nothing inside it', () async {
      final (s, r, n, clock) = await setupQ(
        startMinutes: 0,
        endMinutes: 23 * 60 + 59,
      );
      clock.now = DateTime(2026, 12, 5, 3, 30);
      await _add(s, 250, at: DateTime(2026, 12, 5, 0, 30));
      final fire = await r.rearm();
      expect(fire, DateTime(2026, 12, 5, 7));
      expect(n.scheduled, hasLength(1));
      expect(n.scheduled.single.$2, DateTime(2026, 12, 5, 7));
    });

    test('a pre-change pending arm inside the window is replaced', () async {
      final (s, r, n, clock) = await setupQ(
        startMinutes: 0,
        endMinutes: 23 * 60 + 59,
      );
      clock.now = DateTime(2026, 12, 5, 1);
      await _add(s, 250, at: DateTime(2026, 12, 5, 0, 30));
      // The arm the OLD build would have left pending for 03:30.
      n.scheduled.add((
        WaterReminders.notificationId,
        DateTime(2026, 12, 5, 3, 30),
        'seeded by the pre-change build',
      ));
      final fire = await r.rearm();
      expect(fire, DateTime(2026, 12, 5, 7));
      expect(n.cancelled, contains(WaterReminders.notificationId));
      expect(n.scheduled.last.$2, DateTime(2026, 12, 5, 7));
    });
  });

  group('Dex fix round — store / derivation blockers', () {
    test(
      'B2 (store): replaceDerived refuses a write stamped with a stale owner',
      () async {
        final s = await _store(
          _Clock(DateTime(2026, 12, 5, 10)),
          owner: 'a@example.com',
        );
        const glass = WaterParseResult(
          amountMl: 250,
          amountSource: AmountSource.serving,
          drinkType: DrinkType.water,
        );
        await s.replaceDerived(
          logEntryId: 'e1',
          fingerprint: 'f1',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: glass,
          expectedOwner: 'a@example.com',
        );
        expect(s.allEntries, hasLength(1));
        // Account B signs in; the store is rebound.
        await s.clearIfOwnerMismatch('b@example.com');
        // A stale pass still stamping account A is refused.
        await s.replaceDerived(
          logEntryId: 'e2',
          fingerprint: 'f2',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: glass,
          expectedOwner: 'a@example.com',
        );
        expect(s.allEntries, isEmpty);
        // A write stamped with the CURRENT owner lands.
        await s.replaceDerived(
          logEntryId: 'e2',
          fingerprint: 'f2',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: glass,
          expectedOwner: 'b@example.com',
        );
        expect(s.allEntries, hasLength(1));
      },
    );

    test(
      'B2 (derivation): a mid-pass account switch aborts the pass',
      () async {
        final disk = _Disk();
        late WaterStore s;
        var flipped = false;
        Future<void> write(String k, String v) async {
          disk.data[k] = v;
          if (!flipped) {
            flipped = true;
            // Account B signs in while the pass is writing entry 1.
            await s.clearIfOwnerMismatch('b@example.com');
          }
        }

        s = WaterStore.testInstance(
          clock: () => DateTime(2026, 12, 5, 10),
          dayKeyOf: tabsDayFormat,
        );
        s.debugSetStore(read: disk.read, write: write, delete: disk.delete);
        await s.warmFromDisk(currentEmail: 'a@example.com');
        final outbox = LogEntryOutbox.instance;
        outbox.debugReset();
        addTearDown(outbox.debugReset);
        final derivation = WaterDerivation(store: s, outbox: outbox);
        QuickLogEntry entry(String id) => QuickLogEntry(
          id: id,
          categoryId: 'c1',
          body: 'drank a glass of water',
          chips: '',
          manualText: 'drank a glass of water',
          timestamp: DateTime(2026, 12, 5, 9).millisecondsSinceEpoch,
        );
        await derivation.reconcile([entry('e1'), entry('e2')]);
        expect(s.ownerEmail, 'b@example.com');
        // Nothing of account A's remains, and e2 was never written
        // into account B's store.
        expect(s.allEntries, isEmpty);
      },
    );

    test(
      'M13: Undo after a re-derive replaces the replacement (no double-count)',
      () async {
        final s = await _store(_Clock(DateTime(2026, 12, 5, 10)));
        const r1 = WaterParseResult(
          amountMl: 250,
          amountSource: AmountSource.serving,
          drinkType: DrinkType.water,
        );
        await s.replaceDerived(
          logEntryId: 'e1',
          fingerprint: 'f1',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: r1,
        );
        final original = s.allEntries.single;
        final removed = await s.deleteEntry(original.id);
        // The log entry is edited; reconcile derives a replacement
        // with a new id for the same log entry.
        await s.replaceDerived(
          logEntryId: 'e1',
          fingerprint: 'f2',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: const WaterParseResult(
            amountMl: 500,
            amountSource: AmountSource.serving,
            drinkType: DrinkType.water,
          ),
        );
        expect(s.allEntries, hasLength(1));
        // Undo restores the deleted drink INSTEAD OF the replacement.
        await s.restoreEntry(removed!);
        expect(s.allEntries, hasLength(1));
        expect(s.allEntries.single.id, original.id);
        expect(s.today.totalMl, 250);
      },
    );

    test(
      'M15: replaceDerived preserves the stored Tabs day on a text edit (D9)',
      () async {
        final disk = _Disk();
        var dayShift = 0;
        final s = WaterStore.testInstance(
          clock: () => DateTime(2026, 12, 5, 10),
          dayKeyOf: (t) => tabsDayFormat(t.subtract(Duration(days: dayShift))),
        );
        s.debugSetStore(
          read: disk.read,
          write: disk.write,
          delete: disk.delete,
        );
        await s.warmFromDisk(currentEmail: 'me@example.com');
        const r1 = WaterParseResult(
          amountMl: 250,
          amountSource: AmountSource.serving,
          drinkType: DrinkType.water,
        );
        await s.replaceDerived(
          logEntryId: 'e1',
          fingerprint: 'f1',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: r1,
        );
        expect(s.allEntries.single.tabsDay, '2026-12-05');
        // The boundary rule moves: the same instant would now bucket
        // to the previous day. A text edit must NOT move the drink.
        dayShift = 1;
        await s.replaceDerived(
          logEntryId: 'e1',
          fingerprint: 'f2',
          loggedAt: DateTime(2026, 12, 5, 9),
          result: const WaterParseResult(
            amountMl: 500,
            amountSource: AmountSource.stated,
            drinkType: DrinkType.water,
          ),
        );
        expect(s.allEntries.single.tabsDay, '2026-12-05');
        expect(s.totalForDay('2026-12-05'), 500);
        expect(s.totalForDay('2026-12-04'), 0);
      },
    );
  });
}
