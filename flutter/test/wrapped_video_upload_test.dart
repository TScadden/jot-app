import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// Video upload wire shape (F-A1): the server route
/// (wt-server src/routes/wrapped.js, POST /api/wrapped/:year/video)
/// parses JSON only — `{frames: ["<base64 PNG>", …]}` in deck
/// order — and answers 201 {downloadUrl, expiresAt}. The app's
/// previous multipart upload + 200-only success check could never
/// succeed against it; these tests pin the reconciled shape.

void main() {
  late Directory tempDir;
  late List<File> frames;

  // PNG magic bytes + a payload byte, per frame index.
  List<int> pngBytes(int tag) => [0x89, 0x50, 0x4E, 0x47, tag];

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wrapped_video_upload');
    frames = [
      for (var i = 0; i < 2; i++)
        File('${tempDir.path}/frame_$i.png')..writeAsBytesSync(pngBytes(i)),
    ];
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  TabsBackend backend(
    http.Response Function(http.Request) respond, {
    required List<http.Request> captured,
  }) {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    return TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        captured.add(request);
        return respond(request);
      }),
    );
  }

  test('posts JSON base64 frames (never multipart) and accepts '
      'the server\'s 201', () async {
    final captured = <http.Request>[];
    final api = backend(
      (_) => http.Response(
        jsonEncode({
          'downloadUrl': 'https://api.jottracker.com/api/wrapped/'
              'video-download/abc123',
          'expiresAt': '2026-01-01T00:00:00.000Z',
        }),
        201,
      ),
      captured: captured,
    );

    final url = await api.postWrappedVideo(2026, frames);
    expect(url.diagnostic, isNull);
    expect(url.url,
        'https://api.jottracker.com/api/wrapped/video-download/abc123');

    expect(captured, hasLength(1));
    final request = captured.single;
    expect(request.url.path, '/api/wrapped/2026/video');
    expect(request.headers['content-type'],
        contains('application/json'));
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body.keys, ['frames']);
    expect(body['frames'], [
      base64Encode(pngBytes(0)),
      base64Encode(pngBytes(1)),
    ]);
  });


  test('video stitching can exceed the ordinary request timeout', () async {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    final capturedTimeouts = <Duration>[];
    final api = TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        // Model a response arriving after a normal request would time out.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return http.Response(
          jsonEncode({'downloadUrl': 'https://x.invalid/v.mp4'}),
          201,
        );
      }),
    );
    final url = await runZoned(
      () => api.postWrappedVideo(2026, frames),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          capturedTimeouts.add(duration);
          // Accelerate only the ordinary 20-second network timeout.
          final delay = duration == TabsBackend.requestTimeout
              ? Duration.zero
              : duration;
          return parent.createTimer(zone, delay, callback);
        },
      ),
    );
    expect(url.url, 'https://x.invalid/v.mp4');
    expect(url.diagnostic, isNull);
    expect(capturedTimeouts, contains(const Duration(seconds: 150)));
    expect(capturedTimeouts, isNot(contains(TabsBackend.requestTimeout)));
  });

  test('any 2xx succeeds (200 included), non-2xx fails closed',
      () async {
    final ok200 = <http.Request>[];
    final api200 = backend(
      (_) => http.Response(
          jsonEncode({'downloadUrl': 'https://x.invalid/v.mp4'}), 200),
      captured: ok200,
    );
    expect((await api200.postWrappedVideo(2026, frames)).url,
        'https://x.invalid/v.mp4');

    final bad = <http.Request>[];
    final api400 = backend(
      (_) => http.Response(jsonEncode({'error': 'invalid_frames'}), 400),
      captured: bad,
    );
    final invalid = await api400.postWrappedVideo(2026, frames);
    expect(invalid.url, isNull);
    expect(invalid.diagnostic, 'HTTP 400 · invalid_frames');

    final noUrl = <http.Request>[];
    final apiNoUrl = backend(
      (_) => http.Response(jsonEncode({'expiresAt': 'x'}), 201),
      captured: noUrl,
    );
    final missing = await apiNoUrl.postWrappedVideo(2026, frames);
    expect(missing.url, isNull);
    expect(missing.diagnostic, 'HTTP 201 · missing_download_url');
  });

  test('proxy HTML errors expose status and a UUID only', () async {
    const id = 'e2da9a48-a97b-4f78-8ff3-598fa97eec42';
    for (final status in [413, 502, 504]) {
      final api = backend(
        (_) => http.Response('<html>private diagnostic content</html>', status,
          headers: {'x-request-id': id}),
        captured: [],
      );
      final result = await api.postWrappedVideo(2026, frames);
      expect(result.url, isNull);
      expect(result.diagnostic, 'HTTP $status · Request $id');
    }
  });

  test('known server codes are safe; free-form response content is not', () async {
    final busy = backend(
      (_) => http.Response(jsonEncode({'error': 'video_stitch_busy'}), 503),
      captured: [],
    );
    expect((await busy.postWrappedVideo(2026, frames)).diagnostic,
        'HTTP 503 · video_stitch_busy');

    final unsafe = backend(
      (_) => http.Response(
        jsonEncode({'error': 'sensitive response detail', 'token': 'private'}),
        500, headers: {'x-request-id': 'bad: secret-token'}),
      captured: [],
    );
    final result = await unsafe.postWrappedVideo(2026, frames);
    expect(result.url, isNull);
    expect(result.diagnostic, 'HTTP 500');
  });

  test('transport timeout does not claim a server response', () async {
    final session = FakeSessionStore()
      ..token = 'tok'
      ..email = 'a@x.com';
    final api = TabsBackend(
      sessionStore: session,
      client: MockClient((_) async => throw TimeoutException('private detail')),
    );
    final result = await api.postWrappedVideo(2026, frames);
    expect(result.url, isNull);
    expect(result.diagnostic, 'timeout');
  });

  test('missing local frame is classified before dispatch', () async {
    final captured = <http.Request>[];
    final api = backend((_) => http.Response('', 500), captured: captured);
    await frames.first.delete();
    final result = await api.postWrappedVideo(2026, frames);
    expect(result.url, isNull);
    expect(result.diagnostic, 'frame_read_failed');
    expect(captured, isEmpty);
  });

}
