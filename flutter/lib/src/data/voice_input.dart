import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Round 19 — voice input for the Quick Log details field.
///
/// Mirrors the native mic flow (`QuickLogScreen` → `VoiceLogActivity`):
/// the user speaks, recognized text lands in the details field, and
/// tapping Log saves the entry. The native activity does continuous
/// `SpeechRecognizer` listening with its own UI; the Flutter Lab port
/// uses Android's intent-based recognizer
/// (`RecognizerIntent.ACTION_RECOGNIZE_SPEECH`) — no `RECORD_AUDIO`
/// permission, no extra dependency — and returns the top result.
///
/// Team lesson (silent channel failures): every call surfaces its error
/// code visibly (`[CODE] message`), never a silent no-op.
class VoiceInput {
  static const MethodChannel _channel =
      MethodChannel('com.notel.notel.playground.flutter/voice');

  /// The same channel, for [VoiceSession] — the speak screen's live
  /// recognition rides on this one handler, not a second one.
  static MethodChannel get channel => _channel;

  /// Whether voice input can work on this platform. The recognizer
  /// handler exists only in Android's MainActivity.kt — iOS has no
  /// handler registered, so every call there throws
  /// [MissingPluginException]. Surfaces consult this gate and hide
  /// their mic affordances where it is false (Juno pre-submission
  /// sweep, Nov 22, 2026). When an iOS handler is built, this getter
  /// is the only Dart change needed.
  static bool get isSupported =>
      defaultTargetPlatform == TargetPlatform.android;

  /// Launches the system voice recognizer and returns the recognized
  /// text. Throws [VoiceInputException] with a visible `[CODE]` on any
  /// failure (no recognizer app, cancelled, empty result, timeout).
  Future<String> startVoiceInput() async {
    try {
      final text = await _channel.invokeMethod<String>('startVoiceInput');
      if (text == null || text.trim().isEmpty) {
        throw const VoiceInputException(
            'No speech was recognized — try again.');
      }
      return text.trim();
    } on PlatformException catch (e) {
      throw VoiceInputException(
          e.message ?? 'Voice input failed.');
    } on MissingPluginException {
      throw const VoiceInputException(
          'Voice input is not available on this device.');
    }
  }
}

class VoiceInputException implements Exception {
  final String message;
  const VoiceInputException(this.message);

  @override
  String toString() => message;
}

/// Dec 2026 speak screen — the live, headless side of voice input.
///
/// The speak screen draws its own listening UI, so the recognizer must
/// run with no system dialog over it. [VoiceSession] drives Android's
/// `SpeechRecognizer` through the same method channel and reads partial
/// results off a companion event channel.
///
/// A session is a chain of recognizer runs: Android stops the recognizer
/// at every pause, and the native side restarts it and keeps appending,
/// so a thinking pause does not end the entry. Only [stop] and [cancel]
/// end a session — or an error, which always arrives as [onError] with a
/// visible code (team lesson: never a silent no-op).
class VoiceSession {
  VoiceSession({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _channel = methodChannel ?? VoiceInput.channel,
        _events = eventChannel ?? const EventChannel(voiceEventsChannelName);

  static const String voiceEventsChannelName =
      'com.notel.notel.playground.flutter/voice_events';

  final MethodChannel _channel;
  final EventChannel _events;
  StreamSubscription<dynamic>? _subscription;

  /// The text recognized so far — finished segments plus the live run.
  /// Replaces rather than appends: the native side always sends the
  /// whole transcript, so a dropped event cannot desync the screen.
  void Function(String transcript)? onTranscript;

  /// Loudness in dB, for the listening animation. Noisy — roughly ten a
  /// second.
  void Function(double db)? onLevel;

  /// The recognizer is open and listening.
  void Function()? onReady;

  /// The session ended on its own with a visible reason. The transcript
  /// is whatever was heard before it stopped, which may be worth keeping.
  void Function(VoiceInputException error, String transcript)? onError;

  bool _listening = false;
  bool get isListening => _listening;

  /// Whether the microphone permission has already been granted.
  Future<bool> hasPermission() async =>
      await _channel.invokeMethod<bool>('hasMicPermission') ?? false;

  /// Asks for the microphone, showing the system prompt if needed.
  /// Returns whether Tabs may now listen.
  Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestMicPermission') ?? false;
    } on PlatformException catch (e) {
      throw VoiceInputException(e.message ?? 'Could not ask for the microphone.');
    } on MissingPluginException {
      throw const VoiceInputException(
          'Voice input is not available on this device.');
    }
  }

