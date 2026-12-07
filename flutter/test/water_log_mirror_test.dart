// Water log mirror tests (build-water-log-mirror ACCEPTANCE.md).
//
// The named regression: log water on the Water screen → totals
// move exactly once → the mirrored log entry exists → re-running
// derivation changes nothing.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_day.dart';
import 'package:tabs_lab/src/data/water_derivation.dart';
import 'package:tabs_lab/src/data/water_log_mirror.dart';
import 'package:tabs_lab/src/data/water_models.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart'
    show editedEntryCategory, entryCombinedText;

class _Clock {
  DateTime now;
  _Clock(this.now);
  DateTime call() => now;
}

class _Disk {
  final Map<String, String> data = {};
  Future<String?> read(String k) async => data[k];
  Future<void> write(String k, String v) async => data[k] = v;
  Future<void> delete(String k) async => data.remove(k);
}

const _owner = 'me@example.com';
const _day = '2026-12-05';

class _Harness {
  final _Clock clock = _Clock(DateTime(2026, 12, 5, 10));
  late final WaterStore store;
  final LogEntryOutbox outbox = LogEntryOutbox.instance;
  late final WaterLogMirror mirror;
  late final WaterDerivation derivation;
  final List<String> remoteDeletes = [];
  bool remoteDeleteOk = true;

  Future<void> setUp({bool withDerivation = true}) async {
    final disk = _Disk();
    store = WaterStore.testInstance(
      clock: clock.call,
      dayKeyOf: tabsDayFormat,
    );
    store.debugSetStore(read: disk.read, write: disk.write, delete: disk.delete);
    await store.warmFromDisk(currentEmail: _owner);
    // The goal is the switch (Dec 6, 2026): this harness studies
    // the mirror while tracking is ON.
    await store.setGoal(2000);

    final outboxDisk = _Disk();
    outbox.debugReset();
    outbox.debugSetStore(
      read: outboxDisk.read,
      write: outboxDisk.write,
      delete: outboxDisk.delete,
    );
    await outbox.load(ownerEmail: _owner);

    mirror = WaterLogMirror(
      store: store,
      outbox: outbox,
      allocateId: () => outbox.allocateEntryId(ownerEmail: _owner),
      stage: (entry, {required serverKnown}) =>
          outbox.stage(entry, serverKnown: serverKnown, ownerEmail: _owner),
      cancel: (id) => outbox.cancel(id, ownerEmail: _owner),
      restore: (record) => outbox.restore(record, ownerEmail: _owner),
      deleteRemote: (id) async {
        remoteDeletes.add(id);
        if (remoteDeleteOk) LogEntryOutbox.reportDeleted(id);
        return remoteDeleteOk;
      },
      resolveCategoryId: () async => 'hydration-cat',
    )..attach();
    if (withDerivation) {
      derivation = WaterDerivation(store: store, outbox: outbox)..attach();
    }
  }

  void tearDown() {
    mirror.detach();
    derivation.detach();
    outbox.debugReset();
  }

  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await mirror.reconcileNow();
    await Future<void>.delayed(Duration.zero);
  }

  QuickLogEntry? get mirrorRecord => outbox.entries
      .where(isWaterMirrorEntry)
      .firstOrNull;
}

