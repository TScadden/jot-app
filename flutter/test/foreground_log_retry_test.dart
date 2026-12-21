import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/foreground_log_retry.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

const _owner = 'offline-test@example.com';
const _create = '3177fd58-a5ac-4f0b-8ad4-b25f5cd7de33';
const _edit = '3f924f5e-ffef-4e51-b561-9ecb529f113c';

QuickLogEntry _entry(String id) => QuickLogEntry(
      id: id,
      categoryId: '3',
      body: 'fictional fixture',
      chips: '[]',
      manualText: '',
      timestamp: 1,
    );

class _Changes extends ChangeNotifier {
  void changed() => notifyListeners();
}

class _Backend extends TabsBackend {
  _Backend(this.email);
  String? email;
  bool online = false;
  Completer<void>? postGate;
  final entered = Completer<void>();
  final started = <String>[];
  final remote = <String, QuickLogEntry>{};

  @override
  Future<String?> readEmail() async => email;

  @override
  Future<bool> postLogEntries(List<QuickLogEntry> entries) async {
    started.addAll(entries.map((e) => e.id));
    if (!entered.isCompleted) entered.complete();
    await postGate?.future;
    if (!online) return false;
    for (final entry in entries) {
      remote[entry.id] = entry;
    }
    return true;
  }
}

void main() {
  testWidgets('foreground pump backs off, retries without resume, then sleeps',
      (tester) async {
    final change = _Changes();
    var pending = false;
    var active = true;
    var attempts = 0;
    final retry = ForegroundLogRetry(
      changes: change,
      hasPending: () => pending,
      canRun: () => active,
      retry: () async {
        attempts++;
        if (attempts < 2) return false;
        pending = false;
        change.changed();
        return true;
      },
      initialDelay: const Duration(seconds: 1),
      maxDelay: const Duration(seconds: 4),
    );
    retry.start();
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 0, reason: 'idle queue must not poll');
    pending = true;
    change.changed();
    await tester.pump(const Duration(seconds: 1));
    expect(attempts, 1);
    change.changed(); // failure and pending notifications must not reset backoff
    await tester.pump(const Duration(seconds: 1));
    expect(attempts, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(attempts, 2, reason: 'network can recover while the app stays open');
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 2);
    pending = true;
    change.changed();
    active = false;
    retry.stop();
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 2, reason: 'background or logout cancels retry');
    active = true;
    retry.start();
    await tester.pump(const Duration(seconds: 1));
    expect(attempts, 3, reason: 'new foreground session resets delay');
    retry.dispose();
    change.dispose();
  });

  testWidgets('notifications and resume do not overlap an in-flight attempt',
      (tester) async {
    final change = _Changes();
    final gate = Completer<bool>();
    var attempts = 0;
    final retry = ForegroundLogRetry(
      changes: change,
      hasPending: () => true,
      canRun: () => true,
      retry: () {
        attempts++;
        return gate.future;
      },
      initialDelay: const Duration(seconds: 1),
      maxDelay: const Duration(seconds: 2),
    );
    retry.start();
    await tester.pump(const Duration(seconds: 1));
    expect(attempts, 1);
    change.changed();
    retry.stop();
    retry.start();
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 1);
    retry.stop();
    gate.complete(false);
    await tester.pump();
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 1);
    retry.dispose();
    change.dispose();
  });

  group('durable create retry', () {
    final outbox = LogEntryOutbox.instance;
    late Map<String, String> disk;
    setUp(() {
      disk = {};
      outbox.debugReset();
      outbox.debugSetStore(
        read: (key) async => disk[key],
        write: (key, value) async => disk[key] = value,
        delete: (key) async => disk.remove(key),
      );
    });
    tearDown(outbox.debugReset);

    test('failed create remains durable, retry preserves same UUID and edit',
        () async {
      final backend = _Backend(_owner);
      expect(await outbox.stage(_entry(_create),
          serverKnown: false, ownerEmail: _owner), isTrue);
      expect(await outbox.stage(_entry(_edit),
          serverKnown: true, ownerEmail: _owner), isTrue);
      expect(await outbox.stage(_entry('42'),
          serverKnown: false, ownerEmail: _owner), isTrue);
      expect(await outbox.flush(backend, createsOnly: true), isFalse);
      expect(outbox.failedIds, {_create});
      expect(outbox.recordFor(_edit)?.serverKnown, isTrue);
      expect(disk[LogEntryOutbox.storageKey], contains(_create));
      outbox.debugReset(); // simulated process restart
      await outbox.load(ownerEmail: _owner);
      expect(outbox.failedIds, {_create});
      backend.online = true;
      expect(await outbox.flush(backend, createsOnly: true), isTrue);
      expect(backend.started, [_create, _create]);
      expect(backend.remote.keys.toSet(), {_create});
      expect(outbox.recordFor(_create), isNull);
      expect(outbox.recordFor(_edit), isNotNull,
          reason: 'unattended retry must never push a known remote edit');
      expect(outbox.recordFor('42'), isNotNull,
          reason: 'legacy numeric IDs may collide across devices');
      expect(await outbox.flush(backend), isTrue);
      expect(backend.started, [_create, _create, _edit, '42']);
      expect(outbox.hasPending, isFalse);
    });

    test('unattended retry cannot load, delete or send a foreign queue',
        () async {
      final backend = _Backend('other@example.com')..online = true;
      await outbox.stage(_entry(_create),
          ownerEmail: _owner, serverKnown: false);
      final saved = disk[LogEntryOutbox.storageKey];
      expect(await outbox.flush(backend, createsOnly: true), isFalse);
      expect(backend.started, isEmpty);
      expect(outbox.ownerEmail, _owner);
      expect(disk[LogEntryOutbox.storageKey], saved);
    });

    test('full retry joins create pass then still sends the known edit',
        () async {
      final backend = _Backend(_owner)..online = true;
      backend.postGate = Completer<void>();
      await outbox.stage(_entry(_create),
          ownerEmail: _owner, serverKnown: false);
      await outbox.stage(_entry(_edit),
          ownerEmail: _owner, serverKnown: true);
      final createPass = outbox.flush(backend, createsOnly: true);
      // Give the first POST a chance to enter its gate.
      await backend.entered.future.timeout(const Duration(seconds: 2));
      final full = outbox.flush(backend);
      backend.postGate!.complete();
      expect(await createPass, isTrue);
      expect(await full, isTrue);
      expect(backend.started, [_create, _edit]);
      expect(outbox.hasPending, isFalse);
    });
  });
}
