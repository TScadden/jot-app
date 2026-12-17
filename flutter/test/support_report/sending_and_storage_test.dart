import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

import '../test_helpers.dart';

/// P3 client reporter (design §1.4–§1.8): the brief's named fail-first
/// tests for the send modes, the queue's delete/keep rules, the unknown
/// server-code header, and the never-persisted breadcrumb buffer.

/// An upload client whose requests hang until [close] — which then fails
/// them with a [http.ClientException], exactly like a real `IOClient`
/// aborted mid-request.
class _HangingClient extends http.BaseClient {
  final List<Completer<http.StreamedResponse>> pending =
      <Completer<http.StreamedResponse>>[];
  int requests = 0;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests++;
    final c = Completer<http.StreamedResponse>();
    pending.add(c);
    return c.future;
  }

  @override
  void close() {
    closed = true;
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(http.ClientException('Connection closed'));
      }
    }
    pending.clear();
  }
}

class _Rig {
  _Rig(this.dir, this.reporter, this.queue, this.settings);

  final Directory dir;
  final SupportReporter reporter;
  final ReportQueue queue;
  final Map<String, String> settings;

  Future<void> dispose() async {
    reporter.dispose();
    if (dir.existsSync()) await dir.delete(recursive: true);
  }
}

Future<_Rig> _rig({
  required http.Client Function() client,
  Map<String, String>? settings,
}) async {
  final dir = await Directory.systemTemp.createTemp('support_send_test_');
  final backing = settings ?? <String, String>{};
  final queue = ReportQueue(directoryProvider: () async => dir);
  final reporter = SupportReporter.forTesting(
    queue: queue,
    installIdStore: InstallIdStore(
      directoryProvider: () async => dir,
      excludeFromBackup: (_) async {},
    ),
    sender: ReportSender(clientFactory: client),
    settingsStore: SettingsStore.withStorage(
      read: (k) async => backing[k],
      write: (k, v) async => backing[k] = v,
      delete: (k) async => backing.remove(k),
    ),
    appVersionLoader: () async => (version: '1.4.0', buildNumber: '212'),
    deviceInfoLoader: () async => (
      platform: ReportPlatform.android,
      osVersion: '15',
      deviceModel: 'Pixel 8',
    ),
    connectivityLoader: () async => Transport.wifi,
    connectivityStream: () => const Stream<Transport>.empty(),
    platformOverride: ReportPlatform.android,
  );
  await reporter.init();
  return _Rig(dir, reporter, queue, backing);
}

FailureInput _failure() => FailureInput(
      operation: Operation.habitCheckin,
      failureKind: FailureKind.httpError,
      errorClass: ErrorClass.none,
      errorCode: ClientErrorCode.httpRefused,
      httpStatus: 400,
      serverCode: ServerCode.categoryRefInvalid,
      attempts: 1,
      failedAt: DateTime.now().toUtc(),
    );

