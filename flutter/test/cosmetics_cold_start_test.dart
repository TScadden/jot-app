import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/data/cosmetics_service.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_repository.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/bandit_reading_slot.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

import 'test_helpers.dart';

/// Bandit cosmetics cold-start fix (Nov 29, 2026) — regression
/// tests for the two diagnosed defects:
///
/// 1. No startup hydration: CosmeticsService started every cold
///    start at the defaults, so Home flashed (or kept) the
///    default Bandit/chair/book until a network pull landed.
///    Fixed by persisting every adopted look to a local,
///    account-bound blob and seeding from it at app init
///    (CosmeticsService.hydrateFromDisk).
/// 2. The app-open refresh was the tail of Home's gems settle
///    chain (_syncGemsOnOpen), after awaited network steps in
///    one shared try/catch — a throw/stall upstream skipped it
///    for the whole session. Fixed by firing the refresh
///    independently at Home init (HomeScreen._refreshCosmeticsOnOpen).
///
/// All tokens/fixtures are obviously fake (Vera rule).

const _email = 'founder@tabs.app';

/// The persisted non-default look: Rose Bandit, Ocean chair,
/// Teal book, Classic Black shades.
Map<String, dynamic> _lookA() => {
  'owned': [
    'bandit_original',
    'chair_classic',
    'book_purple',
    'bandit_rose',
    'chair_ocean',
    'book_teal',
    'shades_black',
  ],
  'equipped': {
    'bandit': 'bandit_rose',
    'chair': 'chair_ocean',
    'book': 'book_teal',
    'shades': 'shades_black',
  },
};

/// A different non-default look, carried by a later server
/// payload: Sky Bandit, Crimson chair, Gold Leaf book, no shades.
Map<String, dynamic> _lookB() => {
  'owned': [
    'bandit_original',
    'chair_classic',
    'book_purple',
    'bandit_sky',
    'chair_crimson',
    'book_gold',
  ],
  'equipped': {
    'bandit': 'bandit_sky',
    'chair': 'chair_crimson',
    'book': 'book_gold',
    'shades': null,
  },
};

BanditSelection _selectionA() => const BanditSelection(
  bandit: CosmeticCatalog.banditRose,
  chair: CosmeticCatalog.chairOcean,
  book: CosmeticCatalog.bookTeal,
  shades: CosmeticCatalog.shadesBlack,
);

BanditSelection _selectionB() => const BanditSelection(
  bandit: CosmeticCatalog.banditSky,
  chair: CosmeticCatalog.chairCrimson,
  book: CosmeticCatalog.bookGold,
  shades: null,
);

/// A persisted hydration blob in the exact shape
/// CosmeticsService._persist writes.
String _blob({
  required String? owner,
  String? ownerAccountId,
  required Map<String, dynamic> cosmetics,
}) => jsonEncode({
  'ownerEmail': owner,
  if (ownerAccountId != null) 'ownerAccountId': ownerAccountId,
  'source': CosmeticsService.hydrationSourceTag,
  'cosmetics': cosmetics,
});

/// A CosmeticsService wired to an in-memory disk + counting
/// profile pull. Purchase/equip are inert stubs.
class _Harness {
  _Harness({Map<String, String>? disk}) : disk = disk ?? {};

  final Map<String, String> disk;
  int pullCalls = 0;
  Map<String, dynamic>? pullBody;
  bool pullThrows = false;

  late final CosmeticsService service = CosmeticsService(
    purchase: (_, _) async => (statusCode: 200, body: null),
    equip: (_, _) async => (statusCode: 200, body: null),
    pullProfile: () async {
      pullCalls++;
      if (pullThrows) throw StateError('fake pull failure');
      return pullBody;
    },
    keyGen: () => 'key-0',
  )..debugSetStore(
    read: (k) async => disk[k],
    write: (k, v) async => disk[k] = v,
    delete: (k) async => disk.remove(k),
  );
}

