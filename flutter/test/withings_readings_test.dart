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

  const owner = (generation: 1, owner: 'synthetic-owner');
  Future<void> open(WidgetTester tester, FakeSessions sessions, WithingsMetric metric) async {
    tester.view.physicalSize = const Size(500, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: WithingsMetricDetailScreen(
        metric: metric, owner: owner,
        sessions: sessions, readingsService: service,
      ),
    ));
    await tester.pumpAndSettle();
  }

  test('five additional types have canonical source-only read contract', () async {
    expect(withingsAdditionalMetrics.map((m) => m.name), [
      'bodyFat', 'leanBodyMass', 'boneMass', 'bodyTemperature', 'bmr',
    ]);
    for (final metric in withingsAdditionalMetrics) {
      handler((_) => payload(metric.name, [point(time, 0)]));
      final result = await service.read(metric, 7);
      expect(result.readings.single.value, 0);
    }
    expect(withingsDisplayValue(0.45359237, WithingsMetric.boneMass), 1);
    expect(withingsDisplayUnit(WithingsMetric.bodyTemperature), '°F');
    expect(withingsDisplayValue(37, WithingsMetric.bodyTemperature), closeTo(98.6, 0.000001));
    expect(withingsDisplayDelta(1, WithingsMetric.bodyTemperature), closeTo(1.8, 0.000001));
    expect(withingsDisplayDelta(-1, WithingsMetric.bodyTemperature), closeTo(-1.8, 0.000001));
    expect(withingsDisplayUnit(WithingsMetric.bmr), 'kcal/day');
  });

  testWidgets('Key Metrics detail shows selected source, actual values, history and bounded chart',
      (tester) async {
    handler((_) => payload('leanBodyMass', [point(time, 60.25), point(time + 2000, 61.5)]));
    await open(tester, FakeSessions(), WithingsMetric.leanBodyMass);
    expect(calls.map((c) => c.method), ['readWithingsMeasurements']);
    expect(find.text('Withings via Health Connect'), findsOneWidget);
    expect(find.text('2 readings from Withings'), findsOneWidget);
    expect(find.text('135.58 lb'), findsWidgets);
    await tester.scrollUntilVisible(find.text('132.83 lb'), 250);
    expect(find.text('132.83 lb'), findsOneWidget);
    expect(find.text('Observed readings'), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('withings_observed_chart'))).height, 130);
    expect(find.text('135.58'), findsOneWidget);
    expect(find.text('132.83'), findsOneWidget);
  });

  testWidgets('verified session required before native bridge',
      (tester) async {
    handler((_) => payload('bodyFat', [point(time, 22.1)]));
    await open(tester, FakeSessions()..verified = false, WithingsMetric.bodyFat);
    expect(calls, isEmpty);
    expect(find.textContaining('Sign in with a verified account'), findsOneWidget);
  });

  testWidgets('account switch during native read discards result',
      (tester) async {
    final completer = Completer<Object?>();
    handler((_) => completer.future);
    final sessions = FakeSessions();
    await open(tester, sessions, WithingsMetric.leanBodyMass);
    expect(calls, hasLength(1));
    sessions..generation = 2..owner = 'another-synthetic-owner';
    completer.complete(payload('leanBodyMass', [point(time, 70.5)]));
    await tester.pumpAndSettle();
    expect(find.text('155.43 lb'), findsNothing);
    expect(find.textContaining('The account changed'), findsOneWidget);
  });

  testWidgets('optional new read permission requires separate affirmative disclosure',
      (tester) async {
    handler((call) => call.method == 'readWithingsMeasurements'
        ? {'status': 'permission'} : <String>[]);
    await open(tester, FakeSessions(), WithingsMetric.boneMass);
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
    expect(calls.map((c) => c.method), ['readWithingsMeasurements','requestWithingsMeasurementPermission']);
  });
}
