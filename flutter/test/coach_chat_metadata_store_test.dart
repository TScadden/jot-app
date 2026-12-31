import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/coach_chat_metadata_store.dart';

void main() {
  const evidence = [
    <String, Object?>{'source': 'logs', 'status': 'empty'},
  ];
  late String? wire;
  CoachChatMetadataStore open() => CoachChatMetadataStore.withStorage(
        () async => wire,
        (value) async { wire = value; },
        () async { wire = null; },
      );

  setUp(() => wire = null);

  test('restores only this account, chat, and message; keeps evidence on denial',
      () async {
    final s = open();
    expect(await s.save(generation: s.generation, email: 'A@example.test',
        sessionId: 'chat', messageId: 'message', evidence: evidence), isTrue);
    expect(await s.save(generation: s.generation, email: 'a@example.test',
        sessionId: 'chat', messageId: 'message', action: 'reminder',
        resolution: 'DENIED'), isTrue);
    final reopened = open();
    Future<Map<String, Map<String, dynamic>>> load(String owner, String session) =>
        reopened.load(generation: reopened.generation, email: owner,
            sessionId: session, messageIds: ['message']);
    final same = (await load('a@example.test', 'chat'))['message']!;
    expect(same['evidence'], evidence);
    expect(same['resolutions'], {'reminder': 'DENIED'});
    expect(await load('b@example.test', 'chat'), isEmpty);
    expect(await load('a@example.test', 'another-chat'), isEmpty);
  });

  test('sign-out invalidates existing screens and clears a delayed save',
      () async {
    final started = Completer<void>(), release = Completer<void>();
    final s = CoachChatMetadataStore.withStorage(
      () async => wire,
      (value) async { started.complete(); await release.future; wire = value; },
      () async { wire = null; },
    );
    final epoch = s.generation;
    final pending = s.save(generation: epoch, email: 'a@example.test',
        sessionId: 'chat', messageId: 'message', evidence: evidence);
    await started.future;
    final wipe = s.clear();
    release.complete();
    expect(await pending, isFalse);
    await wipe;
    expect(wire, isNull);
    expect(await s.save(generation: epoch, email: 'a@example.test',
        sessionId: 'chat', messageId: 'late', evidence: evidence), isFalse);
  });

  test('backfill approval and dismissal are restored only for the owner and chat', () async {
    final s = open();
    for (final (message, resolution) in [('added', 'APPROVED'), ('denied', 'DENIED')]) {
      expect(await s.save(generation: s.generation, email: 'a@example.test',
          sessionId: 'chat', messageId: message, action: 'backfill',
          resolution: resolution), isTrue);
    }
    final reopened = open();
    Future<Map<String, Map<String, dynamic>>> load(String owner, String session) =>
        reopened.load(generation: reopened.generation, email: owner,
            sessionId: session, messageIds: ['added', 'denied']);
    final same = await load('a@example.test', 'chat');
    expect(same['added']!['resolutions'], {'backfill': 'APPROVED'});
    expect(same['denied']!['resolutions'], {'backfill': 'DENIED'});
    expect(await load('b@example.test', 'chat'), isEmpty);
    expect(await load('a@example.test', 'other'), isEmpty);
  });
}