Future<void> _flushMicrotasks() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('cold-start hydration', () {
    test(
      'cold start with a persisted non-default look renders that '
      'look with zero network calls',
      () async {
        final h = _Harness();
        h.disk[CosmeticsService.storageKey] = _blob(
          owner: _email,
          cosmetics: _lookA(),
        );
        // The pull would answer with the DEFAULTS profile if it
        // were ever called — hydration must not need it.
        h.pullBody = {
          'profile': {'cosmetics': CosmeticsState.defaults.toPayload()},
        };

        await h.service.hydrateFromDisk(currentEmail: _email);

        expect(h.pullCalls, 0, reason: 'hydration is a local read only');
        expect(h.service.equipped, _selectionA());
        expect(
          h.service.loaded,
          isFalse,
          reason: 'hydration seeds the look but is not a server '
              'payload — the store load-failure state keys off '
              'server landings only',
        );
      },
    );

    testWidgets(
      'cold start with a persisted non-default look renders that '
      'look with zero network calls (Bandit slot)',
      (tester) async {
        final h = _Harness();
        h.disk[CosmeticsService.storageKey] = _blob(
          owner: _email,
          cosmetics: _lookA(),
        );
        await tester.runAsync(
          () => h.service.hydrateFromDisk(currentEmail: _email),
        );
        expect(h.pullCalls, 0);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BanditReadingSlot(cosmeticsService: h.service),
            ),
          ),
        );
        await tester.pump();

        // The slot paints the layered composite for the hydrated
        // look on its first frame — not the default poster path.
        final layered = tester.widget<LayeredBanditView>(
          find.byType(LayeredBanditView),
        );
        expect(layered.selection, _selectionA());
        expect(h.pullCalls, 0, reason: 'rendering needed no network');
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      },
    );

    test('hydration is fail-soft: a throwing store read leaves '
        'defaults and never throws', () async {
      final service = CosmeticsService(
        purchase: (_, _) async => (statusCode: 200, body: null),
        equip: (_, _) async => (statusCode: 200, body: null),
        pullProfile: () async => null,
        keyGen: () => 'key-0',
      )..debugSetStore(
        read: (_) async => throw StateError('fake keystore failure'),
        write: (_, _) async {},
        delete: (_) async {},
      );

      await service.hydrateFromDisk(currentEmail: _email);
      expect(service.equipped, BanditSelection.defaults);
      expect(service.state, CosmeticsState.defaults);
    });

    test('hydration drops a blob owned by a different account',
        () async {
      final h = _Harness();
      h.disk[CosmeticsService.storageKey] = _blob(
        owner: 'someone-else@tabs.app',
        cosmetics: _lookA(),
      );

      await h.service.hydrateFromDisk(currentEmail: _email);

      expect(h.service.equipped, BanditSelection.defaults);
      expect(
        h.disk.containsKey(CosmeticsService.storageKey),
        isFalse,
        reason: 'a foreign blob is wiped, never seeded',
      );
    });

    test('a later server payload overrides the hydrated look',
        () async {
      final h = _Harness();
      h.disk[CosmeticsService.storageKey] = _blob(
        owner: _email,
        cosmetics: _lookA(),
      );
      await h.service.hydrateFromDisk(currentEmail: _email);
      expect(h.service.equipped, _selectionA());

      // The next profile pull lands carrying look B: the server
      // stays authoritative over the hydrated seed.
      h.pullBody = {
        'profile': {'cosmetics': _lookB()},
      };
      final landed = await h.service.refreshFromProfile();

      expect(landed, isTrue);
      expect(h.service.loaded, isTrue);
      expect(h.service.equipped, _selectionB());

      // And the override is what the NEXT cold start hydrates:
      // the adoption mirrored look B into the persisted blob.
      await _flushMicrotasks();
      final persisted =
          jsonDecode(h.disk[CosmeticsService.storageKey]!)
              as Map<String, dynamic>;
      final rehydrated = CosmeticsState.fromPayload(persisted['cosmetics']);
      expect(rehydrated.equipped, _selectionB());
    });
  });

  group('decoupled app-open refresh', () {
    setUp(TabsBackend.debugResetSharedCaches);

    testWidgets(
      'a throwing gems settle still leaves the cosmetics refresh '
      'executed',
      (tester) async {
        // The app-open load chain wedges at its head: the Health
        // Connect probe never answers, so _loadHealthData never
        // reaches the streak settle — and the gems settle
        // (_syncGemsOnOpen) never runs at all. Under the shipped
        // code the cosmetics refresh was the TAIL of that settle
        // (after its awaited streak-record push, gem-balance load
        // and GemService.onAppOpen, inside one shared try/catch),
        // so a wedged or throwing settle skipped it for the whole
        // session — the founder's bug. The sync pull answers
        // normally, so the load chain genuinely engages; only
        // the settle is unreachable.
        var backendPulls = 0;
        final store = FakeSessionStore()..token = 'fake-token';
        final client = MockClient((request) async {
          if (request.url.path == '/api/sync/pull') {
            backendPulls++;
            final now = DateTime.now();
            return http.Response(
              jsonEncode({
                'entries': [
                  {'timestamp': now.millisecondsSinceEpoch},
                ],
                'categories': <dynamic>[],
                'profile': {'currentStreak': 12, 'bestStreak': 30},
              }),
              200,
            );
          }
          return http.Response('not found', 404);
        });
        final backend = TabsBackend(client: client, sessionStore: store);
        final repo = HealthRepository(hc: _StalledHc(), backend: backend);

        final h = _Harness();
        h.pullBody = {
          'profile': {'cosmetics': _lookA()},
        };

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: HomeScreen(
                email: _email,
                weatherApi: WeatherApiClient(
                  client: MockClient(
                    (_) async => http.Response('not found', 404),
                  ),
                ),
                healthRepository: repo,
                tabsBackend: backend,
                cosmeticsService: h.service,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // The load chain engaged (its pull was requested) but is
        // wedged ahead of the settle — the settle can never fire
        // its old cosmetics tail in this state.
        expect(
          backendPulls,
          greaterThan(0),
          reason: 'the app-open load chain engaged',
        );

        // The cosmetics refresh fired at Home init, in parallel —
        // it neither waited for nor was skipped by the wedged
        // settle, and the non-default look landed.
        expect(h.pullCalls, greaterThan(0),
            reason: 'the decoupled refresh executed');
        expect(h.service.equipped, _selectionA());

        // Drain: Home's 20s HTTP-timeout timers and the Daily
        // Score capture's 30s read bounds must elapse before
        // teardown (the launch_perf_r60_test pattern).
        await tester.pump(const Duration(seconds: 21));
        await tester.pump();
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(seconds: 30));
        }
      },
    );
  });

  group('owner binding fix (Dec 13, 2026)', () {
    test(
      'null-owner blob under a claim is adopted and restamped, never deleted',
      () async {
        final h = _Harness();
        h.disk[CosmeticsService.storageKey] = _blob(
          owner: null,
          cosmetics: _lookA(),
        );

        await h.service.hydrateFromDisk(currentEmail: _email);
        await _flushMicrotasks();

        expect(h.service.equipped, _selectionA());
        expect(h.disk.containsKey(CosmeticsService.storageKey), isTrue);
        final persisted =
            jsonDecode(h.disk[CosmeticsService.storageKey]!)
                as Map<String, dynamic>;
        expect(persisted['ownerEmail'], _email);
      },
    );

    test(
      'a no-claim session never restamps a stamped blob ownerless',
      () async {
        final sharedDisk = <String, String>{
          CosmeticsService.storageKey: _blob(
            owner: _email,
            cosmetics: _lookA(),
          ),
        };
        final h1 = _Harness(disk: sharedDisk);

        h1.service.adoptCosmetics(_lookB());
        await _flushMicrotasks();

        final persisted =
            jsonDecode(sharedDisk[CosmeticsService.storageKey]!)
                as Map<String, dynamic>;
        expect(persisted['ownerEmail'], isNotNull);
        expect(persisted['ownerEmail'], _email);

        final h2 = _Harness(disk: sharedDisk);
        await h2.service.hydrateFromDisk(currentEmail: _email);
        expect(h2.service.equipped, _selectionB());
      },
    );

    test('a no-claim first adoption writes no ownerless blob', () async {
      final h = _Harness();

      h.service.adoptCosmetics(_lookA());
      await _flushMicrotasks();

      final raw = h.disk[CosmeticsService.storageKey];
      if (raw != null) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        expect(decoded['ownerEmail'], isNotNull);
      }
    });

    test(
      'legacy email-only blob still wipes under a different-account claim',
      () async {
        final h = _Harness();
        h.disk[CosmeticsService.storageKey] = _blob(
          owner: 'someone-else@tabs.app',
          cosmetics: _lookA(),
        );

        await h.service.clearIfOwnerMismatch(_email);
        await _flushMicrotasks();

        expect(h.service.equipped, BanditSelection.defaults);
        expect(h.disk.containsKey(CosmeticsService.storageKey), isFalse);
      },
    );

    test('same account, new email string, no wipe', () async {
      final h = _Harness();
      h.disk[CosmeticsService.storageKey] = _blob(
        owner: 'e1@tabs.app',
        ownerAccountId: 'acct-a',
        cosmetics: _lookA(),
      );

      await h.service.hydrateFromDisk(
        currentEmail: 'e2@tabs.app',
        currentAccountId: 'acct-a',
      );
      await _flushMicrotasks();

      expect(h.service.equipped, _selectionA());
      expect(h.disk.containsKey(CosmeticsService.storageKey), isTrue);
    });

    test('genuine account change still wipes (id-keyed)', () async {
      final h = _Harness();
      h.disk[CosmeticsService.storageKey] = _blob(
        owner: 'e1@tabs.app',
        ownerAccountId: 'acct-a',
        cosmetics: _lookA(),
      );

      await h.service.hydrateFromDisk(
        currentEmail: 'e2@tabs.app',
        currentAccountId: 'acct-b',
      );
      await _flushMicrotasks();

      expect(h.service.equipped, BanditSelection.defaults);
      expect(h.service.loaded, isFalse);
      expect(h.disk.containsKey(CosmeticsService.storageKey), isFalse);
    });
  });
}

/// Health Connect fake whose probe NEVER answers (mirrors
/// launch_perf_r60_test's _StalledHc): Home's load chain awaits
/// the probe ahead of the streak/gems settle, so the settle can
/// never run while this probe is outstanding.
class _StalledHc extends HealthConnectService {
  @override
  Future<HcAvailability> probeAvailability() =>
      Completer<HcAvailability>().future;
}
