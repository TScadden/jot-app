import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/bandit_spike_facts.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'bandit_action_approval_guard_test.dart' show GuardBackend, fixtureOwner;
import 'test_helpers.dart';

List<HrSample> fixture(DateTime now, int count) => [
  for (var i = 0; i < count; i++)
    HrSample(timeMs: DateTime(now.year, now.month, now.day)
        .add(Duration(minutes: i * 7)).millisecondsSinceEpoch,
        bpm: i == 0 ? 136 : 105),
];

class _Backend extends GuardBackend {
  int modelCalls = 0;
  final replies = <String>[];
  @override
  Future<String?> fetchCoachTitle(String firstMessage) async => null;
  @override
  Future<Map<String, dynamic>?> postAi(String path, Map<String, dynamic> body) async {
    modelCalls++;
    return {'result': '8 spikes over 160 bpm'};
  }
  @override
  Future<bool> syncCoachMessages(List<Map<String, dynamic>> messages) async {
    replies.addAll(messages.where((m) => m['role'] == 'coach')
        .map((m) => m['content'].toString()));
    return true;
  }
}

void main() {
  test('26 starts and 136 peak match the Heart card, not stale profile 8', () {
    final now = DateTime(2026, 12, 22, 13, 31);
    final samples = fixture(now, 26);
    final facts = BanditSpikeFacts.fromSamples(now, samples);
    expect(facts.count, computeHeartSpikesCard(samples).spikeCount);
    expect(facts.peak, 136);
    expect(facts.count, 26);
    expect(facts.starts, hasLength(26));
    final answer = facts.answer(BanditSpikeQuestion.todayTiming);
    expect(answer, contains('26 significant heart-rate spikes'));
    expect(answer, contains('Recorded peak: 136 bpm'));
    expect(answer, contains('Recorded start times'));
    expect(answer, isNot(contains('160')));
    expect(answer, contains('12:00 AM'));
    final data = buildCoachHealthContext(profile: {'todaySpikes': 8},
        health: const CoachHealthSnapshot(spikesToday: 26), now: now);
    expect(data, contains('26 heart rate spikes today'));
    expect(data, isNot(contains('8 heart rate spikes today')));
    final cached = buildCoachHealthContext(profile: {'todaySpikes': 8},
        health: const CoachHealthSnapshot(spikesToday: 26),
        includeSpikeCounts: false, now: now);
    expect(cached, isNot(contains('spikes today')));
  });

  test('historical timing uses captured bins when available, not top peaks', () {
    final now = DateTime(2026, 12, 22, 13, 31);
    final hours = List.filled(24, 0);
    hours[3] = 12;
    hours[9] = 3;
    final facts = BanditSpikeFacts.fromSamples(now, fixture(now, 26),
        historicalHours: hours, historicalDays: 8);
    final text = facts.answer(BanditSpikeQuestion.usualTiming);
    expect(text, contains('3:00 AM–4:00 AM'));
    expect(text, contains('8 of the previous 29'));
    expect(text, contains('12 recorded starts'));
    final unknown = BanditSpikeFacts(now: now);
    expect(unknown.answer(BanditSpikeQuestion.usualTiming), contains('don’t have enough'));
    expect(unknown.todayText, contains('does not mean zero'));
    final zero = BanditSpikeFacts.fromSamples(now, [
      HrSample(timeMs: now.millisecondsSinceEpoch, bpm: 75),
    ]);
    expect(zero.count, 0);
    expect(zero.answer(BanditSpikeQuestion.todayTiming), contains('No event starts'));
    final partial = BanditSpikeFacts(now: now, count: 8);
    expect(partial.answer(BanditSpikeQuestion.todayTiming), contains('won’t guess'));
  });

  test('only factual spike questions and contextual time followups use local lookup', () {
    expect(banditSpikeQuestion('When do I usually have my most spikes'),
        BanditSpikeQuestion.usualTiming);
    expect(banditSpikeQuestion("Can't you see what time they happened",
        previousUser: 'When do I get spikes?'), BanditSpikeQuestion.todayTiming);
    expect(banditSpikeQuestion('How many spikes today?'), BanditSpikeQuestion.todayCount);
    expect(banditSpikeQuestion('Why do I get spikes?'), isNull);
    expect(banditSpikeQuestion('Can you log my spikes?'), isNull);
    expect(banditSpikeQuestion('When did I have spikes yesterday?'), isNull);
    expect(banditSpikeQuestion('What time did they happen?'), isNull);
  });

  testWidgets('Bandit answers current count and times itself, never asks model for those facts', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final backend = _Backend();
    var reads = 0;
    await tester.pumpWidget(MaterialApp(home: CoachChatScreen(
      backend: backend, accountEmail: fixtureOwner, banditDesign: true,
      sessionId: 'spike-fixture',
      notificationService: FakeReminderNotificationService(),
      profile: const {'todaySpikes': 8},
      spikeFactsLoader: (owner, now, includeTrend) async {
        expect(owner, fixtureOwner);
        reads++;
        final fixtureNow = DateTime(2026, 12, 22, 13, 31);
        return BanditSpikeFacts.fromSamples(fixtureNow, fixture(fixtureNow, reads == 1 ? 26 : 28));
      },
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'How many spikes today?');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(find.textContaining('26 significant heart-rate spikes'), findsOneWidget);
    expect(find.textContaining('Recorded peak: 136 bpm'), findsOneWidget);
    expect(backend.modelCalls, 0);
    await tester.enterText(find.byType(TextField), "Can't you see what time they happened");
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(find.textContaining('28 significant heart-rate spikes'), findsOneWidget);
    expect(find.textContaining('Recorded start times'), findsOneWidget);
    expect(backend.modelCalls, 0);
    expect(reads, 2);
    expect(backend.replies.any((reply) => reply.contains('28 significant')), isTrue);
  });
}
