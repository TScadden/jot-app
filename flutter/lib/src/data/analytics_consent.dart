import 'dart:async';

import 'analytics.dart';
import 'session_store.dart';
import 'settings_store.dart';

/// Local-only consent, bound to the existing durable auth generation. The
/// generation is a local counter, not an email, user ID, token or analytics
/// identifier. No account metadata is passed to Analytics or the provider.
class AnalyticsConsentController {
  AnalyticsConsentController({
    SettingsStore? settings,
    Future<int?> Function()? sessionGeneration,
  }) : _settings = settings ?? SettingsStore(),
       _sessionGeneration = sessionGeneration ?? _activeSessionGeneration;

  final SettingsStore _settings;
  final Future<int?> Function() _sessionGeneration;

  // Serializes writes even if settings routes overlap. Disabling closes the
  // wrapper gate immediately, not after the preference write.
  static Future<void> _writes = Future.value();
  static int _revision = 0;

  static Future<int?> _activeSessionGeneration() async {
    final session = SessionStore();
    try {
      return await session.withCredentials((generation) async {
        if (generation == null) return null;
        // A generation zero without credentials is not a signed-in session.
        final hasCredentials = (await session.readToken())?.isNotEmpty == true;
        return hasCredentials ? generation : null;
      });
    } catch (_) {
      return null;
    }
  }

  Future<int?> grantedGeneration() async {
    try {
      final generation = await _sessionGeneration();
      if (generation == null ||
          !await _settings.getUsageAnalyticsEnabled(sessionGeneration: generation)) {
        return null;
      }
      // The session may have changed while storage was being read.
      return await _sessionGeneration() == generation ? generation : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isGrantedFor(int generation) async =>
      await grantedGeneration() == generation;

  Future<bool> enabled() async => await grantedGeneration() != null;

  /// Returns the actual persisted new choice. Callers show a save error if
  /// storage was unavailable, never silently claim a positive grant.
  Future<bool> setChoice(bool enabled) {
    final revision = ++_revision;
    if (!enabled) {
      unawaited(Analytics.setEnabled(false));
    }
    final write = _writes.then((_) async {
      if (revision != _revision) return false;
      if (!enabled) {
        await _settings.setUsageAnalyticsEnabled(false);
        return false;
      }
      final generation = await _sessionGeneration();
      if (revision != _revision) return false;
      if (generation == null) throw StateError('Usage analytics unavailable');
      await _settings.setUsageAnalyticsEnabled(true, sessionGeneration: generation);
      if (revision != _revision ||
          !await isGrantedFor(generation) ||
          revision != _revision) {
        return false;
      }
      await Analytics.setEnabled(true,
        consentVerifier: () => isGrantedFor(generation));
      return revision == _revision && await isGrantedFor(generation);
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  /// Use on app startup; a denied/unavailable session never initializes the
  /// SDK. Even a grant cannot bypass the separate hard release hold.
  Future<void> bootstrap() async {
    if (!Analytics.buildEnabled) {
      // Avoid extra secure-store / auth-lock I/O on the startup path while
      // the release hold is in place. Settings loads the choice on demand.
      await Analytics.bootstrap(usageEnabled: false);
      return;
    }
    final generation = await grantedGeneration();
    await Analytics.bootstrap(
      usageEnabled: generation != null,
      consentVerifier: () async =>
          generation != null && await isGrantedFor(generation),
    );
  }
}
