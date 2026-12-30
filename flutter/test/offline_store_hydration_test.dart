import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';

const _mainKey = 'offline_sync_snapshot_v1';
const _habitKey = 'offline_sync_habits_v2';

const _a = 'a@example.invalid';
const _b = 'b@example.invalid';
const _c = 'c@example.invalid';

String _blob(String owner, bool enabled) => jsonEncode({
  'ownerEmail': owner,
  'profile': {'habitReminderEnabled': enabled},
  'entries': [],
  'categories': [],
  'habits': [],
});

Map<String, dynamic> _pull(bool enabled) => {
  'profile': {'habitReminderEnabled': enabled},
  'entries': [],
  'categories': [],
};

Future<void> _ignoreWrite(String _, String _) async {}
Future<void> _ignoreDelete(String _) async {}

void main() {
  group('Habit roster write isolation', () {
    Map<String, dynamic> habit({List<String> logs = const []}) =>
        {'id': 'h1', 'title': 'Synthetic stretch', 'logs': logs};

    test('legacy hydration and confirmed check-in write only the small roster',
        () async {
      final legacy = jsonEncode({
        'ownerEmail': _a,
        'entries': [
          for (var i = 0; i < 2000; i++)
            {'id': i, 'body': List.filled(300, 'x').join(),
              'timestamp': 1796000000000 + i * 1000},
        ],
        'categories': [],
        'habits': [habit()],
      });
      final files = <String, String>{_mainKey: legacy};
      final writes = <({String key, int bytes})>[];
      final wrote = Completer<void>();
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key],
        write: (key, value) async {
          writes.add((key: key, bytes: utf8.encode(value).length));
          files[key] = value;
          if (!wrote.isCompleted) wrote.complete();
        },
        delete: (key) async { files.remove(key); },
      );
      await store.warmFromDisk(currentEmail: _a);
      expect(store.peekSnapshotHabits(_a)?.single.logs, isEmpty);
      final stopwatch = Stopwatch()..start();
      await store.applyConfirmedHabitLog(habitId: 'h1',
          date: '2026-12-30', completed: true, owner: _a);
      stopwatch.stop();
      expect(store.peekSnapshotHabits(_a)?.single.logs, ['2026-12-30']);
      await wrote.future;
      expect(writes.map((w) => w.key), [_habitKey]);
      expect(writes.single.bytes, lessThan(1024));
      expect(files[_mainKey], legacy);
      debugPrint('Synthetic legacy snapshot bytes: ${utf8.encode(legacy).length}; '
          'habit acknowledgement bytes: ${writes.single.bytes}; '
          'local apply elapsed us: ${stopwatch.elapsedMicroseconds}');
      final fresh = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key],
        write: _ignoreWrite,
      );
      await fresh.warmFromDisk(currentEmail: _a);
      expect(fresh.peekSnapshotHabits(_a)?.single.logs, ['2026-12-30']);
      expect(fresh.peekLogWeek(_a)?.timestamps.length, 2000);
    });

    test('new authoritative roster persists without a legacy snapshot',
        () async {
      final files = <String, String>{};
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key],
        write: (key, value) async { files[key] = value; },
      );
      await store.saveHabits([habit(logs: ['2026-12-30'])], owner: _a);
      expect(files.keys, [_habitKey]);
      final fresh = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key],
        write: _ignoreWrite,
      );
      expect((await fresh.habits(owner: _a))?.single.logs, ['2026-12-30']);
    });

    test('foreign or older companion cannot replace the legacy roster',
        () async {
      for (final entry in [
        (owner: _b, revision: 9),
        (owner: _a, revision: 1),
      ]) {
        final files = <String, String>{
          _mainKey: jsonEncode({
            'ownerEmail': _a, 'habitsRevision': 2,
            'habits': [habit(logs: ['2026-12-29'])],
          }),
          _habitKey: jsonEncode({
            'version': 2, 'ownerEmail': entry.owner, 'revision': entry.revision,
            'habits': [habit(logs: ['2026-12-30'])],
          }),
        };
        final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
          read: (key) async => files[key],
          write: _ignoreWrite,
        );
        expect((await store.habits(owner: _a))?.single.logs, ['2026-12-29']);
      }
    });

    test('newer authoritative roster follows a held acknowledgement write',
        () async {
      final files = <String, String>{
        _mainKey: jsonEncode({'ownerEmail': _a, 'habits': [habit()]}),
      };
      final started = Completer<void>();
      final release = Completer<void>();
      var writes = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key],
        write: (key, value) async {
          if (key == _habitKey && ++writes == 1) {
            started.complete();
            await release.future;
          }
          files[key] = value;
        },
      );
      await store.warmFromDisk(currentEmail: _a);
      await store.applyConfirmedHabitLog(habitId: 'h1', date: '2026-12-30',
          completed: true, owner: _a);
      await started.future;
      final newer = store.saveHabits([habit(logs: ['2026-12-29'])], owner: _a);
      release.complete();
      await newer;
      expect(writes, 2);
      final fresh = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key], write: _ignoreWrite,
      );
      expect((await fresh.habits(owner: _a))?.single.logs, ['2026-12-29']);
    });

    test('logout deletes companion after an in-flight confirmed write',
        () async {
      final files = <String, String>{
        _mainKey: jsonEncode({'ownerEmail': _a, 'habits': [habit()]}),
      };
      final started = Completer<void>();
      final release = Completer<void>();
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) async => files[key],
        write: (key, value) async {
          if (key == _habitKey) {
            started.complete();
            await release.future;
          }
          files[key] = value;
        },
        delete: (key) async { files.remove(key); },
      );
      await store.warmFromDisk(currentEmail: _a);
      await store.applyConfirmedHabitLog(habitId: 'h1', date: '2026-12-30',
          completed: true, owner: _a);
      await started.future;
      final cleared = store.clear();
      expect(store.peekSnapshotHabits(_a), isNull);
      release.complete();
      await cleared;
      expect(files, isEmpty);
    });
  });

  group('Offline hydration lease', () {
    test('cold readers share one secure-storage read per partition and owner', () async {
      final gate = Completer<String?>();
      var reads = 0;
      var rosterReads = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) {
          if (key == _habitKey) {
            rosterReads++;
            return Future.value(null);
          }
          reads++;
          return gate.future;
        },
        write: _ignoreWrite,
      );
      final profile = store.profile(owner: _a);
      final entries = store.entries(owner: _a);
      final categories = store.categories(owner: _a.toUpperCase());
      final habits = store.habits(owner: _a);
      gate.complete(_blob(_a, true));

      expect((await profile)?['habitReminderEnabled'], isTrue);
      expect(await entries, isEmpty);
      expect(await categories, isEmpty);
      expect(await habits, isEmpty);
      expect(reads, 1, reason: 'four cold readers share one legacy read');
      expect(rosterReads, 1, reason: 'one shared independent roster read');
    });

    test('late cold read cannot overwrite a newer confirmed same-owner pull',
        () async {
      final gate = Completer<String?>();
      var reads = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) {
          if (key == _habitKey) return Future.value(null);
          reads++;
          return reads == 1 ? gate.future : Future.value(_blob(_a, false));
        },
        write: _ignoreWrite,
      );
      final firstRead = store.profile(owner: _a);
      final save = store.savePull(_pull(true), owner: _a);
      // A duplicate disk read (if any) has time to resolve and save.
      await Future<void>.delayed(Duration.zero);
      gate.complete(_blob(_a, false));
      await firstRead;
      await save;

      expect(store.peekSnapshotProfile(_a)?['habitReminderEnabled'], isTrue,
          reason: 'late hydration must not regress the latest answered pull');
      expect(reads, 1);
    });

    test('logout invalidates an in-flight display hydration', () async {
      final gate = Completer<String?>();
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) => key == _habitKey ? Future.value(null) : gate.future,
        write: _ignoreWrite,
        delete: _ignoreDelete,
      );
      final old = store.profile(owner: _a);
      await store.clear();
      gate.complete(_blob(_a, true));

      expect(await old, isNull);
      expect(store.peekSnapshotProfile(_a), isNull);
    });

    test('slower old-owner hydrate cannot replace the new owner', () async {
      final oldGate = Completer<String?>();
      final newGate = Completer<String?>();
      var reads = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) => key == _habitKey
            ? Future.value(null) : (++reads == 1) ? oldGate.future : newGate.future,
        write: _ignoreWrite,
        delete: _ignoreDelete,
      );
      final old = store.profile(owner: _a);
      final current = store.profile(owner: _b);
      newGate.complete(_blob(_b, false));
      expect((await current)?['habitReminderEnabled'], isFalse);
      oldGate.complete(_blob(_a, true));

      expect(await old, isNull);
      expect(store.peekSnapshotProfile(_b)?['habitReminderEnabled'], isFalse);
      expect(store.peekSnapshotProfile(_a), isNull);
    });

    test('stale read failure cannot invalidate a successful new-owner hydrate',
        () async {
      final oldGate = Completer<String?>();
      final newGate = Completer<String?>();
      var reads = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) => key == _habitKey
            ? Future.value(null) : (++reads == 1) ? oldGate.future : newGate.future,
        write: _ignoreWrite,
      );
      final old = store.profile(owner: _a);
      final current = store.profile(owner: _b);
      newGate.complete(_blob(_b, false));
      expect((await current)?['habitReminderEnabled'], isFalse);
      oldGate.completeError(StateError('synthetic departing owner read failed'));

      expect(await old, isNull);
      expect(store.peekSnapshotProfile(_b)?['habitReminderEnabled'], isFalse);
    });

    test('superseded owner rebind cannot read replacement account memory',
        () async {
      final firstDelete = Completer<void>();
      final nextDelete = Completer<void>();
      var deletes = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (_) async => null,
        write: _ignoreWrite,
        delete: (key) => key == _habitKey
            ? Future.value() : (++deletes == 1) ? firstDelete.future : nextDelete.future,
      );
      await store.savePull(_pull(false), owner: _a);
      final pending = store.profile(owner: _b);
      final newOwner = store.savePull(_pull(true), owner: _c);
      nextDelete.complete();
      await newOwner;
      firstDelete.complete();

      expect(await pending, isNull);
      expect(store.peekSnapshotProfile(_c)?['habitReminderEnabled'], isTrue);
      expect(store.peekSnapshotProfile(_b), isNull);
    });

    test('common hydration failure does not poison a later retry', () async {
      final gate = Completer<String?>();
      var reads = 0;
      var fail = true;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (key) {
          if (key == _habitKey) return Future.value(null);
          reads++;
          return fail ? gate.future : Future.value(_blob(_a, true));
        },
        write: _ignoreWrite,
      );
      final p = store.profile(owner: _a);
      final e = store.entries(owner: _a);
      gate.completeError(StateError('synthetic secure storage read failed'));
      expect(await p, isNull);
      expect(await e, isNull);
      expect(reads, 1);
      fail = false;
      expect((await store.profile(owner: _a))?['habitReminderEnabled'], isTrue);
      expect(reads, 2);
    });

    test('late habit outbox hydrate cannot repopulate a cleared queue', () async {
      final gate = Completer<String?>();
      final outbox = HabitLogOutbox.testInstance()..debugSetStore(
        read: (_) => gate.future,
        write: _ignoreWrite,
        delete: _ignoreDelete,
      );
      final pending = outbox.pending(owner: _a);
      await outbox.clear();
      gate.complete(jsonEncode({
        'ownerEmail': _a,
        'pending': [
          PendingHabitLog(
            habitId: 'synthetic',
            title: 'Synthetic task',
            date: '2026-12-20',
            completed: true,
            at: DateTime.utc(2026, 12, 20, 12),
          ).toJson(),
        ],
      }));

      expect(await pending, isEmpty);
      expect(outbox.hasPending, isFalse);
      expect(outbox.ownerEmail, isNull);
    });

    test('late completion journal hydrate cannot restore cleared records',
        () async {
      final gate = Completer<String?>();
      final journal = SummaryCompletionJournal.testInstance()..debugSetStore(
        read: (_) => gate.future,
        write: _ignoreWrite,
        delete: _ignoreDelete,
      );
      final pending = journal.unreconciled(owner: _a);
      await journal.clear();
      gate.complete(jsonEncode({
        'ownerEmail': _a,
        'completions': {
          '2026-12-20': DateTime.utc(2026, 12, 20, 12).millisecondsSinceEpoch,
        },
      }));

      expect(await pending, isEmpty);
    });
  });
}
