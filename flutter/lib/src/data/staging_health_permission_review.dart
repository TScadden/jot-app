import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'session_store.dart';
import 'tabs_environment.dart';

/// A temporary local review of the future staging permission-only test.
/// This deliberately cannot grant/read Health Connect data or call a server.
enum StagingHealthReviewState { unavailable, awaitingConfirmation, reviewed }

typedef StagingHealthReviewOwner = ({String userId, int generation});

/// A review receipt is tied to this gate instance and an active auth epoch.
/// It is NOT a persisted consent, OS grant, or server authorization.
final class StagingHealthReviewReceipt {
  const StagingHealthReviewReceipt._(this._owner);
  final StagingHealthReviewOwner _owner;
  static const disclosureVersion = 'staging-health-permission-review-v1';
}

/// Phase-zero opt-in lifecycle for a future foreground permission-only test.
/// No platform channel, database, analytics, preference, or sync dependency.
/// The Android manifest/bridge still deny staging health operations.
final class StagingHealthPermissionReview {
  StagingHealthPermissionReview({
    required bool Function() isForeground,
    SessionStore? sessionStore,
  }) : this._(
         isStaging: TabsEnvironment.isStaging && TabsEnvironment.validBuild,
         isForeground: isForeground,
         captureOwner: () => _captureOwner(sessionStore ?? SessionStore()),
       );

  /// Exercise the lifecycle using synthetic auth epochs; no native grants.
  @visibleForTesting
  StagingHealthPermissionReview.forTest({
    required bool isStaging,
    required bool Function() isForeground,
    required Future<StagingHealthReviewOwner?> Function() captureOwner,
  }) : this._(
         isStaging: isStaging,
         isForeground: isForeground,
         captureOwner: captureOwner,
       );

  StagingHealthPermissionReview._({
    required bool isStaging,
    required bool Function() isForeground,
    required Future<StagingHealthReviewOwner?> Function() captureOwner,
  }) : _isStaging = isStaging,
       _isForeground = isForeground,
       _capture = captureOwner;

  final bool _isStaging;
  final bool Function() _isForeground;
  final Future<StagingHealthReviewOwner?> Function() _capture;
  StagingHealthReviewReceipt? _pending;
  StagingHealthReviewReceipt? _reviewed;
  int _revision = 0;

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  static bool _validOwner(StagingHealthReviewOwner? owner) =>
      owner != null && owner.generation > 0 && _uuid.hasMatch(owner.userId);

  /// Credential reads remain serialized with login/teardown. Do not use
  /// email identity, accept unverified/legacy sessions, or infer server grants.
  static Future<StagingHealthReviewOwner?> _captureOwner(SessionStore session) =>
      session.withCredentials((generation) async {
        if (generation == null || generation <= 0 ||
            await session.readEmailVerified() != true) {
          return null;
        }
        final token = await session.readToken();
        final userId = await session.readUserId();
        if (token == null || userId == null ||
            !credentialMatches(
              token: token,
              userId: userId,
              issuer: TabsEnvironment.stagingBaseUrl,
              now: DateTime.now(),
            )) {
          return null;
        }
        final owner = (userId: userId, generation: generation);
        return _validOwner(owner) ? owner : null;
      });

  /// JWT payload consistency only, NOT signature verification. This prevents
  /// stale locally stored account IDs or a production token from creating a
  /// local review. A future server-issued grant must cryptographically verify
  /// the access token and independently authorize the staging owner.
  @visibleForTesting
  static bool credentialMatches({
    required String token,
    required String userId,
    required String issuer,
    required DateTime now,
  }) {
    try {
      final parts = token.split('.');
      if (issuer.isEmpty || parts.length != 3 ||
          parts.any((part) => part.isEmpty)) {
        return false;
      }
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      if (decoded is! Map<String, dynamic>) return false;
      final expiresAt = decoded['exp'];
      return decoded['userId'] == userId && decoded['iss'] == issuer &&
          expiresAt is int && expiresAt > now.millisecondsSinceEpoch ~/ 1000;
    } catch (_) {
      return false;
    }
  }

  bool get _eligible => _isStaging && _isForeground();

  Future<StagingHealthReviewOwner?> _safeCapture() async {
    try {
      if (!_eligible) return null;
      final owner = await _capture();
      return _eligible && _validOwner(owner) ? owner : null;
    } catch (_) {
      return null;
    }
  }

  /// Start a fresh explicit disclosure review, invalidating any stale receipt.
  Future<StagingHealthReviewReceipt?> beginReview() async {
    revoke();
    final revision = _revision;
    final owner = await _safeCapture();
    if (revision != _revision || owner == null) return null;
    return _pending = StagingHealthReviewReceipt._(owner);
  }

  /// Only the current explicit review can be confirmed. Never call from a
  /// restore/background path; there is no permission request in this phase.
  Future<bool> confirmReview(StagingHealthReviewReceipt receipt) async {
    if (!identical(receipt, _pending)) return false;
    final revision = _revision;
    final current = await _safeCapture();
    if (revision != _revision || !identical(receipt, _pending)) return false;
    if (current == null || current != receipt._owner) {
      revoke();
      return false;
    }
    _pending = null;
    _reviewed = receipt;
    _revision++;
    return true;
  }

  /// Recheck the live owner every time; never display a cached approval.
  Future<StagingHealthReviewState> state() async {
    final receipt = _reviewed ?? _pending;
    if (receipt == null) return StagingHealthReviewState.unavailable;
    final revision = _revision;
    final current = await _safeCapture();
    if (revision != _revision) return StagingHealthReviewState.unavailable;
    if (current == null || current != receipt._owner) {
      revoke();
      return StagingHealthReviewState.unavailable;
    }
    return identical(receipt, _reviewed)
        ? StagingHealthReviewState.reviewed
        : StagingHealthReviewState.awaitingConfirmation;
  }

  /// Call synchronously on background, logout, disconnect or dismissal.
  /// Any pending async capture/confirmation is invalidated as well.
  void revoke() {
    _revision++;
    _pending = null;
    _reviewed = null;
  }
}
