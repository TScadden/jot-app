import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';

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
  group('Offline hydration lease', () {
    test('cold readers perform one secure-storage read per owner', () async {
      final gate = Completer<String?>();
      var reads = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (_) {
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
      expect(reads, 1, reason: 'four cold readers share one disk read');
    });

    test('late cold read cannot overwrite a newer confirmed same-owner pull',
        () async {
      final gate = Completer<String?>();
      var reads = 0;
      final store = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read: (_) {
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
        read: (_) => gate.future,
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
        read: (_) => (++reads == 1) ? oldGate.future : newGate.future,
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
        read: (_) => (++reads == 1) ? oldGate.future : newGate.future,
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
        delete: (_) => (++deletes == 1) ? firstDelete.future : nextDelete.future,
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
        read: (_) {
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
