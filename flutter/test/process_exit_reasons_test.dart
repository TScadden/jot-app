import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/process_exit_reasons.dart';

/// Android exit reasons on the diagnostics snapshot (Dec 31, 2026).
///
/// The crash breadcrumb can say a run died without saying goodbye, but
/// not what killed it. Android's own exit history can, and these pin the
/// three things that matter: the codes come through, nothing else does,
/// and a platform that cannot answer costs the snapshot nothing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.notel.notel/app_info');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answerWith(Object? Function() reply) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'getExitReasons') return null;
      return reply();
    });
  }

  setUp(() => ProcessExitReasons.debugSupportedOverride = true);

  tearDown(() {
    ProcessExitReasons.debugSupportedOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('a low-memory kill arrives with its codes and counters', () async {
    answerWith(() => [
          {
            'reason': 3,
            'status': 0,
            'importance': 100,
            'pssKb': 412000,
            'rssKb': 520000,
            'atMs': 1798676206632,
          },
        ]);

    final exits = await ProcessExitReasons.instance.read();

    expect(exits, hasLength(1));
    expect(exits.single['reason'], 3);
    expect(exits.single['pssKb'], 412000);
    expect(exits.single['atMs'], 1798676206632);
    expect(ProcessExitReasons.reasonName(3), 'low-memory');
    expect(ProcessExitReasons.reasonName(5), 'crash-native');
    expect(ProcessExitReasons.reasonName(6), 'anr');
  });

  test('free text and unknown fields never ride along', () async {
    answerWith(() => [
          {
            'reason': 6,
            'atMs': 1798676206632,
            // The system's description is free text that could quote
            // anything the process was doing. Even handed to us, it
            // must not reach the payload.
            'description': 'Input dispatching timed out: BP 128/84',
            'processName': 'com.notel.notel',
          },
        ]);

    final exits = await ProcessExitReasons.instance.read();

    expect(exits.single.keys, unorderedEquals(['reason', 'atMs']));
  });

  test('the payload stays bounded however many exits come back', () async {
    answerWith(() => [
          for (var i = 0; i < 40; i++) {'reason': 3, 'atMs': 1798676206632 + i},
        ]);

    expect(await ProcessExitReasons.instance.read(),
        hasLength(ProcessExitReasons.maxEntries));
  });

  test('a platform that cannot answer costs the snapshot nothing', () async {
    answerWith(() => throw PlatformException(code: 'EXIT_REASONS_FAILED'));
    expect(await ProcessExitReasons.instance.read(), isEmpty);

    messenger.setMockMethodCallHandler(channel, null);
    expect(await ProcessExitReasons.instance.read(), isEmpty);

    ProcessExitReasons.debugSupportedOverride = false;
    answerWith(() => [
          {'reason': 3, 'atMs': 1},
        ]);
    expect(await ProcessExitReasons.instance.read(), isEmpty,
        reason: 'only Android keeps an exit history');
  });
}
