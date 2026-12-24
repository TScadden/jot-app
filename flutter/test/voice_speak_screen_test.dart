import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/quicklog/voice_speak_screen.dart';

import 'test_helpers.dart';

/// Dec 2026 speak screen. What matters here is that the user's words are
/// never lost and nothing is ever saved behind their back:
///  * the live transcript is whatever the recognizer last said,
///  * a failed parse still hands back the words,
///  * the screen pops only what the user confirmed.
///
/// The sparkle animation repeats forever, so these tests pump frames by
/// hand — pumpAndSettle would time out.

const _categories = {'1': 'Symptoms', '3': 'Food'};

/// A session with no platform channel behind it. The test drives the
/// callbacks the way the native side would.
class _FakeSession extends VoiceSession {
  _FakeSession({
    this.available = true,
    this.permitted = true,
    this.grantOnRequest = true,
  });

  final bool available;
  final bool permitted;
  final bool grantOnRequest;

  bool started = false;
  bool stopped = false;
  bool cancelled = false;
  String finalText = '';

  @override
  Future<bool> isRecognitionAvailable() async => available;

  @override
  Future<bool> hasPermission() async => permitted;

  @override
  Future<bool> requestPermission() async => grantOnRequest;

  @override
  Future<void> start() async => started = true;

  @override
  Future<String> stop() async {
    stopped = true;
    return finalText;
  }

  @override
  Future<void> cancel() async => cancelled = true;

  @override
  Future<void> dispose() async {}

  /// Stands in for the native event stream.
  void say(String text) => onTranscript?.call(text);

  void fail(String message, {String keptText = ''}) =>
      onError?.call(VoiceInputException(message), keptText);
}

TabsBackend _backendReturning(Object? resultJson, {int status = 200}) {
  final store = FakeSessionStore()..token = 'test-token';
  return TabsBackend(
    sessionStore: store,
    client: MockClient((request) async {
      if (request.url.path == '/api/ai/parse-voice-log') {
        return http.Response(
          resultJson == null ? 'nope' : jsonEncode({'result': resultJson}),
          status,
        );
      }
      return http.Response('not found', 404);
    }),
  );
}

