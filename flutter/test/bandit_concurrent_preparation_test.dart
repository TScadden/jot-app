import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'bandit_action_approval_guard_test.dart' show GuardBackend, fixtureOwner;
import 'test_helpers.dart';

class _SlowHealth extends HealthConnectService {
  final grant = Completer<HcAvailability>();
  int probes = 0;

  @override
  Future<HcAvailability> probeGrantState() {
    probes++;
    return grant.future;
  }
}

class _SlowSave extends GuardBackend {
  final firstSave = Completer<bool>();
  int saves = 0;
  int requests = 0;

  @override
  Future<bool> syncCoachSessions(List<Map<String, dynamic>> sessions) async =>
      ++saves == 1 ? firstSave.future : true;

  @override
  Future<String?> fetchCoachTitle(String firstMessage) async => null;

  @override
  Future<List<BpRecord>> fetchManualBpLogs() async => [];

  @override
  Future<List<HabitDto>?> fetchHabitsOrNull() async => null;

  @override
  Future<Map<String, dynamic>?> postAi(
    String path,
    Map<String, dynamic> body,
  ) async {
    requests++;
    return {'result': 'Answer ready.'};
  }
}

Future<void> _send(
  WidgetTester tester,
  _SlowSave backend,
  _SlowHealth health,
  String text,
) async {
  FlutterSecureStorage.setMockInitialValues({});
  await tester.binding.setSurfaceSize(const Size(420, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child!,
    ),
    home: CoachChatScreen(
      backend: backend,
      accountEmail: fixtureOwner,
      banditDesign: true,
      healthConnectService: health,
      notificationService: FakeReminderNotificationService(),
    ),
  ));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), text);
  await tester.tap(find.byIcon(Icons.send));
  await tester.pump();
}

void main() {
  testWidgets('normal Bandit overlaps preparation and chat persistence',
      (tester) async {
    final backend = _SlowSave();
    final health = _SlowHealth();
    await _send(tester, backend, health, 'How did this week go?');
    expect(backend.saves, 1);
    expect(health.probes, 1);
    expect(backend.requests, 0);

    backend.firstSave.complete(true);
    await tester.pump();
    expect(backend.requests, 0);

    health.grant.completeError(StateError('fixture has no health connection'));
    await tester.pumpAndSettle();
    expect(backend.requests, 1);
    expect(find.text('Answer ready.'), findsOneWidget);
  });

  testWidgets('local preference proposals never prepare health data',
      (tester) async {
    final backend = _SlowSave();
    final health = _SlowHealth();
    await _send(tester, backend, health, 'Keep my weekly recaps short.');
    expect(backend.saves, 1);
    expect(health.probes, 0);
    backend.firstSave.complete(true);
    await tester.pumpAndSettle();
    expect(backend.requests, 0);
    expect(health.probes, 0);
    expect(find.text('Save a preference?'), findsOneWidget);
  });
}
