import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_video_player.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_video_store.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_viewer.dart';

import 'test_helpers.dart';

/// The entry screen's local replay: with no payload available, the
/// signed-in account can still watch the video it saved, and nobody
/// else's.

const _notReady = ValueKey('wrappedNotReady');
const _replayButton = ValueKey('wrappedLocalReplayButton');

/// Answers the deck fetch from [body] and records every Wrapped call.
class _RecordingBackend extends TabsBackend {
  final Map<String, dynamic>? body;
  final List<String> calls = [];

  _RecordingBackend(this.body) : super(sessionStore: FakeSessionStore());

  @override
  Future<Map<String, dynamic>?> fetchWrapped(int year) async {
    calls.add('fetch:$year');
    return body;
  }

  @override
  Future<int?> postWrappedShare(int year) async {
    calls.add('share:$year');
    return null;
  }

  @override
  Future<String?> postWrappedVideo(int year, List<File> frames) async {
    calls.add('video:$year');
    return null;
  }
}

/// Records which owners the screen asks about; [gate], when set,
/// stalls every lookup until it completes.
class _RecordingStore extends WrappedVideoStore {
  final List<String?> owners = [];
  Completer<void>? gate;

  _RecordingStore(Directory dir) : super(directoryProvider: () async => dir);

  @override
  Future<File?> localFile({required int year, String? owner}) async {
    owners.add(owner);
    await gate?.future;
    return super.localFile(year: year, owner: owner);
  }
}

Map<String, dynamic> _deck() => {
      'userId': 'id-a',
      'year': 2026,
      'tier': 1,
      'generatedAt': 1798761600000,
      'partial': false,
      'windowStart': '2026-01-01',
      'windowEnd': '2026-12-31',
      'cards': [
        {
          'cardId': 'framing',
          'streamId': 'framing',
          'fieldId': 'g1',
          'kicker': 'TABS PRESENTS',
          'heroValue': '2026',
          'heroLabel': 'your year in review',
          'body': 'It happened.',
          'shareable': true,
        },
      ],
    };

