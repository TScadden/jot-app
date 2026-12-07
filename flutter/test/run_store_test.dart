import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/run_store.dart';

/// RunStore pins (SPEC.md; Juno §A): owner binding like
/// WorkoutSyncStore, the 512-point HR cap enforced at write,
/// blob writable at ~100 runs, tombstone/restore symmetry, and
/// honest write-failure behaviour. Every persisted claim is
/// read back through a FRESH store instance over the same fake
/// disk — the store's own read path.

const _owner = 'a@example.com';

RunRecord _record(
  String id, {
  int startMs = 1000000,
  String fileSha = 'sha-1',
  String fingerprint = 'fp-1',
  String? entryId,
  RunEntryLinkState? state,
  List<HrSample>? series,
}) =>
    RunRecord(
      id: id,
      sourceFormat: 'gpx',
      sourceFileName: 'run.gpx',
      fileSha256: fileSha,
      fingerprint: fingerprint,
      title: null,
      sportLabel: 'Running',
      startMs: startMs,
      endMs: startMs + 1800000,
      elapsedSec: 1800,
      movingSec: 1700,
      distanceMeters: 5000,
      paceSecPerMile: 547,
      avgHrBpm: 150,
      maxHrBpm: 175,
      calories: null,
      elevationGainM: 40,
      hrSeries: series ??
          const [
            HrSample(timeMs: 1000000, bpm: 140),
            HrSample(timeMs: 1060000, bpm: 150),
          ],
      entryId: entryId,
      entryLinkState: state,
      importedAtMs: 2000000,
    );

class _Disk {
  final map = <String, String>{};
  bool failWrites = false;

  RunStore newStore() {
    final s = RunStore.testInstance();
    s.debugSetStore(
      read: (k) async => map[k],
      write: (k, v) async {
        if (failWrites) throw StateError('injected write failure');
        map[k] = v;
      },
      delete: (k) async => map.remove(k),
    );
    return s;
  }
}

