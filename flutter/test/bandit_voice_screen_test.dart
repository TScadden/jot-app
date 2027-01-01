import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/bandit_voice_screen.dart';

import 'test_helpers.dart';

class _VoiceBackend extends TabsBackend {
  final int remaining;
  final String? availabilityVersion;
  final String? ticketVersion;
  bool requestedStart = false;
  bool aiAccepted = true;

  _VoiceBackend(this.remaining, {
    this.availabilityVersion = banditVoiceConsentVersion,
    this.ticketVersion = banditVoiceConsentVersion,
  });

  @override
  Future<({String owner, int generation})?> captureCoachActionSession() async =>
      (owner: 'synthetic@example.test', generation: 1);

  @override
  Future<({int status, Map<String, dynamic>? body})?> labsJsonRequest(
    String method, String path, {Map<String, dynamic>? body}
  ) async => (status: 200, body: {
    'accepted': aiAccepted, 'copy_version': 'ai-consent-v1',
  });

  @override
  Future<({int status, Map<String, dynamic>? body})?> banditVoiceRequest({
    required bool start, required int generation,
  }) async {
    if (start) requestedStart = true;
    final version = start ? ticketVersion : availabilityVersion;
    return (status: 200, body: {
      'available': true, 'remainingMicros': remaining,
      'consentVersion': ?version,
      if (start) 'ticket': 'synthetic-ticket',
    });
  }
}

class _FakeSocket extends Stream<dynamic> implements WebSocket {
  final events = StreamController<dynamic>();
  final outbound = <dynamic>[];
  bool closed = false;

  @override
  Duration? pingInterval;

