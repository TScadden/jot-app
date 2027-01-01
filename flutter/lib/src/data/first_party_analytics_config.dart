import 'package:flutter/foundation.dart';
import 'tabs_environment.dart';

/// Separate, explicit build configuration. Neither environment may use the
/// product API endpoint, an arbitrary fallback, or the other's analytics host.
/// No host or activation flag is sufficient until separately reviewed.
abstract final class FirstPartyAnalyticsConfig {
  static const stagingReviewed = false;
  static const productionReviewed = false;
  static const _stagingHost = String.fromEnvironment('TABS_ANALYTICS_STAGING_HOST');
  static const _productionHost = String.fromEnvironment('TABS_ANALYTICS_PRODUCTION_HOST');
  static const _stagingOrigin = String.fromEnvironment('TABS_ANALYTICS_STAGING_ORIGIN');
  static const _productionOrigin = String.fromEnvironment('TABS_ANALYTICS_PRODUCTION_ORIGIN');
  static const _stagingEnabled = bool.fromEnvironment('TABS_ANALYTICS_STAGING_ENABLED');
  static const _productionEnabled = bool.fromEnvironment('TABS_ANALYTICS_PRODUCTION_ENABLED');
  static const enabled = TabsEnvironment.name == 'staging'
      ? stagingReviewed && _stagingEnabled
      : TabsEnvironment.name == 'production' && productionReviewed && _productionEnabled;

  static Uri? reviewedOrigin() {
    if (!enabled) return null;
    return checkOrigins(environment: TabsEnvironment.name,
      stagingHost: _stagingHost, stagingOrigin: _stagingOrigin,
      productionHost: _productionHost, productionOrigin: _productionOrigin,
      stagingApiHost: TabsEnvironment.stagingHost);
  }

  @visibleForTesting
  static Uri? checkOrigins({required String environment,
    required String stagingHost, required String stagingOrigin,
    required String productionHost, required String productionOrigin,
    String stagingApiHost = '',
  }) {
    final prohibited = {'api.jottracker.com','jottracker.com','www.jottracker.com',
      stagingApiHost, 'us.i.posthog.com','eu.i.posthog.com'};
    if (environment != 'staging' && environment != 'production') return null;
    final stageValid = TabsEnvironment.validStagingOrigin(stagingHost, stagingOrigin);
    final prodValid = TabsEnvironment.validStagingOrigin(productionHost, productionOrigin);
    if (!stageValid || !prodValid || stagingHost == productionHost ||
      prohibited.contains(stagingHost) || prohibited.contains(productionHost)) {
      return null;
    }
    return Uri.parse(environment == 'staging' ? stagingOrigin : productionOrigin);
  }
}

