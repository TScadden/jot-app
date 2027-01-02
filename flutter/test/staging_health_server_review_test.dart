import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/connections/staging_health_permission_test_dialog.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/staging_health_server_review.dart';
import 'package:tabs_lab/src/data/staging_health_prompt_platform.dart';

const _host = 'staging.example.test';
const _origin = 'https://$_host';
const _founder = '11111111-1111-4111-8111-111111111111';
const _other = '22222222-2222-4222-8222-222222222222';
const _family = '33333333-3333-4333-8333-333333333333';

String _token({
  String owner = _founder,
  String issuer = _origin,
  Object? family = _family,
  Object? securityVersion = 2,
  Object? refreshRow = '7',
  bool signup = false,
  int? expiry,
  String signature = 'synthetic-signature',
}) =>
    'synthetic-header.${base64Url.encode(utf8.encode(jsonEncode({
      'userId': owner,
      'iss': issuer,
      'stageSessionFamily': family,
      'stageSessionRefreshId': refreshRow,
      if (signup) 'stageSignup': true,
      'securityVersion': securityVersion,
      'exp': expiry ?? DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
    })))}.$signature';

StagingHealthServerCredentials _credentials({
  String userId = _founder,
  int generation = 7,
  String? token,
}) => StagingHealthServerCredentials(userId, generation, token ?? _token());

Map<String, Object?> _metadata(int generation, bool granted) => {
  'mode': 'permission_review_only',
  'generation': generation,
  'copy_version': StagingHealthServerReviewCopy.version,
  'copy_sha256': StagingHealthServerReviewCopy.sha256Hex,
  'copy': StagingHealthServerReviewCopy.text,
  'review_granted': granted,
  'os_permission_authorized': false,
  'health_reads_authorized': false,
  'health_import_authorized': false,
  'health_ai_authorized': false,
};

http.StreamedResponse _reply(
  Object? value, {
  int code = 200,
  Map<String, String>? headers,
}) => http.StreamedResponse(
  Stream.value(utf8.encode(jsonEncode(value))),
  code,
  headers: headers ?? const {'content-type': 'application/json'},
);

final class _SyntheticTransport extends http.BaseClient {
  final requests = <http.Request>[];
  FutureOr<http.StreamedResponse> Function(http.Request) respond =
      (_) => _reply(_metadata(0, false));

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final captured = request as http.Request;
    requests.add(captured);
    return respond(captured);
  }
}

Map<String, Object?> _promptOffer(int generation) => {
  'mode': 'permission_offer_only',
  'generation': generation,
  'permission': StagingHealthPromptCopy.steps,
  'copy_version': StagingHealthPromptCopy.version,
  'copy_sha256': StagingHealthPromptCopy.sha256Hex,
  'copy': StagingHealthPromptCopy.text,
  'os_permission_authorized': false,
  'health_reads_authorized': false,
  'health_import_authorized': false,
  'health_ai_authorized': false,
};

Map<String, Object?> _lease(int generation) => {
  'mode': 'permission_lease_pending',
  'generation': generation,
  'permission': StagingHealthPromptCopy.steps,
  'lease_id': '44444444-4444-4444-8444-444444444444',
  'expires_at_ms': DateTime.now().millisecondsSinceEpoch + 30000,
  'os_permission_authorized': false,
  'health_reads_authorized': false,
  'health_import_authorized': false,
  'health_ai_authorized': false,
};

Map<String, Object?> _previewOffer(int generation) => {
  'mode': 'steps_preview_offer_only',
  'generation': generation,
  'permission': StagingHealthPromptCopy.steps,
  'range_hours': 24,
  'copy_version': StagingHealthPreviewCopy.version,
  'copy_sha256': StagingHealthPreviewCopy.sha256Hex,
  'copy': StagingHealthPreviewCopy.text,
  'os_permission_authorized': false,
  'health_reads_authorized': false,
  'health_import_authorized': false,
  'health_ai_authorized': false,
};

Map<String, Object?> _previewLease(int generation) => {
  ..._lease(generation),
  'mode': 'steps_preview_lease_pending',
  'range_hours': 24,
};

