import 'dart:async';

import 'analytics.dart';
import 'first_party_analytics_transport.dart';
import 'session_store.dart';
import 'settings_store.dart';

/// Local-only consent, bound to the existing durable auth generation. The
/// generation is a local counter, not an email, user ID, token or analytics
/// identifier. No account metadata is passed to Analytics or the provider.
class AnalyticsConsentController {
  AnalyticsConsentController({
    SettingsStore? settings,
    Future<int?> Function()? sessionGeneration,
    FirstPartyAnalyticsTransport? transport,
  }) : _injectedTransport = transport,
       _settings = settings ?? SettingsStore(),
       _sessionGeneration = sessionGeneration ?? _activeSessionGeneration;

  final SettingsStore _settings;
  final FirstPartyAnalyticsTransport? _injectedTransport;
  static FirstPartyAnalyticsTransport? _activeTransport;
  FirstPartyAnalyticsTransport? get _transport => _injectedTransport ?? _activeTransport;
  Future<bool> requiresEnrollmentPass({required bool preAccount}) async {
    final transport = _transport;
    if (transport == null) return false;
    final generation = await _sessionGeneration();
    if (preAccount) return !transport.hasActiveGrantFor('anonymous');
    return generation == null || !transport.hasActiveGrantFor('local:$generation');
  }
  final Future<int?> Function() _sessionGeneration;

  // Serializes writes even if settings routes overlap. Disabling closes the
  // wrapper gate immediately, not after the preference write.
  static Future<void> _writes = Future.value();
  static int _revision = 0;

  static Future<int?> _activeSessionGeneration() async {
    final session = SessionStore();
    return await session.withCredentials((generation) async {
      // A read failure is not an anonymous scope. Tombstone with stale
      // credential is likewise unavailable, not a fresh anonymous signup.
      final hasCredentials = (await session.readToken())?.isNotEmpty == true;
      if (hasCredentials && generation == null) throw StateError('Analytics scope unavailable');
      return hasCredentials ? generation : null;
    });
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

  Future<bool> enabled() async {
    final generation = await grantedGeneration();
    return generation != null && (_transport == null ||
        _transport!.hasActiveGrantFor('local:$generation'));
  }

  Future<bool> anonymousChoiceEnabled() async => await anonymousEnabled() &&
      (_transport == null || _transport!.hasActiveGrantFor('anonymous'));

  /// Returns the actual persisted new choice. Callers show a save error if
  /// storage was unavailable, never silently claim a positive grant.
  Future<bool> setChoice(bool enabled, {String? enrollmentPass}) {
    final revision = ++_revision;
    if (!enabled) {
      unawaited(Analytics.setEnabled(false));
      unawaited(_transport?.revoke() ?? Future<void>.value());
    }
    final write = _writes.then((_) async {
      if (revision != _revision) return false;
      if (!enabled) {
        await _settings.setUsageAnalyticsEnabled(false);
        await _settings.setAnonymousAnalyticsEnabled(false);
        return false;
      }
      final generation = await _sessionGeneration();
      if (revision != _revision) return false;
      if (generation == null) throw StateError('Usage analytics unavailable');
      final transport = _transport;
      if (transport != null && !transport.hasActiveGrantFor('local:$generation')) {
        await Analytics.setEnabled(false);
        if (revision != _revision || enrollmentPass == null ||
            !await transport.enroll(enrollmentPass,scope:'local:$generation')) {
          return false;
        }
      }
      if (revision != _revision) { await transport?.revoke(); return false; }
      try {
        await _settings.setUsageAnalyticsEnabled(true, sessionGeneration: generation);
      } catch (_) { await transport?.revoke(); rethrow; }
      if (revision != _revision ||
          !await isGrantedFor(generation) ||
          revision != _revision) {
        await transport?.revoke();
        return false;
      }
      await Analytics.setEnabled(true,
        consentVerifier: () async => await isGrantedFor(generation) &&
          (transport == null || transport.hasActiveGrantFor('local:$generation')));
      return revision == _revision && await isGrantedFor(generation);
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<bool> anonymousEnabled() async {
    try {
      return await _sessionGeneration() == null &&
          await _settings.getAnonymousAnalyticsEnabled() &&
          await _sessionGeneration() == null;
    } catch (_) { return false; }
  }

  /// Independent optional pre-account choice. No auth or account ID is
  /// available; no previous steps are reconstructed. Authentication
  /// changes revoke this scope, rather than attaching it to a new owner.
  Future<bool> setAnonymousChoice(bool enabled, {String? enrollmentPass}) {
    final revision = ++_revision;
    if (!enabled) {
      unawaited(Analytics.setEnabled(false));
      unawaited(_transport?.revoke() ?? Future<void>.value());
    }
    final work = _writes.then((_) async {
      if (revision != _revision) return false;
      if (!enabled) {
        await _settings.setAnonymousAnalyticsEnabled(false);
        return false;
      }
      if (await _sessionGeneration() != null) return false;
      final transport = _transport;
      if (transport != null && !transport.hasActiveGrantFor('anonymous')) {
        await Analytics.setEnabled(false);
        if (revision != _revision || enrollmentPass == null ||
            !await transport.enroll(enrollmentPass,scope:'anonymous')) {
          return false;
        }
      }
      if (revision != _revision) { await transport?.revoke(); return false; }
      try { await _settings.setAnonymousAnalyticsEnabled(true); }
      catch (_) { await transport?.revoke(); rethrow; }
      if (revision != _revision || !await anonymousEnabled()) {
        await transport?.revoke();
        return false;
      }
      await Analytics.setEnabled(true, consentVerifier: () async => await anonymousEnabled() &&
        (transport == null || transport.hasActiveGrantFor('anonymous')));
      return revision == _revision && await anonymousEnabled();
    });
    _writes = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  static void revokeForSessionChange() {
    // Close synchronously; a serialized persistent decline and revoke
    // cannot inherit consent from the previous local account or anonymous
    // signup. No account identifier is passed to the transport.
    Analytics.revokeForSessionChange();
    final revision = ++_revision;
    unawaited(_activeTransport?.revoke() ?? Future<void>.value());
    final work = _writes.then((_) async {
      if (revision != _revision) return;
      try {
        final settings = SettingsStore();
        await settings.setAnonymousAnalyticsEnabled(false);
        await settings.setUsageAnalyticsEnabled(false);
      } catch (_) {}
    });
    _writes = work.then<void>((_) {}, onError: (Object _,StackTrace _) {});
  }

  /// App startup: only the explicit independently reviewed first-party
  /// configuration can create a transport; no native SDK is initialized.
  Future<void> bootstrap() async {
    final transport = _injectedTransport ?? FirstPartyAnalyticsTransport.fromBuild();
    _activeTransport = transport;
    if (transport == null) {
      await Analytics.bootstrap(usageEnabled: false);
      return;
    }
    final generation = await grantedGeneration();
    final anonymous = generation == null && await anonymousEnabled();
    final granted = generation != null || anonymous;
    final scope = generation != null ? 'local:$generation' : anonymous ? 'anonymous' : null;
    final restored = await transport.restore(consent: granted,scope:scope);
    await Analytics.bootstrap(
      usageEnabled: granted && restored,
      sink: transport.capture,
      sdkGate: (enabled) async { if (!enabled) await transport.revoke(); },
      consentVerifier: () async => scope != null && transport.hasActiveGrantFor(scope) &&
        (generation != null ? await isGrantedFor(generation) : await anonymousEnabled()),
    );
  }
}
