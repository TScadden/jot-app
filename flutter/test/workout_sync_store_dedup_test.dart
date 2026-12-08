import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';

/// Workout dedup (Dec 8, 2026) — store pins: the adoption
/// facts recorded on a link (the HC session's window + type,
/// which History's combined line is composed from), the
/// all-links-for-an-entry read the split case needs, the
/// tombstone sweep that retires every link to a deleted
/// entry, and the additive entriesMerged run counter.
/// Everything is additive over the pre-dedup blob: legacy
/// records parse with null facts and a 0 counter.

void main() {
  WorkoutSyncStore makeStore(Map<String, String> disk) {
    final store = WorkoutSyncStore.testInstance();
    store.debugSetStore(
      read: (k) async => disk[k],
      write: (k, v) async => disk[k] = v,
      delete: (k) async => disk.remove(k),
    );
    return store;
  }

  Map<String, dynamic> blobOf(Map<String, String> disk) =>
      jsonDecode(disk[WorkoutSyncStore.storageKey]!)
          as Map<String, dynamic>;

  group('session facts on a link', () {
    test('facts round-trip across a fresh instance', () async {
      final disk = <String, String>{};
      final store = makeStore(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.recordLink(
        key: 'hc:uuid-1',
        entryId: 'pu1',
        state: WorkoutLinkState.adopted,
        origin: WorkoutLinkOrigin.manual,
        hcId: 'uuid-1',
        sessionStartMs: 1000,
        sessionEndMs: 1201000,
        exerciseType: 70,
      );

      final fresh = makeStore(disk);
      await fresh.warmFromDisk(currentEmail: 'a@example.com');
      final link = fresh.linkForKey('hc:uuid-1');
      expect(link, isNotNull);
      expect(link!.sessionStartMs, 1000);
      expect(link.sessionEndMs, 1201000);
      expect(link.exerciseType, 70);
    });

    test('a legacy blob without facts parses them as null',
        () async {
      final disk = <String, String>{
        WorkoutSyncStore.storageKey: jsonEncode({
          'ownerEmail': 'a@example.com',
          'links': {
            'hc:old': {
              'state': 'adopted',
              'entryId': '77',
              'origin': 'manual',
            },
          },
          'lastSyncMs': 5,
        }),
      };
      final store = makeStore(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      final link = store.linkForKey('hc:old');
      expect(link, isNotNull);
      expect(link!.sessionStartMs, isNull);
      expect(link.sessionEndMs, isNull);
      expect(link.exerciseType, isNull);
    });

    test('the tombstone strip drops the facts with everything '
        'else identity-bearing', () async {
      final disk = <String, String>{};
      final store = makeStore(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.recordLink(
        key: 'hc:uuid-2',
        entryId: 'pu1',
        state: WorkoutLinkState.adopted,
        origin: WorkoutLinkOrigin.manual,
        sessionStartMs: 1000,
        sessionEndMs: 1201000,
        exerciseType: 70,
      );
      await store.tombstoneForEntry('pu1');

      final links = blobOf(disk)['links'] as Map<String, dynamic>;
      expect(links['hc:uuid-2'], {'state': 'tombstoned'});
      final link = store.linkForKey('hc:uuid-2');
      expect(link!.isTombstoned, isTrue);
      expect(link.sessionStartMs, isNull);
    });
  });

  group('split sessions — every link for an entry', () {
    test('linksForEntry returns both adopted links', () async {
      final disk = <String, String>{};
      final store = makeStore(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.recordLink(
        key: 'hc:part-1',
        entryId: 'pu1',
        state: WorkoutLinkState.adopted,
        origin: WorkoutLinkOrigin.manual,
        sessionStartMs: 1000,
        sessionEndMs: 601000,
        exerciseType: 70,
      );
      await store.recordLink(
        key: 'hc:part-2',
        entryId: 'pu1',
        state: WorkoutLinkState.adopted,
        origin: WorkoutLinkOrigin.manual,
        sessionStartMs: 500000,
        sessionEndMs: 1141000,
        exerciseType: 70,
      );

      final links = store.linksForEntry('pu1');
      expect(links, hasLength(2));
      expect(store.linksForEntry('nobody'), isEmpty);
    });

    test('linksForEntry is empty while unwarmed', () async {
      final store = makeStore(<String, String>{});
      expect(store.linksForEntry('pu1'), isEmpty);
    });

    test('deleting the entry tombstones BOTH split links',
        () async {
      final disk = <String, String>{};
      final store = makeStore(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.recordLink(
        key: 'hc:part-1',
        entryId: 'pu1',
        state: WorkoutLinkState.adopted,
        origin: WorkoutLinkOrigin.manual,
        sessionStartMs: 1000,
        sessionEndMs: 601000,
        exerciseType: 70,
      );
      await store.recordLink(
        key: 'hc:part-2',
        entryId: 'pu1',
        state: WorkoutLinkState.adopted,
        origin: WorkoutLinkOrigin.manual,
        sessionStartMs: 500000,
        sessionEndMs: 1141000,
        exerciseType: 70,
      );

      final tomb = await store.tombstoneForEntry('pu1');
      expect(tomb, isNotNull);
      expect(store.linkForKey('hc:part-1')!.isTombstoned, isTrue);
      expect(store.linkForKey('hc:part-2')!.isTombstoned, isTrue);
      expect(store.linksForEntry('pu1'), isEmpty);
    });
  });

  group('entriesMerged run counter', () {
    WorkoutSyncRunRecord record({int? merged}) => WorkoutSyncRunRecord(
          startedAtMs: 10,
          finishedAtMs: 20,
          stage: 'done',
          grantVerdict: 'granted',
          sessionsRead: 1,
          entriesCreated: 0,
          entriesAdopted: 1,
          entriesMerged: merged ?? 0,
          sessionsSkipped: 0,
          readPartial: false,
          abortCode: null,
        );

    test('round-trips through persist + fresh warm', () async {
      final disk = <String, String>{};
      final store = makeStore(disk);
      await store.warmFromDisk(currentEmail: 'a@example.com');
      await store.recordRun(record(merged: 3));

      final fresh = makeStore(disk);
      await fresh.warmFromDisk(currentEmail: 'a@example.com');
      expect(fresh.lastRun?.entriesMerged, 3);
    });

    test('a legacy run record without the key reads back 0',
        () async {
      final parsed = WorkoutSyncRunRecord.fromJson({
        'startedAtMs': 10,
        'finishedAtMs': 20,
        'stage': 'done',
        'grantVerdict': 'granted',
        'entriesCreated': 0,
        'entriesAdopted': 0,
        'sessionsSkipped': 0,
      });
      expect(parsed, isNotNull);
      expect(parsed!.entriesMerged, 0);
    });
  });
}