Future<void> _pump(WidgetTester tester, {int frames = 4}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<VoiceSpeakOutcome?> _show(
  WidgetTester tester, {
  required _FakeSession session,
  TabsBackend? backend,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  VoiceSpeakOutcome? popped;
  final completer = Completer<void>();
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          popped = await Navigator.of(context).push<VoiceSpeakOutcome>(
            MaterialPageRoute(
              builder: (_) => VoiceSpeakScreen(
                categories: _categories,
                backend: backend,
                session: session,
              ),
            ),
          );
          completer.complete();
        },
        child: const Text('open'),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await _pump(tester);
  addTearDown(() async {
    if (!completer.isCompleted) return;
    await completer.future;
  });
  return popped;
}

void main() {
  testWidgets('it opens listening, with the timer and the caption',
      (tester) async {
    final session = _FakeSession();
    await _show(tester, session: session);

    expect(session.started, isTrue, reason: 'the mic opens on its own');
    expect(find.byKey(const Key('voiceSpeakTimer')), findsOneWidget);
    expect(find.text('Listening, speak naturally'), findsOneWidget);
    // Nothing said yet — no transcript card to show.
    expect(find.byKey(const Key('voiceTranscriptCard')), findsNothing);
  });

  testWidgets('the transcript card shows the latest text, not a running join',
      (tester) async {
    final session = _FakeSession();
    await _show(tester, session: session);

    session.say('woke up with a bad');
    await _pump(tester);
    expect(find.text('woke up with a bad'), findsOneWidget);

    // The native side always sends the WHOLE transcript, so a later
    // event replaces the earlier one rather than appending to it.
    session.say('woke up with a bad migraine');
    await _pump(tester);
    expect(find.text('woke up with a bad migraine'), findsOneWidget);
    expect(find.text('woke up with a bad'), findsNothing);
  });

  testWidgets('pause shuts the mic and keeps the words', (tester) async {
    final session = _FakeSession();
    await _show(tester, session: session);
    session.say('slept badly');
    await _pump(tester);

    await tester.tap(find.byKey(const Key('voiceSpeakPauseResume')));
    await _pump(tester);

    expect(session.stopped, isTrue);
    expect(find.text('slept badly'), findsOneWidget);
    expect(find.text('You said'), findsOneWidget);
  });

  testWidgets('a recognizer error is shown and the words are kept',
      (tester) async {
    final session = _FakeSession();
    await _show(tester, session: session);
    session.say('my heart was racing');
    await _pump(tester);

    session.fail('[NETWORK] Speech recognition needs a connection right now.',
        keptText: 'my heart was racing');
    await _pump(tester);

    expect(
      find.text('[NETWORK] Speech recognition needs a connection right now.'),
      findsOneWidget,
    );
    expect(find.text('my heart was racing'), findsOneWidget);
  });

  testWidgets('no microphone permission stops before the mic opens',
      (tester) async {
    final session =
        _FakeSession(permitted: false, grantOnRequest: false);
    await _show(tester, session: session);

    expect(session.started, isFalse);
    expect(find.text('Tabs needs microphone access to listen.'), findsOneWidget);
  });

  testWidgets('a device with no recognizer says so instead of listening',
      (tester) async {
    final session = _FakeSession(available: false);
    await _show(tester, session: session);

    expect(session.started, isFalse);
    expect(
      find.text('This device has no speech recognizer. Type it instead.'),
      findsOneWidget,
    );
  });

  testWidgets('Done sorts the transcript and shows the fields',
      (tester) async {
    final session = _FakeSession();
    await _show(
      tester,
      session: session,
      backend: _backendReturning({
        'categoryId': '1',
        'text': 'Woke up with a bad migraine, about a seven.',
        'symptom': 'Migraine',
        'severity': 7,
        'alsoNoted': ['Coffee'],
      }),
    );
    session.say('woke up with a bad migraine about a seven');
    await _pump(tester);

    await tester.tap(find.byKey(const Key('voiceSpeakDone')));
    await _pump(tester, frames: 8);

    expect(find.byKey(const Key('voiceSortedHeading')), findsOneWidget);
    expect(find.text('Woke up with a bad migraine, about a seven.'),
        findsOneWidget);
    expect(find.text('Symptoms'), findsOneWidget);
    expect(find.text('Migraine · severity 7'), findsOneWidget);
    expect(find.text('Coffee'), findsOneWidget);
  });

  testWidgets('a failed parse still shows the words, never an empty screen',
      (tester) async {
    final session = _FakeSession();
    await _show(
      tester,
      session: session,
      backend: _backendReturning(null, status: 500),
    );
    session.say('took my evening meds');
    await _pump(tester);

    await tester.tap(find.byKey(const Key('voiceSpeakDone')));
    await _pump(tester, frames: 8);

    expect(find.text("Couldn't sort that one — here are your words."),
        findsOneWidget);
    expect(find.text('took my evening meds'), findsOneWidget);
    expect(find.byKey(const Key('voiceSortedConfirm')), findsOneWidget);
  });

  testWidgets('Add to log pops the parse marked confirmed', (tester) async {
    final session = _FakeSession();
    VoiceSpeakOutcome? popped;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<VoiceSpeakOutcome>(
              MaterialPageRoute(
                builder: (_) => VoiceSpeakScreen(
                  categories: _categories,
                  session: session,
                  backend: _backendReturning({
                    'categoryId': '3',
                    'text': 'Had toast and coffee.',
                    'symptom': null,
                    'severity': null,
                    'alsoNoted': <String>[],
                  }),
                ),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await _pump(tester);
    session.say('had toast and coffee');
    await _pump(tester);
    await tester.tap(find.byKey(const Key('voiceSpeakDone')));
    await _pump(tester, frames: 8);
    await tester.tap(find.byKey(const Key('voiceSortedConfirm')));
    await _pump(tester, frames: 20);

    expect(popped, isNotNull);
    expect(popped!.confirmed, isTrue,
        reason: 'Add to log means log it — Quick Log saves on this');
    expect(popped!.parse.text, 'Had toast and coffee.');
    expect(popped!.parse.categoryId, '3');
    expect(session.cancelled, isTrue,
        reason: 'the mic is released when the screen goes away');
  });

  testWidgets('Edit hands the words over unconfirmed, keeping the sort',
      (tester) async {
    final session = _FakeSession();
    VoiceSpeakOutcome? popped;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            popped = await Navigator.of(context).push<VoiceSpeakOutcome>(
              MaterialPageRoute(
                builder: (_) => VoiceSpeakScreen(
                  categories: _categories,
                  session: session,
                  backend: _backendReturning({
                    'categoryId': '1',
                    'text': 'Lower back pain.',
                    'symptom': 'Lower back pain',
                    'severity': null,
                    'alsoNoted': <String>[],
                  }),
                ),
              ),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await _pump(tester);
    session.say('lower back pain');
    await _pump(tester);
    await tester.tap(find.byKey(const Key('voiceSpeakDone')));
    await _pump(tester, frames: 8);
    await tester.tap(find.byKey(const Key('voiceSortedEdit')));
    await _pump(tester, frames: 20);

    expect(popped, isNotNull);
    expect(popped!.confirmed, isFalse, reason: 'Edit never saves');
    expect(popped!.parse.text, 'Lower back pain.',
        reason: 'the tidied text is kept, not thrown back to the raw words');
  });

  group('VoiceLogParse.fromJson', () {
    test('keeps the transcript when the server sends no text', () {
      final parse = VoiceLogParse.fromJson(
        const {'text': '   ', 'categoryId': null},
        fallbackText: '  what I said  ',
      );
      expect(parse.text, 'what I said');
      expect(parse.isBare, isTrue);
    });

    test('drops a severity outside 1-10', () {
      for (final bad in [0, 11, -2, 97]) {
        final parse = VoiceLogParse.fromJson(
          {'text': 'x', 'severity': bad},
          fallbackText: 'x',
        );
        expect(parse.severity, isNull, reason: 'severity $bad');
      }
      expect(
        VoiceLogParse.fromJson(const {'text': 'x', 'severity': 7},
                fallbackText: 'x')
            .severity,
        7,
      );
    });

    test('takes at most four tags, strings only', () {
      final parse = VoiceLogParse.fromJson(
        const {
          'text': 'x',
          'alsoNoted': ['a', 'b', '  ', 'c', 'd', 'e', 5],
        },
        fallbackText: 'x',
      );
      expect(parse.alsoNoted, ['a', 'b', 'c', 'd']);
    });
  });
}