final class _FakePrompt implements StagingHealthPromptPlatform, StagingHealthPreviewPlatform {
  bool ready = true;
  int requests = 0;
  int cancels = 0;
  final previewSources = <StagingHealthPreviewSource>[];
  FutureOr<StagingHealthStepsPreview> Function() previewResult = () =>
      const StagingHealthStepsPreview(StagingHealthPreviewStatus.data, steps: 0);
  FutureOr<StagingHealthPromptResult> Function() result =
      () => StagingHealthPromptResult.granted;
  @override
  Future<bool> available() async => ready;
  @override
  Future<void> cancel() async { cancels++; }
  @override
  Future<bool> previewAvailable() async => ready;
  @override
  Future<StagingHealthStepsPreview> preview({
    required StagingHealthPreviewSource source,
    required String leaseId, required String token,
    required int generation, required int expiresAtMs,
  }) async {
    previewSources.add(source);
    expect(leaseId, '44444444-4444-4444-8444-444444444444');
    expect(token, contains('synthetic-signature'));
    expect(generation, 1);
    expect(expiresAtMs, greaterThan(DateTime.now().millisecondsSinceEpoch));
    return previewResult();
  }
  @override
  Future<StagingHealthPromptResult> request({
    required String leaseId, required String token,
    required int generation, required int expiresAtMs,
  }) async {
    requests++;
    expect(leaseId, '44444444-4444-4444-8444-444444444444');
    expect(token, contains('synthetic-signature'));
    expect(generation, 1);
    expect(expiresAtMs, greaterThan(DateTime.now().millisecondsSinceEpoch));
    return result();
  }
}