  @override
  void add(dynamic data) => outbound.add(data);

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
    await events.close();
  }

  void receive(Map<String, dynamic> event) => events.add(jsonEncode(event));

  @override
  StreamSubscription<dynamic> listen(void Function(dynamic)? onData, {
    Function? onError, void Function()? onDone, bool? cancelOnError,
  }) => events.stream.listen(onData, onError: onError, onDone: onDone,
      cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const audio = MethodChannel(
      'com.notel.notel.playground.flutter/bandit_voice_audio');
  const voice = MethodChannel('com.notel.notel.playground.flutter/voice');
  const pcm = MethodChannel(
      'com.notel.notel.playground.flutter/bandit_voice_pcm');
  late List<String> audioCalls;
  late int micPermissions;
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    audioCalls = [];
    micPermissions = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(audio, (call) async {
      audioCalls.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(voice, (call) async {
      if (call.method == 'hasMicPermission') {
        micPermissions++;
        return true;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(pcm, (_) async => null);
  });
  tearDown(() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(audio, null);
    messenger.setMockMethodCallHandler(voice, null);
    messenger.setMockMethodCallHandler(pcm, null);
  });

  testWidgets('voice screen requires affirmative call consent and shows compact exit controls', (tester) async {
    final backend = _VoiceBackend(2000000);
    await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(backend: backend)));
    await tester.pumpAndSettle();
    expect(find.text('Agree & start call'), findsOneWidget);
    expect(find.textContaining('paid Google Gemini Live'), findsOneWidget);
    expect(find.textContaining('model training'), findsOneWidget);
    expect(find.textContaining('not medical advice'), findsOneWidget);
    expect(find.textContaining('Meta Muse'), findsNothing);
    expect(find.byTooltip('Return to text chat'), findsOneWidget);
    expect(find.byTooltip('End call'), findsOneWidget);
    expect(find.byKey(const ValueKey('bandit_voice_control_pill')), findsOneWidget);
    expect(backend.requestedStart, isFalse);
    expect(micPermissions, 0);
    expect(audioCalls, isNot(contains('start')));
  });

  testWidgets('exhausted shared budget disables a visible contrasting microphone', (tester) async {
    final backend = _VoiceBackend(0);
    await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(backend: backend)));
    await tester.pumpAndSettle();
    expect(find.text(banditVoiceBudgetMessage), findsOneWidget);
    expect(find.text('Agree & start call'), findsNothing);
    final button = tester.widget<IconButton>(find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Microphone unavailable'));
    expect(button.onPressed, isNull);
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(button.style!.foregroundColor!.resolve({WidgetState.disabled}),
        const Color(0xFF51416F));
    expect(button.style!.backgroundColor!.resolve({WidgetState.disabled}),
        const Color(0xFFE7E1F7));
    expect(backend.requestedStart, isFalse);
    expect(micPermissions, 0);
  });

  for (final version in [null, 'bandit-voice-meta-v1', 'unknown']) {
    testWidgets('availability fails closed for version ${version ?? "missing"}', (tester) async {
      final backend = _VoiceBackend(2000000, availabilityVersion: version);
      await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(backend: backend)));
      await tester.pumpAndSettle();
      expect(find.text('Voice unavailable'), findsOneWidget);
      expect(find.text('Agree & start call'), findsNothing);
      expect(backend.requestedStart, isFalse);
      expect(micPermissions, 0);
    });

    testWidgets('ticket version ${version ?? "missing"} cannot open provider or audio', (tester) async {
      final backend = _VoiceBackend(2000000, ticketVersion: version);
      await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(
        backend: backend,
        connect: (_, _) async => throw StateError('must not open socket'),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agree & start call'));
      await tester.pumpAndSettle();
      expect(backend.requestedStart, isTrue);
      expect(find.textContaining('unavailable while the service updates'), findsOneWidget);
      expect(audioCalls, isNot(contains('start')));
    });

    testWidgets('wrong ready version ${version ?? "missing"} cannot start audio', (tester) async {
      final backend = _VoiceBackend(2000000);
      final socket = _FakeSocket();
      await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(
        backend: backend,
        connect: (_, ticket) async {
          expect(ticket, 'synthetic-ticket');
          return socket;
        },
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agree & start call'));
      await tester.pumpAndSettle();
      expect(backend.requestedStart, isTrue);
      socket.receive({'type': 'speaking'});
      socket.receive({'type': 'audio', 'data': 'AAAAAAAA'});
      await tester.pump();
      expect(audioCalls, isNot(contains('play')));
      expect(audioCalls, isNot(contains('start')));
      socket.receive({
        'type': 'ready',
        'consentVersion': ?version,
      });
      await tester.pumpAndSettle();
      expect(audioCalls, isNot(contains('start')));
      expect(socket.outbound, isEmpty);
      expect(socket.closed, isTrue);
      expect(find.textContaining('unavailable while the service updates'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('matching ticket and ready start the unchanged PCM capture once', (tester) async {
    final backend = _VoiceBackend(2000000);
    final socket = _FakeSocket();
    await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(
      backend: backend,
      connect: (endpoint, ticket) async {
        expect(endpoint.scheme, 'wss');
        expect(ticket, 'synthetic-ticket');
        return socket;
      },
    )));
    await tester.pumpAndSettle();
    expect(backend.requestedStart, isFalse);
    expect(audioCalls, isNot(contains('start')));
    await tester.tap(find.text('Agree & start call'));
    await tester.pumpAndSettle();
    expect(backend.requestedStart, isTrue);
    expect(audioCalls, isNot(contains('start')));
    socket.receive({'type': 'ready', 'consentVersion': banditVoiceConsentVersion});
    socket.receive({'type': 'ready', 'consentVersion': banditVoiceConsentVersion});
    await tester.pumpAndSettle();
    expect(audioCalls.where((method) => method == 'start'), hasLength(1));
    expect(find.text('Listening'), findsOneWidget);
    expect(find.byTooltip('Mute microphone'), findsOneWidget);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final pcmBytes = Uint8List.fromList([0, 0, 1, 0]);
    await messenger.handlePlatformMessage(pcm.name,
        const StandardMethodCodec().encodeSuccessEnvelope(pcmBytes), (_) {});
    await tester.pump();
    expect(socket.outbound, hasLength(1));
    expect(socket.outbound.single, pcmBytes);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(socket.closed, isTrue);
  });

  test('ticket HTTP request posts only the Gemini consent version', () async {
    final session = FakeSessionStore()
      ..token = 'synthetic-bearer'
      ..email = 'synthetic@example.test'
      ..userId = 'synthetic';
    final backend = TabsBackend(sessionStore: session, client: MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/api/bandit-voice/session');
      expect(request.headers['authorization'], 'Bearer synthetic-bearer');
      expect(jsonDecode(request.body), {'consentVersion': banditVoiceConsentVersion});
      return http.Response(jsonEncode({'ticket': 'synthetic-ticket',
        'consentVersion': banditVoiceConsentVersion}), 200);
    }));
    final owner = await backend.captureCoachActionSession();
    expect(owner, isNotNull);
    final result = await backend.banditVoiceRequest(start: true, generation: owner!.generation);
    expect(result?.status, 200);
  });
}
