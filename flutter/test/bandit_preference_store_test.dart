import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/bandit_preference_store.dart';

Future<bool> _active() async => true;

void main() {
  test('only the owner sees explicitly saved preferences, even after restart', () async {
    String? blob;
    BanditPreferenceStore makeStore() => BanditPreferenceStore.withStorage(
      read: (_) async => blob,
      write: (_, value) async { blob = value; },
      delete: (_) async { blob = null; },
    );

    final store = makeStore();
    await store.save('a', 'Keep  my recaps short', verifyOwner: _active);
    await store.save('a', 'KEEP MY RECAPS SHORT', verifyOwner: _active);
    expect(await makeStore().read('b', verifyOwner: _active), isEmpty);
    final items = await makeStore().read('A', verifyOwner: _active);
    expect(items.single.text, 'Keep my recaps short');

    await store.save('a', 'Use bullet points', id: items.single.id, verifyOwner: _active);
    final edited = await makeStore().read('a', verifyOwner: _active);
    expect(edited.single.id, items.single.id);
    expect(edited.single.text, 'Use bullet points');
    await store.delete('a', items.single.id, verifyOwner: _active);
    expect(await makeStore().read('a', verifyOwner: _active), isEmpty);
  });

  test('clear is available to the very next read and leaves other owners alone', () async {
    String? blob;
    final store = BanditPreferenceStore.withStorage(
      read: (_) async => blob,
      write: (_, value) async { blob = value; },
      delete: (_) async { blob = null; },
    );
    await store.save('a', 'Use short recaps', verifyOwner: _active);
    await store.save('b', 'Use detailed recaps', verifyOwner: _active);
    final clear = store.clear('a', verifyOwner: _active);
    final read = store.read('a', verifyOwner: _active);
    await clear;
    expect(await read, isEmpty);
    expect((await store.read('b', verifyOwner: _active)).single.text, 'Use detailed recaps');
  });

  test('account invalidated during the write cannot claim a save', () async {
    String? blob;
    var isCurrent = true;
    final started = Completer<void>();
    final release = Completer<void>();
    final store = BanditPreferenceStore.withStorage(
      read: (_) async => blob,
      write: (_, value) async {
        started.complete();
        await release.future;
        blob = value;
      },
      delete: (_) async { blob = null; },
    );
    final rejected = expectLater(
      store.save('a', 'Use short recaps', verifyOwner: () async => isCurrent),
      throwsStateError,
    );
    await started.future;
    isCurrent = false;
    release.complete();
    await rejected;
    expect(blob, isNull);
  });

  test('device teardown invalidates a queued mutation and retries a failed wipe', () async {
    String? blob;
    final reading = Completer<void>();
    final release = Completer<void>();
    var stall = false;
    var failDelete = false;
    final store = BanditPreferenceStore.withStorage(
      read: (_) async {
        if (stall) {
          stall = false;
          reading.complete();
          await release.future;
        }
        return blob;
      },
      write: (_, value) async { blob = value; },
      delete: (_) async {
        if (failDelete) throw StateError('unavailable');
        blob = null;
      },
    );
    await store.save('a', 'Use short recaps', verifyOwner: _active);
    stall = true;
    final rejected = expectLater(
      store.save('a', 'Use bullet points', verifyOwner: _active),
      throwsStateError,
    );
    await reading.future;
    failDelete = true;
    final failedWipe = expectLater(store.clearDevice(), throwsStateError);
    release.complete();
    await rejected;
    await failedWipe;
    failDelete = false;
    expect(await store.read('a', verifyOwner: _active), isEmpty);
  });
}
