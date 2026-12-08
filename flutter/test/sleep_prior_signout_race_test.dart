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
/// second time once the token delete has landed.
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
    final backend = TabsBackend(
      client: MockClient((http.Request req) async {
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

    // Sign-out begins: the first age clear + generation bump run
    // synchronously, then the token delete goes in flight (held).
    final clearing = session.clear();
    await tokenDeleteStarted.future;

    // Inside the window: the pull captures the NEW generation but
    // still reads account A's token, and completes.
    final profile = await backend.fetchProfile();
    expect(profile, isNotNull, reason: 'the pull ran on the old token');
    expect(
      secureStore['auth_token'],
      'account-a',
      reason: 'the token delete has not landed yet',
    );
    // The race is real: the in-window pull DID record account A's
    // age (the first clear's generation guard did not stop it).
    expect(
      currentSleepPriorMinutes(),
      sleepNeedPriorForAge(22),
      reason: 'the window must be reached, or the test proves nothing',
    );

    // The token delete lands; clear finishes.
    tokenDeleteGate.complete();
    await clearing;
    expect(secureStore.containsKey('auth_token'), isFalse);

    // After sign-out completes, no previous-account age may prior
    // the next account's score.
    expect(currentSleepPriorMinutes(), sleepNeedPriorUnknownAge);
  });
}
