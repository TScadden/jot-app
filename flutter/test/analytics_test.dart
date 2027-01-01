import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/analytics_consent.dart';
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

  test('compiled-out production bootstrap skips the version provider',
      () async {
    var calls = 0;
    await Analytics.bootstrap(
      usageEnabled: true,
      versionProvider: () async {
        calls++;
        return (version: '1.0', buildNumber: '1');
      },
    );
    expect(calls, 0);
  }, skip: Analytics.buildEnabled);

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
        '\$rageclick',
        'Application Opened',
        'random_custom_event',
      ]) {
        expect(Analytics.scrubEvent(PostHogEvent(event: name)), isNull,
            reason: name);
      }
    });

    test('\$rageclick is dropped by the scrub (defense in depth)',
        () {
      // The real protection is the config switch (rage-click
      // events are native-initiated on iOS and never reach this
      // Dart scrub — see the SDK config group below); this pins
      // the scrub-level drop for any path that DOES reach Dart.
      expect(
        Analytics.scrubEvent(PostHogEvent(
          event: '\$rageclick',
          properties: {'os_version': '14'},
        )),
        isNull,
      );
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
      // Decline must not even start the SDK side of the gate.
      expect(gateCalls, isEmpty);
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

  group('versioned explicit consent', () {
    test('legacy ON, absent, invalid, old version, other auth generation are off',
        () async {
      final mem = <String, String>{SettingsStore.usageAnalyticsKey: 'true'};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async { mem[k] = v; },
        delete: (k) async { mem.remove(k); },
      );
      expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 7), isFalse);
      mem[SettingsStore.usageAnalyticsConsentKey] = 'v0:7:granted';
      expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 7), isFalse);
      await store.setUsageAnalyticsEnabled(true, sessionGeneration: 7);
      expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 7), isTrue);
      expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 8), isFalse);
      expect(await store.getUsageAnalyticsEnabled(), isFalse);
      await store.setUsageAnalyticsEnabled(false);
      expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 7), isFalse);
      await expectLater(store.setUsageAnalyticsEnabled(true), throwsStateError);
    });

    test('unreadable choice fails closed', () async {
      final store = SettingsStore.withStorage(
        read: (_) async => throw StateError('unreadable'),
        write: (_, _) async {},
        delete: (_) async {},
      );
      expect(await store.getUsageAnalyticsEnabled(sessionGeneration: 1), isFalse);
    });

    test('revocation drops queued events, account change cannot grant old consent',
        () async {
      final mem = <String, String>{};
      final store = SettingsStore.withStorage(
        read: (k) async => mem[k],
        write: (k, v) async { mem[k] = v; },
        delete: (k) async { mem.remove(k); },
      );
      int? generation = 1;
      final consent = AnalyticsConsentController(
        settings: store, sessionGeneration: () async => generation,
      );
      final sent = <String>[];
      await Analytics.bootstrap(usageEnabled: false,
        sink: (name, _) => sent.add(name));
      expect(await consent.enabled(), isFalse);
      expect(await consent.setChoice(true), isTrue);
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent, ['app_opened']);
      Analytics.capture(AnalyticsEvent.coachOpened);
      final disable = consent.setChoice(false);
      expect(Analytics.gateOpenForTesting, isFalse);
      await disable;
      await Future<void>.delayed(Duration.zero);
      expect(sent, ['app_opened']);

      expect(await consent.setChoice(true), isTrue);
      Analytics.capture(AnalyticsEvent.appOpened);
      generation = 2; // another isolate changes durable auth state
      await Future<void>.delayed(Duration.zero);
      expect(sent, ['app_opened']);
      expect(await consent.enabled(), isFalse);
      Analytics.revokeForSessionChange();
      expect(Analytics.gateOpenForTesting, isFalse);
      expect(await consent.setChoice(true), isTrue);
      Analytics.capture(AnalyticsEvent.screenViewed,
        properties: {'screen': 'home'});
      await Future<void>.delayed(Duration.zero);
      expect(sent, ['app_opened', 'screen_viewed']);
    });

    test('revoke while asynchronous opt-in is in flight cannot reopen gate',
        () async {
      final setup = Completer<void>();
      final sink = <String>[];
      await Analytics.bootstrap(
        usageEnabled: false,
        sink: (event, _) => sink.add(event),
        versionProvider: () async {
          await setup.future;
          return (version: '1.0', buildNumber: '1');
        },
      );
      final enable = Analytics.setEnabled(true);
      await Future<void>.delayed(Duration.zero);
      final revoke = Analytics.setEnabled(false);
      setup.complete();
      await enable;
      await revoke;
      expect(Analytics.gateOpenForTesting, isFalse);
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sink, isEmpty);
    });

    test('release latch plus canonical host deny every shipping build', () async {
      expect(Analytics.activationReviewed, isFalse);
      expect(Analytics.buildEnabled, isFalse);
      expect(Analytics.isApprovedIngestionOrigin('https://us.i.posthog.com'), isTrue);
      for (final host in [
        'https://us.posthog.com', 'http://us.i.posthog.com',
        'https://us.i.posthog.com/', 'https://us.i.posthog.com:443',
        'https://evil.example', 'https://us.i.posthog.com@evil.example',
        'https://us.i.posthog.com?q=health', '',
      ]) {
        expect(Analytics.isApprovedIngestionOrigin(host), isFalse, reason: host);
      }
      await Analytics.bootstrap(usageEnabled: false);
      await Analytics.setEnabled(true);
      expect(Analytics.gateOpenForTesting, isFalse);
    });
  });

  group('foreground lifecycle', () {
    test('counts one open/leave per foreground, no duration', () async {
      final sent = <(String, Map<String, Object>)>[];
      await Analytics.bootstrap(usageEnabled: true,
        sink: (event, props) => sent.add((event, props)));
      Analytics.observeLifecycle(AppLifecycleState.resumed);
      Analytics.observeLifecycle(AppLifecycleState.resumed);
      Analytics.observeLifecycle(AppLifecycleState.inactive);
      Analytics.observeLifecycle(AppLifecycleState.resumed);
      Analytics.observeLifecycle(AppLifecycleState.hidden);
      Analytics.observeLifecycle(AppLifecycleState.paused);
      Analytics.observeLifecycle(AppLifecycleState.detached);
      Analytics.observeLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(sent.map((event) => event.$1),
        ['app_opened', 'app_backgrounded', 'app_opened']);
      expect(sent[1].$2.containsKey('duration_bucket'), isFalse);
      expect(sent[1].$2.containsKey('duration'), isFalse);
    });

    test('consent ending during foreground drops unfinished interval', () async {
      final sent = <String>[];
      await Analytics.bootstrap(usageEnabled: true,
        sink: (event, _) => sent.add(event));
      Analytics.observeLifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      await Analytics.setEnabled(false);
      await Analytics.setEnabled(true);
      Analytics.observeLifecycle(AppLifecycleState.paused);
      await Future<void>.delayed(Duration.zero);
      expect(sent, ['app_opened']);
    });

    test('foreground lifecycle never includes a duration', () {
      expect(Analytics.validateProperties('app_backgrounded', {
        'duration_bucket': '1_5m', 'duration_ms': 50123, 'note_text': 'synthetic',
      }), isEmpty);
    });
  });

  group('SDK config cascade (Vera Finding 1)', () {
    test('every autocapture / OFF switch is pinned off', () {
      final config = Analytics.buildPostHogConfig('test-token');
      // Vera Finding 1: rage-click defaults TRUE in pinned
      // posthog_flutter 5.58.4 (posthog_config.dart:737) and is
      // forwarded to native by toMap() (:485). This assertion
      // goes red if the OFF line is ever dropped.
      expect(config.rageClickConfig.enabled, isFalse);
      // The rest of the OFF cascade, pinned in the same place so
      // a future SDK default flip is caught here:
      expect(config.captureApplicationLifecycleEvents, isFalse);
      expect(config.sessionReplay, isFalse);
      expect(config.surveys, isFalse);
      expect(config.sendFeatureFlagEvent, isFalse);
      expect(config.preloadFeatureFlags, isFalse);
      expect(config.capturePushNotificationSubscriptions, isFalse);
      expect(config.capturePushNotificationOpened, isFalse);
      expect(config.debug, isFalse);
      expect(config.logsConfig.beforeSend, hasLength(1));
      // Person profiles + cold-start posture:
      expect(config.personProfiles, PostHogPersonProfiles.never);
      expect(config.optOut, isTrue);
      // Exception autocapture: all six sub-flags off.
      final errors = config.errorTrackingConfig;
      expect(errors.captureFlutterErrors, isFalse);
      expect(errors.captureSilentFlutterErrors, isFalse);
      expect(errors.capturePlatformDispatcherErrors, isFalse);
      expect(errors.captureNativeExceptions, isFalse);
      expect(errors.captureNativeCrashes, isFalse);
      expect(errors.captureIsolateErrors, isFalse);
      // The config as forwarded to native carries the switch off.
      expect(config.toMap()['rageClickConfig'],
          containsPair('enabled', false));
    });
  });

  group('global-key shape bindings (Vera Finding 2)', () {
    // Vera's exact probe value, plus the two free-text shapes the
    // fix round requires for every shape-bound key: a fake
    // medication-style string and a sentence with spaces.
    const probe = 'canary-free-text';
    const medStyle = 'metformin-500mg-tablet';
    const sentence = 'I felt dizzy after lunch today';

    test("Vera's probe is rejected by BOTH layers for every "
        'free-string global key', () {
      for (final key in [
        'app_version',
        'build_number',
        'os_version',
        'device_model',
        'language',
      ]) {
        expect(
          Analytics.validateProperties('app_opened', {key: probe}),
          isEmpty,
          reason: 'validateProperties $key',
        );
        final scrubbed = Analytics.scrubEvent(PostHogEvent(
          event: 'app_opened',
          properties: {key: probe},
        ));
        expect(scrubbed, isNotNull, reason: 'scrubEvent $key');
        expect(scrubbed!.properties!.containsKey(key), isFalse,
            reason: 'scrubEvent $key');
        expect(scrubbed.properties!.values, isNot(contains(probe)),
            reason: 'scrubEvent $key');
      }
    });

    test('app_version: real PackageInfo shape passes, free text '
        'is dropped', () {
      // PackageInfo.version = versionName / CFBundleShortVersion-
      // String of the shipped build: dotted numeric.
      for (final ok in ['1.2.3', '1.0.0', '1.2', '10.20.30']) {
        expect(
          Analytics.validateProperties('app_opened', {'app_version': ok}),
          {'app_version': ok},
          reason: ok,
        );
      }
      for (final bad in [probe, medStyle, sentence, 'v1.2.3', '1.2.x']) {
        expect(
          Analytics.validateProperties(
              'app_opened', {'app_version': bad}),
          isEmpty,
          reason: bad,
        );
      }
    });

    test('build_number: real PackageInfo shape passes, free text '
        'is dropped', () {
      // PackageInfo.buildNumber = versionCode / CFBundleVersion:
      // digits only.
      for (final ok in ['456', '100203', '1']) {
        expect(
          Analytics.validateProperties('app_opened', {'build_number': ok}),
          {'build_number': ok},
          reason: ok,
        );
      }
      // Integer form of the same digit shape is admitted.
      expect(
        Analytics.validateProperties('app_opened', {'build_number': 100203}),
        {'build_number': 100203},
      );
      for (final bad in [probe, medStyle, sentence, '100.5', '-3']) {
        expect(
          Analytics.validateProperties(
              'app_opened', {'build_number': bad}),
          isEmpty,
          reason: bad,
        );
      }
    });

    test('language: ISO 639 code shape passes, free text is '
        'dropped', () {
      // PlatformDispatcher locale.languageCode: 2–3 lowercase
      // letters.
      for (final ok in ['en', 'es', 'he', 'fil']) {
        expect(
          Analytics.validateProperties('app_opened', {'language': ok}),
          {'language': ok},
          reason: ok,
        );
      }
      for (final bad in [probe, medStyle, sentence, 'EN', 'english', 'e']) {
        expect(
          Analytics.validateProperties('app_opened', {'language': bad}),
          isEmpty,
          reason: bad,
        );
      }
    });

    test('raw OS versions are not forwarded, even when source-shaped', () {
      for (final value in ['14', 'Version 14.5 (Build 18E182)',
        'Linux 5.10.149-android13-4-00001 #1 SMP PREEMPT Tue Jan 10 12:34:56 UTC 2023',
        probe, medStyle, sentence,
      ]) {
        expect(Analytics.validateProperties('app_opened', {'os_version':value}), isEmpty);
        final scrubbed = Analytics.scrubEvent(PostHogEvent(
          event: 'app_opened', properties: {'os_version':value}));
        expect(scrubbed!.properties, {'\$geoip_disable':true});
      }
    });

    test('device_model is not admitted by code at all', () {
      // Filed as permitted-but-unsent (ruling §4.2/§4.3) and never
      // sourced; even a real-shaped model string is dropped, so
      // the key is not a free-string channel in either layer.
      expect(
        Analytics.validateProperties(
            'app_opened', {'device_model': 'Pixel 9a'}),
        isEmpty,
      );
      final scrubbed = Analytics.scrubEvent(PostHogEvent(
        event: 'app_opened',
        properties: {'device_model': 'Pixel 9a'},
      ));
      expect(scrubbed!.properties!.containsKey('device_model'), isFalse);
    });

    test('_globalProperties output passes validation end-to-end',
        () async {
      final sent = <(String, Map<String, Object>)>[];
      Analytics.themeProvider = () => 'DARK';
      await Analytics.bootstrap(
        usageEnabled: true,
        sink: (event, props) async => sent.add((event, props)),
        versionProvider: () async =>
            (version: '1.2.3', buildNumber: '100203'),
      );
      Analytics.capture(AnalyticsEvent.appOpened);
      await Future<void>.delayed(Duration.zero);
      expect(sent, hasLength(1));
      final globals = sent.single.$2;
      // The real pipeline's own globals survive…
      expect(globals['app_version'], '1.2.3');
      expect(globals['build_number'], '100203');
      expect(globals['theme'], 'dark');
      // …and re-validating the emitted map drops nothing the
      // pipeline itself put there (language is host-dependent in
      // the test VM, so it is checked by re-validation, not by a
      // literal; os/os_version are omitted off Android/iOS).
      final revalidated =
          Analytics.validateProperties('app_opened', globals);
      expect(revalidated, isNotNull);
      expect(globals['\$geoip_disable'], isTrue);
      for (final key in globals.keys.where((key) => key != '\$geoip_disable')) {
        expect(revalidated!.containsKey(key), isTrue,
            reason: 'pipeline global $key must re-validate');
        expect(revalidated[key], globals[key], reason: key);
      }
      if (globals.containsKey('language')) {
        expect(globals['language'], matches(RegExp(r'^[a-z]{2,3}$')));
      }
    });
  });

  test('shipping wrapper has no provider SDK call path', () {
    final source = File('lib/src/data/analytics.dart').readAsLinesSync()
        .where((line) => !line.trimLeft().startsWith('//')).join('\n');
    expect(source, isNot(contains('Posthog()')));
    expect(Analytics.activationReviewed, isFalse);
  });

  group('source scan — no capture call sites outside the wrapper', () {
    test('lib/ contains no direct Posthog capture outside analytics.dart',
        () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);
      final offenders = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.replaceAll(r'\', '/').endsWith('src/data/analytics.dart')) {
          continue;
        }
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
