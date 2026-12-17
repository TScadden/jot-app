import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/main.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/auth/login_screen.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/settings/settings_screen.dart';
import 'package:tabs_lab/src/features/shell/main_shell.dart';

import 'test_helpers.dart';

const _a = 'account-a@example.test';
const _b = 'account-b@example.test';
const _key = KnowledgeExtractionStore.storageKey;

String _text(String id) => 'Visit notes for $id.';

KnowledgeDocumentMeta _doc(String id) => KnowledgeDocumentMeta(
  id: id,
  name: '$id.txt',
  mimeType: 'text/plain',
  createdAt: 1,
);

class _Disk {
  final _values = <String, String>{};
  Completer<void>? holdRead;
  int reads = 0;

  String? get raw => _values[_key];
  Map<String, dynamic>? get blob =>
      raw == null ? null : jsonDecode(raw!) as Map<String, dynamic>;

  Future<String?> read(String key) async {
    final snapshot = _values[key];
    reads++;
    final gate = holdRead;
    if (gate != null) await gate.future;
    return snapshot;
  }

  Future<void> write(String key, String value) async => _values[key] = value;
  Future<void> delete(String key) async => _values.remove(key);

  KnowledgeExtractionStore newStore() => KnowledgeExtractionStore.withStorage(
    read: read,
    write: write,
    delete: delete,
  );
}

class _Harness {
  _Harness(this.documents);

  final Map<String, List<String>> documents;
  final session = FakeSessionStore();
  final _onboarding = <String, String>{};
  final pulls = <String>[];
  final bytes = <(String, String)>[];
  final extractions = <(String, String)>[];
  final failFirstBytes = <String>{};
  Completer<void>? holdBytes;
  Completer<void>? holdExtraction;
  final bytesStarted = Completer<void>();
  final extractionStarted = Completer<void>();

