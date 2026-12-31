import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_share.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_video_store.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

WrappedCard _card(String id, String fieldId) => WrappedCard(
      cardId: id,
      streamId: id,
      fieldId: fieldId,
      kicker: 'KICKER $id',
      heroValue: '42',
      heroLabel: 'things this year',
      body: 'Body about $id.',
      shareable: true,
    );

WrappedPayload _payload({
  String userId = 'user-1',
  int year = 2026,
  String? videoUrl,
  DateTime? videoExpiresAt,
}) =>
    WrappedPayload(
      userId: userId,
      year: year,
      tier: 1,
      generatedAtMs: 1798761600000,
      partial: false,
      windowStart: '2026-01-01',
      windowEnd: '2026-12-31',
      cards: [_card('framing', 'g1'), _card('heart', 'g4')],
      videoUrl: videoUrl,
      videoExpiresAt: videoExpiresAt,
    );

Future<void> _loadWrappedFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    await (FontLoader('Anton')
          ..addFont(rootBundle.load('assets/fonts/Anton-Regular.ttf')))
        .load();
    await (FontLoader('Montserrat')
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-Bold.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Montserrat-ExtraBold.ttf')))
        .load();
  });
}

SettingsStore _fakeSettings(Map<String, String> map) =>
    SettingsStore.withStorage(
      read: (k) async => map[k],
      write: (k, v) async => map[k] = v,
      delete: (k) async => map.remove(k),
    );

class _CleanupBackend extends TabsBackend {
  _CleanupBackend({super.sessionStore});

  @override
  Future<bool> logoutAccount() async => true;

  @override
  Future<bool> deleteAccount() async => true;
}