void main() {
  late Directory dir;
  late _RecordingStore store;
  late FakeSessionStore session;
  late Map<String, String> viewed;
  late _RecordingBackend backend;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('wrapped_local_replay');
    store = _RecordingStore(dir);
    session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@example.com'
      ..userId = 'id-a';
    viewed = {};
  });

  tearDown(() => dir.deleteSync(recursive: true));

  /// Lets real file IO and the widget tree both make progress.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<File> save(WidgetTester tester, String? owner,
      {int year = 2026}) async {
    final file = await tester.runAsync(
        () => store.saveBytes(year: year, owner: owner, bytes: [1, 2, 3]));
    return file!;
  }

  Future<void> pumpEntry(
    WidgetTester tester, {
    Map<String, dynamic>? body,
    DateTime? now,
    bool settled = true,
  }) async {
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    backend = _RecordingBackend(body);
    await tester.pumpWidget(MaterialApp(
      home: WrappedEntryScreen(
        wrappedService: WrappedService(
          backendFactory: () => backend,
          viewedStore: WrappedViewedStore(
            read: (k) async => viewed[k],
            write: (k, v) async => viewed[k] = v,
          ),
          now: () => now ?? DateTime(2027, 1, 9),
        ),
        sessionStore: session,
        videoStore: store,
      ),
    ));
    if (settled) await settle(tester);
  }

  void expectNotReady() {
    expect(find.byKey(_notReady), findsOneWidget);
    expect(
      find.text("Your Wrapped isn't ready yet. "
          'It arrives at the end of the year.'),
      findsOneWidget,
    );
    expect(find.byKey(_replayButton), findsNothing);
    expect(find.byType(WrappedVideoPlayerScreen), findsNothing);
  }

  Future<void> expectReplays(WidgetTester tester, File file) async {
    expect(find.byKey(_notReady), findsNothing);
    // Offered, never auto-played.
    expect(find.byType(WrappedVideoPlayerScreen), findsNothing);
    await tester.tap(find.byKey(_replayButton));
    await settle(tester);
    final player = tester.widget<WrappedVideoPlayerScreen>(
        find.byType(WrappedVideoPlayerScreen));
    expect(player.source.isLocal, isTrue);
    expect(player.source.file!.path, file.path);
    expect(find.byType(WrappedViewerScreen, skipOffstage: false), findsNothing);
  }

  testWidgets(
      "no payload + a video saved under the account ID (the viewer's save "
      'key): replay plays it with no server call and no viewed stamp',
      (tester) async {
    final file = await save(tester, 'id-a');
    await pumpEntry(tester);
    final callsAfterLoad = List.of(backend.calls);
    await expectReplays(tester, file);

    // Only the normal availability check ran; the replay added nothing.
    expect(callsAfterLoad, ['fetch:2027', 'fetch:2026']);
    expect(backend.calls, callsAfterLoad);
    expect(viewed, isEmpty);
  });

  testWidgets('no payload + a video saved under the session email: replays',
      (tester) async {
    session.userId = null;
    final file = await save(tester, 'a@example.com');
    await pumpEntry(tester);
    await expectReplays(tester, file);
  });

  testWidgets('the saved video stays reachable after January', (tester) async {
    final file = await save(tester, 'id-a');
    await pumpEntry(tester, now: DateTime(2027, 6, 1));
    await expectReplays(tester, file);
  });

  testWidgets('no payload + no saved video: not-ready', (tester) async {
    await pumpEntry(tester);
    expectNotReady();
  });

  testWidgets("no payload + only another account's video: not-ready",
      (tester) async {
    await save(tester, 'id-b');
    await save(tester, 'b@example.com');
    await pumpEntry(tester);
    expectNotReady();
    expect(store.owners.toSet(), {'id-a', 'a@example.com'});
  });

  testWidgets('signed out: not-ready, and the store is never consulted',
      (tester) async {
    await save(tester, 'id-a');
    await save(tester, null); // the store's shared 'anonymous' segment
    session
      ..email = null
      ..userId = null;
    await pumpEntry(tester);
    expectNotReady();
    expect(store.owners, isEmpty);
  });

  testWidgets('an account switch before the tap plays nothing',
      (tester) async {
    await save(tester, 'id-a');
    await pumpEntry(tester);
    session
      ..email = 'b@example.com'
      ..userId = 'id-b';
    await tester.tap(find.byKey(_replayButton));
    await settle(tester);
    expectNotReady();
  });

  testWidgets(
      'a stalled lookup lands on not-ready after the grace period, and the '
      'replay still appears when it answers', (tester) async {
    await save(tester, 'id-a');
    final gate = store.gate = Completer<void>();
    await pumpEntry(tester, settled: false);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(_notReady), findsNothing);

    await tester.pump(WrappedEntryScreen.savedVideoGrace);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expectNotReady();

    gate.complete();
    await settle(tester);
    expect(find.byKey(_notReady), findsNothing);
    expect(find.byKey(_replayButton), findsOneWidget);
  });

  testWidgets('leaving during a stalled lookup is safe', (tester) async {
    final gate = store.gate = Completer<void>();
    await pumpEntry(tester, settled: false);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    gate.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'payload available: the deck opens and is stamped viewed, with no '
      'replay offered', (tester) async {
    await save(tester, 'id-a');
    await pumpEntry(tester, body: _deck(), now: DateTime(2026, 12, 31));
    expect(find.byType(WrappedViewerScreen), findsOneWidget);
    expect(find.byKey(_replayButton, skipOffstage: false), findsNothing);
    expect(find.byKey(_notReady, skipOffstage: false), findsNothing);
    expect(viewed, {'wrapped_viewed_2026': 'a@example.com'});
  });
}
