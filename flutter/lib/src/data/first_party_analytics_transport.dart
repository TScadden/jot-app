import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'analytics.dart';
import 'first_party_analytics_config.dart';
import 'tabs_environment.dart';

/// Local anonymous capture/revoke controls, isolated from authentication.
/// No event queue, identifiers, automatic retransmission, user-entered content,
/// auth client, provider SDK, URL overrides or account headers.
class FirstPartyAnalyticsTransport {
  FirstPartyAnalyticsTransport._(this._origin, this._environment,
      this._read, this._write, this._delete);
  final Uri _origin;
  final String _environment;
  final Future<String?> Function() _read;
  final Future<void> Function(String) _write;
  final Future<void> Function() _delete;
  static const storageKey = 'tabs_first_party_analytics_control_v1';
  static final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');
  String? _capture;
  String? _revoke;
  String? _scope; // local consent generation only; never sent over HTTP.
  bool _open = false;
  bool _sending = false;
  int _epoch = 0;
  Future<void> _control = Future.value();

  static FirstPartyAnalyticsTransport? fromBuild() {
    final origin = FirstPartyAnalyticsConfig.reviewedOrigin();
    // Current staging-only pilot is private. No production transport,
    // even if a future build flag and endpoint were accidentally supplied.
    if (origin == null || !TabsEnvironment.isStaging || !TabsEnvironment.validBuild) return null;
    const disk = FlutterSecureStorage();
    return FirstPartyAnalyticsTransport._(origin, TabsEnvironment.name,
      () => disk.read(key: storageKey),
      (value) => disk.write(key: storageKey, value: value),
      () => disk.delete(key: storageKey));
  }

  @visibleForTesting
  factory FirstPartyAnalyticsTransport.forLoopbackTest({required Uri origin,
    required Future<String?> Function() read,
    required Future<void> Function(String) write,
    required Future<void> Function() delete}) {
    if (origin.scheme != 'http' || origin.host != '127.0.0.1' ||
        origin.userInfo.isNotEmpty || origin.path.isNotEmpty ||
        origin.hasQuery || origin.hasFragment) {
      throw ArgumentError('Invalid test origin');
    }
    return FirstPartyAnalyticsTransport._(origin,'fixture',read,write,delete);
  }

  bool get hasActiveGrant => _open && _capture != null && _revoke != null && _scope != null;
  bool hasActiveGrantFor(String scope) => hasActiveGrant && _scope == scope;
  static bool _validScope(String? scope) => scope == 'anonymous' ||
      (scope != null && RegExp(r'^local:[0-9]+$').hasMatch(scope));