void main() {
  late StagingHealthServerCredentials? credentials;
  late _SyntheticTransport transport;
  late bool foreground;
  late int captures;

  setUp(() {
    credentials = _credentials();
    foreground = true;
    transport = _SyntheticTransport();
    captures = 0;
  });

  StagingHealthServerReview client({
    bool isStaging = true,
    bool promptCandidate = false,
    bool localPreviewCandidate = false,
    String host = _host,
    String baseUrl = _origin,
  }) => StagingHealthServerReview.forTest(
    isStaging: isStaging,
    promptCandidate: promptCandidate,
    localPreviewCandidate: localPreviewCandidate,
    host: host,
    baseUrl: baseUrl,
    isForeground: () => foreground,
    captureOwner: () async {
      captures++;
      return credentials;
    },
    transport: transport,
  );

  test('production, invalid origin, and background cannot read credentials or network', () async {
    for (final config in [
      (false, _host, _origin),
      (true, 'api.jottracker.com', 'https://api.jottracker.com'),
      (true, _host, 'http://$_host'),
      (true, _host, '$_origin/path'),
      (true, _host, 'https://other.example.test'),
    ]) {
      final review = client(
        isStaging: config.$1,
        host: config.$2,
        baseUrl: config.$3,
      );
      expect(await review.beginReview(), isNull);
      review.dispose();
    }
    foreground = false;
    final review = client();
    expect(await review.beginReview(), isNull);
    expect(await review.revokeReview(), isNull);
    expect(captures, 0);
    expect(transport.requests, isEmpty);
  });

  test('absent credentials, stale owner or issuer, bad JWT fields and expiry deny before network', () async {
    final review = client();
    for (final candidate in <StagingHealthServerCredentials?>[
      null,
      _credentials(generation: 0),
      _credentials(userId: _other),
      _credentials(token: _token(issuer: 'https://api.jottracker.com')),
      _credentials(token: _token(family: null)),
      _credentials(token: _token(family: 'not-a-uuid')),
      _credentials(token: _token(refreshRow: null)),
      _credentials(token: _token(refreshRow: 7)),
      _credentials(token: _token(refreshRow: '0')),
      _credentials(token: _token(signup: true)),
      _credentials(token: _token(securityVersion: 0)),
      _credentials(token: _token(expiry: 1)),
      _credentials(token: 'invalid'),
    ]) {
      credentials = candidate;
      expect(await review.beginReview(), isNull);
    }
    expect(transport.requests, isEmpty);
  });

  test('exact status, explicit grant, fresh status and revoke metadata handshake', () async {
    final review = client();
    var generation = 0;
    var granted = false;
    transport.respond = (request) {
      if (request.url.path.endsWith('/grant')) {
        generation++;
        granted = true;
      }
      if (request.url.path.endsWith('/revoke')) {
        generation++;
        granted = false;
      }
      return _reply(_metadata(generation, granted));
    };
    final offer = (await review.beginReview())!;
    expect(offer.copy,
        'I agree to review a future permission-only test in Tabs Staging. This review does not grant Health Connect access, read or upload health records, or share health information with AI providers.');
    expect(offer.status.generation, 0);
    expect(offer.status.reviewGranted, false);
    expect(transport.requests.length, 1);
    final accepted = (await review.confirmReview(offer))!;
    expect(accepted.generation, 1);
    expect(accepted.reviewGranted, true);
    expect(await review.confirmReview(offer), isNull);
    expect((await review.status())?.reviewGranted, true);
    final revoked = (await review.revokeReview())!;
    expect(revoked.generation, 2);
    expect(revoked.reviewGranted, false);
    expect(await review.status(), isNull);

    expect(transport.requests.map((r) => r.method).toList(), [
      'GET', 'POST', 'GET', 'POST',
    ]);
    expect(transport.requests.map((r) => r.url.toString()).toList(), [
      '$_origin/api/staging-health/status',
      '$_origin/api/staging-health/grant',
      '$_origin/api/staging-health/status',
      '$_origin/api/staging-health/revoke',
    ]);
    expect(transport.requests.every((r) => !r.followRedirects), true);
    expect(transport.requests.every(
      (r) => r.headers['authorization']?.startsWith('Bearer ') == true,
    ), true);
    expect(transport.requests[0].body, '');
    expect(jsonDecode(transport.requests[1].body), {
      'accepted': true,
      'copy_version': 'staging-health-permission-review-v1',
      'copy_sha256': StagingHealthServerReviewCopy.sha256Hex,
      'expected_generation': 0,
    });
    expect(transport.requests[3].body, '{}');
  });

  test('stale or cross-instance offer cannot be confirmed; no duplicate grant', () async {
    final a = client();
    final b = client();
    final old = (await a.beginReview())!;
    final fresh = (await a.beginReview())!;
    expect(await a.confirmReview(old), isNull);
    expect(await b.confirmReview(fresh), isNull);
    expect(transport.requests.length, 2);
    transport.respond = (_) => _reply(_metadata(1, true));
    expect((await a.confirmReview(fresh))?.reviewGranted, true);
    expect(await a.confirmReview(fresh), isNull);
    expect(transport.requests.length, 3);
  });

  test('owner swap, logout, reauthentication and bearer rotation invalidate offer before POST', () async {
    for (final newCredentials in <StagingHealthServerCredentials?>[
      null,
      _credentials(userId: _other, token: _token(owner: _other)),
      _credentials(generation: 8),
      _credentials(token: _token(refreshRow: '8', signature: 'rotated-synthetic-signature')),
    ]) {
      credentials = _credentials();
      final review = client();
      final offer = (await review.beginReview())!;
      final before = transport.requests.length;
      credentials = newCredentials;
      expect(await review.confirmReview(offer), isNull);
      expect(await review.revokeReview(), isNull);
      expect(transport.requests.length, before);
    }
  });

  test('backgrounding prevents grant and revocation POST', () async {
    final review = client();
    final offer = (await review.beginReview())!;
    foreground = false;
    expect(await review.confirmReview(offer), isNull);
    expect(await review.revokeReview(), isNull);
    expect(transport.requests.length, 1);
  });

  test('cancel during status request discards response and cannot recreate offer', () async {
    final review = client();
    final started = Completer<void>();
    final reply = Completer<http.StreamedResponse>();
    transport.respond = (_) {
      started.complete();
      return reply.future;
    };
    final pending = review.beginReview();
    await started.future;
    review.cancelLocal();
    reply.complete(_reply(_metadata(0, false)));
    expect(await pending, isNull);
    expect(await review.status(), isNull);
  });

  test('logout or token rotation in flight discards grant result', () async {
    for (final replacement in <StagingHealthServerCredentials?>[
      null, _credentials(token: _token(signature: 'rotated')),
    ]) {
      credentials = _credentials();
      transport.respond = (_) => _reply(_metadata(0, false));
      final review = client();
      final offer = (await review.beginReview())!;
      final started = Completer<void>();
      final reply = Completer<http.StreamedResponse>();
      transport.respond = (_) {
        started.complete();
        return reply.future;
      };
      final pending = review.confirmReview(offer);
      await started.future;
      credentials = replacement;
      reply.complete(_reply(_metadata(1, true)));
      expect(await pending, isNull);
      expect(await review.status(), isNull);
    }
  });

  test('explicit revoke racing grant invalidates local result; server generation remains decisive', () async {
    final review = client();
    final offer = (await review.beginReview())!;
    final started = Completer<void>();
    final pendingGrant = Completer<http.StreamedResponse>();
    transport.respond = (r) {
      if (r.url.path.endsWith('/grant')) {
        started.complete();
        return pendingGrant.future;
      }
      expect(r.url.path, '/api/staging-health/revoke');
      expect(r.body, '{}');
      return _reply(_metadata(2, false));
    };
    final grant = review.confirmReview(offer);
    await started.future;
    final revoked = await review.revokeReview();
    expect(revoked?.reviewGranted, false);
    pendingGrant.complete(_reply(_metadata(1, true)));
    expect(await grant, isNull);
    expect(await review.status(), isNull);
  });

  test('bad server metadata, changed copy, or any data capability denies offer', () async {
    final review = client();
    final valid = _metadata(0, false);
    final malformed = <Object?>[
      null,
      [],
      {...valid, 'mode': 'data_enabled'},
      {...valid, 'copy_version': 'older'},
      {...valid, 'copy_sha256': 'wrong'},
      {...valid, 'copy': 'Changed copy'},
      {...valid, 'generation': -1},
      {...valid, 'generation': 0.0},
      {...valid, 'generation': '0'},
      {...valid, 'generation': 2147483648},
      {...valid, 'review_granted': 'false'},
      {...valid, 'review_granted': true},
      {...valid, 'unexpected': true},
      {...valid}..remove('copy'),
      for (final key in [
        'os_permission_authorized',
        'health_reads_authorized',
        'health_import_authorized',
        'health_ai_authorized',
      ]) ...[
        {...valid, key: true},
        {...valid, key: null},
        {...valid}..remove(key),
      ],
    ];
    for (final value in malformed) {
      transport.respond = (_) => _reply(value);
      expect(await review.beginReview(), isNull);
    }
  });

  test('HTTP refusal, redirect and malformed bytes never retry or refresh', () async {
    final review = client();
    for (final code in [301, 302, 307, 308, 401, 403, 409, 503]) {
      final before = transport.requests.length;
      transport.respond = (_) => _reply(
        {'error': 'synthetic'}, code: code,
        headers: {'location': 'https://api.jottracker.com'},
      );
      expect(await review.beginReview(), isNull);
      expect(transport.requests.length, before + 1);
      expect(transport.requests.last.followRedirects, false);
      expect(transport.requests.last.url.host, _host);
    }
    transport.respond = (_) => http.StreamedResponse(
      Stream.value(utf8.encode('malformed')), 200,
    );
    expect(await review.beginReview(), isNull);
    transport.respond = (_) => http.StreamedResponse(
      Stream.value(List<int>.filled(8193, 65)), 200,
    );
    expect(await review.beginReview(), isNull);
  });

  test('wrong grant generation, false grant or 409 clears local state', () async {
    for (final response in [
      _reply(_metadata(1, false)),
      _reply(_metadata(2, true)),
      _reply(_metadata(1, true), code: 409),
      _reply({..._metadata(1, true), 'health_reads_authorized': true}),
    ]) {
      transport.respond = (_) => _reply(_metadata(0, false));
      final review = client();
      final offer = (await review.beginReview())!;
      transport.respond = (_) => response;
      expect(await review.confirmReview(offer), isNull);
      expect(await review.status(), isNull);
      expect(await review.revokeReview(), isNull);
    }
  });

  test('fresh status observes server change and invalidates stale offer', () async {
    final review = client();
    final offer = (await review.beginReview())!;
    transport.respond = (_) => _reply(_metadata(2, false));
    expect((await review.status())?.generation, 2);
    final before = transport.requests.length;
    expect(await review.confirmReview(offer), isNull);
    expect(transport.requests.length, before);
    transport.respond = (_) => _reply(_metadata(1, false));
    expect(await review.status(), isNull);
  });

  Future<StagingHealthServerReview> reviewedClient({bool candidate = true, bool preview = false}) async {
    final review = client(promptCandidate: candidate, localPreviewCandidate: preview);
    transport.respond = (_) => _reply(_metadata(0, false));
    final offer = (await review.beginReview())!;
    transport.respond = (_) => _reply(_metadata(1, true));
    expect((await review.confirmReview(offer))?.reviewGranted, true);
    return review;
  }

  void promptProtocol() {
    transport.respond = (request) {
      if (request.url.path.endsWith('/permission-offer')) {
        return _reply(_promptOffer(1));
      }
      if (request.url.path.endsWith('/permission-lease')) {
        expect(jsonDecode(request.body), {
          'accepted': true,
          'copy_version': StagingHealthPromptCopy.version,
          'copy_sha256': StagingHealthPromptCopy.sha256Hex,
          'expected_generation': 1,
        });
        return _reply(_lease(1));
      }
      return _reply(_metadata(1, true));
    };
  }

  test('permission candidate off and native gate unavailable cannot issue offer', () async {
    final review = await reviewedClient(candidate: false);
    final native = _FakePrompt();
    final before = transport.requests.length;
    expect(await review.beginPrompt(native), isNull);
    expect(transport.requests.length, before);
    expect(native.requests, 0);

    final enabled = await reviewedClient();
    native.ready = false;
    final next = transport.requests.length;
    expect(await enabled.beginPrompt(native), isNull);
    expect(transport.requests.length, next);
  });

  test('separate exact disclosure required before a native permission prompt', () async {
    final review = await reviewedClient();
    final platform = _FakePrompt();
    promptProtocol();
    final offer = (await review.beginPrompt(platform))!;
    expect(offer.copy, StagingHealthPromptCopy.text);
    expect(platform.requests, 0);
    expect(transport.requests.last.url.path, '/api/staging-health/permission-offer');
    expect(await review.confirmPrompt(offer, platform), StagingHealthPromptResult.granted);
    expect(platform.requests, 1);
    expect(await review.confirmPrompt(offer, platform), StagingHealthPromptResult.unavailable);
    expect(platform.requests, 1);
    expect(transport.requests.any((r) => r.url.path.endsWith('/permission-lease/consume')), false);
    // The fake native Activity is the consume boundary; Flutter never claims OS authorization.
  });

  test('permission denial reports only denial; no read or upload endpoint', () async {
    final review = await reviewedClient();
    final platform = _FakePrompt()..result = () => StagingHealthPromptResult.denied;
    promptProtocol();
    final offer = (await review.beginPrompt(platform))!;
    expect(await review.confirmPrompt(offer, platform), StagingHealthPromptResult.denied);
    expect(platform.requests, 1);
    expect(transport.requests.every((r) =>
        r.url.path.startsWith('/api/staging-health/')), true);
  });

  test('incorrect offer copy, step type or capability is denied', () async {
    final review = await reviewedClient();
    final platform = _FakePrompt();
    for (final wrong in [
      {..._promptOffer(1), 'copy_version': 'wrong'},
      {..._promptOffer(1), 'copy': 'wrong'},
      {..._promptOffer(1), 'permission': 'android.permission.health.READ_SLEEP'},
      {..._promptOffer(1), 'os_permission_authorized': true},
      {..._promptOffer(1), 'health_reads_authorized': true},
    ]) {
      transport.respond = (r) => r.url.path.endsWith('/permission-offer')
          ? _reply(wrong) : _reply(_metadata(1, true));
      expect(await review.beginPrompt(platform), isNull);
    }
    expect(platform.requests, 0);
  });

  test('expired, malformed or premature OS-authorized lease cannot launch', () async {
    final platform = _FakePrompt();
    for (final wrong in [
      {..._lease(1), 'expires_at_ms': 1},
      {..._lease(1), 'lease_id': 'bad'},
      {..._lease(1), 'generation': 2},
      {..._lease(1), 'os_permission_authorized': true},
      {..._lease(1), 'health_import_authorized': true},
    ]) {
      final review = await reviewedClient();
      promptProtocol();
      final offer = (await review.beginPrompt(platform))!;
      transport.respond = (_) => _reply(wrong);
      expect(await review.confirmPrompt(offer, platform), StagingHealthPromptResult.unavailable);
    }
    expect(platform.requests, 0);
  });

  test('owner switch and revoked review prevent native permission request', () async {
    final review = await reviewedClient();
    final native = _FakePrompt();
    promptProtocol();
    final offer = (await review.beginPrompt(native))!;
    credentials = _credentials(userId: _other, token: _token(owner: _other));
    expect(await review.confirmPrompt(offer, native), StagingHealthPromptResult.unavailable);
    expect(native.requests, 0);

    credentials = _credentials();
    final again = await reviewedClient();
    promptProtocol();
    final fresh = (await again.beginPrompt(native))!;
    transport.respond = (_) => _reply(_metadata(2, false));
    expect((await again.revokeReview())?.reviewGranted, false);
    expect(await again.confirmPrompt(fresh, native), StagingHealthPromptResult.unavailable);
    expect(native.requests, 0);
  });

  test('logout while OS dialog open discards grant result', () async {
    final review = await reviewedClient();
    final started = Completer<void>();
    final completion = Completer<StagingHealthPromptResult>();
    final native = _FakePrompt()..result = () {
      started.complete();
      return completion.future;
    };
    promptProtocol();
    final offer = (await review.beginPrompt(native))!;
    final pending = review.confirmPrompt(offer, native);
    await started.future;
    credentials = null;
    review.cancelLocal();
    completion.complete(StagingHealthPromptResult.granted);
    expect(await pending, StagingHealthPromptResult.cancelled);
  });

  testWidgets('permission dialog shows both disclosures and only explicit second confirmation requests OS',
      (tester) async {
    final review = client(promptCandidate: true);
    final platform = _FakePrompt();
    var generation = 0;
    var granted = false;
    transport.respond = (r) {
      if (r.url.path.endsWith('/grant')) {
        generation = 1;
        granted = true;
      }
      if (r.url.path.endsWith('/permission-offer')) {
        return _reply(_promptOffer(1));
      }
      if (r.url.path.endsWith('/permission-lease')) {
        return _reply(_lease(1));
      }
      if (r.url.path.endsWith('/revoke')) {
        generation = 2;
        granted = false;
      }
      return _reply(_metadata(generation, granted));
    };
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(
      home: StagingHealthPermissionTestDialog(review: review, platform: platform),
    ));
    // The synthetic HTTP response streams use real async delivery. Do not
    // advance fake widget time through the 12s transport timeout while
    // a busy progress indicator is animating.
    Future<void> tapAsync(String label) async {
      await tester.runAsync(() async {
        await tester.tap(find.text(label));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
    }
    expect(transport.requests, isEmpty);
    await tapAsync('Start permission test');
    expect(find.text(StagingHealthServerReviewCopy.text), findsOneWidget);
    expect(platform.requests, 0);
    await tapAsync('Review and continue');
    expect(find.text(StagingHealthPromptCopy.text), findsOneWidget);
    expect(platform.requests, 0);
    await tapAsync('Open Steps permission dialog');
    expect(find.textContaining('Steps permission granted. No health records were read or synced.'), findsOneWidget);
    expect(platform.requests, 1);
    await tapAsync('Revoke review');
    expect(find.textContaining('Staging review revoked'), findsOneWidget);
    expect(transport.requests.last.url.path, '/api/staging-health/revoke');
  });

  void previewProtocol() {
    transport.respond = (r) {
      if (r.url.path.endsWith('/steps-preview-offer')) return _reply(_previewOffer(1));
      if (r.url.path.endsWith('/steps-preview-lease')) {
        expect(jsonDecode(r.body), {
          'accepted': true,
          'copy_version': StagingHealthPreviewCopy.version,
          'copy_sha256': StagingHealthPreviewCopy.sha256Hex,
          'expected_generation': 1,
        });
        return _reply(_previewLease(1));
      }
      return _reply(_metadata(1, true));
    };
  }

  test('local preview is separately gated and requires an explicit fresh offer', () async {
    final platform = _FakePrompt();
    final ordinary = await reviewedClient();
    final before = transport.requests.length;
    expect(await ordinary.beginPreview(StagingHealthPreviewSource.oura, platform), isNull);
    expect(transport.requests.length, before);
    expect(platform.previewSources, isEmpty);
    final review = await reviewedClient(preview: true);
    previewProtocol();
    final offer = (await review.beginPreview(StagingHealthPreviewSource.oura, platform))!;
    expect(offer.copy, StagingHealthPreviewCopy.text);
    expect(platform.previewSources, isEmpty);
    final result = await review.confirmPreview(offer, platform);
    expect(result.status, StagingHealthPreviewStatus.data);
    expect(result.steps, 0); // Real count zero is not missing.
    expect(platform.previewSources, [StagingHealthPreviewSource.oura]);
    expect((await review.confirmPreview(offer, platform)).status,
        StagingHealthPreviewStatus.unavailable);
    expect(transport.requests.every((r) => !r.body.contains('oura') &&
        !r.body.contains('"steps"') && !r.body.contains('"source"')), isTrue);
  });

  test('phone no-data and native denied are not converted into zero', () async {
    final platform = _FakePrompt();
    for (final state in [StagingHealthPreviewStatus.noData, StagingHealthPreviewStatus.denied]) {
      final review = await reviewedClient(preview: true);
      platform.previewResult = () => StagingHealthStepsPreview(state);
      previewProtocol();
      final offer = (await review.beginPreview(StagingHealthPreviewSource.phone, platform))!;
      final result = await review.confirmPreview(offer, platform);
      expect(result.status, state);
      expect(result.steps, isNull);
    }
    expect(platform.previewSources, [StagingHealthPreviewSource.phone, StagingHealthPreviewSource.phone]);
  });

  test('preview offer and lease refuse incorrect scope, copy or authorization', () async {
    final platform = _FakePrompt();
    for (final wrong in [
      {..._previewOffer(1), 'range_hours': 48},
      {..._previewOffer(1), 'permission': 'android.permission.health.READ_HEART_RATE'},
      {..._previewOffer(1), 'copy_sha256': 'bad'},
      {..._previewOffer(1), 'health_reads_authorized': true},
      {..._previewOffer(1), 'health_import_authorized': true},
    ]) {
      final review = await reviewedClient(preview: true);
      transport.respond = (r) => r.url.path.endsWith('/steps-preview-offer')
          ? _reply(wrong) : _reply(_metadata(1,true));
      expect(await review.beginPreview(StagingHealthPreviewSource.oura, platform), isNull);
    }
    for (final wrong in [
      _lease(1), // wrong-purpose prompt lease
      {..._previewLease(1), 'range_hours': 48},
      {..._previewLease(1), 'expires_at_ms': 1},
      {..._previewLease(1), 'health_reads_authorized': true},
      {..._previewLease(1), 'health_ai_authorized': true},
    ]) {
      final review = await reviewedClient(preview: true);
      previewProtocol();
      final offer = (await review.beginPreview(StagingHealthPreviewSource.oura, platform))!;
      transport.respond = (_) => _reply(wrong);
      expect((await review.confirmPreview(offer, platform)).status,
          StagingHealthPreviewStatus.unavailable);
    }
    expect(platform.previewSources, isEmpty);
  });

  test('logout or local cancellation during read discards even a successful synthetic count', () async {
    final review = await reviewedClient(preview: true);
    final started = Completer<void>();
    final done = Completer<StagingHealthStepsPreview>();
    final platform = _FakePrompt()..previewResult = () {
      started.complete();
      return done.future;
    };
    previewProtocol();
    final offer = (await review.beginPreview(StagingHealthPreviewSource.oura, platform))!;
    final pending = review.confirmPreview(offer, platform);
    await started.future;
    credentials = null;
    review.cancelLocal();
    done.complete(const StagingHealthStepsPreview(StagingHealthPreviewStatus.data, steps: 42));
    final result = await pending;
    expect(result.status, StagingHealthPreviewStatus.cancelled);
    expect(result.steps, isNull);
  });

  test('native preview parser preserves true zero and refuses malformed count or extra fields', () {
    expect(StagingHealthStepsPreview.fromNative({'status':'data','steps':0}).steps, 0);
    expect(StagingHealthStepsPreview.fromNative({'status':'no_data'}).status, StagingHealthPreviewStatus.noData);
    for (final bad in [
      {'status':'data','steps':-1},
      {'status':'data','steps':'0'},
      {'status':'data','steps':0,'record':'unexpected'},
      {'status':'no_data','steps':0},
      {'status':'data'},
    ]) {
      final parsed = StagingHealthStepsPreview.fromNative(bad);
      expect(parsed.status, StagingHealthPreviewStatus.unavailable);
      expect(parsed.steps, isNull);
    }
  });

  for (final source in StagingHealthPreviewSource.values) {
    final label = switch (source) {
      StagingHealthPreviewSource.phone => 'Health Connect steps (available sources)',
      StagingHealthPreviewSource.oura => 'Steps written by Oura',
      StagingHealthPreviewSource.googleHealth => 'Steps written by Google Health',
      StagingHealthPreviewSource.garmin => 'Steps written by Garmin Connect',
      StagingHealthPreviewSource.galaxy => 'Steps written by Samsung Health',
      StagingHealthPreviewSource.withings => 'Steps written by Withings',
    };
  testWidgets('${source.name} local preview requires third disclosure and clears on auth change',
      (tester) async {
    final review = client(promptCandidate: true, localPreviewCandidate: true);
    final platform = _FakePrompt()..previewResult = () =>
        const StagingHealthStepsPreview(StagingHealthPreviewStatus.data, steps: 12345);
    var generation = 0;
    var granted = false;
    transport.respond = (r) {
      if (r.url.path.endsWith('/grant')) { generation = 1; granted = true; }
      if (r.url.path.endsWith('/permission-offer')) return _reply(_promptOffer(1));
      if (r.url.path.endsWith('/permission-lease')) return _reply(_lease(1));
      if (r.url.path.endsWith('/steps-preview-offer')) return _reply(_previewOffer(1));
      if (r.url.path.endsWith('/steps-preview-lease')) return _reply(_previewLease(1));
      return _reply(_metadata(generation, granted));
    };
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MaterialApp(home: StagingHealthPermissionTestDialog(
      review: review, platform: platform, previewEnabledForTest: true,
      previewSource: source,
    )));
    Future<void> tapAsync(String label) async {
      await tester.runAsync(() async {
        await tester.tap(find.text(label));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
    }
    await tapAsync('Start permission test');
    await tapAsync('Review and continue');
    await tapAsync('Open Steps permission dialog');
    expect(platform.previewSources, isEmpty);
    await tapAsync('Preview steps locally');
    expect(find.text(StagingHealthPreviewCopy.text), findsOneWidget);
    expect(platform.previewSources, isEmpty);
    await tapAsync('Show local Steps preview');
    expect(find.text('$label · last 24 hours'), findsOneWidget);
    expect(find.text('12345'), findsOneWidget);
    expect(platform.previewSources, [source]);
    expect(transport.requests.every((r) => !r.body.contains('12345') && !r.body.contains('"source"')), isTrue);
    PatternsCacheSession.authChanges.value++;
    await tester.pumpAndSettle();
    expect(find.text('12345'), findsNothing);
    expect(find.textContaining('Your session changed'), findsOneWidget);
  });

  }

  test('disposed client cannot capture credentials or send requests', () async {
    final review = client();
    review.dispose();
    expect(await review.beginReview(), isNull);
    expect(await review.revokeReview(), isNull);
    expect(captures, 0);
    expect(transport.requests, isEmpty);
  });
}