void main() {
  group('round trip through the store read path', () {
    test('add then re-warm a fresh instance: record reads back whole',
        () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      expect(
        await store.addRun(_record('r1',
            entryId: 'e1', state: RunEntryLinkState.linked)),
        isTrue,
      );

      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      final back = fresh.runById('r1');
      expect(back, isNotNull);
      expect(back!.distanceMeters, 5000);
      expect(back.elapsedSec, 1800);
      expect(back.hrSeries.map((s) => s.bpm), [140, 150]);
      expect(back.entryId, 'e1');
      expect(back.entryLinkState, RunEntryLinkState.linked);
      expect(fresh.recordForEntry('e1')!.id, 'r1');
      expect(fresh.findByFileSha('sha-1')!.id, 'r1');
      expect(fresh.findByFingerprint('fp-1')!.id, 'r1');
      expect(fresh.ownerEmail, _owner);
    });

    test('blob carries no lat/lon keys and no raw file (Juno A)', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1'));
      final blob = disk.map[RunStore.storageKey]!;
      expect(blob.contains('lat'), isFalse);
      expect(blob.contains('lon'), isFalse);
      expect(blob.contains('<gpx'), isFalse);
      expect(blob.contains('trkpt'), isFalse);
    });

    test('runs list is newest first', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('old', startMs: 1000, fileSha: 'a', fingerprint: 'a'));
      await store.addRun(_record('new', startMs: 9000, fileSha: 'b', fingerprint: 'b'));
      expect(store.runs.map((r) => r.id), ['new', 'old']);
    });
  });

  group('owner binding', () {
    test('a foreign-owned blob is dropped on warm, never loaded',
        () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1'));

      final other = disk.newStore();
      await other.warmFromDisk(currentEmail: 'b@example.com');
      expect(other.runs, isEmpty);
      expect(disk.map.containsKey(RunStore.storageKey), isFalse);
    });

    test('clearIfOwnerMismatch wipes for a different account only',
        () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1'));

      expect(await store.clearIfOwnerMismatch(_owner), isFalse);
      expect(store.runs, hasLength(1));
      expect(await store.clearIfOwnerMismatch('b@example.com'), isTrue);
      expect(store.runs, isEmpty);
      expect(store.ownerEmail, 'b@example.com');
    });
  });

  group('HR series cap at write (Juno A hard cap)', () {
    test('a 600-point series with a zero is stored capped, bpm > 0',
        () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      final series = [
        for (var i = 0; i < 600; i++)
          HrSample(timeMs: 1000000 + i * 1000, bpm: i == 5 ? 0 : 100 + (i % 60)),
      ];
      expect(await store.addRun(_record('r1', series: series)), isTrue);

      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      final back = fresh.runById('r1')!;
      expect(back.hrSeries.length, lessThanOrEqualTo(512));
      expect(back.hrSeries.any((s) => s.bpm <= 0), isFalse);
    });
  });

  group('blob growth', () {
    test('100 runs stay writable and read back', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      for (var i = 0; i < 100; i++) {
        final ok = await store.addRun(_record(
          'run-$i',
          startMs: 1000000 + i * 86400000,
          fileSha: 'sha-$i',
          fingerprint: 'fp-$i',
          series: [
            for (var j = 0; j < 512; j++)
              HrSample(timeMs: 1000000 + j * 3500, bpm: 120 + (j % 50)),
          ],
        ));
        expect(ok, isTrue, reason: 'run $i');
      }
      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      expect(fresh.runs, hasLength(100));
      expect(fresh.runById('run-99')!.hrSeries, hasLength(512));
      // The blob is real JSON on the fake disk.
      expect(jsonDecode(disk.map[RunStore.storageKey]!), isA<Map>());
    });
  });

  group('write failure is honest (Juno A)', () {
    test('addRun returns false and commits nothing when persist fails',
        () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      disk.failWrites = true;
      expect(await store.addRun(_record('r1')), isFalse);
      expect(store.runs, isEmpty);
      expect(disk.map.containsKey(RunStore.storageKey), isFalse);
    });
  });

  group('tombstone / restore', () {
    test('tombstone drops the link, keeps the record + window; '
        'restore brings the link back exactly', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1',
          entryId: 'e1', state: RunEntryLinkState.linked));

      final tombstone = await store.tombstoneForEntry('e1');
      expect(tombstone, isNotNull);
      expect(tombstone!.persisted, isTrue);
      final prior = tombstone.prior;
      expect(prior.entryId, 'e1');

      final tombstoned = store.runById('r1')!;
      expect(tombstoned.isTombstoned, isTrue);
      expect(tombstoned.entryId, isNull);
      expect(store.recordForEntry('e1'), isNull);
      expect(store.tombstonedWindows(), [(startMs: 1000000, endMs: 2800000)]);

      // Read back through a fresh instance: the tombstone and
      // its window survive the blob round trip.
      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      expect(fresh.runById('r1')!.isTombstoned, isTrue);
      expect(fresh.tombstonedWindows(), hasLength(1));

      expect(await fresh.restoreRecord(prior), isTrue);
      final restored = fresh.runById('r1')!;
      expect(restored.entryId, 'e1');
      expect(restored.entryLinkState, RunEntryLinkState.linked);
      expect(fresh.recordForEntry('e1')!.id, 'r1');
      expect(fresh.tombstonedWindows(), isEmpty);
    });

    test('tombstone persist failure reports persisted:false and '
        'rolls memory back to the live link (Vera c2)', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1',
          entryId: 'e1', state: RunEntryLinkState.linked));

      disk.failWrites = true;
      final result = await store.tombstoneForEntry('e1');
      expect(result, isNotNull);
      expect(result!.persisted, isFalse);
      expect(result.prior.entryId, 'e1');
      // Memory matches disk: no phantom tombstone.
      expect(store.runById('r1')!.isTombstoned, isFalse);
      expect(store.recordForEntry('e1')!.id, 'r1');
      expect(store.tombstonedWindows(), isEmpty);

      // Read back through a fresh instance: the link is intact.
      disk.failWrites = false;
      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      expect(fresh.runById('r1')!.isTombstoned, isFalse);
      expect(fresh.runById('r1')!.entryId, 'e1');
      expect(fresh.tombstonedWindows(), isEmpty);
    });

    test('restoreRecord persist failure returns false and leaves '
        'the durable tombstone standing (Vera c2)', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1',
          entryId: 'e1', state: RunEntryLinkState.linked));
      final tombstone = await store.tombstoneForEntry('e1');
      expect(tombstone!.persisted, isTrue);

      disk.failWrites = true;
      expect(await store.restoreRecord(tombstone.prior), isFalse);
      // Memory rolled back to match disk: still tombstoned.
      expect(store.runById('r1')!.isTombstoned, isTrue);
      expect(store.tombstonedWindows(), hasLength(1));

      disk.failWrites = false;
      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      expect(fresh.runById('r1')!.isTombstoned, isTrue);
      expect(fresh.tombstonedWindows(), hasLength(1));

      // With writes healthy the same restore succeeds durably.
      expect(await fresh.restoreRecord(tombstone.prior), isTrue);
      final restored = disk.newStore();
      await restored.warmFromDisk(currentEmail: _owner);
      expect(restored.runById('r1')!.entryId, 'e1');
      expect(restored.tombstonedWindows(), isEmpty);
    });

    test('tombstone of an unlinked entry returns null', () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      expect(await store.tombstoneForEntry('nope'), isNull);
    });

    test('removeRun returns the snapshot; restoreRun undoes it',
        () async {
      final disk = _Disk();
      final store = disk.newStore();
      await store.warmFromDisk(currentEmail: _owner);
      await store.addRun(_record('r1',
          entryId: 'e1', state: RunEntryLinkState.linked));
      final removed = await store.removeRun('r1');
      expect(removed, isNotNull);
      expect(store.runs, isEmpty);

      final fresh = disk.newStore();
      await fresh.warmFromDisk(currentEmail: _owner);
      expect(fresh.runs, isEmpty); // the removal persisted

      expect(await fresh.restoreRun(removed!), isTrue);
      final again = disk.newStore();
      await again.warmFromDisk(currentEmail: _owner);
      expect(again.runById('r1')!.entryId, 'e1');
    });
  });
}
