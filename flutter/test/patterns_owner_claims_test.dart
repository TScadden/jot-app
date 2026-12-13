import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _stores = ['PatternSurfaceStore', 'CorrelationInsightStore'];

String _callbackBody(String source, String name) {
  // The callbacks are class members indented two spaces, including their
  // closing braces. Ignore comments when looking for executable statements.
  final callback = RegExp(
    '^  (?:void|Future<void>) $name'
        r'\([^\n]*\) (?:async )?\{\n'
        r'([\s\S]*?)^  \}',
    multiLine: true,
  ).firstMatch(source);
  expect(callback, isNotNull, reason: 'Missing $name in lib/main.dart');
  return callback!.group(1)!
      .replaceAll(RegExp(r'/\*[\s\S]*?\*/|//[^\n]*'), '');
}

List<String> _storesMissingCall(String body, String call) => [
  for (final store in _stores)
    if (!RegExp(
      r'^\s*unawaited\(\s*' + store + r'\.instance\.' +
          RegExp.escape(call) + r'\s*\);',
      multiLine: true,
    ).hasMatch(body))
      store,
];

void main() {
  final source = File('lib/main.dart').readAsStringSync().replaceAll('\r\n', '\n');

  // Pin the wiring of the private callbacks. The store tests exercise the
  // owner-mismatch behavior directly, without bringing up the app shell.
  for (final callback in [
    '_onRegisterSuccess',
    '_onLoginSuccess',
    '_restoreSession',
  ]) {
    test('$callback claims both Patterns stores for the session owner', () {
      final body = _callbackBody(source, callback);
      expect(_storesMissingCall(body, 'clearIfOwnerMismatch(email)'), isEmpty);
    });
  }

  test('_onSessionExpired clears both Patterns stores', () {
    final body = _callbackBody(source, '_onSessionExpired');
    expect(_storesMissingCall(body, 'clear()'), isEmpty);
  });
}
