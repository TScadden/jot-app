// Isolated synthetic native SDK probe. Never an app entrypoint in a shipped
// build; CI copies this into a throwaway Android package with NO account,
// health, permissions, app bootstrap, or real project token. Target is exactly
// loopback via adb reverse. Do not change it to a real provider.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:tabs_lab/src/data/analytics.dart';

const _loopback = 'http://127.0.0.1:8765';
const _fakeToken = 'phc_tabs_synthetic_canary_invalid';

Future<void> _marker(String phase) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse('$_loopback/fixture/$phase'));
    final response = await request.close();
    await response.drain<void>();
    if (response.statusCode != 200) throw StateError('Canary marker failed');
  } finally {
    client.close(force: true);
  }
}

Future<void> _settle() async {
  await Posthog().flush();
  await Future<void>.delayed(const Duration(seconds: 3));
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode || !Platform.isAndroid) {
    throw StateError('Synthetic debug Android canary only');
  }
  runApp(const Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: Text('Offline synthetic analytics canary')),
  ));
  await _marker('before_setup');
  final config = Analytics.buildPostHogConfig(_fakeToken)
    ..host = _loopback
    ..flushAt = 20
    ..flushInterval = const Duration(seconds: 60);
  // Deliberately probe the native bridge with a fake token. The actual app
  // does not setup at all on decline; this additionally tests SDK optOut.
  await Posthog().setup(config);
  await Posthog().capture(eventName: 'login_completed',
    properties: {'method': 'email', 'note_text': 'CANARY_NOT_REAL_NOTE'});
  await _settle();

  await _marker('enabled');
  await Posthog().optIn();
  await Posthog().capture(eventName: 'app_opened', properties: {
    'app_version': '1.2.3',
    'os': 'android',
    'device_model': 'CANARY_FAKE_MODEL',
    'os_version': 'CANARY_RAW_OS',
    '\$ip': '203.0.113.7',
    'user_id': 'CANARY_FAKE_ACCOUNT',
    'note_text': 'CANARY_NOT_REAL_NOTE',
  });
  await Posthog().capture(eventName: 'quick_log_completed', properties: {
    'method': 'typed',
    'query': 'CANARY_FAKE_QUERY',
  }, userProperties: {'email': 'canary@example.invalid'});
  await Posthog().capture(eventName: 'app_backgrounded', properties: {
    'duration_bucket': '1_5m', 'duration_ms': 123456,
  });
  await Posthog().capture(eventName: 'CANARY_UNAPPROVED_EVENT');
  // Real log-API call with an invented marker; the Dart log guard drops it.
  await Posthog().captureLog(body: 'CANARY_FAKE_CONSOLE');
  await _settle();

  // Deliberately stage an unflushed event before revocation.
  await Posthog().capture(eventName: 'paywall_viewed',
    properties: {'placement': 'settings_membership'});
  await _marker('revoked');
  await Posthog().optOut();
  await Posthog().reset();
  await Posthog().capture(eventName: 'coach_opened');
  await _settle();
  await _marker('done');
}
