import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/workout_deletion_barrier.dart';

void main() {
  test('deletion waits for late writes and makes a concurrent warm wait', () async {
    final barrier = WorkoutDeletionBarrier();
    final paused = Completer<void>();
    const old = '{"ownerEmail":"a@example.com","runs":{"geo":"private"}}';
    String? disk;
    final pending = barrier.trackWrite(() async {
      await paused.future;
      disk = old;
    });
    var reset = false;
    final erased = barrier.erase(
      owner: 'a@example.com',
      currentOwner: 'a@example.com',
      resetMemory: () => reset = true,
      read: () async => disk,
      delete: () async => disk = null,
      writeEmpty: () async => disk = '',
    );
    expect(reset, isTrue);
    expect(barrier.blocked, isTrue);
    final ready = barrier.ready();
    paused.complete();
    await pending;
    expect(await erased, isTrue);
    expect(await ready, isTrue);
    expect(disk, isNull);
  });

  test('a foreign-owned disk blob is never erased', () async {
    final barrier = WorkoutDeletionBarrier();
    var attempted = false;
    expect(await barrier.erase(
      owner: 'a@example.com',
      currentOwner: null,
      resetMemory: () {},
      read: () async => '{"ownerEmail":"b@example.com"}',
      delete: () async => attempted = true,
      writeEmpty: () async => attempted = true,
    ), isTrue);
    expect(attempted, isFalse);
  });

  test('failed delete attempts an empty overwrite and checks it landed', () async {
    final barrier = WorkoutDeletionBarrier();
    var disk = '{"ownerEmail":"a@example.com"}';
    expect(await barrier.erase(
      owner: 'a@example.com',
      currentOwner: 'a@example.com',
      resetMemory: () {},
      read: () async => disk,
      delete: () async => throw StateError('delete failed'),
      writeEmpty: () async => disk = '',
    ), isTrue);
    expect(disk, isEmpty);
  });
}
