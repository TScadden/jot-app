import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/withings_health_connect_service.dart';
import 'package:tabs_lab/src/features/connections/withings_readings_screen.dart';

const channel = MethodChannel('withings_readings_test');
const source = WithingsHealthConnectService.sourcePackage;
const time = 1780000000000;

Map<String, Object?> payload(String metric, List<Map<String, Object?>> rows,
        {String package = source}) =>
    {'status': 'ready', 'source': package, 'metric': metric, 'records': rows};

Map<String, Object?> point(int t, num value, [num? second]) =>
    {'t': t, 'value': value, 'second': second};

class FakeSessions extends SessionStore {
  int? generation = 1;
  String? owner = 'synthetic-owner';
  bool verified = true;

  @override
  Future<T> withCredentials<T>(Future<T> Function(int?) action) =>
      action(generation);

  @override
  Future<String?> readUserId() async => owner;

  @override
  Future<String?> readToken() async => generation == null ? null : 'synthetic';

  @override
  Future<bool?> readEmailVerified() async => verified;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = WithingsHealthConnectService(channel: channel);
  final calls = <MethodCall>[];

  void handler(FutureOr<Object?> Function(MethodCall) respond) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return respond(call);
    });
  }

  tearDown(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('one exact source, sorted dedupe, and true zero are preserved', () async {
    handler((_) => payload('weight', [
          point(time, 60.25),
          point(time + 2000, 61.5),
          point(time, 60.25),
          point(time, 0),
        ]));
    final result = await service.read(WithingsMetric.weight, 7);
    expect(result.status, WithingsReadStatus.ready);
    expect(calls.single.method, 'readWithingsMeasurements');
    expect(calls.single.arguments, {'metric': 'weight', 'days': 7});
    expect(result.readings.map((r) => r.value), [61.5, 60.25, 0]);
  });

  test('no records, missing, restricted and limit are distinct', () async {
    handler((_) => payload('boneMass', []));
    final empty = await service.read(WithingsMetric.boneMass, 7);
    expect(empty.status, WithingsReadStatus.ready);
    expect(empty.readings, isEmpty);
    handler((_) => {'status': 'permission'});
    expect((await service.read(WithingsMetric.boneMass, 7)).status,
        WithingsReadStatus.permission);
    handler((_) => {'status': 'limit'});
    expect((await service.read(WithingsMetric.boneMass, 30)).status,
        WithingsReadStatus.limit);
    handler((_) => throw PlatformException(code: 'DENIED'));
    expect((await service.read(WithingsMetric.boneMass, 7)).status,
        WithingsReadStatus.unavailable);
  });

  test('bad or foreign-source data fails closed; BP is a true pair', () async {
    handler((_) => payload('weight', [point(time, 63)], package: 'other.app'));
    expect((await service.read(WithingsMetric.weight, 7)).status,
        WithingsReadStatus.unavailable);
    handler((_) => payload('height', [point(time, 63)]));
    expect((await service.read(WithingsMetric.weight, 7)).status,
        WithingsReadStatus.unavailable);
    handler((_) => payload('bloodPressure', [point(time, 112, 76)]));
    expect((await service.read(WithingsMetric.bloodPressure, 7))
        .readings.single.second, 76);
    handler((_) => payload('bloodPressure', [point(time, 112)]));
    expect((await service.read(WithingsMetric.bloodPressure, 7)).status,
        WithingsReadStatus.unavailable);
    handler((_) => payload('weight', [point(time, double.nan)]));
    expect((await service.read(WithingsMetric.weight, 7)).status,
        WithingsReadStatus.unavailable);
  });

  test('only optional body metric may invoke a permission request', () async {
    handler((_) => <String>[]);
    expect(await service.requestOptionalPermission(WithingsMetric.weight), false);
    expect(calls, isEmpty);
    expect(await service.requestOptionalPermission(WithingsMetric.boneMass), true);
    expect(calls.single.method, 'requestWithingsMeasurementPermission');
    expect(calls.single.arguments, {'metric': 'boneMass'});
    calls.clear();
    expect(await service.requestOptionalPermission(WithingsMetric.leanBodyMass), true);
    expect(calls.single.arguments, {'metric': 'leanBodyMass'});
  });

  Future<void> open(WidgetTester tester, FakeSessions sessions) async {
    tester.view.physicalSize = const Size(500, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: WithingsReadingsScreen(
        sessions: sessions,
        readingsService: service,
      ),
    ));
    await tester.pumpAndSettle();
  }

  final readButton = find.byKey(const ValueKey('read_withings_measurement'));

  Future<void> read(WidgetTester tester) async {
    final weight = find.byKey(const ValueKey('withings_card_weight'));
    if (weight.evaluate().isNotEmpty) {
      await tester.ensureVisible(weight);
      await tester.tap(weight);
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(readButton);
    await tester.tap(readButton);
    await tester.pumpAndSettle();
  }

  testWidgets('actual reader shows origin, exact unsupported metric and history',
      (tester) async {
    handler((_) => payload('weight', [
          point(time, 60.25),
          point(time + 2000, 61.5),
        ]));
    await open(tester, FakeSessions());
    expect(calls, isEmpty);
    await tester.scrollUntilVisible(find.text('Skeletal muscle mass'), 250);
    expect(find.textContaining('Not available through Health Connect'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('withings_card_weight')), -250);
    await read(tester);
    expect(find.text('2 readings from Withings'), findsOneWidget);
    expect(find.text('135.58 lb'), findsWidgets);
    await tester.scrollUntilVisible(find.text('132.83 lb'), 250);
    expect(find.text('132.83 lb'), findsOneWidget);
    expect(find.text('Observed readings'), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('withings_observed_chart'))).height, 130);
    expect(find.text('135.58'), findsOneWidget);
    expect(find.text('132.83'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('withings_card_weight')), findsOneWidget);
  });

  testWidgets('grouped latest readings only use confirmed selected source',
      (tester) async {
    handler((call) => switch (call.arguments['metric']) {
      'weight' => payload('weight', [point(time, 61.5)]),
      'height' => payload('height', [point(time, 182.88)]),
      'boneMass' => payload('boneMass', [point(time, 2.25)]),
      _ => {'status': 'permission'},
    });
    await open(tester, FakeSessions());
    final button = find.byKey(const ValueKey('read_all_withings_measurements'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.method),
        everyElement('readWithingsMeasurements'));
    expect(calls.length, WithingsMetric.values.length);
    expect(find.text('Body measurements · Withings'), findsOneWidget);
    expect(find.text('Vitals · Withings'), findsOneWidget);
    expect(find.text('Access not granted'), findsWidgets);
    expect(find.text('135.58 lb'), findsWidgets);
    expect(find.text('6 ft 0 in'), findsOneWidget);
    expect(find.text('4.96 lb'), findsOneWidget);
  });

  testWidgets('setup help is conditional and never requests permission when source data exists',
      (tester) async {
    handler((call) => call.arguments['metric'] == 'weight'
        ? payload('weight', [point(time, 61.5)])
        : {'status': 'permission'});
    await open(tester, FakeSessions());
    final help = find.byTooltip('Data availability and privacy');
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.textContaining('Only if Withings is not linked'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('read_all_withings_measurements'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.textContaining('Only if Withings is not linked'), findsNothing);
    expect(find.textContaining('read-only'), findsOneWidget);
    expect(calls.map((call) => call.method), everyElement('readWithingsMeasurements'));
  });

  testWidgets('verified session required before calling native bridge',
      (tester) async {
    handler((_) => payload('weight', [point(time, 60.25)]));
    await open(tester, FakeSessions()..verified = false);
    await read(tester);
    expect(calls, isEmpty);
    expect(find.textContaining('Sign in with a verified account'), findsOneWidget);
  });

  testWidgets('an account switch during native read discards the result',
      (tester) async {
    final completer = Completer<Object?>();
    handler((_) => completer.future);
    final sessions = FakeSessions();
    await open(tester, sessions);
    final weight = find.byKey(const ValueKey('withings_card_weight'));
    await tester.ensureVisible(weight);
    await tester.tap(weight);
    await tester.pumpAndSettle();
    await tester.ensureVisible(readButton);
    await tester.tap(readButton);
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    sessions
      ..generation = 2
      ..owner = 'another-synthetic-owner';
    completer.complete(payload('weight', [point(time, 70.5)]));
    await tester.pumpAndSettle();
    expect(find.text('155.43 lb'), findsNothing);
    expect(find.textContaining('The account changed'), findsOneWidget);
  });

  testWidgets('optional permission requires separate affirmative disclosure',
      (tester) async {
    handler((call) => call.method == 'readWithingsMeasurements'
        ? {'status': 'permission'}
        : <String>[]);
    await open(tester, FakeSessions());
    final bone = find.byKey(const ValueKey('withings_card_boneMass'));
    await tester.scrollUntilVisible(bone, 200);
    await tester.tap(bone);
    await tester.pumpAndSettle();
    await read(tester);
    final grant = find.byKey(const ValueKey('withings_optional_permission'));
    await tester.ensureVisible(grant);
    await tester.tap(grant);
    await tester.pumpAndSettle();
    expect(find.text('Allow bone mass?'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.method), ['readWithingsMeasurements']);
    await tester.ensureVisible(grant);
    await tester.tap(grant);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.method),
        ['readWithingsMeasurements', 'requestWithingsMeasurementPermission']);
  });
}
