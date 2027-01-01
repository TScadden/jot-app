import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/tools/ai_consent_gate.dart';

const banditVoiceBudgetMessage =
    'You have reached Bandit’s daily AI budget. It resets at midnight UTC.';

/// Voice beta is Android only. The server is the sole availability and
/// monetary-budget authority; the device never receives the provider key.
/// Captions are transient and voice requests cannot approve writes.
class BanditVoiceScreen extends StatefulWidget {
  final TabsBackend backend;
  /// Test seam for the authenticated first-party WebSocket handshake.
  @visibleForTesting
  final Future<WebSocket> Function(Uri endpoint, String ticket)? connect;
  const BanditVoiceScreen({super.key, required this.backend, this.connect});

  static bool get isSupported => VoiceInput.isSupported;

  @override
  State<BanditVoiceScreen> createState() => _BanditVoiceScreenState();
}

class _BanditVoiceScreenState extends State<BanditVoiceScreen>
    with WidgetsBindingObserver {
  static const _audio = MethodChannel(
      'com.notel.notel.playground.flutter/bandit_voice_audio');
  static const _pcm = EventChannel(
      'com.notel.notel.playground.flutter/bandit_voice_pcm');

  String _phase = 'Checking availability';
  String _caption = '';
  String _lastUser = '';
  String? _error;
  bool _canStart = false;
  bool _starting = false;
  bool _live = false;
  bool _audioStarting = false;
  bool _muted = false;
  bool _checkingOwner = false;
  bool _speaking = false;
  int _generation = 0;
  ({String owner, int generation})? _owner;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _incoming;
  StreamSubscription<dynamic>? _capture;
  Timer? _silence;
  Timer? _ownerTimer;
  Timer? _readyTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_availability());
  }

  Future<void> _availability() async {
    final owner = await widget.backend.captureCoachActionSession();
    if (!mounted) return;
    if (owner == null) {
      setState(() => _error = 'Sign in to use Bandit voice.');
      return;
    }
    _owner = owner;
    final result = await widget.backend.banditVoiceRequest(
      start: false, generation: owner.generation,
    );
    if (!mounted || await widget.backend.captureCoachActionSession() != owner) {
      return;
    }
    if (!mounted) return;
    final remaining = result?.body?['remainingMicros'];
    final matchingProvider = result?.body?['consentVersion'] ==
        banditVoiceConsentVersion;
    setState(() {
      _canStart = result?.status == 200 &&
          result?.body?['available'] == true && matchingProvider &&
          remaining is num && remaining >= 10020;
      _phase = _canStart ? 'Ready to talk' : 'Voice unavailable';
      _error = _canStart ? null :
          result?.status == 200 && !matchingProvider
              ? 'Bandit voice is unavailable while the service updates.'
              : remaining is num && remaining < 10020
                  ? banditVoiceBudgetMessage
                  : 'Bandit voice is not available on this account yet.';
    });
  }

  Future<void> _start() async {
    if (!_canStart || _starting || _live) return;
    final owner = _owner;
    if (owner == null) return;
    final gen = ++_generation;
    setState(() {
      _starting = true;
      _phase = 'Connecting';
      _error = null;
    });
    try {
      if (!await ensureAiConsent(context, api: LabsApi(backend: widget.backend))) {
        if (mounted) _failed('AI permission is required.');
        return;
      }
      if (!mounted || gen != _generation ||
          await widget.backend.captureCoachActionSession() != owner) {
        if (mounted) _failed('Your account changed. Open voice again.');
        return;
      }
      if (!mounted) return;
      final mic = VoiceSession();
      final permission = await mic.hasPermission() || await mic.requestPermission();
      await mic.dispose();
      if (!permission) {
        if (mounted) _failed('Microphone permission was not granted.');
        return;
      }
      if (!mounted || gen != _generation ||
          await widget.backend.captureCoachActionSession() != owner) {
        if (mounted) _failed('Your account changed. Open voice again.');
        return;
      }
      final result = await widget.backend.banditVoiceRequest(
          start: true, generation: owner.generation);
      if (!mounted || gen != _generation) return;
      final ticket = result?.body?['ticket'];
      if (result?.status == 200 &&
          result?.body?['consentVersion'] != banditVoiceConsentVersion) {
        _failed('Bandit voice is unavailable while the service updates.');
        return;
      }
      if (result?.status != 200 || ticket is! String || ticket.isEmpty) {
        _failed(result?.status == 429 ? banditVoiceBudgetMessage :
            'Could not start Bandit voice. Try again later.');
        return;
      }
      if (await widget.backend.captureCoachActionSession() != owner ||
          !mounted || gen != _generation) {
        if (mounted) _failed('Your account changed. Open voice again.');
        return;
      }
      final endpoint = widget.backend.banditVoiceEndpoint;
      final pending = widget.connect?.call(endpoint, ticket) ??
          WebSocket.connect(endpoint.toString(),
              headers: {'Authorization': 'BanditVoice $ticket'});
      // If the route is dismissed while a connect is pending, close any
      // socket which arrives after its generation has been invalidated.
      unawaited(pending.then<void>((socket) {
        if (!mounted || gen != _generation) unawaited(socket.close());
      }, onError: (Object _) {}));
      final socket = await pending.timeout(const Duration(seconds: 12));
      if (!mounted || gen != _generation) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 10);
      _incoming = socket.listen(
        (dynamic value) => _event(value, gen),
        onError: (Object _) { if (mounted && gen == _generation) _failed('Voice connection lost.'); },
        onDone: () { if (mounted && gen == _generation) _failed('Voice call ended.'); },
        cancelOnError: true,
      );
      _readyTimer = Timer(const Duration(seconds: 15), () {
        if (mounted && gen == _generation && !_live) _failed('Could not connect to voice.');
      });
      _ownerTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (_checkingOwner || gen != _generation) return;
        _checkingOwner = true;
        try {
          if (await widget.backend.captureCoachActionSession() != owner &&
              mounted && gen == _generation) {
            _failed('Your account changed.');
          }
        } finally { _checkingOwner = false; }
      });
    } catch (_) {
      if (mounted && gen == _generation) _failed('Could not start Bandit voice.');
    }
  }

  void _event(dynamic value, int gen) {
    if (!mounted || gen != _generation || value is! String) return;
    try {
      final data = jsonDecode(value);
      if (data is! Map) return;
      final type = data['type'];
      final text = data['text'];
      // No provider playback, native capture, or captions before the
      // ticketed server confirms the exact disclosed provider version.
      if (type != 'ready' && type != 'ended' && !_live) return;
      switch (type) {
        case 'ready':
          if (data['consentVersion'] != banditVoiceConsentVersion) {
            _failed('Bandit voice is unavailable while the service updates.');
          } else if (!_live && !_audioStarting) {
            unawaited(_startAudio(gen));
          }
          break;
        case 'listening':
          _speaking = false;
          unawaited(_invoke('flush', gen: gen));
          setState(() { _caption = ''; _phase = _muted ? 'Muted' : 'Listening'; });
          break;
        case 'user_delta':
          if (text is String) {
            _lastUser = text;
            if (!_speaking) setState(() => _caption = text);
          }
          break;
        case 'speaking':
          _speaking = true;
          setState(() { _caption = ''; _phase = 'Speaking'; });
          break;
        case 'assistant_delta':
          if (text is String) {
            setState(() {
              _caption = '$_caption$text';
              if (_caption.length > 3000) {
                _caption = _caption.substring(_caption.length - 3000);
              }
            });
          }
          break;
        case 'assistant_final':
          if (text is String) setState(() => _caption = text);
          break;
        case 'audio':
          final encoded = data['data'];
          if (_speaking && encoded is String && encoded.length <= 256000) {
            unawaited(_invoke('play', argument: base64Decode(encoded), gen: gen));
          }
          break;
        case 'response_done':
          _speaking = false;
          setState(() => _phase = _muted ? 'Muted' : 'Listening');
          break;
        case 'ended':
          final code = data['code'];
          _failed(code == 'BANDIT_BUDGET_EXHAUSTED' ? banditVoiceBudgetMessage
            : code == 'VOICE_SUPPORT_REQUIRED'
              ? 'Voice mode cannot continue. Return to Bandit chat for support resources. If you are in immediate danger, contact local emergency services.'
              : 'Voice call ended.');
          break;
      }
    } catch (_) {
      _failed('Voice connection stopped.');
    }
  }

  Future<void> _startAudio(int gen) async {
    _audioStarting = true;
    try {
      final owner = _owner;
      if (owner == null ||
          await widget.backend.captureCoachActionSession() != owner) {
        if (mounted && gen == _generation) _failed('Your account changed.');
        return;
      }
      if (!mounted || gen != _generation) return;
      _capture = _pcm.receiveBroadcastStream().listen(
        (dynamic data) {
          if (mounted && gen == _generation && _live && !_muted &&
              data is Uint8List && data.isNotEmpty && data.length <= 4800) {
            _socket?.add(data);
          }
        },
        onError: (Object _) {
          if (mounted && gen == _generation) _failed('Microphone stopped.');
        },
      );
      await _audio.invokeMethod<void>('start');
      final current = mounted && gen == _generation &&
          await widget.backend.captureCoachActionSession() == owner;
      if (!current || !mounted || gen != _generation) {
        await _audio.invokeMethod<void>('stop');
        if (mounted && gen == _generation) _failed('Your account changed.');
        return;
      }
      _readyTimer?.cancel();
      setState(() { _live = true; _starting = false; _phase = 'Listening'; });
    } catch (_) {
      if (mounted && gen == _generation) _failed('Microphone or speaker unavailable.');
    }
  }

  Future<void> _invoke(String method, {Object? argument, required int gen}) async {
    try { await _audio.invokeMethod<void>(method, argument); }
    catch (_) { if (mounted && gen == _generation) _failed('Voice audio stopped.'); }
  }

  Future<void> _toggleMute() async {
    if (!_live) return;
    final gen = _generation;
    final muted = !_muted;
    // Fence mic events immediately on mute. Stop the native AudioRecord;
    // silent PCM keeps only the active provider turn alive.
    setState(() { _muted = muted; _phase = muted ? 'Muted' : 'Listening'; });
    _silence?.cancel();
    await _invoke('mute', argument: muted, gen: gen);
    if (!mounted || gen != _generation) return;
    if (muted) {
      _silence = Timer.periodic(const Duration(milliseconds: 40), (_) {
        if (_muted && _live && gen == _generation) _socket?.add(Uint8List(1920));
      });
    }
  }

  void _failed(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _phase = 'Call ended';
      _live = false;
      _starting = false;
      _canStart = false;
    });
    unawaited(_cleanup());
  }

  Future<void> _cleanup() async {
    _generation++;
    _live = false;
    _audioStarting = false;
    _speaking = false;
    _silence?.cancel();
    _ownerTimer?.cancel();
    _readyTimer?.cancel();
    final socket = _socket;
    _socket = null;
    final incoming = _incoming;
    _incoming = null;
    final capture = _capture;
    _capture = null;
    // Close the billed network connection first and stop native mic immediately.
    if (socket != null) unawaited(socket.close());
    try { await _audio.invokeMethod<void>('stop'); } catch (_) {}
    await capture?.cancel();
    await incoming?.cancel();
  }

  Future<void> _exit({bool text = false}) async {
    final draft = text ? _lastUser : '';
    await _cleanup();
    if (mounted) Navigator.of(context).pop(draft);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
         state == AppLifecycleState.hidden ||
         state == AppLifecycleState.detached) && (_socket != null || _live)) {
      _failed('Voice call ended when you left Tabs.');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_cleanup());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFF8F5FF);
    return Scaffold(
      backgroundColor: const Color(0xFF170D30),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Color(0xFF170D30), Color(0xFF2C174F),
              Color(0xFF73509D), Color(0xFF271345)],
            stops: [0, .40, .76, 1],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(builder: (context, constraints) {
            final showingConsent = _canStart && !_starting && !_live;
            final artHeight = (constraints.maxHeight * (showingConsent ? .30 : .45))
                .clamp(0.0, constraints.maxWidth * .98).toDouble();
            return Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                    child: SingleChildScrollView(
                      reverse: _live,
                      child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(color: const Color(0xFF5F2BA6),
                              borderRadius: BorderRadius.circular(40)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(_phase == 'Muted' ? Icons.mic_off : Icons.graphic_eq,
                                size: 18, color: white),
                            const SizedBox(width: 6),
                            Text(_phase, style: const TextStyle(
                                fontWeight: FontWeight.w600, color: white)),
                          ]),
                        ),
                        const SizedBox(height: 16),
                        Text(
                              _error ?? (_caption.isNotEmpty ? _caption : _live
                                ? 'Talk to Bandit.' : _starting ? 'Connecting…' :
                                'Talk to Bandit'),
                              key: const ValueKey('bandit_voice_caption'),
                              style: const TextStyle(color: white, fontSize: 28,
                                  fontWeight: FontWeight.w400, height: 1.18),
                        ),
                      ],
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  height: artHeight,
                  width: artHeight * 841 / 946,
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => const LinearGradient(
                      begin: Alignment.topCenter, end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
                      stops: [0, .06, .86, 1],
                    ).createShader(bounds),
                    child: ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (bounds) => const LinearGradient(
                        colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
                        stops: [0, .08, .92, 1],
                      ).createShader(bounds),
                      child: Image.asset('assets/images/bandit_welcome_art.webp',
                          fit: BoxFit.contain, cacheHeight: 946,
                          semanticLabel: 'Bandit'),
                    ),
                  ),
                ),
                if (showingConsent)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(children: [
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: constraints.maxHeight * .24),
                        child: const SingleChildScrollView(
                          child: Text('Your microphone audio and transcripts go through Tabs to paid Google Gemini Live. To answer health questions, permitted Tabs and Health Connect data may also be included. Under paid Gemini terms, Google does not use this content for model training and retains it for a limited time for safety, security or required legal disclosures. Tabs does not save voice calls. Mute or end anytime. Voice mode is read-only and informational, not medical advice.',
                            style: TextStyle(color: white, fontSize: 12), textAlign: TextAlign.center),
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton(onPressed: _start,
                          child: const Text('Agree & start call')),
                    ]),
                  ),
                const SizedBox(height: 12),
                Container(
                  key: const ValueKey('bandit_voice_control_pill'),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  decoration: const ShapeDecoration(color: Colors.white, shape: StadiumBorder()),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Return to text chat',
                      onPressed: () => _exit(text: true),
                      icon: const Icon(Icons.text_fields, color: Color(0xFF756D80)),
                    ),
                    IconButton.filled(
                      tooltip: !_live ? 'Microphone unavailable' :
                          _muted ? 'Unmute microphone' : 'Mute microphone',
                      onPressed: _live ? _toggleMute : null,
                      style: IconButton.styleFrom(backgroundColor: const Color(0xFF7865FA),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFFE7E1F7),
                          disabledForegroundColor: const Color(0xFF51416F)),
                      icon: Icon(_muted ? Icons.mic_off : Icons.mic),
                    ),
                    IconButton(
                      tooltip: 'End call',
                      onPressed: _exit,
                      icon: const Icon(Icons.close, color: Color(0xFF756D80)),
                    ),
                  ]),
                ),
                const SizedBox(height: 16),
              ],
            );
          }),
        ),
      ),
    );
  }
}
