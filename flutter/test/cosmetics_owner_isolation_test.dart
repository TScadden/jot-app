import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';

import 'email_verification_flow_test.dart' as flow;
import 'test_helpers.dart';

const _emailA = 'account-a@example.test';
const _emailB = 'pending@tabs.app'; // The address flow.driveLogin enters.
const _idA = 'acct-a';
const _idB = 'acct-b';
const _rose = 'bandit_rose';
const _sky = 'bandit_sky';
const _original = 'bandit_original';

Map<String, Object> _look(String bandit) => {
  'owned': [bandit],
  'equipped': {'bandit': bandit},
};

class _Disk {
  String? raw = jsonEncode({
    'ownerEmail': _emailA,
    'ownerAccountId': _idA,
    'source': CosmeticsService.hydrationSourceTag,
    'cosmetics': _look(_rose),
  });
  final writes = <Map<String, dynamic>>[];

  void attach(CosmeticsService service) {
    service.debugSetStore(
      read: (_) async => raw,
      write: (_, value) async {
        raw = value;
        writes.add(jsonDecode(value) as Map<String, dynamic>);
      },
      delete: (_) async => raw = null,
    );
  }

  List<Object?> get skyOwners => [
    for (final write in writes)
      if (write['cosmetics']['equipped']['bandit'] == _sky)
        write['ownerAccountId'],
  ];
}

Future<void> _mountFlow(WidgetTester tester, FakeSessionStore session) async {
  final backend = await flow.pumpFlow(
    tester,
    session: session,
    authApi: AuthApiClient(
      client: MockClient((request) async {
        expect(request.url.path, '/api/auth/login');
        return http.Response(
          jsonEncode({
            'token': 'token-b',
            'refreshToken': 'refresh-b',
            'email': _emailB,
            'emailVerified': true,
            'userId': _idB,
          }),
          200,
        );
      }),
    ),
  );
  backend.pullBody = {'entries': [], 'profile': <String, dynamic>{}};
}

Future<void> _loginAsB(WidgetTester tester, FakeSessionStore session) async {
  await flow.driveLogin(tester);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
  expect(session.userId, _idB);
  expect(find.byType(MainShell), findsOneWidget);
}

CosmeticsService _appCosmetics(_Disk disk) {
  final service = CosmeticsService.instance..debugReset();
  disk.attach(service);
  addTearDown(service.debugReset);
  return service;
}

void main() {
  setUp(TabsBackend.debugResetSharedCaches);
  tearDown(() => TabsBackend.onSessionExpired = null);

  testWidgets('P1-A in-process switch clears A before B paints or persists', (
    tester,
  ) async {
    final disk = _Disk();
    final service = _appCosmetics(disk);
    final session = FakeSessionStore()
      ..token = 'token-a'
      ..email = _emailA
      ..userId = _idA;
    await service.hydrateFromDisk(
      currentEmail: _emailA,
      currentAccountId: _idA,
    );
    expect(service.equipped.bandit.id, _rose);
    await _mountFlow(tester, session);

    // AccountActions clears the session before calling the shell's logout hook.
    await session.clear();
    tester.widget<MainShell>(find.byType(MainShell)).onLogout!();
    await tester.pumpAndSettle();
    await _loginAsB(tester, session);

    final firstBandit = service.equipped.bandit.id;
    service.adoptCosmetics(_look(_sky));
    await tester.pump();
    expect([firstBandit, ...disk.skyOwners], [_original, _idB]);
  });

  testWidgets('P1-A signed-out cold start never paints A before B adopts', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final disk = _Disk();
    final service = _appCosmetics(disk);
    await service.hydrateFromDisk();
    final signedOutBandit = service.equipped.bandit.id;
    final session = FakeSessionStore();
    await _mountFlow(tester, session);
    await _loginAsB(tester, session);

    final firstBandit = service.equipped.bandit.id;
    service.adoptCosmetics(_look(_sky));
    await tester.pump();
    expect(
      [signedOutBandit, firstBandit, ...disk.skyOwners],
      [_original, _original, _idB],
    );
  });

  test(
    'P2 reader-null claim drops an ID-bound blob with a different email',
    () async {
      final disk = _Disk();
      final service = CosmeticsService(
        accountIdReader: () async => null,
        pullProfile: () async => null,
      );
      disk.attach(service);

      await service.hydrateFromDisk(currentEmail: _emailB);

      expect([service.equipped.bandit.id, disk.raw], [_original, null]);
    },
  );

  test(
    'P3 ID-only switch wipes synchronously and drops the old email stamp',
    () async {
      final disk = _Disk();
      final service = CosmeticsService(pullProfile: () async => null);
      disk.attach(service);
      await service.hydrateFromDisk(
        currentEmail: _emailA,
        currentAccountId: _idA,
      );

      final claim = service.clearIfOwnerMismatch(null, accountId: _idB);
      expect(service.equipped.bandit.id, _original);
      expect(service.loaded, isFalse);
      await claim;
      service.adoptCosmetics(_look(_sky));
      await Future<void>.delayed(Duration.zero);

      final blob = disk.writes.single;
      expect([blob['ownerAccountId'], blob['ownerEmail']], [_idB, null]);
    },
  );
}