void main() {
  group('payload', () {
    test('round-trips a water entry', () {
      final e = WaterEntry(
        id: 'w1',
        timestampMs: 1765000000000,
        tabsDay: _day,
        amountMl: 750,
        amountSource: AmountSource.stated,
        drinkType: DrinkType.water,
        sourceRoute: RouteSource.summaryRow,
        updatedAt: 1765000000000,
      );
      final p = WaterMirrorPayload.tryParse(
        WaterMirrorPayload.of(e).encode(),
      );
      expect(p, isNotNull);
      expect(p!.waterEntryId, 'w1');
      expect(p.amountMl, 750);
      expect(p.route, RouteSource.summaryRow);
      final back = p.toWaterEntry(
        logEntryId: 'log1',
        fingerprint: 'fp',
        updatedAt: 1,
      );
      expect(back.id, 'w1');
      expect(back.mirrorLogEntryId, 'log1');
      expect(back.logEntryId, isNull);
    });

    test('strict parse refuses malformed payloads', () {
      String enc(Map<String, dynamic> m) => jsonEncode(m);
      final base = {
        'v': 1,
        'wid': 'w1',
        'ml': 250,
        'type': 'water',
        'src': 'stated',
        'route': 'waterScreen',
        'ts': 1765000000000,
        'day': _day,
      };
      expect(WaterMirrorPayload.tryParse(''), isNull);
      expect(WaterMirrorPayload.tryParse('not json'), isNull);
      expect(WaterMirrorPayload.tryParse(enc({...base, 'v': 2})), isNull);
      expect(WaterMirrorPayload.tryParse(enc({...base, 'ml': '250'})), isNull);
      expect(WaterMirrorPayload.tryParse(enc({...base, 'ml': 0})), isNull);
      expect(
        WaterMirrorPayload.tryParse(enc({...base, 'route': 'logParse'})),
        isNull,
      );
      expect(
        WaterMirrorPayload.tryParse(enc({...base}..remove('wid'))),
        isNull,
      );
      expect(
        WaterMirrorPayload.tryParse(enc({...base, 'type': 'bogus'})),
        isNull,
      );
    });
  });

  group('body shapes (Juno finals)', () {
    WaterEntry drink({
      int ml = 250,
      DrinkType type = DrinkType.water,
      AmountSource src = AmountSource.serving,
    }) => WaterEntry(
      id: 'w',
      timestampMs: 1765000000000,
      tabsDay: _day,
      amountMl: ml,
      amountSource: src,
      drinkType: type,
      sourceRoute: RouteSource.waterScreen,
      updatedAt: 0,
    );

    String body(WaterEntry e) => waterMirrorBody(
      e,
      servings: const WaterServings(),
      unit: WaterUnit.ml,
    );

    test('named servings carry no number', () {
      expect(body(drink(ml: 60)), 'Drank a sip of water');
      expect(body(drink(ml: 250)), 'Drank a glass of water');
      expect(body(drink(ml: 500)), 'Drank a bottle of water');
    });

    test('stated water and other types use the prose family', () {
      expect(
        body(drink(ml: 750, src: AmountSource.stated)),
        'Drank 750 ml of water',
      );
      expect(
        body(drink(ml: 350, type: DrinkType.coffeeTea, src: AmountSource.stated)),
        'Drank 350 ml of coffee/tea',
      );
      expect(
        body(drink(ml: 500, type: DrinkType.electrolyte, src: AmountSource.stated)),
        'Drank 500 ml of electrolyte drink',
      );
      expect(
        body(drink(ml: 330, type: DrinkType.juiceSoda, src: AmountSource.stated)),
        'Drank 330 ml of juice/soda',
      );
      expect(
        body(drink(ml: 250, type: DrinkType.milk, src: AmountSource.stated)),
        'Drank 250 ml of milk',
      );
      expect(
        body(drink(ml: 200, type: DrinkType.other, src: AmountSource.stated)),
        'Drank 200 ml of other drink',
      );
    });

    test('IV fluids are received, assumed glass is marked', () {
      expect(
        body(drink(ml: 500, type: DrinkType.ivFluids, src: AmountSource.stated)),
        'Received 500 ml of IV fluids',
      );
      expect(
        body(drink(src: AmountSource.assumed)),
        'Drank a glass of water (assumed)',
      );
    });
  });

  group('mirror service', () {
    late _Harness h;
    setUp(() async {
      h = _Harness();
      await h.setUp();
    });
    tearDown(() => h.tearDown());

    test(
      'REGRESSION: water screen entry mirrors once, derivation never double counts',
      () async {
        final w = await h.store.addEntry(
          amountMl: 750,
          drinkType: DrinkType.water,
          amountSource: AmountSource.stated,
          route: RouteSource.waterScreen,
        );
        await h.settle();

        // The total moved exactly once.
        expect(h.store.totalForDay(_day), 750);
        expect(h.store.allEntries, hasLength(1));

        // The mirrored log entry exists, tagged and payloaded.
        final m = h.mirrorRecord;
        expect(m, isNotNull);
        expect(m!.body, 'Drank 750 ml of water');
        expect(m.categoryId, 'hydration-cat');
        expect(m.timestamp, w.timestampMs);
        expect(hasWaterMirrorTag(m), isTrue);
        final payload = WaterMirrorPayload.tryParse(m.manualText);
        expect(payload!.waterEntryId, w.id);

        // Re-running derivation changes nothing: no derived drink,
        // no second count, no second log entry.
        await h.derivation.reconcileNow();
        await h.settle();
        expect(h.store.totalForDay(_day), 750);
        expect(h.store.allEntries, hasLength(1));
        expect(h.store.allEntries.single.logEntryId, isNull);
        expect(h.outbox.entries.where(isWaterMirrorEntry), hasLength(1));
        expect(deriveDrink(m, const WaterServings()), isNull);
      },
    );

    test('quick-add glass mirrors with the serving body', () async {
      await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.summaryRow,
      );
      await h.settle();
      expect(h.mirrorRecord!.body, 'Drank a glass of water');
      expect(h.store.totalForDay(_day), 250);
    });

    test('edit propagates to the same log entry', () async {
      final w = await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      final logId = h.mirrorRecord!.id;
      expect(h.mirrorRecord!.body, 'Drank a glass of water');

      await h.store.updateEntry(w.id, amountMl: 400);
      await h.settle();
      expect(h.mirrorRecord!.id, logId);
      expect(h.mirrorRecord!.body, 'Drank 400 ml of water');
      expect(h.store.totalForDay(_day), 400);
      expect(h.outbox.entries.where(isWaterMirrorEntry), hasLength(1));
    });

    test('water-side delete removes a local-only mirror, no remote call',
        () async {
      final w = await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.summaryRow,
      );
      await h.settle();
      expect(h.mirrorRecord, isNotNull);

      await h.store.deleteEntry(w.id); // the quick-add Undo path
      await h.settle();
      expect(h.mirrorRecord, isNull);
      expect(h.remoteDeletes, isEmpty);
      expect(h.store.totalForDay(_day), 0);
    });

    test('water-side delete of a server-known mirror calls the remote delete',
        () async {
      final w = await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      final m = h.mirrorRecord!;
      // Simulate the push confirming the row server-side.
      await h.outbox.stage(m, serverKnown: true, ownerEmail: _owner);
      expect(h.outbox.isServerKnown(m.id), isTrue);

      await h.store.deleteEntry(w.id);
      await h.settle();
      expect(h.remoteDeletes, [m.id]);
      expect(h.outbox.recordFor(m.id), isNull);
      expect(h.store.pendingMirrorDeletes, isEmpty);
    });

    test('failed remote delete lands on the pending list and retries',
        () async {
      final w = await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      final m = h.mirrorRecord!;
      await h.outbox.stage(m, serverKnown: true, ownerEmail: _owner);

      h.remoteDeleteOk = false;
      await h.store.deleteEntry(w.id);
      await h.settle();
      expect(h.store.pendingMirrorDeletes, contains(m.id));

      h.remoteDeleteOk = true;
      await h.settle();
      expect(h.store.pendingMirrorDeletes, isEmpty);
      expect(h.outbox.recordFor(m.id), isNull);
    });

    test('log-side delete removes the water entry and its total', () async {
      await h.store.addEntry(
        amountMl: 500,
        drinkType: DrinkType.water,
        amountSource: AmountSource.stated,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      final m = h.mirrorRecord!;
      expect(h.store.totalForDay(_day), 500);

      // History's local delete funnel: cancel fires reportDeleted.
      await h.outbox.cancel(m.id, ownerEmail: _owner);
      await h.settle();
      expect(h.store.allEntries, isEmpty);
      expect(h.store.totalForDay(_day), 0);
      // The mirror service must not answer by deleting again.
      expect(h.remoteDeletes, isEmpty);
    });

    test('History Undo of a log-side delete recreates the drink', () async {
      final w = await h.store.addEntry(
        amountMl: 500,
        drinkType: DrinkType.water,
        amountSource: AmountSource.stated,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      final m = h.mirrorRecord!;

      final cancelled = await h.outbox.cancel(m.id, ownerEmail: _owner);
      await h.settle();
      expect(h.store.allEntries, isEmpty);

      await h.outbox.restore(cancelled!, ownerEmail: _owner);
      await h.settle();
      final back = h.store.entryById(w.id);
      expect(back, isNotNull);
      expect(back!.amountMl, 500);
      expect(back.mirrorLogEntryId, m.id);
      expect(h.store.totalForDay(_day), 500);
    });

    test(
      'Vera F1: a repeat copy never resurrects a water-side delete',
      () async {
        final w = await h.store.addEntry(
          amountMl: 250,
          drinkType: DrinkType.water,
          amountSource: AmountSource.serving,
          route: RouteSource.waterScreen,
        );
        await h.settle();
        final m = h.mirrorRecord!;

        // History's "repeat last entry": same body, chips, and
        // payload under a NEW log id.
        await h.outbox.stage(
          QuickLogEntry(
            id: 'repeat-copy-1',
            categoryId: m.categoryId,
            body: m.body,
            chips: m.chips,
            manualText: m.manualText,
            timestamp: m.timestamp,
          ),
          serverKnown: false,
          ownerEmail: _owner,
        );
        await h.settle();
        expect(h.store.totalForDay(_day), 250);
        expect(h.store.allEntries, hasLength(1));

        // The user deletes the drink on the Water screen. The
        // delete sticks: the copy is not an Undo, and the service
        // must not adopt it to recreate the drink.
        await h.store.deleteEntry(w.id);
        await h.settle();
        expect(h.store.allEntries, isEmpty);
        expect(h.store.totalForDay(_day), 0);
        expect(h.outbox.recordFor(m.id), isNull);
        // The copy remains only as an unlinked log line.
        expect(h.outbox.recordFor('repeat-copy-1'), isNotNull);
        expect(h.store.entryByMirrorLogId('repeat-copy-1'), isNull);
      },
    );

    test('goal cleared: no creates, but log-side deletes still honored',
        () async {
      final w = await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      final m = h.mirrorRecord!;
      expect(m, isNotNull);

      await h.store.setGoal(null);
      await h.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.waterScreen,
      );
      await h.settle();
      // Still exactly one mirror — the new drink got none.
      expect(h.outbox.entries.where(isWaterMirrorEntry), hasLength(1));

      await h.outbox.cancel(m.id, ownerEmail: _owner);
      await h.settle();
      expect(h.store.entryById(w.id), isNull);
    });

    test('derived drinks are never mirrored', () async {
      await h.outbox.stage(
        QuickLogEntry(
          id: 'free1',
          categoryId: 'c1',
          body: 'drank a glass of water',
          chips: '',
          manualText: 'drank a glass of water',
          timestamp: DateTime(2026, 12, 5, 9).millisecondsSinceEpoch,
        ),
        serverKnown: false,
        ownerEmail: _owner,
      );
      await h.derivation.reconcileNow();
      await h.settle();
      expect(h.store.totalForDay(_day), 250);
      expect(h.store.allEntries.single.logEntryId, 'free1');
      expect(h.outbox.entries.where(isWaterMirrorEntry), isEmpty);
      expect(h.outbox.entries, hasLength(1));
    });

    test('category resolution failure skips mirroring, never misfiling',
        () async {
      final h2 = _Harness();
      await h2.setUp(withDerivation: false);
      // Rebuild the mirror with a resolver that finds no Hydration.
      h2.mirror.detach();
      final m2 = WaterLogMirror(
        store: h2.store,
        outbox: h2.outbox,
        allocateId: () => h2.outbox.allocateEntryId(ownerEmail: _owner),
        stage: (entry, {required serverKnown}) => h2.outbox.stage(
          entry,
          serverKnown: serverKnown,
          ownerEmail: _owner,
        ),
        cancel: (id) => h2.outbox.cancel(id, ownerEmail: _owner),
        restore: (record) => h2.outbox.restore(record, ownerEmail: _owner),
        deleteRemote: (id) async => true,
        resolveCategoryId: () async => null,
      )..attach();
      await h2.store.addEntry(
        amountMl: 250,
        drinkType: DrinkType.water,
        amountSource: AmountSource.serving,
        route: RouteSource.waterScreen,
      );
      await Future<void>.delayed(Duration.zero);
      await m2.reconcileNow();
      expect(h2.outbox.entries, isEmpty);
      expect(h2.store.totalForDay(_day), 250);
      m2.detach();
      h2.outbox.debugReset();
    });
  });

  group('history guards', () {
    QuickLogEntry mirrorEntry() => buildWaterMirrorEntry(
      water: WaterEntry(
        id: 'w1',
        timestampMs: 1765000000000,
        tabsDay: _day,
        amountMl: 750,
        amountSource: AmountSource.stated,
        drinkType: DrinkType.water,
        sourceRoute: RouteSource.waterScreen,
        updatedAt: 0,
      ),
      logId: 'log1',
      categoryId: 'hydration-cat',
      servings: const WaterServings(),
      unit: WaterUnit.ml,
    );

    test('combined text shows the body only, never the payload', () {
      final e = mirrorEntry();
      expect(entryCombinedText(e), 'Drank 750 ml of water');
    });

    test('category edit preserves the mirror chips', () {
      final e = mirrorEntry();
      final moved = editedEntryCategory(
        e,
        const QuickLogCategory(
          id: 'other',
          name: 'Other',
          icon: '',
          colorHex: '',
          isDefault: false,
          sortOrder: 9,
        ),
      );
      expect(moved.categoryId, 'other');
      expect(moved.chips, e.chips);
      expect(hasWaterMirrorTag(moved), isTrue);
    });
  });
}
