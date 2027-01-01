import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart' show energyDayLabel;
import 'package:tabs_lab/src/data/health_history_queries.dart' show historyDateStr;
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/features/home/home_checkin_strip.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';

import 'test_helpers.dart';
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
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(bubble, findsOneWidget);
    expect(tester.widget<AnimatedSize>(find.byType(AnimatedSize)).duration,
        Duration.zero);
    await tester.tap(bubble);
    await tester.pump();
    expect(bubble, findsNothing);
  });

  testWidgets('real Home check-in opens the heads-up slot only after a saved 3/5',
      (tester) async {
    TabsBackend.debugResetSharedCaches();
    final history = HealthHistoryStore.instance;
    final historyDisk = <String, String>{};
    final outboxDisk = <String, String>{};
    final outbox = LogEntryOutbox.instance;
    history.debugReset();
    history.debugSetStore(
      read: (key) async => historyDisk[key],
      write: (key, value) async => historyDisk[key] = value,
      delete: (key) async => historyDisk.remove(key),
    );
    outbox.debugReset();
    outbox.debugSetStore(
      read: (key) async => outboxDisk[key],
      write: (key, value) async => outboxDisk[key] = value,
      delete: (key) async => outboxDisk.remove(key),
    );
    addTearDown(() {
      history.debugReset();
      outbox.debugReset();
      TabsBackend.debugResetSharedCaches();
    });
    final now = DateTime.now();
    final date = historyDateStr(now);
    await history.clearIfOwnerMismatch(_owner);
    await history.mergeFillGaps([
      DailyBiometrics(date: date, sleepMinutes: 310, hrvRmssdMs: 55)
    ]);
    expect(await history.persistScore(date, dailyScore: 64,
        scoreSleep: 52, scoreHrv: 80), isTrue);
    expect(history.ownerEmail, _owner);

    final posts = <Map<String, dynamic>>[];
    final backend = TabsBackend(
      sessionStore: FakeSessionStore()..token = 'headsup-fixture'..email = _owner,
      client: MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(jsonEncode({
            'entries': [],
            'categories': [{
              'id': 6, 'name': 'Mood & Energy', 'icon': 'Mood',
              'colorHex': '#FFD93D', 'isDefault': true, 'sortOrder': 6,
            }],
            'profile': {'currentStreak': 3, 'bestStreak': 9},
          }), 200);
        }
        if (request.url.path == '/api/sync/entries' &&
            request.method == 'POST') {
          posts.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response('{}', 200);
        }
        return http.Response('not found', 404);
      }),
    );
    final weather = WeatherApiClient(client: MockClient((request) async {
      return request.url.host == 'ipinfo.io'
        ? http.Response('{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}', 200)
        : http.Response('{"current":{"temperature_2m":70.0,"weather_code":2,"is_day":1}}', 200);
    }));
    await tester.pumpWidget(MaterialApp(home: HomeScreen(
      email: _owner, tabsBackend: backend, weatherApi: weather,
      logEntryOutbox: outbox, settingsStore: store,
      healthHistoryStore: history, dailyScoreSnapshotCapture: ({bool force = false}) async => true,
    )));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(HomeCheckInStrip), findsOneWidget);
    expect(bubble, findsNothing);
    expect(disk.keys.where((k) => k.startsWith('bandit_heads_up_seen_')), isEmpty);
    await tester.tap(find.descendant(
      of: find.byType(HomeCheckInStrip), matching: find.text('3')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(posts, isNotEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // The real check-in uses the 4 AM energy-day boundary. A closing-day
    // check-in before that boundary must not unlock the new night's score.
    if (energyDayLabel(now.millisecondsSinceEpoch) == date) {
      expect(find.text(_message), findsOneWidget);
      expect(bubble, findsOneWidget);
      expect(tester.getTopLeft(bubble).dy,
          greaterThan(tester.getBottomLeft(find.byKey(const ValueKey('home_bandit_bar'))).dy));
      expect(disk.keys.where((k) => k.startsWith('bandit_heads_up_seen_')),
          hasLength(1));
      await tester.tap(bubble);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(HealthCoachScreen), findsOneWidget);
      expect(tester.widget<HealthCoachScreen>(find.byType(HealthCoachScreen)).initialDraft, _draft);
    } else {
      expect(bubble, findsNothing);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('new Bandit chat preloads an editable draft without sending',
      (tester) async {
    var providerRequests = 0;
    final backend = TabsBackend(
      sessionStore: FakeSessionStore()..token = 'draft-fixture'..email = _owner,
      client: MockClient((request) async {
        providerRequests++;
        return http.Response('{}', 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: CoachChatScreen(
      backend: backend, initialDraft: _draft,
      accountEmail: _owner, banditDesign: true, premiumActive: true,
    )));
    await tester.pump();
    final editor = find.byType(EditableText);
    expect(editor, findsOneWidget);
    expect(tester.widget<EditableText>(editor).controller.text, _draft);
    await tester.enterText(editor, 'My own question');
    expect(providerRequests, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
