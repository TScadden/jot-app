import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/water_store.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';

import 'test_helpers.dart';

/// Home water visibility (Dec 6, 2026) — the "Salt & water"
/// IntakeCard on Home renders ONLY while a water goal is in
/// effect. The gate is the Water Screen B predicate,
/// [WaterStore.featureEnabled] ("a goal in effect today"), the
/// same derivation the Water summary row already uses. These
/// tests pump the REAL HomeScreen with the Hydration category
/// resolved and intake totals loaded — the card's pre-existing
/// mount conditions fully met — and vary only the goal.
///
/// All tokens/fixtures are obviously fake (Vera rule).

const _owner = 'founder@example.com';

Map<String, dynamic> _catJson(int id, String name) => {
      'id': id,
      'name': name,
      'icon': 'circle',
      'colorHex': '#4ECDC4',
      'isDefault': true,
      'sortOrder': 0,
    };

/// Hydration resolves BY NAME at a non-1 id (the card's own rule).
final _catsHydration = [
  _catJson(7, 'Hydration'),
  _catJson(3, 'Symptoms'),
  _catJson(6, 'Mood & Energy'),
];

TabsBackend _backend() {
  final store = FakeSessionStore()
    ..token = 'test-token'
    ..email = _owner;
  final client = MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': <Map<String, dynamic>>[],
          'categories': _catsHydration,
          'profile': <String, dynamic>{},
          'isUnlimited': true,
          'isAdmin': false,
        }),
        200,
      );
    }
    return http.Response('not found', 404);
  });
  return TabsBackend(client: client, sessionStore: store);
}

WeatherApiClient _weather() => WeatherApiClient(
      client: MockClient((request) async {
        if (request.url.host == 'ipinfo.io') {
          return http.Response(
            '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
            200,
          );
        }
        return http.Response(
          '{"current":{"temperature_2m":70.0,"weather_code":2,"is_day":1}}',
          200,
        );
      }),
    );

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 300,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Pumps a fixed, generous settle window so an ABSENCE assertion
/// is made only after every fake async load has landed.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 50; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Unmounts Home before the test ends (the intake_logging_test
/// pattern): HomeScreen owns timers that the test binding's
/// pending-timer invariant would otherwise flag at teardown.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: SizedBox()));
  await tester.pump();
  // Flush any entrance-stagger timers created while Home was
  // mounted (StaggeredEntrance delays of 160/320 ms) so the
  // binding's pending-timer invariant is satisfied at teardown.
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  late Map<String, String> disk;
  late Map<String, String> settingsDisk;
  late Map<String, String> waterDisk;

  SettingsStore settingsStore() => SettingsStore.withStorage(
        read: (key) async => settingsDisk[key],
        write: (key, value) async => settingsDisk[key] = value,
        delete: (key) async => settingsDisk.remove(key),
      );

  setUp(() async {
    TabsBackend.debugResetSharedCaches();
    disk = <String, String>{};
    settingsDisk = <String, String>{};
    waterDisk = <String, String>{};
    final outbox = LogEntryOutbox.instance;
    outbox.debugReset();
    outbox.debugSetStore(
      read: (key) async => disk[key],
      write: (key, value) async => disk[key] = value,
      delete: (key) async => disk.remove(key),
    );
    // The Home water surfaces read the WaterStore singleton
    // (warmed at app init in production). Seed it on an in-memory
    // disk, warmed, with NO goal — each test sets its own state.
    final water = WaterStore.instance;
    water.debugReset();
    water.debugSetStore(
      read: (key) async => waterDisk[key],
      write: (key, value) async => waterDisk[key] = value,
      delete: (key) async => waterDisk.remove(key),
    );
    await water.warmFromDisk(currentEmail: _owner);
  });

  tearDown(() {
    LogEntryOutbox.instance.debugReset();
    WaterStore.instance.debugReset();
  });

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(
        weatherApi: _weather(),
        tabsBackend: _backend(),
        logEntryOutbox: LogEntryOutbox.instance,
        settingsStore: settingsStore(),
      ),
    ));
  }

  testWidgets(
      'H1: no water goal -> the Salt & water card does not render on Home, '
      'even with Hydration resolved and totals loaded', (tester) async {
    expect(WaterStore.instance.featureEnabled, isFalse);
    await pumpHome(tester);
    await _settle(tester);
    expect(find.text('Salt & water'), findsNothing);
    // The summary row (already goal-keyed) is likewise absent.
    expect(find.byKey(const ValueKey('water-summary-row')), findsNothing);
    await _unmount(tester);
  });

  testWidgets(
      'H2: a water goal in effect -> the Salt & water card renders on Home '
      'exactly as before', (tester) async {
    await tester.runAsync(() => WaterStore.instance.setGoal(2000));
    expect(WaterStore.instance.featureEnabled, isTrue);
    await pumpHome(tester);
    await _pumpUntil(
      tester,
      () => find.text('Salt & water').evaluate().isNotEmpty,
    );
    expect(find.text('Salt & water'), findsOneWidget);
    expect(find.text('Log intake'), findsOneWidget);
    // The summary row renders too — both Home water surfaces keyed
    // on the one predicate.
    expect(find.byKey(const ValueKey('water-summary-row')), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets(
      'H3: setting a goal on a mounted Home makes the card appear; '
      'clearing it makes it disappear (no navigation, no restart)',
      (tester) async {
    await pumpHome(tester);
    await _settle(tester);
    expect(find.text('Salt & water'), findsNothing);

    await tester.runAsync(() => WaterStore.instance.setGoal(2000));
    await _pumpUntil(
      tester,
      () => find.text('Salt & water').evaluate().isNotEmpty,
    );
    expect(find.text('Salt & water'), findsOneWidget);

    await tester.runAsync(() => WaterStore.instance.setGoal(null));
    await _pumpUntil(
      tester,
      () => find.text('Salt & water').evaluate().isEmpty,
    );
    await tester.pump();
    expect(find.text('Salt & water'), findsNothing);
    await _unmount(tester);
  });
}