  // The endpoint is fixed; no authentication cookie or other application
  // client is used. Response body is bounded; redirects never followed.
  Future<Map<String, dynamic>> _post(String path, Map<String, Object> body,
      {String? enrollment, String? capture, String? revoke}) async {
    final client = HttpClient()
      ..userAgent = null
      ..autoUncompress = false
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 3);
    try {
      final req = await client.postUrl(_origin.replace(path: '/analytics-synthetic-v1/$path'))
          .timeout(const Duration(seconds: 4));
      req.followRedirects = false;
      req.persistentConnection = false;
      req.headers.removeAll(HttpHeaders.acceptEncodingHeader);
      req.headers.set(HttpHeaders.contentTypeHeader,'application/json');
      if (enrollment != null) req.headers.set('x-analytics-enrollment',enrollment);
      if (capture != null) req.headers.set('x-analytics-capture',capture);
      if (revoke != null) req.headers.set('x-analytics-revoke',revoke);
      final bytes = utf8.encode(jsonEncode(body));
      if (bytes.length > 4096) throw StateError('Analytics request unavailable');
      req.contentLength = bytes.length;
      req.add(bytes);
      final response = await req.close().timeout(const Duration(seconds: 4));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        // A generic 403 cannot prove a remote revoke. Preserve pending
        // revoke-only control on every unconfirmed response.
        throw StateError('Analytics request unavailable');
      }
      final received = await response.fold<List<int>>(<int>[], (buffer,chunk) {
        if (buffer.length + chunk.length > 4096) {
          throw StateError('Analytics response unavailable');
        }
        return buffer..addAll(chunk);
      }).timeout(const Duration(seconds: 4));
      return jsonDecode(utf8.decode(received)) as Map<String,dynamic>;
    } finally { client.close(force:true); }
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final work = _control.then((_) => action());
    _control = work.then<void>((_) {},onError:(Object _,StackTrace _){});
    return work;
  }

  Future<void> _persist(String revoke, String? capture, {String? scope}) =>
      _write(jsonEncode({'environment':_environment,'revoke':revoke,
        if(capture != null && _validScope(scope)) ...{'capture':capture,'scope':scope}}));

  Future<void> _load() async {
    _capture = null; _revoke = null; _scope = null;
    final raw = await _read();
    if (raw == null) return;
    final data = jsonDecode(raw) as Map<String,dynamic>;
    if (data['environment'] != _environment ||
        data['revoke'] is! String || !_token.hasMatch(data['revoke'] as String)) {
      throw StateError('Analytics control unavailable');
    }
    _revoke = data['revoke'] as String;
    final capture = data['capture'];
    final scope = data['scope'];
    if (capture is String && _token.hasMatch(capture) && capture != _revoke &&
        scope is String && _validScope(scope)) {
      _capture = capture; _scope = scope;
    }
  }

  Future<void> _revokeLoaded() async {
    final token = _revoke;
    _capture = null; _scope = null;
    if (token == null) return;
    // Persist only revoke capability BEFORE network. On failure, restart
    // remains closed and may retry revoke, never reconstruct events.
    await _persist(token,null);
    final response = await _post('revoke',{},revoke:token);
    if (response['captureStopped'] != true) throw StateError('Revoke unconfirmed');
    await _delete();
    _revoke = null;
  }

  /// On startup, consent must already be explicitly verified for the local
  /// owner scope. A pending revoke cannot become a grant.
  Future<bool> restore({required bool consent, String? scope}) {
    final epoch = ++_epoch;
    _open = false;
    return _serial(() async {
      try {
        if (epoch != _epoch) return false;
        await _load();
        if (epoch != _epoch) return false;
        if (!consent || _capture == null || !_validScope(scope) || _scope != scope) {
          await _revokeLoaded();
          return false;
        }
        _open = epoch == _epoch;
        return hasActiveGrant;
      } catch (_) { return false; }
    });
  }

  /// Enrollment pass is manually supplied by the private pilot operator,
  /// never persisted, bundled, or accepted in a URL.
  Future<bool> enroll(String pass, {required String scope}) {
    final epoch = ++_epoch;
    _open = false;
    return _serial(() async {
      if (epoch != _epoch || !_token.hasMatch(pass) || !_validScope(scope)) return false;
      try {
        await _load();
        await _revokeLoaded(); // Do not enroll while an earlier revoke is pending.
        if (epoch != _epoch) return false;
        final reply = await _post('enroll',{},enrollment:pass);
        final capture = reply['captureToken'];
        final revoke = reply['revokeToken'];
        if (capture is! String || revoke is! String || capture == revoke ||
          !_token.hasMatch(capture) || !_token.hasMatch(revoke)) {
          return false;
        }
        _revoke = revoke;
        // A concurrent withdrawal after redemption saves a revoke-only token;
        // it never makes the returned capture credential usable.
        await _persist(revoke, epoch == _epoch ? capture : null, scope:scope);
        if (epoch != _epoch) { await _revokeLoaded(); return false; }
        _capture = capture; _scope = scope; _open = true;
        return true;
      } catch (_) {
        _capture = null;
        if (_revoke != null) {
          try { await _revokeLoaded(); } catch (_) {}
        }
        return false;
      }
    });
  }

  Future<void> revoke() {
    ++_epoch;
    _open = false;
    _capture = null; _scope = null;
    return _serial(() async {
      try {
        await _load();
        await _revokeLoaded();
      } catch (_) {
        _capture = null; // Local gate stays closed on every failure.
      }
    });
  }

  Future<void> capture(String event, Map<String,Object> properties) async {
    final token = _capture;
    if (!_open || token == null || _sending) return;
    final clean = Analytics.validateProperties(event, properties);
    if (clean == null) return;
    // Relay counts events and only approved screen/step dimensions.
    // Do not transmit even allowed global metadata that is not retained.
    final dimension = event == 'screen_viewed' ? 'screen' :
        event == 'onboarding_step_completed' ? 'step' : null;
    final minimized = <String,Object>{
      if (dimension != null && clean.containsKey(dimension)) dimension:clean[dimension]!,
    };
    _sending = true;
    try {
      await _post('events',{'events':[{'event':event,'properties':minimized}]},capture:token);
    } catch (_) {
      // Lost or refused events are never replayed or queued.
    } finally { _sending = false; }
  }
}
