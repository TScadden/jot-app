import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'session_store.dart';
import 'staging_health_prompt_platform.dart';
import 'tabs_environment.dart';

/// Metadata only, never OS permission or data authorization. Matches the
/// versioned staging server review copy exactly (jot-server #269).
abstract final class StagingHealthServerReviewCopy {
  static const version = 'staging-health-permission-review-v1';
  static const text =
      'I agree to review a future permission-only test in Tabs Staging. This review does not grant Health Connect access, read or upload health records, or share health information with AI providers.';
  static final sha256Hex = sha256.convert(utf8.encode(text)).toString();
}

final class StagingHealthServerReviewStatus {
  const StagingHealthServerReviewStatus._(this.generation, this.reviewGranted);

  final int generation;
  final bool reviewGranted;
  String get copy => StagingHealthServerReviewCopy.text;
}

/// A one-use offer returned only by an authenticated, fresh status request.
/// The UI must show [copy] before explicitly calling confirmReview.
/// This is not a grant of OS permission.
final class StagingHealthServerReviewOffer {
  const StagingHealthServerReviewOffer._(this.status);

  final StagingHealthServerReviewStatus status;
  String get copy => status.copy;
}

/// Separate explicit Steps permission-disclosure offer. No OS authorization.
final class StagingHealthPromptOffer {
  const StagingHealthPromptOffer._(this.generation);
  final int generation;
  String get copy => StagingHealthPromptCopy.text;
}

/// One explicit, source-bound local preview offer. The source never goes
/// to the staging server; only authorization metadata does.
final class StagingHealthPreviewOffer {
  const StagingHealthPreviewOffer._(this.generation, this.source);
  final int generation;
  final StagingHealthPreviewSource source;
  String get copy => StagingHealthPreviewCopy.text;
}

final class _PromptLease {
  const _PromptLease(this.id, this.generation, this.expiresAtMs);
  final String id;
  final int generation;
  final int expiresAtMs;
}

/// The access token never leaves the exact staging origin and is not logged,
/// persisted by this client, or returned to the UI.
final class StagingHealthServerCredentials {
  const StagingHealthServerCredentials(
    this._userId,
    this._generation,
    this._token,
  );

  final String _userId;
  final int _generation;
  final String _token;

  bool _sameAs(StagingHealthServerCredentials other) =>
      _userId == other._userId &&
      _generation == other._generation &&
      _token == other._token;
}

/// Phase-zero staging metadata handshake. No native bridge, Health Connect,
/// OS permission request, real health read, normal sync, or AI call exists
/// here. Not wired into onboarding/settings until separately reviewed.
final class StagingHealthServerReview {
  StagingHealthServerReview({
    required bool Function() isForeground,
    SessionStore? sessionStore,
  }) : this._(
         TabsEnvironment.isStaging && TabsEnvironment.validBuild,
         TabsEnvironment.stagingHealthPermissionCandidate,
         TabsEnvironment.stagingHealthLocalPreviewCandidate,
         TabsEnvironment.stagingBaseUrl,
         isForeground,
         () => _captureOwner(sessionStore ?? SessionStore()),
         TabsEnvironment.apiClient(null),
       );

  /// Synthetic transport only. Retains the same origin validation and
  /// no-redirect wrapper as the real staging client.
  @visibleForTesting
  factory StagingHealthServerReview.forTest({
    required bool isStaging,
    bool promptCandidate = false,
    bool localPreviewCandidate = false,
    required String host,
    required String baseUrl,
    required bool Function() isForeground,
    required Future<StagingHealthServerCredentials?> Function() captureOwner,
    required http.Client transport,
  }) {
    final enabled =
        isStaging && TabsEnvironment.validStagingOrigin(host, baseUrl);
    return StagingHealthServerReview._(
      enabled,
      promptCandidate,
      localPreviewCandidate,
      baseUrl,
      isForeground,
      captureOwner,
      StagingApiClient(transport, enabled ? Uri.parse(baseUrl) : null),
    );
  }

  StagingHealthServerReview._(
    this._enabled,
    this._promptCandidate,
    this._localPreviewCandidate,
    this._origin,
    this._isForeground,
    this._capture,
    this._client,
  );

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static final _refreshRow = RegExp(r'^[1-9][0-9]{0,18}$');
  static const _timeout = Duration(seconds: 12);
  static const _maxBytes = 8192;
  static const _maxGeneration = 2147483647;
  static const _keys = {
    'mode',
    'generation',
    'copy_version',
    'copy_sha256',
    'copy',
    'review_granted',
    'os_permission_authorized',
    'health_reads_authorized',
    'health_import_authorized',
    'health_ai_authorized',
  };