  /// Whether a recognizer is installed at all. False on an Android build
  /// with no speech service — the screen offers the keyboard instead.
  Future<bool> isRecognitionAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isRecognitionAvailable') ??
          false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens the microphone and starts streaming events to the callbacks.
  Future<void> start() async {
    if (_listening) return;
    _subscription ??= _events.receiveBroadcastStream().listen(
          _handleEvent,
          onError: (Object e) => onError?.call(
            VoiceInputException('Listening stopped: $e'),
            '',
          ),
        );
    try {
      await _channel.invokeMethod<void>('startListening');
      _listening = true;
    } on PlatformException catch (e) {
      await _subscription?.cancel();
      _subscription = null;
      throw VoiceInputException(
          '[${e.code}] ${e.message ?? 'Could not start listening.'}');
    } on MissingPluginException {
      await _subscription?.cancel();
      _subscription = null;
      throw const VoiceInputException(
          'Voice input is not available on this device.');
    }
  }

  /// Closes the microphone and returns everything that was heard.
  Future<String> stop() async {
    if (!_listening) return '';
    _listening = false;
    try {
      return await _channel.invokeMethod<String>('stopListening') ?? '';
    } on PlatformException catch (e) {
      throw VoiceInputException(
          '[${e.code}] ${e.message ?? 'Could not stop listening.'}');
    } on MissingPluginException {
      return '';
    }
  }

  /// Drops the session and everything heard in it.
  Future<void> cancel() async {
    _listening = false;
    try {
      await _channel.invokeMethod<void>('cancelListening');
    } on PlatformException {
      // Nothing to cancel — the session is over either way.
    } on MissingPluginException {
      // No handler on this platform.
    }
  }

  /// Releases the event subscription. Call it from the screen's dispose,
  /// after [stop] or [cancel].
  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
  }

  void _handleEvent(dynamic event) {
    if (event is! Map) return;
    switch (event['type']) {
      case 'transcript':
        final text = event['text'];
        if (text is String) onTranscript?.call(text);
        break;
      case 'rms':
        final db = event['db'];
        if (db is num) onLevel?.call(db.toDouble());
        break;
      case 'ready':
        onReady?.call();
        break;
      case 'done':
        _listening = false;
        break;
      case 'error':
        _listening = false;
        final code = event['code'];
        final message = event['message'];
        final text = event['text'];
        onError?.call(
          VoiceInputException(
            '[${code is String ? code : 'VOICE_ERROR'}] '
            '${message is String ? message : 'Listening stopped unexpectedly.'}',
          ),
          text is String ? text : '',
        );
        break;
    }
  }
}

/// Dec 2026 speak screen — what the server made of a spoken entry.
///
/// Every field but [text] can be absent: the server returns null rather
/// than inventing, and drops anything the model made up (a category the
/// app never offered, a severity outside 1-10). [text] is always present
/// — at worst it is the raw transcript.
@immutable
class VoiceLogParse {
  const VoiceLogParse({
    required this.text,
    this.categoryId,
    this.symptom,
    this.severity,
    this.alsoNoted = const [],
  });

  /// The transcript tidied up — filler words dropped, capitalisation
  /// fixed. Not a summary: the user confirms what they said.
  final String text;

  /// A category id from the list the app sent, or null.
  final String? categoryId;

  /// The main symptom in a few words, or null.
  final String? symptom;

  /// 1-10 if the user said a number, else null.
  final int? severity;

  /// Other things mentioned — foods, triggers, other symptoms.
  final List<String> alsoNoted;

  /// True when the parse added nothing beyond the words themselves, so
  /// the screen shows the entry as a plain note.
  bool get isBare =>
      categoryId == null &&
      symptom == null &&
      severity == null &&
      alsoNoted.isEmpty;

  factory VoiceLogParse.fromJson(
    Map<String, dynamic> json, {
    required String fallbackText,
  }) {
    final rawText = json['text'];
    final rawCategory = json['categoryId'];
    final rawSymptom = json['symptom'];
    final rawSeverity = json['severity'];
    final rawAlsoNoted = json['alsoNoted'];

    // The server validates all of this too; re-checking here keeps the
    // screen honest against an older or misbehaving server.
    int? severity;
    if (rawSeverity is num) {
      final value = rawSeverity.toInt();
      if (value >= 1 && value <= 10) severity = value;
    }

    return VoiceLogParse(
      text: rawText is String && rawText.trim().isNotEmpty
          ? rawText.trim()
          : fallbackText.trim(),
      categoryId: rawCategory is String && rawCategory.isNotEmpty
          ? rawCategory
          : (rawCategory is num ? '${rawCategory.toInt()}' : null),
      symptom: rawSymptom is String && rawSymptom.trim().isNotEmpty
          ? rawSymptom.trim()
          : null,
      severity: severity,
      alsoNoted: rawAlsoNoted is List
          ? rawAlsoNoted
              .whereType<String>()
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty)
              .take(4)
              .toList(growable: false)
          : const [],
    );
  }
}
