import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/sleep_need_v2.dart';
import 'package:tabs_lab/src/data/sleep_prior_source.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Score-prior sign-out race (Dec 8, 2026; package-1 pre-check
/// round 3 finding). `SessionStore.clear` bumps the sleep-prior
/// generation FIRST and deletes the session token LATER. A sync
/// pull that starts inside that window captures the NEW generation
/// (guard passes) but still reads the OLD token, so it records the
/// previous account's age after sign-out. The fix clears the age a
/// second time once the token delete has landed, and since the
/// Patterns session fix (Dec 14, 2026) the pull's credential read
/// waits on the teardown lock, so the window is closed outright.
///
/// Drives the REAL SessionStore over a mocked secure-storage
/// channel whose `auth_token` delete is held open by a gate, and a
/// REAL TabsBackend reading tokens through that same store.
const _secureStorage = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> secureStore;
  late Completer<void> tokenDeleteGate;
  late Completer<void> tokenDeleteStarted;

  setUp(() {
    TabsBackend.debugResetSharedCaches();
    clearSleepPriorProfileAge();
    secureStore = {'auth_token': 'account-a'};
    tokenDeleteGate = Completer<void>();
    tokenDeleteStarted = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorage, (call) async {
          final args = call.arguments is Map
              ? (call.arguments as Map).cast<String, dynamic>()
              : const <String, dynamic>{};
          switch (call.method) {
            case 'read':
              return secureStore[args['key']];
            case 'write':
              secureStore[args['key'] as String] = args['value'] as String;
              return null;
            case 'delete':
              if (args['key'] == 'auth_token') {
                if (!tokenDeleteStarted.isCompleted) {
                  tokenDeleteStarted.complete();
                }
                await tokenDeleteGate.future;
              }
              secureStore.remove(args['key']);
              return null;
            case 'containsKey':
              return secureStore.containsKey(args['key']);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorage, null);
    clearSleepPriorProfileAge();
  });

  test('a sync pull that starts after the sign-out generation bump but '
      'before the token delete lands does not leave the previous '
      "account's age recorded once clear completes", () async {
    final session = SessionStore();
    final sentTokens = <String?>[];
    final backend = TabsBackend(
      client: MockClient((http.Request req) async {
        sentTokens.add(req.headers['Authorization']);
        return http.Response(
          jsonEncode({
            'profile': {'age': 22},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
      sessionStore: session,
    );

    // Sign-out begins: the age clear runs, then the token delete goes
    // in flight (held) under the Patterns session lock.
    final clearing = session.clear();
    await tokenDeleteStarted.future;

    // Inside the window: since the Patterns session fix (Dec 14) the
    // pull's credential read waits on the teardown lock, so it can no
    // longer read account A's token while the delete is pending.
    var pullDone = false;
    final pulling = backend.fetchProfile().whenComplete(() => pullDone = true);
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(pullDone, isFalse, reason: 'the pull waits for the teardown');
    expect(sentTokens, isEmpty);
    expect(currentSleepPriorMinutes(), sleepNeedPriorUnknownAge);

    // The token delete lands; clear finishes; the pull then finds no
    // session and records nothing.
    tokenDeleteGate.complete();
    expect(await clearing, isTrue);
    expect(secureStore.containsKey('auth_token'), isFalse);
    expect(await pulling, isNull);
    expect(sentTokens, isEmpty);

    // After sign-out completes, no previous-account age may prior
    // the next account's score.
    expect(currentSleepPriorMinutes(), sleepNeedPriorUnknownAge);
  });
}
