import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/staging_health_server_review.dart';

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
  int? expiry,
  String signature = 'synthetic-signature',
}) =>
    'synthetic-header.${base64Url.encode(utf8.encode(jsonEncode({
      'userId': owner,
      'iss': issuer,
      'stageSessionFamily': family,
      'securityVersion': securityVersion,
      'exp': expiry ?? DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600,
    })))}.$signature';

StagingHealthServerCredentials _credentials({
  String userId = _founder,
  int generation = 7,
  String? token,
}) => StagingHealthServerCredentials(
  userId: userId,
  generation: generation,
  token: token ?? _token(),
);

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
    String host = _host,
    String baseUrl = _origin,
  }) => StagingHealthServerReview.forTest(
    isStaging: isStaging,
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
      _credentials(token: _token(signature: 'rotated-synthetic-signature')),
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

  test('disposed client cannot capture credentials or send requests', () async {
    final review = client();
    review.dispose();
    expect(await review.beginReview(), isNull);
    expect(await review.revokeReview(), isNull);
    expect(captures, 0);
    expect(transport.requests, isEmpty);
  });
}
