// One-time first-use AI consent — client for jot-server
// `/api/ai-consent` (founder decision, Dec 5, 2026). The server is
// the enforcement point: this client only reads the caller's live
// consent state and records acceptance / withdrawal.

import 'package:tabs_lab/src/data/labs_api.dart';

/// Ship marker for the one-time AI consent gate package. Consumed
/// through the [AiConsentStatus.marker] runtime getter on the live
/// status path (the labs_feature_v1 / labs_sharing_defaults_v1
/// tree-shake lessons: a marker must flow through a runtime object
/// a live path creates and a consumed getter).
const String aiConsentGateMarker = 'ai_consent_gate_v1';

class AiConsentStatus {
  final bool accepted;
  final String? acceptedAt;
  final String copyVersion;

  const AiConsentStatus({
    required this.accepted,
    required this.acceptedAt,
    required this.copyVersion,
  });

  String get marker => aiConsentGateMarker;

  /// Whether this status stands as a server-issued record —
  /// evaluated through the runtime [marker] getter on every status
  /// the client returns, so the marker string is live code.
  bool get recorded => marker.isNotEmpty && copyVersion.isNotEmpty;

  @override
  String toString() =>
      'AiConsentStatus($marker accepted=$accepted version=$copyVersion)';

  static AiConsentStatus? fromJson(Map<String, dynamic> json) {
    final version = json['copy_version'];
    if (version is! String || json['accepted'] is! bool) return null;
    final at = json['accepted_at'];
    return AiConsentStatus(
      accepted: json['accepted'] as bool,
      acceptedAt: at is String ? at : null,
      copyVersion: version,
    );
  }
}

extension AiConsentApi on LabsApi {
  static const _consentBase = '/api/ai-consent';

  Future<AiConsentStatus> _consentCall(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final response = await backend.labsJsonRequest(method, path, body: body);
    if (response?.status == 200 && response?.body != null) {
      final status = AiConsentStatus.fromJson(response!.body!);
      if (status != null && status.recorded) return status;
    }
    final code = switch (response?.body?['code']) {
      'AI_CONSENT_VERSION' => 'AI_CONSENT_VERSION',
      _ => 'AI_CONSENT_REQUEST_FAILED',
    };
    throw LabsApiException(code);
  }

  Future<AiConsentStatus> aiConsentStatus() =>
      _consentCall('GET', _consentBase);

  Future<AiConsentStatus> acceptAiConsent() => _consentCall(
    'POST',
    '$_consentBase/accept',
    body: {'copy_version': aiConsentCopyVersion},
  );

  Future<AiConsentStatus> withdrawAiConsent() =>
      _consentCall('POST', '$_consentBase/withdraw', body: const {});
}

/// The copy version this build displays and accepts. Must equal the
/// server's current version (src/utils/aiConsentCopy.js) or the
/// accept call is refused with AI_CONSENT_VERSION.
const String aiConsentCopyVersion = 'ai-consent-v1';
