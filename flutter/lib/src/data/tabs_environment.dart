import 'package:http/http.dart' as http;

/// Build-time routing; a staging binary is never allowed to fall back to
/// production. The dedicated staging DNS hostname is supplied by an approved protected CI
/// configuration, never discovered or changed at runtime.
abstract final class TabsEnvironment {
  static const productionBaseUrl = 'https://api.jottracker.com';
  static const stagingPackage = 'com.notel.notel.staging';
  static const name = String.fromEnvironment('TABS_ENVIRONMENT',
      defaultValue: 'production');
  static const stagingHost = String.fromEnvironment('TABS_STAGING_APPROVED_HOST');
  static const stagingBaseUrl = String.fromEnvironment('TABS_STAGING_API_URL');
  static const isStaging = name == 'staging';
  static const stagingHealthPermissionCandidate = bool.fromEnvironment(
    'TABS_STAGING_HC_PERMISSION_CANDIDATE',
  );
  static const stagingHealthLocalPreviewCandidate = bool.fromEnvironment(
    'TABS_STAGING_HC_LOCAL_PREVIEW_CANDIDATE',
  );
  static const apiBaseUrl = isStaging ? stagingBaseUrl : productionBaseUrl;
  // Only the reviewed red Steps candidate uses its distinct policy.
  // Release is blocked until this exact bundled page is publicly served.
  static const privacyPolicyUrl = isStaging && stagingHealthPermissionCandidate
      ? 'https://jottracker.com/tabs-staging-privacy.html'
      : 'https://api.jottracker.com/privacy.html';
  // Opens a user-controlled draft, never calls production account deletion.
  static const stagingDeletionSupportUri =
      'mailto:support@jottracker.com?subject=Tabs%20Staging%20account%20deletion&body=I%20request%20deletion%20of%20my%20separate%20red%20Tabs%20Staging%20account.%20Please%20verify%20my%20staging%20mailbox%20before%20deleting.%20I%20am%20not%20requesting%20deletion%20of%20my%20purple%20production%20account.';
  static const stagingDeletionRequestUrl =
      'https://jottracker.com/tabs-staging-delete-account.html';

  /// Strictly canonical dedicated staging HTTPS origin: no user info, path, port,
  /// query, fragment, fallback, or arbitrary host.
  static bool validStagingOrigin(String host, String baseUrl) {
    final hostname = RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$');
    const forbiddenHosts = {'api.jottracker.com', 'jottracker.com', 'www.jottracker.com'};
    return host.length <= 253 && hostname.hasMatch(host) &&
        !forbiddenHosts.contains(host) && baseUrl == 'https://$host';
  }

  static bool get validBuild =>
      isStaging ? validStagingOrigin(stagingHost, stagingBaseUrl) :
          name == 'production' && stagingHost.isEmpty && stagingBaseUrl.isEmpty;

  static http.Client apiClient(http.Client? client) {
    final inner = client ?? http.Client();
    if (!isStaging || inner is StagingApiClient) return inner;
    return StagingApiClient(inner,
      validBuild ? Uri.parse(apiBaseUrl) : null);
  }
}

/// Fences authenticated API traffic to the exact staging origin, including
/// accidental explicit URL overrides; redirects cannot forward a bearer.
class StagingApiClient extends http.BaseClient {
  final http.Client _inner;
  final Uri? _origin;
  StagingApiClient(this._inner, this._origin);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final origin = _origin;
    if (origin == null || request.url.scheme != 'https' ||
        request.url.host != origin.host || request.url.port != origin.port ||
        request.url.userInfo.isNotEmpty) {
      throw StateError('Staging API origin unavailable or not approved.');
    }
    request.followRedirects = false;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
