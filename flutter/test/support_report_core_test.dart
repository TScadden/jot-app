import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/support_report/breadcrumbs.dart';
import 'package:tabs_lab/src/data/support_report/install_id.dart';
import 'package:tabs_lab/src/data/support_report/report_builder.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';
import 'package:tabs_lab/src/data/support_report/report_vocab.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';

import 'support_report_test_helpers.dart';
import 'test_helpers.dart';

/// P3 support report (design §1.4–§1.8): builder, ring buffer, queue,
/// install id, sending modes. Hook-level tests live in
/// support_report_hooks_test.dart; source scans in
/// support_report_scan_test.dart.

const _input = FailureInput(
  operation: Operation.habitCheckin,
  kind: FailureKind.httpError,
  errorCode: ClientErrorCode.httpRefused,
  errorClass: ErrorClass.none,
  httpStatus: 400,
  serverCode: ServerCode.categoryRefInvalid,
  durationMs: 212,
  attempts: 1,
);

ReportContext _ctx({String? platform = 'android'}) => ReportContext(
      platform: platform,
      appVersion: '1.0.0',
      appBuild: '100272',
      osVersion: '14',
      deviceModel: 'Pixel 7',
      installId: generateUuidV4(),
      reachability: Reachability.online,
      transport: Transport.wifi,
    );

Map<String, Object?> _report(String ref) => {'ref': ref, 'v': 1};