void main() {
  group('WrappedVideoStore persistence and replay', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wrapped_video_store');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
        'fetches remote video via GET only, persists locally, and replays '
        'local copy after 24-hour server expiry across restart', () async {
      final methods = <String>[];
      var now = DateTime.utc(2026, 12, 28, 12);
      final videoBytes = [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70];
      const url = 'https://api.jottracker.com/api/wrapped/video-download/tok1';
      final expiresAt = now.add(const Duration(hours: 24));

      final store = WrappedVideoStore(
        directoryProvider: () async => tempDir,
        now: () => now,
        httpClientFactory: () => MockClient((req) async {
          methods.add(req.method);
          return http.Response.bytes(videoBytes, 200);
        }),
      );

      // Initial fetch: downloads via GET and persists locally.
      final first = await store.resolvePlaybackSource(
        year: 2026,
        owner: 'alice@example.com',
        remoteUrl: url,
        remoteExpiresAt: expiresAt,
      );
      expect(first, isNotNull);
      expect(first!.isLocal, isTrue);
      expect(methods, ['GET']);
      expect(first.file!.uri.pathSegments.last, 'tabs-wrapped-2026.mp4');
      expect(first.file!.path, contains('wrapped-videos'));
      expect(first.file!.path, isNot(contains('alice@example.com')));
      expect(await first.file!.readAsBytes(), videoBytes);

      // Simulate >24h passing (server link expired + server returns 410)
      // and a fresh store instance (process restart).
      now = now.add(const Duration(hours: 25));
      var networkCallsAfterExpiry = 0;
      final restarted = WrappedVideoStore(
        directoryProvider: () async => tempDir,
        now: () => now,
        httpClientFactory: () => MockClient((req) async {
          networkCallsAfterExpiry++;
          return http.Response('expired', 410);
        }),
      );

      final replayed = await restarted.resolvePlaybackSource(
        year: 2026,
        owner: 'alice@example.com',
        remoteUrl: url,
        remoteExpiresAt: expiresAt,
      );
      expect(replayed, isNotNull);
      expect(replayed!.isLocal, isTrue);
      expect(replayed.file!.path, first.file!.path);
      expect(await replayed.file!.readAsBytes(), videoBytes);
      expect(networkCallsAfterExpiry, 0);

      // Also works when server omits the expired URL altogether.
      final replayedNoUrl = await restarted.resolvePlaybackSource(
        year: 2026,
        owner: 'alice@example.com',
      );
      expect(replayedNoUrl, isNotNull);
      expect(replayedNoUrl!.isLocal, isTrue);
    });

    test('auth generation can only be pinned to its current deck owner', () async {
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'a@example.com'
        ..userId = 'id-a';
      final api = TabsBackend(sessionStore: session);
      expect(await api.captureWrappedExportSession('id-b'), isNull);
      expect(await api.captureWrappedExportSession(''), isNull);
      expect(await api.captureWrappedExportSession('id-a'), isNotNull);
    });

    test('logout before a background export save invalidates its lease', () async {
      final store = WrappedVideoStore(directoryProvider: () async => tempDir);
      final lease = store.exportGeneration;
      final source = File('${tempDir.path}/pending.mp4')
        ..writeAsBytesSync([1, 2, 3, 4]);
      await store.clear();
      expect(await store.saveFromFile(
        year: 2026, owner: 'alice@example.com', source: source,
        expectedClearGeneration: lease,
      ), isNull);
      expect(await store.localFile(year: 2026, owner: 'alice@example.com'), isNull);
    });

    test('isolates persisted videos per account owner', () async {
      final store = WrappedVideoStore(directoryProvider: () async => tempDir);
      final saved = await store.saveBytes(
        year: 2026,
        owner: 'alice@example.com',
        bytes: [1, 2, 3, 4],
      );
      expect(saved, isNotNull);
      expect(
        await store.localFile(year: 2026, owner: 'alice@example.com'),
        isNotNull,
      );
      expect(
        await store.localFile(year: 2026, owner: 'bob@example.com'),
        isNull,
      );
    });

    test('falls back to remote streaming when local persistence fails',
        () async {
      const url = 'https://api.jottracker.com/api/wrapped/video-download/tok2';
      final failingStore = WrappedVideoStore(
        directoryProvider: () async =>
            throw const FileSystemException('disk full'),
        httpClientFactory: () => MockClient(
          (_) async => http.Response.bytes([9, 8, 7, 6], 200),
        ),
      );

      final source = await failingStore.resolvePlaybackSource(
        year: 2026,
        owner: 'alice@example.com',
        remoteUrl: url,
        remoteExpiresAt: DateTime.now().add(const Duration(hours: 12)),
      );
      expect(source, isNotNull);
      expect(source!.isRemote, isTrue);
      expect(source.url, url);
    });

    test('returns null when server link expired and no local copy exists',
        () async {
      final now = DateTime.utc(2026, 12, 29, 12);
      final store = WrappedVideoStore(
        directoryProvider: () async => tempDir,
        now: () => now,
      );

      final source = await store.resolvePlaybackSource(
        year: 2026,
        owner: 'alice@example.com',
        remoteUrl: 'https://api.jottracker.com/api/wrapped/video-download/old',
        remoteExpiresAt: now.subtract(const Duration(minutes: 1)),
      );
      expect(source, isNull);
    });

    test('WrappedPayload.fromJson parses optional videoUrl and videoExpiresAt',
        () {
      final payload = WrappedPayload.fromJson({
        'userId': 'u1',
        'year': 2026,
        'tier': 1,
        'generatedAt': 1798761600000,
        'partial': false,
        'windowStart': '2026-01-01',
        'windowEnd': '2026-12-31',
        'videoUrl': 'https://api.jottracker.com/api/wrapped/video-download/abc',
        'videoExpiresAt': '2026-12-29T12:00:00.000Z',
        'cards': const [],
      });
      expect(
        payload.videoUrl,
        'https://api.jottracker.com/api/wrapped/video-download/abc',
      );
      expect(
        payload.videoExpiresAt,
        DateTime.utc(2026, 12, 29, 12),
      );
    });
  });

  group('Android backup exclusion rules', () {
    test('wrapped-videos/ is excluded from backup and device transfer', () {
      final backupRules =
          File('android/app/src/main/res/xml/backup_rules.xml')
              .readAsStringSync();
      final extractionRules =
          File('android/app/src/main/res/xml/data_extraction_rules.xml')
              .readAsStringSync();
      const rule = '<exclude domain="file" path="wrapped-videos/" />';
      expect(backupRules, contains(rule));
      expect(
        RegExp(RegExp.escape(rule)).allMatches(extractionRules).length,
        2,
        reason: 'must exclude wrapped-videos/ from both cloud-backup '
            'and device-transfer',
      );
    });
  });

  group('WrappedViewerScreen store, replay, and streaming fallback', () {
    late Directory tempDir;
    late Directory storeDir;
    late List<File> shared;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wrapped_viewer_tmp');
      storeDir = await Directory.systemTemp.createTemp('wrapped_viewer_store');
      shared = [];
      WrappedShareService.debugSetShareFn(
        (file) async => shared.add(file),
        tempDir: () async => tempDir,
      );
    });

    tearDown(() async {
      WrappedShareService.debugSetShareFn(null);
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      if (await storeDir.exists()) await storeDir.delete(recursive: true);
    });

    testWidgets(
        'export persists local copy, and viewer replays local copy when '
        'server link has expired', (tester) async {
      await _loadWrappedFonts(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = WrappedVideoStore(directoryProvider: () async => storeDir);
      final downloaded = File('${tempDir.path}/tabs-wrapped-2026.mp4')
        ..writeAsBytesSync([10, 20, 30, 40]);

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload(userId: 'u1', year: 2026),
          videoStore: store,
          videoUploader: (_) async => 'https://example.invalid/video.mp4',
          videoDownloader: (_) async => downloaded,
        ),
      ));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();

      await tester.runAsync(() async {
        await tester
            .tap(find.byKey(const ValueKey('wrappedExportVideoButton')));
      });
      for (var i = 0; i < 50 && shared.isEmpty; i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
      }
      expect(shared, hasLength(1));

      // Verify persisted copy exists independently of temp file.
      final persisted = await tester.runAsync(() async {
        await downloaded.delete();
        return store.localFile(year: 2026, owner: 'u1');
      });
      expect(persisted, isNotNull);
      final persistedBytes =
          await tester.runAsync(() => persisted!.readAsBytes());
      expect(persistedBytes, [10, 20, 30, 40]);

      // Reopen a fresh viewer with an EXPIRED server link; tapping Watch
      // plays the local copy loaded from disk.
      final launched = <WrappedVideoPlaybackSource>[];
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          key: const ValueKey('reopenedWrappedViewer'),
          payload: _payload(
            userId: 'u1',
            year: 2026,
            videoUrl: 'https://example.invalid/expired.mp4',
            videoExpiresAt: DateTime.utc(2020, 1, 1),
          ),
          videoStore: store,
          videoPlayerLauncher: (_, source) async => launched.add(source),
        ),
      ));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      final playBtn = find.byKey(const ValueKey('wrappedPlayVideoButton'));
      expect(playBtn, findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(playBtn);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(launched, hasLength(1));
      expect(launched.single.isLocal, isTrue);
      expect(launched.single.file!.path, persisted!.path);
    });

    testWidgets('export shows bounded upload error from the real backend',
        (tester) async {
      await _loadWrappedFonts(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = WrappedVideoStore(directoryProvider: () async => storeDir);
      final session = FakeSessionStore()
        ..token = 'tok'
        ..email = 'fixture@example.com'
        ..userId = 'u1';
      const requestId = 'e2da9a48-a97b-4f78-8ff3-598fa97eec42';
      var uploads = 0;
      final backend = TabsBackend(
        sessionStore: session,
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/wrapped/2026/video');
          expect(request.headers['authorization'], 'Bearer tok');
          uploads++;
          return http.Response('<html>private proxy content</html>', 413,
              headers: {'x-request-id': requestId});
        }),
      );

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload(userId: 'u1', year: 2026),
          backend: backend,
          videoStore: store,
          videoDownloader: (_) async {
            fail('Failed upload must never attempt a video download');
          },
        ),
      ));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('wrappedExportVideoButton')));
      });

      final diagnostic = find.textContaining('HTTP 413 · Request $requestId');
      for (var i = 0; i < 50 && diagnostic.evaluate().isEmpty; i++) {
        await tester.runAsync(() async {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
      }
      expect(uploads, 1);
      expect(diagnostic, findsOneWidget);
      expect(find.textContaining('private proxy content'), findsNothing);
      expect(shared, isEmpty);
    });

    testWidgets(
        'viewer still streams remote video when local persistence fails',
        (tester) async {
      await _loadWrappedFonts(tester);
      tester.view.physicalSize = const Size(540, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const remoteUrl = 'https://example.invalid/live-wrapped.mp4';
      final failingStore = WrappedVideoStore(
        directoryProvider: () async =>
            throw const FileSystemException('storage unavailable'),
        httpClientFactory: () => MockClient(
          (_) async => http.Response.bytes([1, 2, 3], 200),
        ),
      );
      final launched = <WrappedVideoPlaybackSource>[];

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
        home: WrappedViewerScreen(
          payload: _payload(
            userId: 'u1',
            year: 2026,
            videoUrl: remoteUrl,
            videoExpiresAt: DateTime.now().add(const Duration(hours: 12)),
          ),
          videoStore: failingStore,
          videoPlayerLauncher: (_, source) async => launched.add(source),
        ),
      ));
      await tester.pump();

      final playBtn = find.byKey(const ValueKey('wrappedPlayVideoButton'));
      expect(playBtn, findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(playBtn);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();

      expect(launched, hasLength(1));
      expect(launched.single.isRemote, isTrue);
      expect(launched.single.url, remoteUrl);
    });
  });

  group('cleanup on logout and account deletion', () {
    late Directory storeDir;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel =
          MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final platformDisk = <String, String>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map<Object?, Object?>?;
        final key = args?['key'] as String?;
        switch (call.method) {
          case 'read':
            return platformDisk[key];
          case 'readAll':
            return Map<String, String>.of(platformDisk);
          case 'containsKey':
            return platformDisk.containsKey(key);
          case 'write':
            platformDisk[key!] = args?['value'] as String;
            return null;
          case 'delete':
            platformDisk.remove(key);
            return null;
          case 'deleteAll':
            platformDisk.clear();
            return null;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      storeDir = await Directory.systemTemp.createTemp('wrapped_cleanup_store');
      WrappedVideoStore.instance
          .debugSetDirectoryProvider(() async => storeDir);
    });

    tearDown(() async {
      WrappedVideoStore.instance.debugSetDirectoryProvider(null);
      if (await storeDir.exists()) {
        await storeDir.delete(recursive: true);
      }
    });

    test('AccountActions.logout deletes the persisted Wrapped video', () async {
      final saved = await WrappedVideoStore.instance.saveBytes(
        year: 2026,
        owner: 'a@example.com',
        bytes: [1, 2, 3, 4],
      );
      expect(saved, isNotNull);
      expect(await saved!.exists(), isTrue);

      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final actions = AccountActions(
        backend: _CleanupBackend(sessionStore: session),
        sessionStore: session,
        settingsStore: _fakeSettings(<String, String>{}),
      );

      await actions.logout();

      expect(await saved.exists(), isFalse);
      expect(
        await WrappedVideoStore.instance
            .localFile(year: 2026, owner: 'a@example.com'),
        isNull,
      );
    });

    test('AccountActions.deleteAccount deletes the persisted Wrapped video',
        () async {
      final saved = await WrappedVideoStore.instance.saveBytes(
        year: 2026,
        owner: 'a@example.com',
        bytes: [5, 6, 7, 8],
      );
      expect(saved, isNotNull);
      expect(await saved!.exists(), isTrue);

      final session = FakeSessionStore()
        ..token = 'tok'
        ..refreshToken = 'ref'
        ..email = 'a@example.com';
      final actions = AccountActions(
        backend: _CleanupBackend(sessionStore: session),
        sessionStore: session,
        settingsStore: _fakeSettings(<String, String>{}),
      );

      final deleted = await actions.deleteAccount();
      expect(deleted, isTrue);
      expect(await saved.exists(), isFalse);
      expect(
        await WrappedVideoStore.instance
            .localFile(year: 2026, owner: 'a@example.com'),
        isNull,
      );
    });
  });
}