  final bool _enabled;
  final bool _promptCandidate;
  final bool _localPreviewCandidate;
  final String _origin;
  final bool Function() _isForeground;
  final Future<StagingHealthServerCredentials?> Function() _capture;
  final http.Client _client;
  StagingHealthServerCredentials? _bound;
  StagingHealthServerReviewOffer? _offer;
  StagingHealthPromptOffer? _promptOffer;
  StagingHealthPreviewOffer? _previewOffer;
  int? _lastGeneration;
  int _revision = 0;
  bool _disposed = false;

  static Future<StagingHealthServerCredentials?> _captureOwner(
    SessionStore session,
  ) => session.withCredentials((generation) async {
    if (generation == null ||
        generation <= 0 ||
        await session.readEmailVerified() != true) {
      return null;
    }
    final userId = await session.readUserId();
    final token = await session.readToken();
    if (userId == null || token == null) return null;
    return StagingHealthServerCredentials(userId, generation, token);
  });

  /// Local claim consistency, NOT cryptographic authentication. The server
  /// checks signature, founder UUID, live refresh family and consent epoch.
  bool _valid(StagingHealthServerCredentials credentials) {
    if (credentials._generation <= 0 ||
        !_uuid.hasMatch(credentials._userId)) {
      return false;
    }
    try {
      final parts = credentials._token.split('.');
      if (parts.length != 3 || parts.any((part) => part.isEmpty)) {
        return false;
      }
      final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      if (claims is! Map<String, dynamic>) return false;
      final family = claims['stageSessionFamily'];
      final refreshRow = claims['stageSessionRefreshId'];
      final security = claims['securityVersion'];
      final expiry = claims['exp'];
      return claims['userId'] == credentials._userId &&
          claims['iss'] == _origin &&
          claims['stageSignup'] != true &&
          refreshRow is String && _refreshRow.hasMatch(refreshRow) &&
          family is String &&
          _uuid.hasMatch(family) &&
          security is int &&
          security > 0 &&
          expiry is int &&
          expiry > DateTime.now().millisecondsSinceEpoch ~/ 1000;
    } catch (_) {
      return false;
    }
  }

  bool get _eligible => _enabled && !_disposed && _isForeground();

  bool _alive(int revision) {
    try {
      return revision == _revision && _eligible;
    } catch (_) {
      return false;
    }
  }

  Future<StagingHealthServerCredentials?> _current(int revision) async {
    try {
      if (!_alive(revision)) return null;
      final credentials = await _capture();
      if (!_alive(revision) ||
          credentials == null ||
          !_valid(credentials)) {
        return null;
      }
      return credentials;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _stillCurrent(
    StagingHealthServerCredentials credentials,
    int revision,
  ) async {
    final current = await _current(revision);
    return _alive(revision) && current != null && credentials._sameAs(current);
  }

  static StagingHealthServerReviewStatus? _parse(List<int> bytes) {
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map<String, dynamic> ||
          data.length != _keys.length ||
          !data.keys.toSet().containsAll(_keys) ||
          data['mode'] != 'permission_review_only' ||
          data['copy_version'] != StagingHealthServerReviewCopy.version ||
          data['copy_sha256'] != StagingHealthServerReviewCopy.sha256Hex ||
          data['copy'] != StagingHealthServerReviewCopy.text ||
          data['os_permission_authorized'] != false ||
          data['health_reads_authorized'] != false ||
          data['health_import_authorized'] != false ||
          data['health_ai_authorized'] != false) {
        return null;
      }
      final generation = data['generation'];
      final granted = data['review_granted'];
      if (generation is! int ||
          generation < 0 ||
          generation > _maxGeneration ||
          granted is! bool ||
          (granted && generation == 0)) {
        return null;
      }
      return StagingHealthServerReviewStatus._(generation, granted);
    } catch (_) {
      return null;
    }
  }

