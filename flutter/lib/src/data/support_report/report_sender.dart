import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

enum SendResult {
  /// 2xx (201 stored, or 200 "already have it"): delete from queue.
  sent,

  /// 400/413/422: a permanent schema reject — delete, never retry.
  rejected,

  /// No response, timeout, or any other status: keep, back off.
  failed,
}

/// The unauthenticated uploader (design §1.8, J-C 3, J-excl 4). It
/// owns its OWN http.Client per upload (never the API backend's),
/// talks only to the diag host, and sends `Content-Type` and nothing
/// else: no auth header, no cookies, no session material of any kind.
/// It reads nothing from the session store.
class ReportSender {
  static final endpoint = Uri.parse('https://diag.jottracker.com/v1/reports');
  static const timeout = Duration(seconds: 10);

  final http.Client Function() _newClient;
  http.Client? _autoInFlight;

  ReportSender({http.Client Function()? newClient})
      : _newClient = newClient ?? http.Client.new;

  /// One report per request. [auto] marks an automatic upload, which
  /// [abortAuto] can cancel mid-flight.
  Future<SendResult> send(Map<String, Object?> payload,
      {bool auto = false}) async {
    final client = _newClient();
    if (auto) _autoInFlight = client;
    try {
      final r = await client
          .post(endpoint,
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode(payload))
          .timeout(timeout);
      final s = r.statusCode;
      if (s >= 200 && s <= 299) return SendResult.sent;
      if (s == 400 || s == 413 || s == 422) return SendResult.rejected;
      return SendResult.failed;
    } catch (_) {
      return SendResult.failed;
    } finally {
      if (identical(_autoInFlight, client)) _autoInFlight = null;
      client.close();
    }
  }

  /// Auto-send turned off: abort the in-flight automatic upload.
  void abortAuto() {
    _autoInFlight?.close();
    _autoInFlight = null;
  }
}
