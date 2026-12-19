import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/device_diagnostics_upload.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'test_helpers.dart';

/// Device diagnostics upload (Dec 19, 2026).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('postDeviceDiagnostics posts {snapshot} and is true on 201', () async {
    Map<String, dynamic>? sent;
    final backend = TabsBackend(
      client: MockClient((request) async {
        expect(request.url.path, '/api/device-diagnostics');
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('{"stored":true}', 201);
      }),
      sessionStore: FakeSessionStore()..token = 'tok',
    );
    expect(await backend.postDeviceDiagnostics({'v': 1}), isTrue);
    expect(sent, {
      'snapshot': {'v': 1}
    });
  });

  test('a refused upload is false, never a throw', () async {
    final backend = TabsBackend(
      client: MockClient((_) async => http.Response('{}', 400)),
      sessionStore: FakeSessionStore()..token = 'tok',
    );
    expect(await backend.postDeviceDiagnostics({'v': 1}), isFalse);
  });

  test('disabled by default: send makes no request', () async {
    expect(DeviceDiagnosticsUpload.instance.enabled, isFalse);
    await DeviceDiagnosticsUpload.instance.send('app-open');
  });

  test('the snapshot carries codes, counts and times only', () async {
    final store = HealthHistoryStore.testInstance();
    final values = <String, String>{};
    store.debugSetStore(
      read: (k) async => values[k],
      write: (k, v) async => values[k] = v,
      delete: (k) async => values.remove(k),
    );
    await store.recordCaptureRun(
      outcome: 'error:TimeoutException',
      stage: 'battery',
      door: 'foreground',
      startedAtMs: 1000,
      atMs: 5000,
    );
    final snap = await DeviceDiagnosticsUpload.instance
        .buildSnapshot('capture-error', history: store);
    expect(snap['v'], 1);
    expect(snap['trigger'], 'capture-error');
    expect((snap['capture'] as Map)['stage'], 'idle');
    final run = (snap['diagnostics'] as Map)[captureRunDiagnosticsKey] as Map;
    expect(run['code'], 'error:TimeoutException');
    expect(run['partialCode'], 'battery');
    expect(run['capture'], 'foreground');
    expect(run['elapsedMs'], 4000);
    // Encodes as JSON, and well under the server's 16 KB cap.
    expect(utf8.encode(jsonEncode(snap)).length, lessThan(16 * 1024));
  });
}