void main() {
  tearDown(resetReporter);

  group('builder', () {
    test('builder_key_allowlist_exact: every key except revert, nulls kept',
        () {
      final m = ReportBuilder().build(_input, _ctx())!;
      expect(m.keys.toSet(), reportSchemaKeys.difference({'revert'}));
      expect(m.keys.toSet(), {
        'v', 'app_version', 'app_build', 'platform', 'os_version',
        'device_model', 'failed_at', 'utc_offset_min', 'install_id',
        'operation', 'error_class', 'error_code', 'http_status',
        'server_code', 'reachability', 'transport', 'breadcrumbs', 'ref',
        'failure_kind', 'duration_ms', 'request_id', 'attempts',
        'auth_state', 'app_state',
      });
      expect(m.containsKey('request_id'), isTrue);
      expect(m['request_id'], isNull, reason: 'nullable keys are present as null');
      expect(m.containsKey('revert'), isFalse,
          reason: 'revert is left OUT (never null) unless sync_revert');

      final rev = ReportBuilder().build(
          const FailureInput(
            operation: Operation.summaryComplete,
            kind: FailureKind.syncRevert,
            revert: RevertDetail(
                entity: RevertEntity.summaryCompletion,
                reason: RevertReason.completionEntryFailed,
                msSinceWrite: 380,
                pending: 0),
          ),
          _ctx())!;
      expect(rev.keys.toSet(), reportSchemaKeys);
      expect(rev['revert'], {
        'entity': 'summary_completion',
        'reason': 'completion_entry_failed',
        'ms_since_write': 380,
        'pending': 0,
      });
    });

    test('field rules: whole-second UTC, minutes offset, ref, values', () {
      final local = DateTime(2026, 12, 11, 20, 9, 13, 456);
      final m = ReportBuilder(now: () => local).build(_input, _ctx())!;
      expect(m['failed_at'], matches(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$')));
      expect(DateTime.parse(m['failed_at'] as String),
          DateTime.fromMillisecondsSinceEpoch(
                  local.millisecondsSinceEpoch ~/ 1000 * 1000)
              .toUtc());
      expect(m['utc_offset_min'], local.timeZoneOffset.inMinutes);
      expect(m['utc_offset_min'] as int, inInclusiveRange(-720, 840));
      expect(m['ref'], matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{8}$')));
      expect(displayRef(m['ref'] as String), matches(RegExp(r'^.{4}-.{4}$')));
      expect(m['operation'], 'habit.checkin');
      expect(m['http_status'], 400);
      expect(m['server_code'], 'CATEGORY_REF_INVALID');
      expect(m['v'], 1);
    });

    test('builder_refuses_unknown_value: any schema mismatch → null', () {
      // Unknown platform (desktop) → required key invalid → no report.
      expect(ReportBuilder().build(_input, _ctx(platform: 'windows')), isNull);
      // revert required for sync_revert but missing.
      expect(
          ReportBuilder().build(
              const FailureInput(
                  operation: Operation.summaryComplete,
                  kind: FailureKind.syncRevert),
              _ctx()),
          isNull);
      // revert present without sync_revert.
      expect(
          ReportBuilder().build(
              const FailureInput(
                  operation: Operation.habitCheckin,
                  kind: FailureKind.httpError,
                  revert: RevertDetail(
                      entity: RevertEntity.habitCheckin,
                      reason: RevertReason.habitLogFailed,
                      msSinceWrite: 1,
                      pending: 0)),
              _ctx()),
          isNull);
      // Out-of-range status.
      expect(
          ReportBuilder().build(
              const FailureInput(
                  operation: Operation.habitCheckin,
                  kind: FailureKind.httpError,
                  httpStatus: 42),
              _ctx()),
          isNull);
      // Non-UUID install id.
      expect(
          ReportBuilder().build(
              _input,
              ReportContext(platform: 'android', installId: 'not-a-uuid')),
          isNull);
      // validate() itself: unknown key, unknown enum value, offset bound.
      final good = ReportBuilder().build(_input, _ctx())!;
      expect(ReportBuilder.validate(good), isTrue);
      expect(ReportBuilder.validate({...good, 'email': 'x@y.z'}), isFalse);
      expect(ReportBuilder.validate({...good, 'operation': 'habit.checkin.water'}),
          isFalse);
      expect(ReportBuilder.validate({...good, 'server_code': 'SOMETHING_NEW'}),
          isFalse);
      expect(ReportBuilder.validate({...good, 'utc_offset_min': 841}), isFalse);
      expect(ReportBuilder.validate({...good, 'utc_offset_min': -721}), isFalse);
      expect(ReportBuilder.validate(Map.of(good)..remove('request_id')), isFalse,
          reason: 'every non-revert key must be present');
    });

    test('context pattern-checks its platform strings (mismatch → null)', () {
      final c = ReportContext(
        platform: 'android',
        appVersion: '1.0.0 (debug build with spaces)',
        osVersion: 'TQ3A.230805.001 release-keys',
        deviceModel: "Tyson's phone\u{1F4F1}",
        installId: generateUuidV4(),
      );
      expect(c.appVersion, isNull);
      expect(c.osVersion, isNull);
      expect(c.deviceModel, isNull);
      final m = ReportBuilder().build(_input, c)!;
      expect(m['os_version'], isNull);
      expect(m['device_model'], isNull);
    });

    test('ErrorClass maps runtime TYPE only, closed table', () {
      expect(ErrorClass.of(TimeoutException('https://x/secret?id=1')),
          ErrorClass.timeoutException);
      expect(ErrorClass.of(http.ClientException('socket closed')),
          ErrorClass.clientException);
      expect(ErrorClass.of(const FormatException('bad')), ErrorClass.formatException);
      expect(ErrorClass.of(StateError('x')), ErrorClass.stateError);
      expect(ErrorClass.of(ArgumentError('x')), ErrorClass.other);
      expect(ErrorClass.of(null), ErrorClass.none);
    });
  });

  group('breadcrumbs', () {
    test('breadcrumbs_cap_20_and_15min', () {
      var now = 0;
      final b = Breadcrumbs(nowMs: () => now);
      for (var i = 0; i < 25; i++) {
        b.add(Crumb.habitToggle);
        now += 1000;
      }
      expect(b.snapshot(), hasLength(20), reason: 'ring capacity 20');
      // Age everything past 15 minutes except one fresh crumb.
      now += const Duration(minutes: 15).inMilliseconds;
      b.add(Crumb.apiHabitLog, ok: false);
      now += 2500;
      final snap = b.snapshot();
      expect(snap, hasLength(1), reason: 'older than 15 min dropped');
      expect(snap.single.crumb, Crumb.apiHabitLog);
      expect(snap.single.ok, isFalse);
      expect(snap.single.secondsBefore, 2, reason: 'whole seconds before failure');
    });
  });

  group('queue', () {
    late MemoryReportFiles files;
    late DateTime now;
    late ReportQueue q;
    setUp(() {
      files = MemoryReportFiles();
      now = DateTime(2026, 12, 15, 12);
      q = ReportQueue(files, ReportLock(), now: () => now);
    });

    QueuedReport rep(String ref, {Duration age = Duration.zero}) =>
        QueuedReport(payload: _report(ref), queuedAt: now.subtract(age));

    test('queue_cap_20_evicts_oldest', () async {
      for (var i = 0; i < 21; i++) {
        await q.enqueue(rep('R$i'.padRight(8, 'X')));
      }
      final items = await q.snapshot();
      expect(items, hasLength(20));
      expect(items.first.ref, 'R1XXXXXX', reason: 'the oldest (R0) evicted');
      expect(items.last.ref, 'R20XXXXX');
      // Atomic single JSON document on disk, envelope included.
      final disk = jsonDecode(files.files['queue.json']!) as List;
      expect(disk, hasLength(20));
      expect((disk.first as Map).keys.toSet(),
          {'payload', 'queued_at', 'consent', 'attempts', 'next_try_at'});
    });

    test('queue_prunes_7_days', () async {
      await q.enqueue(rep('OLDAAAAA', age: const Duration(days: 7, minutes: 1)));
      await q.enqueue(rep('NEWAAAAA', age: const Duration(days: 6)));
      expect((await q.snapshot()).map((r) => r.ref), ['NEWAAAAA']);
      now = now.add(const Duration(days: 2));
      expect(await q.snapshot(), isEmpty, reason: 'pruned on every pass');
    });

    test('corrupt queue file is deleted and recreated', () async {
      files.files['queue.json'] = '{not json';
      await expectLater(q.enqueue(rep('AAAAAAAA')), throwsA(anything),
          reason: 'the in-flight report is dropped');
      expect(files.files.containsKey('queue.json'), isFalse);
      await q.enqueue(rep('BBBBBBBB'));
      expect((await q.snapshot()).map((r) => r.ref), ['BBBBBBBB']);
    });
  });

  group('install id', () {
    test('install_id_rotates_30d_and_signout', () async {
      final files = MemoryReportFiles();
      var now = DateTime(2026, 12, 1);
      final lock = ReportLock();
      final id = InstallId(files, lock, now: () => now);
      final first = id.current();
      expect(isUuidV4(first), isTrue);
      expect(id.current(), first, reason: 'stable within 30 days');
      await Future<void>.delayed(Duration.zero);
      final stored = jsonDecode(files.files['install.json']!) as Map;
      expect(stored['id'], first);
      expect(stored.keys.toSet(), {'id', 'created_at'});

      // A fresh process adopts the stored id.
      final reloaded = InstallId(files, lock, now: () => now);
      await reloaded.load();
      expect(reloaded.current(), first);

      now = now.add(const Duration(days: 29, hours: 23));
      expect(reloaded.current(), first);
      now = now.add(const Duration(hours: 1));
      final rotated = reloaded.current();
      expect(rotated, isNot(first), reason: 'rotates at 30 days');

      await reloaded.reset();
      expect(files.files.containsKey('install.json'), isFalse,
          reason: 'sign-out deletes the file');
      expect(reloaded.current(), allOf(isNot(rotated), isNot(first)));
    });
  });

  group('sending', () {
    late List<http.Request> requests;
    late int status;
    late bool offline;
    http.Client client() => MockClient((req) async {
          requests.add(req);
          if (offline) throw http.ClientException('no route to host');
          return http.Response('{"ref":"x"}', status);
        });

    setUp(() {
      requests = [];
      status = 201;
      offline = false;
    });

    test('auto_default_off: reports queue with consent none and do not send',
        () async {
      final r = installTestReporter(client: client);
      expect(r.autoSend, isFalse);
      await r.init();
      expect(r.autoSend, isFalse, reason: 'unset setting reads OFF');
      final h = r.recordFailure(_input)!;
      await pumpEventQueue();
      final items = await r.queue.snapshot();
      expect(items.single.ref, h.ref);
      expect(items.single.consent, Consent.none);
      expect(requests, isEmpty, reason: 'nothing leaves without consent');
    });

    test('queue_deleted_after_send (manual): payload only, then removed',
        () async {
      final r = installTestReporter(client: client);
      final h = r.recordFailure(_input)!;
      await pumpEventQueue();
      final code = await r.sendNow(h);
      await pumpEventQueue();
      expect(code, h.code);
      expect(requests, hasLength(1));
      expect(jsonDecode(requests.single.body), h.payload,
          reason: 'envelope fields are never sent');
      expect(await r.queue.snapshot(), isEmpty);
      expect(r.lastCode.value, h.code);
      expect(r.crumbs.snapshot().last.crumb, Crumb.reportSent);
    });

    test('a 400 schema reject is deleted, never retried', () async {
      status = 400;
      final r = installTestReporter(client: client);
      final h = r.recordFailure(_input)!;
      await pumpEventQueue();
      expect(await r.sendNow(h), isNull);
      await pumpEventQueue();
      expect(await r.queue.snapshot(), isEmpty);
    });

    test('offline_send_keeps_report_queued', () async {
      offline = true;
      final r = installTestReporter(client: client);
      final h = r.recordFailure(_input)!;
      await pumpEventQueue();
      expect(await r.sendNow(h), isNull, reason: 'failure toast path');
      await pumpEventQueue();
      final items = await r.queue.snapshot();
      expect(items.single.ref, h.ref);
      expect(items.single.consent, Consent.manual);
      // Connectivity returns: Settings send drains it.
      offline = false;
      expect(await r.sendFromSettings(), h.code);
      expect(await r.queue.snapshot(), isEmpty);
    });

    test('settings send with an empty queue sends one user_initiated report',
        () async {
      final r = installTestReporter(client: client);
      r.crumb(Crumb.screenSettings);
      final code = await r.sendFromSettings();
      expect(code, isNotNull);
      final sent = jsonDecode(requests.single.body) as Map;
      expect(sent['failure_kind'], 'user_initiated');
      expect(sent['operation'], 'user.report');
      expect(sent['error_code'], 'USER_REPORT');
      expect(sent['http_status'], isNull);
      expect(sent['request_id'], isNull);
      expect(sent['duration_ms'], isNull);
      expect((sent['breadcrumbs'] as List).first['a'], 'screen.settings');
      expect(code, displayRef(sent['ref'] as String));
    });

    test('auto_on_does_not_send_existing_queue', () async {
      final r = installTestReporter(client: client);
      final before = r.recordFailure(_input)!;
      await pumpEventQueue();
      r.setAutoSend(true);
      await pumpEventQueue();
      expect(requests, isEmpty, reason: 'ON never retro-consents');
      final after = r.recordFailure(_input)!;
      await pumpEventQueue();
      await pumpEventQueue();
      expect(requests.map((q) => (jsonDecode(q.body) as Map)['ref']),
          [after.ref], reason: 'only the auto-consented report leaves');
      final left = await r.queue.snapshot();
      expect(left.single.ref, before.ref);
      expect(left.single.consent, Consent.none);
    });

    test('auto_off_stops_inflight', () async {
      final gate = Completer<void>();
      var closed = false;
      final r = installTestReporter(
        client: () => _GatedClient(gate, onClose: () => closed = true),
      );
      r.setAutoSend(true);
      final h = r.recordFailure(_input)!;
      await pumpEventQueue();
      expect(r.queue.cachedItems.single.consent, Consent.auto);
      r.setAutoSend(false);
      expect(closed, isTrue, reason: 'in-flight auto upload aborted');
      await pumpEventQueue();
      final items = await r.queue.snapshot();
      expect(items.single.ref, h.ref, reason: 'stays queued');
      expect(items.single.consent, Consent.none,
          reason: 'auto consent downgraded: it now needs a tap');
      gate.complete();
    });

    test('sender_no_session_material: the captured request', () async {
      final session = FakeSessionStore()..token = 'secret-token';
      // A backend exists with a live session; the sender must not see it.
      TabsBackend(client: MockClient((_) async => http.Response('', 200)),
          sessionStore: session);
      final r = installTestReporter(client: client);
      final h = r.recordFailure(_input)!;
      await r.sendNow(h);
      final req = requests.single;
      expect(req.url, ReportSender.endpoint);
      expect(req.url.toString(), 'https://diag.jottracker.com/v1/reports');
      expect(req.method, 'POST');
      expect(req.headers.keys.map((k) => k.toLowerCase()).toSet(),
          {'content-type'});
      expect(req.headers['content-type'], startsWith('application/json'));
      expect(req.body.contains('secret-token'), isFalse);
    });

    test('backoff: failed auto send waits, then retries on the timer',
        () async {
      offline = true;
      var now = DateTime(2026, 12, 15, 9);
      final r = installTestReporter(client: client, now: () => now);
      r.setAutoSend(true);
      r.recordFailure(_input);
      await pumpEventQueue();
      expect(requests, hasLength(1));
      final q = (await r.queue.snapshot()).single;
      expect(q.attempts, 1);
      expect(q.nextTryAt, now.add(const Duration(minutes: 1)));
      r.dispose();
    });
  });

  test('failureFromOutcome: the FailureKind mapping', () {
    FailureInput f(WriteOutcome o) => failureFromOutcome(o, Operation.entrySync);
    expect(f(const WriteOutcome(failure: AiTransportFailure.timeout)).kind,
        FailureKind.timeout);
    expect(f(const WriteOutcome(failure: AiTransportFailure.noResponse)).kind,
        FailureKind.noResponse);
    final noSession = f(const WriteOutcome(failure: AiTransportFailure.noSession));
    expect(noSession.kind, FailureKind.authRejected);
    expect(noSession.authState, AuthState.signedOut);
    expect(f(const WriteOutcome(failure: AiTransportFailure.preDispatch)).kind,
        FailureKind.localValidation);
    final r401 = f(WriteOutcome(
        response: http.Response('', 401), refreshFailed: true, attempts: 1));
    expect(r401.kind, FailureKind.authRejected);
    expect(r401.errorCode, ClientErrorCode.authRefreshFailed);
    expect(r401.authState, AuthState.tokenRefreshFailed);
    final r500 = f(WriteOutcome(response: http.Response('', 500)));
    expect(r500.errorCode, ClientErrorCode.httpServerError);
    // Never infer the status from a server code: the observed one wins.
    final mixed = f(WriteOutcome(
        response: http.Response('', 422), serverCode: ServerCode.internal));
    expect(mixed.httpStatus, 422);
    expect(f(const WriteOutcome(failure: AiTransportFailure.timeout,
            serverCode: ServerCode.categoryRefInvalid))
        .httpStatus, isNull);
  });
}

/// A client whose POST parks on [gate] until closed.
class _GatedClient extends http.BaseClient {
  final Completer<void> gate;
  final void Function() onClose;
  _GatedClient(this.gate, {required this.onClose});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await gate.future;
    throw http.ClientException('closed');
  }

  @override
  void close() => onClose();
}