  Future<List<int>?> _requestBytes(
    String action,
    StagingHealthServerCredentials credentials,
    int revision, {
    Map<String, Object?>? body,
  }) async {
    try {
      if (!await _stillCurrent(credentials, revision) || !_alive(revision)) {
        return null;
      }
      final request = http.Request(
        body == null ? 'GET' : 'POST',
        Uri.parse('$_origin/api/staging-health/$action'),
      );
      request.followRedirects = false;
      request.headers['Authorization'] = 'Bearer ${credentials._token}';
      request.headers['Accept'] = 'application/json';
      if (body != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      // A plain staging client: no automatic auth refresh, retries or
      // redirect handling. Never inspect/log error payloads.
      final response = await _client.send(request).timeout(_timeout);
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > _maxBytes ||
          !await _stillCurrent(credentials, revision)) {
        await response.stream.listen((_) {}).cancel();
        return null;
      }
      final bytes = await response.stream
          .timeout(_timeout)
          .fold<List<int>>(<int>[], (buffer, chunk) {
            if (buffer.length + chunk.length > _maxBytes) {
              throw const FormatException('Review response too large');
            }
            return buffer..addAll(chunk);
          }).timeout(_timeout);
      if (!await _stillCurrent(credentials, revision)) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<StagingHealthServerReviewStatus?> _request(
    String action,
    StagingHealthServerCredentials credentials,
    int revision, {
    Map<String, Object?>? body,
  }) async {
    final bytes = await _requestBytes(action, credentials, revision, body: body);
    return bytes == null ? null : _parse(bytes);
  }

  static Map<String, dynamic>? _permissionJson(
    List<int>? bytes,
    Set<String> keys,
    String mode,
  ) {
    if (bytes == null) return null;
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map<String, dynamic> ||
          data.length != keys.length ||
          !data.keys.toSet().containsAll(keys) ||
          data['mode'] != mode ||
          data['permission'] != StagingHealthPromptCopy.steps ||
          data['os_permission_authorized'] != false ||
          data['health_reads_authorized'] != false ||
          data['health_import_authorized'] != false ||
          data['health_ai_authorized'] != false) {
        return null;
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  /// A new review requires a fresh server response. No grant occurs here.
  Future<StagingHealthServerReviewOffer?> beginReview() async {
    cancelLocal();
    final revision = _revision;
    final credentials = await _current(revision);
    if (credentials == null) return null;
    final status = await _request('status', credentials, revision);
    if (status == null ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      return null;
    }
    _bound = credentials;
    _lastGeneration = status.generation;
    return _offer = StagingHealthServerReviewOffer._(status);
  }

  /// Explicit confirmation of the exact one-use offer. No silent retry,
  /// changed copy, stale server generation or rotated bearer can succeed.
  Future<StagingHealthServerReviewStatus?> confirmReview(
    StagingHealthServerReviewOffer offer,
  ) async {
    final credentials = _bound;
    if (!identical(offer, _offer) ||
        credentials == null ||
        offer.status.generation >= _maxGeneration) {
      return null;
    }
    _offer = null;
    _promptOffer = null;
    _previewOffer = null;
    final revision = ++_revision;
    final status = await _request(
      'grant',
      credentials,
      revision,
      body: {
        'accepted': true,
        'copy_version': StagingHealthServerReviewCopy.version,
        'copy_sha256': StagingHealthServerReviewCopy.sha256Hex,
        'expected_generation': offer.status.generation,
      },
    );
    if (status == null ||
        !status.reviewGranted ||
        status.generation != offer.status.generation + 1 ||
        (_lastGeneration != null && status.generation < _lastGeneration!) ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      if (revision == _revision) cancelLocal();
      return null;
    }
    _lastGeneration = status.generation;
    return status;
  }

  /// Recheck metadata online; never present a cached review as live.
  Future<StagingHealthServerReviewStatus?> status() async {
    final credentials = _bound;
    if (credentials == null) return null;
    final revision = _revision;
    final prior = _lastGeneration;
    final status = await _request('status', credentials, revision);
    if (status == null ||
        (prior != null && status.generation < prior) ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      if (revision == _revision) cancelLocal();
      return null;
    }
    final latest = _lastGeneration;
    if (latest != null && status.generation < latest) {
      cancelLocal();
      return null;
    }
    if (status.generation != latest) {
      _offer = null;
      _promptOffer = null;
      _previewOffer = null;
    }
    _lastGeneration = status.generation;
    return status;
  }

  /// Permission-only is a separate build and server feature. Phase-zero
  /// review metadata is NEVER permission authorization.
  Future<StagingHealthPromptOffer?> beginPrompt(
    StagingHealthPromptPlatform platform,
  ) async {
    _promptOffer = null;
    if (!_promptCandidate || !_alive(_revision) || !await platform.available()) {
      return null;
    }
    final current = await status();
    final credentials = _bound;
    final revision = _revision;
    if (current == null ||
        !current.reviewGranted ||
        credentials == null ||
        !_alive(revision)) {
      return null;
    }
    final bytes = await _requestBytes('permission-offer', credentials, revision);
    final data = _permissionJson(bytes, {
      'mode', 'generation', 'permission', 'copy_version', 'copy_sha256', 'copy',
      'os_permission_authorized', 'health_reads_authorized',
      'health_import_authorized', 'health_ai_authorized',
    }, 'permission_offer_only');
    if (data == null ||
        data['generation'] is! int ||
        data['generation'] != current.generation ||
        data['copy_version'] != StagingHealthPromptCopy.version ||
        data['copy_sha256'] != StagingHealthPromptCopy.sha256Hex ||
        data['copy'] != StagingHealthPromptCopy.text ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      return null;
    }
    return _promptOffer = StagingHealthPromptOffer._(current.generation);
  }

  static _PromptLease? _parseLease(List<int>? bytes, int expected, {bool preview = false}) {
    final data = _permissionJson(bytes, {
      'mode', 'generation', 'permission', 'lease_id', 'expires_at_ms',
      'os_permission_authorized', 'health_reads_authorized',
      'health_import_authorized', 'health_ai_authorized',
      if (preview) 'range_hours',
    }, preview ? 'steps_preview_lease_pending' : 'permission_lease_pending');
    if (data == null) return null;
    final id = data['lease_id'];
    final generation = data['generation'];
    final expiry = data['expires_at_ms'];
    final now = DateTime.now().millisecondsSinceEpoch;
    if (id is! String ||
        !_uuid.hasMatch(id) ||
        generation is! int ||
        generation != expected ||
        expiry is! int ||
        expiry <= now ||
        expiry > now + 60000 ||
        (preview && (data['range_hours'] is! int || data['range_hours'] != 24))) {
      return null;
    }
    return _PromptLease(id, generation, expiry);
  }

  /// Explicit confirmation of the SECOND disclosure. The native foreground
  /// Activity consumes the permit itself before launching the exact Steps
  /// dialog; no data access is possible in this lane.
  Future<StagingHealthPromptResult> confirmPrompt(
    StagingHealthPromptOffer offer,
    StagingHealthPromptPlatform platform,
  ) async {
    final credentials = _bound;
    if (!_promptCandidate ||
        !identical(offer, _promptOffer) ||
        credentials == null) {
      return StagingHealthPromptResult.unavailable;
    }
    _promptOffer = null;
    final revision = ++_revision;
    final bytes = await _requestBytes('permission-lease', credentials, revision, body: {
      'accepted': true,
      'copy_version': StagingHealthPromptCopy.version,
      'copy_sha256': StagingHealthPromptCopy.sha256Hex,
      'expected_generation': offer.generation,
    });
    final lease = _parseLease(bytes, offer.generation);
    if (lease == null ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision) ||
        !await platform.available() ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      return StagingHealthPromptResult.unavailable;
    }
    final outcome = await platform.request(
      leaseId: lease.id,
      token: credentials._token,
      generation: lease.generation,
      expiresAtMs: lease.expiresAtMs,
    );
    // The OS Activity may pause the Flutter screen. Native only delivers
    // after resume; discard every result after logout, auth rotation,
    // dismissal or loss of foreground. Recheck server review as well.
    if (!await _stillCurrent(credentials, revision) || !_alive(revision)) {
      return StagingHealthPromptResult.cancelled;
    }
    if (outcome == StagingHealthPromptResult.granted ||
        outcome == StagingHealthPromptResult.denied) {
      final current = await status();
      if (current == null ||
          !current.reviewGranted ||
          current.generation != offer.generation ||
          !_alive(revision)) {
        return StagingHealthPromptResult.cancelled;
      }
    }
    return outcome;
  }

  /// A third independent feature gate and explicit local-read disclosure.
  /// The source is fixed by the visible guide, never included in HTTP.
  Future<StagingHealthPreviewOffer?> beginPreview(
    StagingHealthPreviewSource source,
    StagingHealthPreviewPlatform platform,
  ) async {
    _previewOffer = null;
    if (!_promptCandidate || !_localPreviewCandidate || !_alive(_revision)) {
      return null;
    }
    try {
      if (!await platform.previewAvailable()) return null;
    } catch (_) {
      return null;
    }
    final current = await status();
    final credentials = _bound;
    final revision = _revision;
    if (current == null || !current.reviewGranted ||
        credentials == null || !_alive(revision)) {
      return null;
    }
    final bytes = await _requestBytes('steps-preview-offer', credentials, revision);
    final data = _permissionJson(bytes, {
      'mode', 'generation', 'permission', 'range_hours',
      'copy_version', 'copy_sha256', 'copy',
      'os_permission_authorized', 'health_reads_authorized',
      'health_import_authorized', 'health_ai_authorized',
    }, 'steps_preview_offer_only');
    if (data == null ||
        data['generation'] is! int || data['generation'] != current.generation ||
        data['range_hours'] is! int || data['range_hours'] != 24 ||
        data['copy_version'] != StagingHealthPreviewCopy.version ||
        data['copy_sha256'] != StagingHealthPreviewCopy.sha256Hex ||
        data['copy'] != StagingHealthPreviewCopy.text ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      return null;
    }
    return _previewOffer = StagingHealthPreviewOffer._(current.generation, source);
  }

  /// Explicit confirmation only: one bounded native aggregate, returned to
  /// this caller's local UI. Count and source are NEVER sent to any server.
  Future<StagingHealthStepsPreview> confirmPreview(
    StagingHealthPreviewOffer offer,
    StagingHealthPreviewPlatform platform,
  ) async {
    const unavailable = StagingHealthStepsPreview(StagingHealthPreviewStatus.unavailable);
    const cancelled = StagingHealthStepsPreview(StagingHealthPreviewStatus.cancelled);
    final credentials = _bound;
    if (!_promptCandidate || !_localPreviewCandidate ||
        !identical(offer, _previewOffer) || credentials == null) {
      return unavailable;
    }
    _previewOffer = null;
    _promptOffer = null;
    final revision = ++_revision;
    final bytes = await _requestBytes('steps-preview-lease', credentials, revision, body: {
      'accepted': true,
      'copy_version': StagingHealthPreviewCopy.version,
      'copy_sha256': StagingHealthPreviewCopy.sha256Hex,
      'expected_generation': offer.generation,
    });
    final lease = _parseLease(bytes, offer.generation, preview: true);
    if (lease == null || !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      return unavailable;
    }
    try {
      if (!await platform.previewAvailable() ||
          !await _stillCurrent(credentials, revision) || !_alive(revision)) {
        return unavailable;
      }
      final result = await platform.preview(
        source: offer.source,
        leaseId: lease.id,
        token: credentials._token,
        generation: lease.generation,
        expiresAtMs: lease.expiresAtMs,
      );
      if (!await _stillCurrent(credentials, revision) || !_alive(revision)) {
        return cancelled;
      }
      if (result.status == StagingHealthPreviewStatus.data ||
          result.status == StagingHealthPreviewStatus.noData) {
        // Fresh metadata status only; no count/source or payload is sent.
        final current = await status();
        if (current == null || !current.reviewGranted ||
            current.generation != offer.generation || !_alive(revision)) {
          return cancelled;
        }
      }
      final steps = result.steps;
      if (result.status == StagingHealthPreviewStatus.data
          ? steps == null || steps < 0
          : steps != null) {
        return unavailable;
      }
      return result;
    } catch (_) {
      return unavailable;
    }
  }

  /// An explicit revoke invalidates local UI immediately. Only send the
  /// empty JSON request for the same current authenticated review owner.
  Future<StagingHealthServerReviewStatus?> revokeReview() async {
    final credentials = _bound;
    final prior = _lastGeneration;
    cancelLocal();
    final revision = _revision;
    if (credentials == null || prior == null) return null;
    final status = await _request(
      'revoke',
      credentials,
      revision,
      body: const <String, Object?>{},
    );
    if (status == null ||
        status.reviewGranted ||
        status.generation <= prior ||
        !await _stillCurrent(credentials, revision) ||
        !_alive(revision)) {
      return null;
    }
    return status;
  }

  /// Call synchronously on dismissal, background, owner change, logout or
  /// a token-generation change. No background requests are sent. Only an
  /// explicit foreground revoke sends the server revoke POST.
  void cancelLocal() {
    _revision++;
    _offer = null;
    _promptOffer = null;
    _previewOffer = null;
    _bound = null;
    _lastGeneration = null;
  }

  void dispose() {
    cancelLocal();
    _disposed = true;
    _client.close();
  }
}