void main() {
  test('server_code_unknown_header_is_null', () async {
    // The vocabulary parser: unknown → null, never a pass-through string.
    expect(ServerCode.tryParse('HABIT_NAME_Drink water'), isNull);
    expect(ServerCode.tryParse(''), isNull);
    expect(ServerCode.tryParse(null), isNull);
    expect(ServerCode.tryParse('CATEGORY_REF_INVALID'),
        ServerCode.categoryRefInvalid);

    // Through the backend: an unknown X-Error-Code header yields a null
    // serverCode on the observed outcome; status is still kept.
    final backend = TabsBackend(
      client: MockClient((_) async => http.Response('{}', 400,
          headers: const {'X-Error-Code': 'SOMETHING_NEW_FROM_SERVER'})),
      sessionStore: FakeSessionStore()..token = 'tok',
    );
    final outcome = await backend.logHabitObserved(
        habitId: 'h1', date: '2026-12-15', completed: true);
    expect(outcome.ok, isFalse);
    expect(outcome.statusCode, 400);
    expect(outcome.serverCode, isNull);
    final detailed = await backend.logHabitDetailedObserved(
        habitId: 'h1', date: '2026-12-15', completed: true);
    expect(detailed.result, HabitWriteOutcome.refused);
    expect(detailed.outcome.serverCode, isNull);
  });

  test('breadcrumbs_never_persisted', () {
    // Scan: the buffer is only ever read through Breadcrumbs.snapshot(),
    // and only the builder (the queued report's `breadcrumbs` field)
    // consumes a snapshot. No I/O, encoding, storage or logging in the
    // buffer itself.
    final buffer =
        File('lib/src/data/support_report/breadcrumbs.dart').readAsStringSync();
    for (final banned in [
      'dart:io',
      'dart:convert',
      'jsonEncode',
      'SettingsStore',
      'SharedPreferences',
      'FlutterSecureStorage',
      'path_provider',
      'print(',
      'debugPrint',
      'log(',
    ]) {
      expect(buffer.contains(banned), isFalse,
          reason: 'breadcrumbs.dart must not touch "$banned"');
    }

    final libDir = Directory('lib');
    final snapshotReaders = <String>[];
    for (final f in libDir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      final src = f.readAsStringSync();
      if (src.contains('_breadcrumbs.snapshot()') ||
          src.contains('breadcrumbs.snapshot()')) {
        snapshotReaders.add(f.path.replaceAll('\\', '/'));
      }
    }
    expect(snapshotReaders,
        ['lib/src/data/support_report/support_reporter.dart'],
        reason: 'only the facade reads the buffer');
    final facade = File('lib/src/data/support_report/support_reporter.dart')
        .readAsStringSync();
    // Every snapshot read is handed straight to the builder.
    final reads = RegExp(r'_breadcrumbs\.snapshot\(\)').allMatches(facade);
    final builderReads =
        RegExp(r'breadcrumbs:\s*_breadcrumbs\.snapshot\(\)|crumbs = _breadcrumbs\.snapshot\(\)')
            .allMatches(facade);
    expect(reads.length, builderReads.length);
    expect(facade.contains(RegExp(r'(debugPrint|print)\([^)]*crumb')), isFalse);
  });

  test('queue_deleted_after_send', () async {
    var status = 201;
    final rig = await _rig(
        client: () => MockClient((_) async => http.Response('{}', status)));
    addTearDown(rig.dispose);

    // 2xx → deleted.
    var h = rig.reporter.recordFailure(_failure())!;
    var r = await rig.reporter.sendNow(h);
    expect(r.sent, isTrue);
    expect(await rig.queue.listEntries(), isEmpty);

    // Idempotent 200 → deleted.
    status = 200;
    h = rig.reporter.recordFailure(_failure())!;
    await rig.reporter.sendNow(h);
    expect(await rig.queue.listEntries(), isEmpty);

    // Permanent rejects 400 / 413 / 422 → deleted (never retried).
    for (final s in [400, 413, 422]) {
      status = s;
      h = rig.reporter.recordFailure(_failure())!;
      r = await rig.reporter.sendNow(h);
      expect(r.sent, isFalse);
      expect(await rig.queue.listEntries(), isEmpty, reason: 'HTTP $s');
    }

    // 5xx → kept for a later pass.
    status = 503;
    h = rig.reporter.recordFailure(_failure())!;
    await rig.reporter.sendNow(h);
    final kept = await rig.queue.listEntries();
    expect(kept, hasLength(1));
    expect(kept.single.attempts, 1);
  });

  test('auto_default_off', () async {
    var uploads = 0;
    final rig = await _rig(
        client: () => MockClient((_) async {
              uploads++;
              return http.Response('{}', 201);
            }));
    addTearDown(rig.dispose);

    expect(rig.reporter.autoSend, isFalse);
    expect(rig.reporter.settingsState.autoSend, isFalse);
    rig.reporter.recordFailure(_failure());
    await rig.reporter.flushPendingWorkForTest();
    await rig.reporter.tryFlush();

    final queued = await rig.queue.listEntries();
    expect(queued, hasLength(1));
    expect(queued.single.consent, QueuedReportConsent.none);
    expect(uploads, 0, reason: 'nothing leaves the device without consent');
  });

  test('auto_on_does_not_send_existing_queue', () async {
    final sent = <String>[];
    final rig = await _rig(
        client: () => MockClient((req) async {
              sent.add(req.body);
              return http.Response('{}', 201);
            }));
    addTearDown(rig.dispose);

    final before = rig.reporter.recordFailure(_failure())!;
    await rig.reporter.flushPendingWorkForTest();

    await rig.reporter.setAutoSend(true);
    await rig.reporter.tryFlush();
    expect(sent, isEmpty, reason: 'toggle ON never retro-consents');
    var queued = await rig.queue.listEntries();
    expect(queued.single.ref, before.ref);
    expect(queued.single.consent, QueuedReportConsent.none);

    // A failure AFTER the toggle is auto-consented and sent at once —
    // and only it.
    final after = rig.reporter.recordFailure(_failure())!;
    await rig.reporter.flushPendingWorkForTest();
    expect(sent, hasLength(1));
    expect(sent.single.contains(after.wireRef), isTrue);
    queued = await rig.queue.listEntries();
    expect(queued.map((q) => q.ref), [before.ref]);
  });

  test('auto_off_stops_inflight', () async {
    final client = _HangingClient();
    final rig = await _rig(client: () => client);
    addTearDown(rig.dispose);

    await rig.reporter.setAutoSend(true);
    final h = rig.reporter.recordFailure(_failure())!;
    // Let the enqueue land and the auto upload start.
    for (var i = 0; i < 50 && client.requests == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(client.requests, 1, reason: 'auto upload is in flight');

    await rig.reporter.setAutoSend(false);
    expect(client.closed, isTrue, reason: 'in-flight upload aborted');
    await rig.reporter.flushPendingWorkForTest();

    final queued = await rig.queue.listEntries();
    expect(queued, hasLength(1), reason: 'aborted report stays on device');
    expect(queued.single.ref, h.ref);
    expect(queued.single.consent, QueuedReportConsent.none,
        reason: 'auto consent is downgraded');

    // No further automatic pass sends it.
    await rig.reporter.tryFlush();
    expect(client.requests, 1);
  });

  test('offline_send_keeps_report_queued', () async {
    final rig = await _rig(
        client: () => MockClient(
            (_) async => throw const SocketException('Network is unreachable')));
    addTearDown(rig.dispose);

    final h = rig.reporter.recordFailure(_failure())!;
    final r = await rig.reporter.sendNow(h);
    expect(r.sent, isFalse);
    final queued = await rig.queue.listEntries();
    expect(queued, hasLength(1));
    expect(queued.single.ref, h.ref);
    expect(queued.single.consent, QueuedReportConsent.manual);
    expect(queued.single.attempts, 1);
    expect(queued.single.nextTryAt, isNotNull);

    // Settings send while still offline: still queued, not dropped.
    final s = await rig.reporter.sendFromSettings();
    expect(s.sent, isFalse);
    expect(await rig.queue.listEntries(), hasLength(1));
  });
}
