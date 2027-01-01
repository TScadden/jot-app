import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/analytics.dart';

// Test-only real loopback HTTP. Not imported by lib/, not a credential or
// endpoint for any build. Exercise the exact injected Analytics sink seam,
// prior to any profile/account creation.
class _RealHttpOverrides extends HttpOverrides {}

class _FixtureClient {
  _FixtureClient(this.port);
  final int port;
  final HttpClient _client = HttpClient()
    ..userAgent = null
    ..autoUncompress = false
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 3);
  String? _capture;
  String? _revoke;
  bool _enabled = false;
  static final capability = List.filled(43, 'f').join();

  Future<Map<String, dynamic>> _post(
    String route, Map<String, Object> body, {String? capture, String? revoke}
  ) async {
    final req = await _client.post('127.0.0.1', port,
        '/analytics-synthetic-v1/$route');
    req.followRedirects = false;
    req.persistentConnection = false;
    req.headers.removeAll(HttpHeaders.acceptEncodingHeader);
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    req.headers.set('x-analytics-synthetic-key', capability);
    if (capture != null) req.headers.set('x-analytics-capture', capture);
    if (revoke != null) req.headers.set('x-analytics-revoke', revoke);
    final bytes = utf8.encode(jsonEncode(body));
    req.contentLength = bytes.length;
    req.add(bytes);
    final response = await req.close().timeout(const Duration(seconds: 4));
    final text = await utf8.decoder.bind(response).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('fixture request rejected');
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<void> gate(bool enabled) async {
    _enabled = false;
    if (!enabled) {
      final revoke = _revoke;
      _capture = null;
      _revoke = null;
      if (revoke != null) await _post('revoke', {}, revoke: revoke);
      return;
    }
    final reply = await _post('enroll', {});
    _capture = reply['captureToken'] as String;
    _revoke = reply['revokeToken'] as String;
    _enabled = true;
  }

  Future<void> send(String event, Map<String, Object> properties) async {
    final token = _capture;
    if (!_enabled || token == null) return;
    await _post('events', {'events': [{'event': event, 'properties': properties}]},
        capture: token);
  }

  void close() {
    _enabled = false;
    _capture = null;
    _revoke = null;
    _client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(Analytics.resetForTesting);

  test('anonymous explicit choice before account setup gates actual fixture wire',
      () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = _FixtureClient(server.port);
      final done = Completer<void>();
      final requests = <({String path, Map<String, List<String>> headers,
          Map<String, dynamic> body})>[];
      final fakeCapture = List.filled(43,'c').join();
      final fakeRevoke = List.filled(43,'r').join();
      server.listen((req) async {
        final headers = <String, List<String>>{};
        req.headers.forEach((key, values) => headers[key] = List.of(values));
        final raw = await utf8.decoder.bind(req).join();
        final body = jsonDecode(raw) as Map<String, dynamic>;
        requests.add((path: req.uri.path, headers: headers, body: body));
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path.endsWith('/enroll')) {
          req.response.statusCode = 201;
          req.response.write(jsonEncode({'captureToken': fakeCapture,
            'revokeToken': fakeRevoke}));
        } else if (req.uri.path.endsWith('/events')) {
          req.response.statusCode = 202;
          req.response.write('{"aggregated":1}');
          if (!done.isCompleted) done.complete();
        } else {
          req.response.write('{"captureStopped":true}');
        }
        await req.response.close();
      });
      try {
        // Explicit fixture choice is intentionally anonymous and zero-state.
        // No SettingsStore, auth generation or profile is created by this test.
        var optedIn = false;
        await Analytics.bootstrap(usageEnabled: false,
          sink: client.send, sdkGate: client.gate,
          consentVerifier: () async => optedIn);
        Analytics.capture(AnalyticsEvent.onboardingStepCompleted,
            properties: {'step': 'consent'});
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(requests, isEmpty);
        optedIn = true;
        await Analytics.setEnabled(true);
        Analytics.capture(AnalyticsEvent.onboardingStepCompleted, properties: {
          'step': 'consent', 'account_id': 'CANARY_ACCOUNT',
          'notes': 'CANARY_HEALTH'
        });
        await done.future.timeout(const Duration(seconds: 5));
        optedIn = false;
        await Analytics.setEnabled(false);
        Analytics.capture(AnalyticsEvent.onboardingStepCompleted,
            properties: {'step': 'profile_setup'});
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(requests.map((r) => r.path), [
          '/analytics-synthetic-v1/enroll', '/analytics-synthetic-v1/events',
          '/analytics-synthetic-v1/revoke'
        ]);
        const allowed = {'host','connection','content-type','content-length',
          'accept','x-analytics-synthetic-key','x-analytics-capture','x-analytics-revoke'};
        for (final r in requests) {
          expect(r.headers.keys.every(allowed.contains), isTrue,
            reason: 'unexpected transport header: ${r.headers.keys.where((k) => !allowed.contains(k))}');
          expect(r.path.contains('?'), isFalse);
          expect(jsonEncode(r.body), isNot(contains('CANARY')));
        }
        expect(requests[0].body, isEmpty);
        expect(requests[1].headers['x-analytics-capture'], [fakeCapture]);
        expect(requests[2].headers['x-analytics-revoke'], [fakeRevoke]);
        final events = requests[1].body['events'] as List<dynamic>;
        expect(events.single['event'], 'onboarding_step_completed');
        expect(events.single['properties']['step'], 'consent');
        expect(requests[2].body, isEmpty);
      } finally {
        client.close();
        await server.close(force: true);
      }
    }, _RealHttpOverrides());
  });
}