  late final client = MockClient(_respond);
  late final backend = TabsBackend(client: client, sessionStore: session);

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  Future<http.Response> _respond(http.Request request) async {
    final path = request.url.path;
    if (path == '/api/auth/login' && request.method == 'POST') {
      final email = (jsonDecode(request.body) as Map)['email'] as String;
      return _json({
        'token': email,
        'refreshToken': 'mock-refresh',
        'email': email,
        'emailVerified': true,
      });
    }
    final owner = request.headers['Authorization']?.replaceFirst('Bearer ', '');
    if (request.method == 'GET' && path == '/api/sync/pull' && owner != null) {
      pulls.add(owner);
      return _json({
        'entries': [],
        'profile': {'onboardingComplete': true},
        'documents': [
          for (final id in documents[owner] ?? const <String>[])
            {
              'id': id,
              'name': '$id.txt',
              'mimeType': 'text/plain',
              'createdAt': 1,
            },
        ],
      });
    }
    const docPath = '/api/sync/documents/';
    if (request.method == 'GET' && path.startsWith(docPath) && owner != null) {
      final id = Uri.decodeComponent(path.substring(docPath.length));
      bytes.add((owner, id));
      if (!bytesStarted.isCompleted) bytesStarted.complete();
      final gate = holdBytes;
      if (gate != null) await gate.future;
      if (failFirstBytes.remove(id)) {
        return _json({'error': 'mock outage'}, 503);
      }
      if (!(documents[owner]?.contains(id) ?? false)) return _json({}, 404);
      return _json({'fileData': base64Encode(utf8.encode(id))});
    }
    if (request.method == 'POST' &&
        path == '/api/ai/process-document' &&
        owner != null) {
      final body = jsonDecode(request.body) as Map;
      final id = utf8.decode(base64Decode(body['base64Data'] as String));
      extractions.add((owner, id));
      if (!extractionStarted.isCompleted) extractionStarted.complete();
      final gate = holdExtraction;
      if (gate != null) await gate.future;
      return _json({'result': _text(id)});
    }
    if (path == '/api/auth/logout' && request.method == 'POST') {
      return _json({});
    }
    return _json({}, 404);
  }

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AppFlow(
          authApi: AuthApiClient(client: client),
          sessionStore: session,
          tabsBackend: backend,
          onboardingStore: OnboardingStore.withStorage(
            read: (key) async => _onboarding[key],
            write: (key, value) async => _onboarding[key] = value,
            delete: (key) async => _onboarding.remove(key),
          ),
          notificationService: FakeReminderNotificationService(),
          weatherApi: WeatherApiClient(client: client),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 3900));
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
  }

  Future<void> signIn(WidgetTester tester, String email) async {
    await tester.tap(find.text('Log In'));
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(LoginScreen),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), email);
    await tester.enterText(fields.at(1), 'mock-password');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Log In'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(
      find.byType(MainShell),
      findsOneWidget,
      reason: 'Sign-in must reach home even with a held document fetch.',
    );
    expect(session.email, email);
    expect(pulls, contains(email));
    // Drain the Home screen's staggered entrance timers.
    await tester.pump(const Duration(milliseconds: 700));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = KnowledgeExtractionStore.instance;
  late _Disk disk;

  setUp(() {
    disk = _Disk();
    store.debugSetStore(
      read: disk.read,
      write: disk.write,
      delete: disk.delete,
    );
    TabsBackend.debugResetSharedCaches();
    TabsBackend.onSessionExpired = null;
    FlutterSecureStorage.setMockInitialValues({});
    mockHealthConnectUnavailable();
  });

  tearDown(() {
    store.invalidateMirror();
    TabsBackend.onSessionExpired = null;
  });

  testWidgets('a1 sign-in restores both documents without opening Settings', (
    tester,
  ) async {
    final app = _Harness({
      _a: ['a-first', 'a-second'],
    });
    expect(disk.raw, isNull);
    expect(store.textFor('a-first'), isNull);
    await app.mount(tester);
    await app.signIn(tester, _a);

    expect(find.byType(SettingsScreen), findsNothing);
    expect(
      {
        'owner': disk.blob?['owner'],
        'first': store.textFor('a-first'),
        'second': store.textFor('a-second'),
        'persisted': disk.blob?['texts'],
      },
      {
        'owner': _a,
        'first': _text('a-first'),
        'second': _text('a-second'),
        'persisted': {
          'a-first': _text('a-first'),
          'a-second': _text('a-second'),
        },
      },
    );
  });

  testWidgets('a2 logout removes A and B restores only B documents', (
    tester,
  ) async {
    final app = _Harness({
      _a: ['a-private'],
      _b: ['b-private'],
    });
    app.session
      ..token = _a
      ..refreshToken = 'mock-refresh'
      ..email = _a;
    await app.mount(tester);
    await store.load(_a);
    await store.saveText('a-private', _text('a-private'));
    expect(store.textFor('a-private'), _text('a-private'));
    expect(disk.raw, contains(_text('a-private')));

    final shell = tester.widget<MainShell>(find.byType(MainShell));
    final actions = AccountActions(
      backend: app.backend,
      sessionStore: app.session,
    );
    expect(await tester.runAsync(actions.logout), isTrue);
    shell.onLogout!();
    await tester.pump();
    expect(app.session.token, isNull);
    expect(store.textFor('a-private'), isNull);
    expect(disk.raw, isNull);
    app.bytes.clear();
    app.extractions.clear();

    await app.signIn(tester, _b);

    expect(store.textFor('a-private'), isNull);
    expect(disk.raw ?? '', isNot(contains(_text('a-private'))));
    expect(
      {
        'owner': disk.blob?['owner'],
        'memory': store.textFor('b-private'),
        'persisted': disk.blob?['texts'],
        'bytes': app.bytes,
        'extractions': app.extractions,
      },
      {
        'owner': _b,
        'memory': _text('b-private'),
        'persisted': {'b-private': _text('b-private')},
        'bytes': [(_b, 'b-private')],
        'extractions': [(_b, 'b-private')],
      },
    );
  });

  test('a3 clear fences backfill and a previously started load', () async {
    const id = 'a-private';
    final doc = _doc(id);
    final observations = <String, Object?>{};

    for (final phase in ['bytes', 'extraction']) {
      final gate = Completer<void>();
      final app = _Harness({
        _a: [id],
      });
      app.session
        ..token = _a
        ..email = _a;
      if (phase == 'bytes') {
        app.holdBytes = gate;
      } else {
        app.holdExtraction = gate;
      }
      final testDisk = _Disk();
      final testStore = testDisk.newStore();
      await testStore.load(_a);
      final service = KnowledgeDocumentService(
        backend: app.backend,
        store: testStore,
      );
      final backfill = service.backfill(doc);
      try {
        final requestStarted = phase == 'bytes'
            ? app.bytesStarted
            : app.extractionStarted;
        await requestStarted.future.timeout(const Duration(seconds: 2));
        expect(app.bytes, [(_a, id)]);
        expect(app.extractions, phase == 'bytes' ? isEmpty : [(_a, id)]);
        await app.session.clear();
        await testStore.clear();
        expect(testStore.textFor(id), isNull);
        expect(testDisk.raw, isNull);

        // Exercise a new owner during the bytes await and a new session for
        // the same owner during the extraction await.
        final nextOwner = phase == 'bytes' ? _b : _a;
        app.session
          ..token = nextOwner
          ..email = nextOwner;
        await testStore.load(nextOwner);
      } finally {
        gate.complete();
        await backfill;
      }
      final memory = testStore.textFor(id);
      final persisted = testDisk.raw;
      testStore.invalidateMirror();
      await testStore.load(phase == 'bytes' ? _b : _a);
      observations[phase] = (
        memory: memory,
        disk: persisted,
        reload: testStore.textFor(id),
      );
    }

    await store.load(_a);
    await store.saveText(id, _text(id));
    store.invalidateMirror();
    final gate = Completer<void>();
    disk.holdRead = gate;
    final readsBeforeLoad = disk.reads;
    final staleLoad = store.load(_a);
    expect(disk.reads, readsBeforeLoad + 1);
    await store.clear();
    expect(disk.raw, isNull);
    gate.complete();
    await staleLoad;
    final afterStaleRead = store.textFor(id);
    await store.load(_a);
    observations['held load'] = (
      memory: afterStaleRead,
      disk: disk.raw,
      reload: store.textFor(id),
    );

    expect(observations, {
      for (final phase in ['bytes', 'extraction', 'held load'])
        phase: (memory: null, disk: null, reload: null),
    });
  });

  testWidgets('a4 session restore drops a foreign mirror before disk returns', (
    tester,
  ) async {
    const id = 'a-private';
    await store.load(_a);
    await store.saveText(id, _text(id));
    expect(store.textFor(id), _text(id));
    expect(disk.blob?['owner'], _a);

    final read = Completer<void>();
    disk.holdRead = read;
    final readsBeforeRestore = disk.reads;
    final app = _Harness({});
    app.session
      ..token = _b
      ..email = _b;
    await app.mount(tester);
    expect(tester.widget<MainShell>(find.byType(MainShell)).email, _b);
    final whileReadHeld = store.textFor(id);
    read.complete();
    await tester.pump();

    expect(
      {
        'ownerCheckReadDisk': disk.reads > readsBeforeRestore,
        'mirrorWhileReadHeld': whileReadHeld,
        'mirrorAfterRead': store.textFor(id),
        'diskAfterRead': disk.raw,
      },
      {
        'ownerCheckReadDisk': true,
        'mirrorWhileReadHeld': null,
        'mirrorAfterRead': null,
        'diskAfterRead': null,
      },
    );
  });

  testWidgets(
    'a5 Settings joins the in-flight sign-in restore for the same id',
    (tester) async {
      const id = 'shared-doc';
      final gate = Completer<void>();
      final app = _Harness({
        _a: [id],
      })..holdBytes = gate;
      await app.mount(tester);
      await app.signIn(tester, _a);
      final bytesBeforeSettings = List.of(app.bytes);
      expect(app.extractions, isEmpty, reason: 'The bytes response is held.');

      tester.view.physicalSize = const Size(1080, 3400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      unawaited(
        Navigator.of(tester.element(find.byType(MainShell))).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => SettingsScreen(
              email: _a,
              backend: app.backend,
              knowledgeStore: store,
              settingsStore: SettingsStore.withStorage(
                read: (_) async => null,
                write: (_, _) async {},
                delete: (_) async {},
              ),
              notificationService: FakeReminderNotificationService(),
              openAiKnowledge: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('documents_toggle')), findsOneWidget);
      final bytesWhileHeld = List.of(app.bytes);
      gate.complete();
      await tester.pumpAndSettle();

      expect(store.textFor(id), _text(id));
      expect(
        {
          'beforeSettings': bytesBeforeSettings,
          'whileHeld': bytesWhileHeld,
          'totalBytes': app.bytes,
          'totalExtractions': app.extractions,
        },
        {
          'beforeSettings': [(_a, id)],
          'whileHeld': [(_a, id)],
          'totalBytes': [(_a, id)],
          'totalExtractions': [(_a, id)],
        },
      );
    },
  );

  testWidgets('a6 background failure stays pending and next sign-in retries', (
    tester,
  ) async {
    const id = 'retry-doc';
    final app = _Harness({
      _a: [id],
    })..failFirstBytes.add(id);
    await app.mount(tester);
    await app.signIn(tester, _a);
    final firstRun = {
      'bytes': List.of(app.bytes),
      'extractions': List.of(app.extractions),
      'outageConsumed': app.failFirstBytes.isEmpty,
      'state': store.stateFor(id),
      'failedOnDisk': (disk.blob?['failed'] as List?)?.contains(id) ?? false,
    };

    // Trigger the next login with the same cache, preserving any failed marker.
    await tester.pumpWidget(const SizedBox.shrink());
    await app.session.clear();
    await app.mount(tester);
    await app.signIn(tester, _a);

    expect(
      {
        'firstRun': firstRun,
        'totalBytes': app.bytes,
        'totalExtractions': app.extractions,
        'finalText': store.textFor(id),
      },
      {
        'firstRun': {
          'bytes': [(_a, id)],
          'extractions': <(String, String)>[],
          'outageConsumed': true,
          'state': KnowledgeExtractionState.pending,
          'failedOnDisk': false,
        },
        'totalBytes': [(_a, id), (_a, id)],
        'totalExtractions': [(_a, id)],
        'finalText': _text(id),
      },
    );
  });

  testWidgets('a7 sign-in leaves a ready document alone', (tester) async {
    const id = 'ready-doc';
    const cachedText = 'Locally edited visit notes.';
    final app = _Harness({
      _a: [id],
    });
    await store.load(_a);
    await store.saveEditedText(id, cachedText);
    // Cold mirror: readiness has to be recovered from the existing blob.
    store.invalidateMirror();
    final before = disk.raw;
    await app.mount(tester);
    await app.signIn(tester, _a);

    expect(app.bytes, isEmpty);
    expect(app.extractions, isEmpty);
    expect(disk.raw, before);
    await store.load(_a);
    expect(store.stateFor(id), KnowledgeExtractionState.ready);
    expect(store.textFor(id), cachedText);
  });
}
