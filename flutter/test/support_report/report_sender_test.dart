import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';

void main() {
  Map<String, Object?> samplePayload() => <String, Object?>{
        'v': 1,
        'ref': 'K7Q29M4D',
        'operation': 'habit.checkin',
        'failure_kind': 'http_error',
      };

  test('sender_headers_exact', () async {
    http.Request? captured;
    final sender = ReportSender(
      clientFactory: () => MockClient((request) async {
        captured = request;
        return http.Response('{"ref":"K7Q29M4D"}', 201);
      }),
    );

    final result = await sender.send(samplePayload());

    expect(result.disposition, equals(SendDisposition.sent));
    expect(result.isSent, isTrue);
    expect(result.shouldDelete, isTrue);
    expect(captured, isNotNull);
    expect(captured!.method, equals('POST'));
    expect(
      captured!.url.toString(),
      equals('https://diag.jottracker.com/v1/reports'),
    );
    expect(
      captured!.headers,
      equals(const <String, String>{'Content-Type': 'application/json'}),
    );
    final lowerKeys = captured!.headers.keys.map((k) => k.toLowerCase()).toSet();
    expect(lowerKeys.contains('authorization'), isFalse);
    expect(lowerKeys.contains('cookie'), isFalse);
    expect(jsonDecode(captured!.body), equals(samplePayload()));
  });

  test('sender_401_no_fallback', () async {
    for (final status in const [401, 403]) {
      var requestCount = 0;
      final logs = <String>[];
      final sender = ReportSender(
        clientFactory: () => MockClient((request) async {
          requestCount++;
          return http.Response('{"error":"AUTH_TOKEN_INVALID"}', status);
        }),
        logger: logs.add,
      );

      final result = await sender.send(samplePayload());

      expect(requestCount, equals(1), reason: 'Status $status must never retry or re-auth');
      expect(result.disposition, equals(SendDisposition.droppedAuth));
      expect(result.statusCode, equals(status));
      expect(result.shouldDelete, isTrue);
      expect(result.shouldBackoff, isFalse);
      expect(logs, isNotEmpty);
    }
  });

  test('sender_outcome_mapping', () async {
    final fixedNow = DateTime.utc(2026, 12, 13, 12, 0, 0);

    Future<SendResult> runStatus(
      int status, {
      Map<String, String> headers = const <String, String>{},
      List<String>? logs,
    }) async {
      final sender = ReportSender(
        clientFactory: () => MockClient((_) async => http.Response('', status, headers: headers)),
        now: () => fixedNow,
        logger: logs != null ? logs.add : null,
      );
      return sender.send(samplePayload());
    }

    // 2xx -> sent + delete
    for (final status in const [200, 201, 204]) {
      final res = await runStatus(status);
      expect(res.disposition, equals(SendDisposition.sent), reason: 'status $status');
      expect(res.shouldDelete, isTrue);
      expect(res.shouldBackoff, isFalse);
    }

    // 400 / 413 / 422 -> drop + delete + log
    for (final status in const [400, 413, 422]) {
      final logs = <String>[];
      final res = await runStatus(status, logs: logs);
      expect(res.disposition, equals(SendDisposition.droppedPermanent), reason: 'status $status');
      expect(res.shouldDelete, isTrue);
      expect(res.shouldBackoff, isFalse);
      expect(logs, isNotEmpty);
    }

    // 401 / 403 -> drop + delete + log (no re-auth)
    for (final status in const [401, 403]) {
      final logs = <String>[];
      final res = await runStatus(status, logs: logs);
      expect(res.disposition, equals(SendDisposition.droppedAuth), reason: 'status $status');
      expect(res.shouldDelete, isTrue);
      expect(res.shouldBackoff, isFalse);
      expect(logs, isNotEmpty);
    }

    // 429 -> keep + backoff (respects Retry-After when present)
    final rateLimited = await runStatus(429, headers: const {'retry-after': '120'});
    expect(rateLimited.disposition, equals(SendDisposition.rateLimited));
    expect(rateLimited.shouldDelete, isFalse);
    expect(rateLimited.shouldBackoff, isTrue);
    expect(rateLimited.retryAfter, equals(const Duration(seconds: 120)));

    // 5xx -> keep for next trigger + backoff
    for (final status in const [500, 502, 503]) {
      final res = await runStatus(status);
      expect(res.disposition, equals(SendDisposition.retryableFailure), reason: 'status $status');
      expect(res.shouldDelete, isFalse);
      expect(res.shouldBackoff, isTrue);
    }

    // Network exception -> keep + backoff
    final netSender = ReportSender(
      clientFactory: () => MockClient((_) async => throw const SocketException('offline')),
      now: () => fixedNow,
    );
    final netRes = await netSender.send(samplePayload());
    expect(netRes.disposition, equals(SendDisposition.retryableFailure));
    expect(netRes.statusCode, isNull);
    expect(netRes.shouldDelete, isFalse);
    expect(netRes.shouldBackoff, isTrue);

    // Timeout -> keep + backoff
    final timeoutSender = ReportSender(
      clientFactory: () => MockClient((_) async => throw TimeoutException('timed out')),
      now: () => fixedNow,
    );
    final timeoutRes = await timeoutSender.send(samplePayload());
    expect(timeoutRes.disposition, equals(SendDisposition.retryableFailure));
    expect(timeoutRes.statusCode, isNull);
    expect(timeoutRes.shouldDelete, isFalse);
    expect(timeoutRes.shouldBackoff, isTrue);

    // Backoff schedule check
    expect(
      netSender.nextTryAt(0),
      equals(fixedNow.add(const Duration(minutes: 1))),
    );
    expect(
      netSender.nextTryAt(1),
      equals(fixedNow.add(const Duration(minutes: 5))),
    );
    expect(
      netSender.nextTryAt(2),
      equals(fixedNow.add(const Duration(minutes: 30))),
    );
    expect(
      netSender.nextTryAt(3),
      equals(fixedNow.add(const Duration(hours: 2))),
    );
    expect(
      netSender.nextTryAt(4),
      equals(fixedNow.add(const Duration(hours: 6))),
    );
    expect(
      netSender.nextTryAt(0, retryAfter: const Duration(seconds: 120)),
      equals(fixedNow.add(const Duration(seconds: 120))),
    );
  });
}
