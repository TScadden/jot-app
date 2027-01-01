import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/home/bandit_heads_up.dart';

const _owner = 'fixture@example.test';
const _other = 'other@example.test';
const _date = '2027-01-01';
const _message = 'Your sleep score is 52/100 today. Want to take a closer look?';
const _draft = 'What contributed to my sleep score today?';
const _insight = BanditHeadsUpInsight('sleep-score-v1', _message, _draft);

DailyBiometrics row({String date = _date, int? sleep = 310,
    int? sleepScore = 52, int? scoreHrv = 80, int? score = 64}) =>
    DailyBiometrics(date: date, sleepMinutes: sleep, scoreSleep: sleepScore,
        scoreHrv: scoreHrv, dailyScore: score);

void main() {
  test('only a substantial, scored, dated, owner-bound observation qualifies', () {
    BanditHeadsUpInsight? result(DailyBiometrics? value,
        {String? owner = _owner, String? historyOwner = _owner}) =>
        banditHeadsUpInsight(owner: owner, historyOwner: historyOwner,
            date: _date, row: value);
    expect(result(row())?.message, _message);
    expect(result(row())?.kind, 'sleep-score-v1');
    expect(result(row(sleepScore: 65)), isNull);
    expect(result(row(sleep: null)), isNull);
    expect(result(row(sleep: 0)), isNull);
    expect(result(row(sleepScore: null)), isNull);
    expect(result(row(scoreHrv: null)), isNull);
    expect(result(row(score: null)), isNull);
    expect(result(row(date: '2026-12-31')), isNull);
    expect(result(row(), owner: _other), isNull);
    expect(result(row(), owner: null), isNull);
    expect(result(row(), historyOwner: null), isNull);
    expect(result(null), isNull);
  });

  late Map<String, String> disk;
  late SettingsStore store;
  SettingsStore newStore() => SettingsStore.withStorage(
      read: (key) async => disk[key],
      write: (key, value) async => disk[key] = value,
      delete: (key) async => disk.remove(key));

  setUp(() {
    disk = {};
    store = newStore();
  });

  Future<bool> claim(String owner, String date, {String kind = 'sleep-score-v1'}) =>
      store.claimBanditHeadsUp(owner: owner, date: date, insightKey: kind);

  test('receipt serializes competing presenters and persists across store instances', () async {
    final attempts = await Future.wait([
      claim(_owner, _date),
      claim(' FIXTURE@example.test ', _date),
    ]);
    expect(attempts.where((value) => value), hasLength(1));
    expect(disk.values, everyElement('1'));
    store = newStore();
    expect(await claim(_owner, _date), isFalse);
    expect(await claim(_other, _date), isTrue);
    expect(await claim(_owner, '2027-01-02'), isTrue);
    expect(await claim(_owner, _date, kind: 'another'), isTrue);
  });

  test('an unavailable receipt store fails closed', () async {
    final failing = SettingsStore.withStorage(
        read: (_) async => null,
        write: (_, _) async => throw StateError('write error'),
        delete: (_) async {});
    expect(await failing.claimBanditHeadsUp(
        owner: _owner, date: _date, insightKey: 'sleep-score-v1'), isFalse);
  });

  final bubble = find.byKey(const ValueKey('bandit_heads_up'));

  Widget app({bool eligible = true, bool visible = true,
      bool reduced = false, String owner = _owner, String date = _date,
      BanditHeadsUpInsight? insight = _insight,
      Future<bool> Function()? reserve,
      Future<void> Function(String)? open}) =>
      MaterialApp(home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Scaffold(body: TickerMode(
          enabled: visible,
          child: Column(children: [
            const Text('Talk with Bandit...'),
            BanditHeadsUp(
              eligible: eligible, insight: insight,
              receipt: insight == null ? null : '$owner/$date/${insight.kind}',
              claim: reserve ?? () => claim(owner, date),
              onOpen: open ?? (_) async {},
            ),
            const Text('Existing tile'),
          ]),
        )),
      ));

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
  }

  testWidgets('no bubble or receipt before check-in or without eligible insight',
      (tester) async {
    await tester.pumpWidget(app(eligible: false));
    await settle(tester);
    expect(bubble, findsNothing);
    expect(disk, isEmpty);
    await tester.pumpWidget(app(insight: null));
    await settle(tester);
    expect(bubble, findsNothing);
    expect(disk, isEmpty);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(bubble, findsOneWidget);
    expect(find.text(_message), findsOneWidget);
    expect(tester.getTopLeft(bubble).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(find.text('Talk with Bandit...')).dy));
    expect(tester.getTopLeft(find.text('Existing tile')).dy,
        greaterThan(tester.getBottomLeft(bubble).dy));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('five seconds from presentation, no repeat after reopen',
      (tester) async {
    await tester.pumpWidget(app());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(bubble, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 4999));
    expect(bubble, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 180));
    expect(bubble, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app());
    await settle(tester);
    expect(bubble, findsNothing);
  });

  testWidgets('swipe dismisses without opening; no repeat on rebuild',
      (tester) async {
    var opened = 0;
    final host = app(open: (_) async { opened++; });
    await tester.pumpWidget(host);
    await settle(tester);
    expect(bubble, findsOneWidget);
    await tester.drag(bubble, const Offset(-700, 0));
    await tester.pumpAndSettle();
    expect(opened, 0);
    expect(bubble, findsNothing);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(bubble, findsNothing);
  });

  testWidgets('tap passes only a draft, never an automatic request',
      (tester) async {
    String? opened;
    await tester.pumpWidget(app(open: (text) async { opened = text; }));
    await settle(tester);
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    expect(opened, _draft);
    expect(bubble, findsNothing);
  });

  testWidgets('offstage check-in does not claim or time; hide never replays',
      (tester) async {
    await tester.pumpWidget(app(visible: false));
    await settle(tester);
    expect(disk, isEmpty);
    expect(bubble, findsNothing);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(bubble, findsOneWidget);
    await tester.pumpWidget(app(visible: false));
    await tester.pump();
    expect(bubble, findsNothing);
    await tester.pumpWidget(app());
    await settle(tester);
    expect(bubble, findsNothing);
  });

  testWidgets('pending old owner receipt never paints after account switch',
      (tester) async {
    final pending = Completer<bool>();
    await tester.pumpWidget(app(reserve: () => pending.future));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pumpWidget(app(owner: _other, eligible: false));
    pending.complete(true);
    await tester.pump();
    expect(bubble, findsNothing);
    await tester.pumpWidget(app(owner: _other));
    await settle(tester);
    expect(bubble, findsOneWidget);
    expect(disk, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('background is silent and dismisses any visible insight',
      (tester) async {
    await tester.pumpWidget(app());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);
    expect(bubble, findsNothing);
    expect(disk, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(bubble, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(bubble, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(bubble, findsNothing);
  });

  testWidgets('reduced motion shows without header delay and collapses instantly',
      (tester) async {
    await tester.pumpWidget(app(reduced: true));
    await tester.pump();
    await tester.pump();
    expect(bubble, findsOneWidget);
    expect(tester.widget<AnimatedSize>(find.byType(AnimatedSize)).duration,
        Duration.zero);
    await tester.tap(bubble);
    await tester.pump();
    expect(bubble, findsNothing);
  });
}
