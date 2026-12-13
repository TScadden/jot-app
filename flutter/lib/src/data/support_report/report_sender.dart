import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Outcome classification of one diagnostic upload attempt
/// (SPEC-P3-DESIGN.md Chapter 2 constraint 3 & Chapter 3 section 1.8).
enum SendDisposition {
  /// 2xx (including 201 stored and 200 idempotent): delete from queue.
  sent,

  /// 400 / 413 / 422 permanent schema or size rejection: drop + delete + log.
  droppedPermanent,

  /// 401 / 403 unexpected rejection: drop + delete + log, with no retry
  /// and no fallback to any authenticated client.
  droppedAuth,

  /// 429 rate limited: keep in queue and back off.
  rateLimited,

  /// 5xx, timeout, or transport failure: keep for the next trigger.
  retryableFailure,
}

/// Result of a single [ReportSender.send] call.
class SendResult {
  const SendResult({
    required this.disposition,
    this.statusCode,
    this.retryAfter,
  });

  final SendDisposition disposition;
  final int? statusCode;
  final Duration? retryAfter;

  bool get isSent => disposition == SendDisposition.sent;

  bool get shouldDelete =>
      disposition == SendDisposition.sent ||
      disposition == SendDisposition.droppedPermanent ||
      disposition == SendDisposition.droppedAuth;

  bool get shouldBackoff =>
      disposition == SendDisposition.rateLimited ||
      disposition == SendDisposition.retryableFailure;
}

/// Unauthenticated uploader for privacy-sealed support reports.
///
/// Owns its own [http.Client] and posts JSON to
/// `https://diag.jottracker.com/v1/reports` with `Content-Type: application/json`
/// as the only header. Never reads credentials or touches account state.
class ReportSender {
  ReportSender({
    http.Client Function()? clientFactory,
    DateTime Function()? now,
    Uri? endpoint,
    this.timeout = defaultTimeout,
    void Function(String message)? logger,
  })  : _clientFactory = clientFactory ?? http.Client.new,
        _now = now ?? _defaultNow,
        _endpoint = endpoint ?? defaultEndpoint,
        _logger = logger ?? _defaultLogger;

  static final Uri defaultEndpoint =
      Uri.parse('https://diag.jottracker.com/v1/reports');
  static const Duration defaultTimeout = Duration(seconds: 10);

  static const Map<String, String> _exactHeaders = <String, String>{
    'Content-Type': 'application/json',
  };

  /// Per-report retry backoff schedule (design section 1.8):
  /// 1 min, 5 min, 30 min, 2 h, 6 h (then each foreground).
  static const List<Duration> backoffSchedule = <Duration>[
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 30),
    Duration(hours: 2),
    Duration(hours: 6),
  ];

  static DateTime _defaultNow() => DateTime.now().toUtc();

  static void _defaultLogger(String message) {
    debugPrint(message);
  }

  static Duration nextBackoffDuration(int priorAttempts) {
    if (priorAttempts <= 0) return backoffSchedule.first;
    if (priorAttempts >= backoffSchedule.length) return backoffSchedule.last;
    return backoffSchedule[priorAttempts];
  }

  final http.Client Function() _clientFactory;
  final DateTime Function() _now;
  final Uri _endpoint;
  final Duration timeout;
  final void Function(String message) _logger;

  http.Client? _client;

  http.Client _ensureClient() => _client ??= _clientFactory();

  /// Computes the next retry timestamp using [retryAfter] if provided or the
  /// stepped backoff schedule based on [priorAttempts].
  DateTime nextTryAt(int priorAttempts, {Duration? retryAfter}) {
    final delay = retryAfter ?? nextBackoffDuration(priorAttempts);
    return _now().toUtc().add(delay);
  }

  /// Sends one report payload. Never throws across the boundary.
  Future<SendResult> send(Map<String, Object?> payload) async {
    final List<int> bodyBytes;
    try {
      bodyBytes = utf8.encode(jsonEncode(payload));
    } catch (_) {
      _logger('SupportReport: dropped unencodable payload');
      return const SendResult(disposition: SendDisposition.droppedPermanent);
    }

    final client = _ensureClient();
    try {
      final response = await client
          .post(
            _endpoint,
            headers: _exactHeaders,
            body: bodyBytes,
          )
          .timeout(timeout);

      return _classifyResponse(response);
    } on TimeoutException {
      return const SendResult(disposition: SendDisposition.retryableFailure);
    } catch (_) {
      return const SendResult(disposition: SendDisposition.retryableFailure);
    }
  }

  SendResult _classifyResponse(http.Response response) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      return SendResult(
        disposition: SendDisposition.sent,
        statusCode: status,
      );
    }
    if (status == 400 || status == 413 || status == 422) {
      _logger('SupportReport: permanent reject HTTP $status; dropping report');
      return SendResult(
        disposition: SendDisposition.droppedPermanent,
        statusCode: status,
      );
    }
    if (status == 401 || status == 403) {
      _logger('SupportReport: unexpected HTTP $status on diag endpoint; dropping report');
      return SendResult(
        disposition: SendDisposition.droppedAuth,
        statusCode: status,
      );
    }
    if (status == 429) {
      return SendResult(
        disposition: SendDisposition.rateLimited,
        statusCode: status,
        retryAfter: _parseRetryAfter(response.headers),
      );
    }
    return SendResult(
      disposition: SendDisposition.retryableFailure,
      statusCode: status,
    );
  }

  Duration? _parseRetryAfter(Map<String, String> headers) {
    String? raw;
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'retry-after') {
        raw = entry.value.trim();
        break;
      }
    }
    if (raw == null || raw.isEmpty) return null;
    final seconds = int.tryParse(raw);
    if (seconds == null || seconds <= 0) return null;
    const maxSeconds = 24 * 60 * 60;
    final clamped = seconds > maxSeconds ? maxSeconds : seconds;
    return Duration(seconds: clamped);
  }

  /// Aborts any in-flight upload by closing the dedicated client.
  /// A fresh client will be lazily created on the next [send].
  void abortInFlight() {
    try {
      _client?.close();
    } catch (_) {
      // Never throw across the reporter boundary.
    } finally {
      _client = null;
    }
  }

  /// Releases the underlying HTTP client.
  void dispose() {
    abortInFlight();
  }
}
