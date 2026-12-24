// Capture harness for the Dec 2026 speak screen.
// Runs only when VOICE_CAPTURE_OUT is set. Three shots: listening,
// paused, sorted.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/quicklog/voice_speak_screen.dart';

import 'test_helpers.dart';

/// No platform channel: the capture drives the screen the way the
/// recognizer would.
class _CaptureSession extends VoiceSession {
  @override
  Future<bool> isRecognitionAvailable() async => true;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> start() async {}

  @override
  Future<String> stop() async => '';

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {}

  void say(String text) => onTranscript?.call(text);

  void level(double db) => onLevel?.call(db);
}

void main() {
  testWidgets('capture the speak screen', (tester) async {
    final outPath = Platform.environment['VOICE_CAPTURE_OUT'];
    if (outPath == null) {
      debugPrint('VOICE_CAPTURE_OUT unset — capture skipped');
      return;
    }
    final outDir = Directory(outPath)..createSync(recursive: true);

    await tester.runAsync(() async {
      final loader = FontLoader('Roboto');
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      loader.addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      await loader.load();
      final iconPath = Platform.environment['MATERIAL_ICONS_OTF'];
      if (iconPath != null) {
        final bytes = await File(iconPath).readAsBytes();
        final icons = FontLoader('MaterialIcons');
        icons.addFont(
            Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
        await icons.load();
      }
    });

    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    TabsBackend.debugResetSharedCaches();

    final session = _CaptureSession();
    final backend = TabsBackend(
      sessionStore: FakeSessionStore()..token = 'tok',
      client: MockClient((request) async {
        if (request.url.path == '/api/ai/parse-voice-log') {
          return http.Response(
            jsonEncode({
              'result': {
                'categoryId': '1',
                'text':
                    'Woke up with a bad migraine, about a seven, and my heart '
                        'was racing after coffee.',
                'symptom': 'Migraine',
                'severity': 7,
                'alsoNoted': ['Heart racing', 'Coffee'],
              }
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      }),
    );

    final rootKey = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: rootKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto'),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            devicePixelRatio: 3,
            padding: EdgeInsets.only(top: 24),
          ),
          child: VoiceSpeakScreen(
            categories: const {'1': 'Symptoms', '3': 'Food'},
            backend: backend,
            session: session,
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();

    Future<void> shot(String name) async {
      final boundary =
          rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        // toImage() must sit inside runAsync or the future never
        // completes and the test hangs to its timeout.
        final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${outDir.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      });
    }

    // 1. Listening, mid-sentence.
    session.say('Woke up with a bad migraine, about a seven…');
    session.level(6);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await shot('voice_listening');

    // 2. Paused, the whole thing heard.
    session.say('Woke up with a bad migraine, about a seven, and my heart '
        'was racing after coffee.');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byKey(const Key('voiceSpeakPauseResume')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await shot('voice_paused');

    // 3. Sorted.
    await tester.tap(find.byKey(const Key('voiceSpeakDone')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    await shot('voice_sorted');
  });
}
