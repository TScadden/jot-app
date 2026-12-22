import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _stores = ['PatternSurfaceStore', 'CorrelationInsightStore'];

String _callbackBody(String source, String name) {
  // The callbacks are class members indented two spaces, including their
  // closing braces. Ignore comments when looking for executable statements.
  final callback = RegExp(
    '^  (?:static )?(?:void|Future<void>|Future<_RefreshOutcome>) $name'
        r'\([^)]*\)[ \t]+(?:async[ \t]+)?\{\n'
        r'([\s\S]*?)^  \}',
    multiLine: true,
  ).firstMatch(source);
  expect(callback, isNotNull, reason: 'Missing $name in lib/main.dart');
  return callback!.group(1)!
      .replaceAll(RegExp(r'/\*[\s\S]*?\*/|//[^\n]*'), '');
}

String _source(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  final source = _source('lib/main.dart');
  final cacheSession = _source('lib/src/data/patterns_cache_session.dart');

  // Pin the wiring of the private callbacks. The store tests exercise the
  // owner-mismatch behavior directly, without bringing up the app shell.
  for (final callback in [
    '_onRegisterSuccess',
    '_onLoginSuccess',
    '_restoreSession',
  ]) {
    test('$callback claims both Patterns stores for the session owner', () {
      final body = _callbackBody(source, callback);
      final claim = _callbackBody(cacheSession, 'claim');
      expect(body, contains('unawaited(PatternsCacheSession.claim(email));'));
      for (final store in _stores) {
        expect(claim, contains('await $store.instance.clearIfOwnerMismatch(owner);'));
      }
    });
  }

  test('expiry wipes both Patterns stores before notifying the shell', () {
    final body = _callbackBody(source, '_onSessionExpired');
    final backend = _source('lib/src/data/tabs_backend.dart');
    final expiry = _callbackBody(backend, '_definitiveFailure');
    final session = _source('lib/src/data/session_store.dart');
    expect(expiry, matches(r'await _sessionStore\.clearIfRejected\(generation, refreshToken\)[\s\S]*callback\(\);'));
    // clear() may forget account-bound display state around the wipe
    // (main's sleep prior + Labs verdict), but the wipe is the result.
    expect(session, matches(r'Future<bool> clear\([^)]*\)(?:\s*=>|\s*async\s*\{[^}]*?return\s+await)\s*PatternsCacheSession\.end\('));
    expect(session, matches(r'clearIfRejected[\s\S]*PatternsCacheSession\.end\([\s\S]*isRejectedPair:.*readRefreshToken\(\) == refreshToken'));
    for (final store in _stores) {
      expect(cacheSession, contains('$store.instance.deleteForSession,'));
    }
    expect(cacheSession, contains('...clearAuth, ..._cacheDeletes'));
    expect(body, contains('PatternsCacheSession.forget();'));
  });
}
