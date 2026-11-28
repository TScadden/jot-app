import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/settings_store.dart';

/// PostHog analytics (clean-room build, Nov 28, 2026) — the spec's
/// four required test groups:
/// 1. Wrapper schema / denylist validation.
/// 2. beforeSend scrub (seeded forbidden strings/keys must not
///    survive).
/// 3. Opt-out gate — including queued events and cold start.
/// 4. Source scan: no capture call sites outside the wrapper.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(Analytics.resetForTesting);

  group('wrapper schema + denylist validation', () {
    test('allowlisted event with enum property passes verbatim', () {
      final out = Analytics.validateProperties('screen_viewed', {
        'screen': 'home',
      });
      expect(out, {'screen': 'home'});
    });

    test('unknown event name is rejected outright', () {
      expect(Analytics.validateProperties('symptom_logged', {}), isNull);
      expect(Analytics.validateProperties('\$screen', {}), isNull);
    });

    test('adversarial health keys are dropped', () {
      final out = Analytics.validateProperties('quick_log_completed', {
        'method': 'typed',
        'symptom_name': 'headache',
        'med_dose': '100mg',
        'note_text': 'felt dizzy',
        'user_id': 'u123',
        'hr_value': 62,
      });
      expect(out, {'method': 'typed'});
    });

    test('any key ending in _id is dropped', () {
      final out = Analytics.validateProperties('sync_completed', {
        'result': 'success',
        'duration_bucket': '1_5s',
        'session_id': 'abc',
        'device_id': 'xyz',
      });
      expect(out, {'result': 'success', 'duration_bucket': '1_5s'});
    });

    test('free-string value where an enum is required is dropped', () {
      final out = Analytics.validateProperties('login_completed', {
        'method': 'my-username@example.com',
      });
      expect(out, isEmpty);
    });

    test('a key from another event\'s row is dropped', () {
      final out = Analytics.validateProperties('app_opened', {
        'screen': 'home',
        'method': 'email',
      });
      expect(out, isEmpty);
    });

    test('global keys are admitted only in their disciplined shapes', () {
      final out = Analytics.validateProperties('app_opened', {
        'os': 'android',
        'theme': 'dark',
        'premium': true,
        'os_version': '14',
        'language': 'en',
        // Not in the global set at all:
        'region': 'us',
        // Wrong shapes:
        'premium_x': 'yes',
      });
      expect(out, {
        'os': 'android',
        'theme': 'dark',
        'premium': true,
        'os_version': '14',
        'language': 'en',
      });
      // Enum-disciplined globals reject off-enum values.
      final bad = Analytics.validateProperties('app_opened', {
        'os': 'windows',
        'theme': 'solarized',
        'premium': 'yes',
      });
      expect(bad, isEmpty);
    });

    test('every allowlisted event name validates with no properties', () {
      for (final e in AnalyticsEvent.values) {
        expect(Analytics.validateProperties(e.wireName, const {}),
            isNotNull,
            reason: e.wireName);
      }
      expect(AnalyticsEvent.values, hasLength(15));
      expect(AnalyticsScreen.values, hasLength(9));
    });
  });

  group('beforeSend scrub', () {
    test('seeded forbidden strings and keys do not survive', () {
      final event = PostHogEvent(
        event: 'quick_log_completed',
        properties: {
          'method': 'typed',
          'symptom_name': 'canary-symptom',
          'medication': 'canary-med',
          'note_text': 'canary note sentence',
          '\$ip': '203.0.113.7',
          '\$screen': 'NotesScreen',
          'user_id': 'u123',
          'free_form': 'anything at all',
        },
        userProperties: {'email': 'canary@example.com'},
        userPropertiesSetOnce: {'name': 'Canary'},
      );
      final scrubbed = Analytics.scrubEvent(event);
      expect(scrubbed, isNotNull);
      expect(scrubbed!.properties, {
        'method': 'typed',
        '\$geoip_disable': true,
      });
      expect(scrubbed.userProperties, isNull);
      expect(scrubbed.userPropertiesSetOnce, isNull);
      final flat = scrubbed.properties.toString();
      expect(flat, isNot(contains('canary')));
      expect(flat, isNot(contains('203.0.113.7')));
    });

    test('non-enum events are dropped, including SDK-originated ones', () {
      for (final name in [
        '\$screen',
        '\$pageview',
        '\$snapshot',
        '\$exception',
        'Application Opened',
        'random_custom_event',
      ]) {
        expect(Analytics.scrubEvent(PostHogEvent(event: name)), isNull,
            reason: name);
      }
    });

    test('\$ip is dropped and \$geoip_disable is set on kept events', () {
      final scrubbed = Analytics.scrubEvent(PostHogEvent(
        event: 'app_opened',
        properties: {'\$ip': '198.51.100.2', '\$geoip_city_name': 'X'},
      ));
      expect(scrubbed, isNotNull);
      expect(scrubbed!.properties!.containsKey('\$ip'), isFalse);
      expect(scrubbed.properties!['\$geoip_disable'], isTrue);
    });
  });

  group('opt-out gate', () {
    Future<List<(String, Map<String, Object>)>> harness({
      required bool usageEnabled,
      List<bool>? sdkGateCalls,
      String? storedThemeMode,
      ({String version, String buildNumber})? version,
    }) async {
      final sent = <(String, Map<String, Object>)>[];
      if (storedThemeMode != null) {
        Analytics.themeProvider = () => storedThemeMode;
      }
      await Analytics.bootstrap(
        usageEnabled: usageEnabled,
        sink: (event, props) async => sent.add((event, props)),
        sdkGate: (enabled) async => sdkGateCalls?.add(enabled),
        versionProvider:
            version == null ? null : () async => version,
      );
      return sent;
    }

    test('enabled: captures reach the sink with globals attached',
        () async {
      final sent =
          await harness(usageEnabled: true, storedThemeMode: 'DARK');
      Analytics.capture(AnalyticsEvent.appOpened);
      Analytics.capture(AnalyticsEvent.screenViewed,
          properties: {'screen': AnalyticsScreen.home.wireName});
      await Future<void>.delayed(Duration.zero);
      expect(sent.map((e) => e.$1), ['app_opened', 'screen_viewed']);
      expect(sent.last.$2['screen'], 'home');
      expect(sent.first.$2['theme'], 'dark');
    });

    test('disabled at cold start: nothing is captured or queued',
        () async {
      final gateCalls = <bool>[];
      final sent =
          await harness(usageEnabled: false, sdkGateCalls: gateCalls);
      expect(Analytics.gateOpenForTesting, isFalse);
      Analytics.capture(AnalyticsEvent.appOpened);
      Analytics.capture(AnalyticsEvent.coachOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent, isEmpty);
      expect(Analytics.pendingCountForTesting, 0);
      // The SDK side of the gate was told to stay opted out.
      expect(gateCalls, [false]);
    });

    test('opting out at runtime suppresses already-queued events',
        () async {
      final gateCalls = <bool>[];
      final sent =
          await harness(usageEnabled: true, sdkGateCalls: gateCalls);
      // Queue two events, then opt out SYNCHRONOUSLY before the
      // wrapper's flush microtask can run.
      Analytics.capture(AnalyticsEvent.appOpened);
      Analytics.capture(AnalyticsEvent.dailySummaryViewed);
      await Analytics.setEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(sent, isEmpty);
      expect(gateCalls, [true, false]);
      // And nothing new queues while off.
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent, isEmpty);
    });

    test('re-enabling resumes capture with allowlisted events only',
        () async {
      final sent = await harness(usageEnabled: false);
      await Analytics.setEnabled(true);
      Analytics.capture(AnalyticsEvent.paywallViewed, properties: {
        'placement':
            AnalyticsPaywallPlacement.settingsMembership.wireName,
        'junk_key': 'junk',
      });
      await Future<void>.delayed(Duration.zero);
      expect(sent, hasLength(1));
      expect(sent.single.$1, 'paywall_viewed');
      expect(sent.single.$2['placement'], 'settings_membership');
      expect(sent.single.$2.containsKey('junk_key'), isFalse);
    });

    test('no bootstrap, no capture (default-build posture)', () async {
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(Analytics.pendingCountForTesting, 0);
    });
  });

  group('Juno enum ruling (Nov 28, 2026)', () {
    Future<List<(String, Map<String, Object>)>> harness({
      String? storedThemeMode,
      ({String version, String buildNumber})? version,
    }) async {
      final sent = <(String, Map<String, Object>)>[];
      if (storedThemeMode != null) {
        Analytics.themeProvider = () => storedThemeMode;
      }
      await Analytics.bootstrap(
        usageEnabled: true,
        sink: (event, props) async => sent.add((event, props)),
        versionProvider: version == null ? null : () async => version,
      );
      return sent;
    }

    test('theme_mode is in the setting_key enum and schema', () {
      expect(AnalyticsSettingKey.themeMode.wireName, 'theme_mode');
      expect(AnalyticsSettingKey.values, hasLength(5));
      expect(
        Analytics.validateProperties('settings_changed', {
          'setting_key': 'theme_mode',
        }),
        {'setting_key': 'theme_mode'},
      );
      // The storage-key string is NOT a wire value (ruling §3.1).
      expect(
        Analytics.validateProperties('settings_changed', {
          'setting_key': 'settings_theme_mode',
        }),
        isEmpty,
      );
    });

    test('theme property reflects the selected mode', () async {
      for (final (stored, wire) in [
        ('DARK', 'dark'),
        ('LIGHT', 'light'),
        ('SYSTEM', 'system'),
      ]) {
        Analytics.resetForTesting();
        final sent = await harness(storedThemeMode: stored);
        Analytics.capture(AnalyticsEvent.appOpened);
        await Future<void>.delayed(Duration.zero);
        expect(sent.single.$2['theme'], wire, reason: stored);
      }
    });

    test('theme property is omitted until the preference is read',
        () async {
      final sent = await harness();
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent.single.$2.containsKey('theme'), isFalse);
    });

    test('app_version and build_number come from the injected source',
        () async {
      final sent = await harness(
          version: (version: '1.2.3', buildNumber: '456'));
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent.single.$2['app_version'], '1.2.3');
      expect(sent.single.$2['build_number'], '456');
    });

    test('app_version and build_number are omitted with no source',
        () async {
      final sent = await harness();
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent.single.$2.containsKey('app_version'), isFalse);
      expect(sent.single.$2.containsKey('build_number'), isFalse);
      // device_model is permitted-but-unsent (ruling §4.2/§4.3).
      expect(sent.single.$2.containsKey('device_model'), isFalse);
    });
  });

  group('opt-out preference (SettingsStore)', () {
    test('settings_usage_analytics_enabled defaults ON and persists',
        () async {
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k),
      );
      expect(SettingsStore.usageAnalyticsKey,
          'settings_usage_analytics_enabled');
      expect(await store.getUsageAnalyticsEnabled(), isTrue);
      await store.setUsageAnalyticsEnabled(false);
      expect(mem[SettingsStore.usageAnalyticsKey], 'false');
      expect(await store.getUsageAnalyticsEnabled(), isFalse);
      await store.setUsageAnalyticsEnabled(true);
      expect(await store.getUsageAnalyticsEnabled(), isTrue);
    });
  });

  group('source scan — no capture call sites outside the wrapper', () {
    test('lib/ contains no direct Posthog capture outside analytics.dart',
        () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);
      final offenders = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('src/data/analytics.dart')) continue;
        final text = entity.readAsStringSync();
        // The wrapper's own SDK calls live in analytics.dart. Any
        // Posthog().capture / Posthog().identify / captureException
        // (PostHog's) elsewhere is a review violation. The
        // pre-existing Sentry pipeline (Sentry.captureException in
        // crash_reporting.dart) is a different SDK and is excluded
        // by matching the Posthog receiver specifically.
        if (text.contains('Posthog().capture') ||
            text.contains('Posthog().identify') ||
            text.contains('Posthog().captureException')) {
          offenders.add(entity.path);
        }
      }
      expect(offenders, isEmpty);
    });

    test('PosthogObserver is never installed in lib/', () {
      final libDir = Directory('lib');
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        expect(entity.readAsStringSync().contains('PosthogObserver('),
            isFalse,
            reason: entity.path);
      }
    });
  });
}
