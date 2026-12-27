import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/community_screen.dart';
import 'package:tabs_lab/src/features/tools/food_screen.dart';
import 'package:tabs_lab/src/features/tools/research_screen.dart';

import 'test_helpers.dart';

/// Builds a TabsBackend against a mock HTTP client with a token.
TabsBackend backendWith(MockClient client, {String? token}) {
  final store = FakeSessionStore()..token = token;
  return TabsBackend(client: client, sessionStore: store);
}

/// HealthConnectService whose channel answers "not connected" — avoids the
/// connected path's secure-storage write so widget tests stay channel-free.
HealthConnectService disconnectedHc() {
  const channel = MethodChannel(HealthConnectService.channelName);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'isAvailable':
        return false;
      case 'getGrantedPermissions':
        return <String>[];
      case 'readBloodPressure':
        return <Map<String, Object>>[];
    }
    return null;
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));
  return HealthConnectService(channel: channel);
}

BpRecord bp(int sys, int dia, int t) =>
    BpRecord(systolic: sys, diastolic: dia, timeEpochMs: t);

void main() {
  // Oct 26, 2026 perf package: the sync-pull and habits caches are
  // STATIC and session-keyed, and cases in this file reuse one session
  // token across fresh fake servers — reset between cases so one
  // case's cached pull/habits body cannot be served to the next case.
  setUp(TabsBackend.debugResetSharedCaches);
  group('mergeBpRecords', () {
    test('merges manual + HC, newest first', () {
      final merged = mergeBpRecords(
        manual: [bp(118, 76, 1000)],
        healthConnect: [bp(122, 80, 2000)],
      );
      expect(merged.length, 2);
      expect(merged.first.record.timeEpochMs, 2000);
      expect(merged.first.source, BpSource.healthConnect);
      expect(merged.last.source, BpSource.manual);
    });

    test('dedupes by timestamp; HC wins the collision', () {
      final merged = mergeBpRecords(
        manual: [bp(110, 70, 1000)],
        healthConnect: [bp(120, 80, 1000)],
      );
      expect(merged.length, 1);
      expect(merged.single.source, BpSource.healthConnect);
      expect(merged.single.record.systolic, 120);
    });

    test('founder rule: 0/0 is a failed read and is dropped', () {
      final merged = mergeBpRecords(
        manual: [bp(0, 0, 1000), bp(118, 76, 2000)],
        healthConnect: [bp(0, 80, 3000), bp(120, 0, 4000)],
      );
      expect(merged.map((r) => r.record.timeEpochMs), [2000]);
    });

    test('empty in → empty out', () {
      expect(mergeBpRecords(manual: const [], healthConnect: const []),
          isEmpty);
    });
  });

  group('splitFoodItems', () {
    test('splits on commas and newlines, lowercases, trims, dedupes', () {
      expect(
        splitFoodItems('Spinach, coffee\nAvocado, spinach\n\n'),
        ['spinach', 'coffee', 'avocado'],
      );
    });

    test('blank input → empty', () {
      expect(splitFoodItems('  \n, '), isEmpty);
    });
  });

  group('buildFoodPrompt', () {
    test('contains the foods and the five topics', () {
      final prompt = buildFoodPrompt(['spinach', 'coffee']);
      expect(prompt, contains('spinach, coffee'));
      for (final topic in foodCoreTopics) {
        expect(prompt, contains('"$topic"'));
      }
      expect(prompt, contains('MUST be exactly one of "High", "Medium", or "Low"'));
    });
  });

  group('parseFoodAiResponse', () {
    const responseBody = '''
```json
{
  "spinach": {
    "Histamine": { "level": "High", "reasoning": "Rich in histamine." },
    "Sugar": { "level": "Low", "reasoning": "Low glycemic load." },
    "FODMAP": { "level": "Low", "reasoning": "Low FODMAP serving." },
    "Inflammation": { "level": "Low", "reasoning": "Antioxidants." },
    "Oxalate": { "level": "High", "reasoning": "Very high oxalate." }
  }
}
```''';

    test('parses fenced JSON into five topics per food', () {
      final results = parseFoodAiResponse(responseBody);
      expect(results.length, 1);
      final food = results.single;
      expect(food.foodName, 'spinach');
      expect(food.levels.length, 5);
      expect(food.levels[0].topicName, 'Histamine');
      expect(food.levels[0].level, 'High');
      expect(food.levels[0].reasoning, 'Rich in histamine.');
    });

    test('missing topics fall back to Low / No details available.', () {
      final results = parseFoodAiResponse('{"coffee": {}}');
      expect(results.single.levels.length, 5);
      for (final lvl in results.single.levels) {
        expect(lvl.level, 'Low');
        expect(lvl.reasoning, 'No details available.');
      }
    });

    test('garbage → FormatException so the caller shows the visible error',
        () {
      expect(() => parseFoodAiResponse('not json at all'),
          throwsA(isA<FormatException>()));
    });
  });

  group('buildFoodAiRequestBody', () {
    test('matches the native AiRequest shape', () {
      final body = buildFoodAiRequestBody(['spinach']);
      final entries = body['entries'] as List;
      final entry = entries.single as Map;
      expect(entry['id'], 99999);
      expect(entry['categoryId'], 7);
      expect(entry['body'], 'Food Sensitivity Scan');
      expect(entry['chips'], '');
      expect(entry['manualText'], 'Food Sensitivity Scan');
      expect(entry['timestamp'], isA<int>());
      expect(body['categories'], isEmpty);
      expect(body['userContext'], contains('spinach'));
    });
  });

  // Round 18b: the research library is bundled assets, not sync-pull
  // `documents`. See tools_r18b_test.dart for ResearchEntry parsing,
  // entriesForCondition filtering, and loadResearchEntries tests.

  group('buildLeaderboard', () {
    test('sorts friends by level, highest first', () {
      final friends = [
        const FriendDto(
            id: 'a', nickname: 'a', tag: '1', status: '', level: 10),
        const FriendDto(
            id: 'b', nickname: 'b', tag: '2', status: '', level: 50),
        const FriendDto(
            id: 'c', nickname: 'c', tag: '3', status: '', level: 25),
      ];
      final board = buildLeaderboard(friends);
      expect(board.map((f) => f.nickname), ['b', 'c', 'a']);
    });
  });

  group('auth failure → honest empty (never invented, never crash)', () {
    test('fetchManualBpLogs 401 → empty', () async {
      final backend = backendWith(
        MockClient((_) async => http.Response('{"error":"bad"}', 401)),
token: 't',
      );
      expect(await backend.fetchManualBpLogs(), isEmpty);
    });

    test('friends + notifications 401 → empty lists', () async {
      final backend = backendWith(
        MockClient((_) async => http.Response('{"error":"bad"}', 401)),
token: 't',
      );
      expect(await backend.fetchFriendsList(), isEmpty);
      expect(await backend.fetchFriendNotifications(), isEmpty);
    });

    test('postAi with no token → null (no AI call fires)', () async {
      final backend = backendWith(MockClient((_) async {
        fail('no request should be made without a token');
      }));
      expect(await backend.postAi('/api/ai/advice', {}), isNull);
    });

    test('postAi 500 → null (caller shows the visible error)', () async {
      final backend = backendWith(
        MockClient((_) async => http.Response('boom', 500)),
token: 't',
      );
      expect(await backend.postAi('/api/ai/advice', {'a': 1}), isNull);
    });
  });

  group('BloodPressureToolScreen widget', () {
    testWidgets('empty state is honest: -- / -- and no crash', (tester) async {
      final backend = backendWith(
        MockClient(
            (_) async => http.Response('{"profile": {}}', 200)),
token: 't',
      );
      await tester.pumpWidget(MaterialApp(
        home: BloodPressureToolScreen(
            backend: backend, healthConnect: disconnectedHc()),
      ));
      await tester.pumpAndSettle();
      expect(find.text('-- / --'), findsOneWidget);
      expect(find.text('No readings logged yet'), findsOneWidget);
      expect(
          find.text('Health Connect is not connected. Showing manual readings only.'),
          findsOneWidget);
    });

    testWidgets('manual records render with latest spotlighted', (tester) async {
      final backend = backendWith(
        MockClient((_) async => http.Response(
            jsonEncode({
              'profile': {
                'manualBloodPressureLogs': jsonEncode([
                  {'systolic': 118, 'diastolic': 76, 'timeEpochMs': 1700000000000},
                  {'systolic': 122, 'diastolic': 80, 'timeEpochMs': 1700100000000},
                ])
              }
            }),
            200)),
token: 't',
      );
      // Taller than the 800pt default: the screen's cards plus both
      // history rows no longer fit one default viewport.
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: BloodPressureToolScreen(
            backend: backend, healthConnect: disconnectedHc()),
      ));
      await tester.pumpAndSettle();
      // Latest (newest) is spotlighted at the top.
      expect(find.text('122 / 80'), findsOneWidget);
      // Both rows appear in the history list.
      expect(find.text('118 / 76 mmHg'), findsOneWidget);
      expect(find.text('122 / 80 mmHg'), findsOneWidget);
    });
  });

  group('foodVerdict', () {
    FoodCheckResult of(List<String> levels) => FoodCheckResult(
          foodName: 'x',
          levels: [
            for (var i = 0; i < levels.length; i++)
              FoodTopicLevel(
                  topicName: foodCoreTopics[i],
                  level: levels[i],
                  reasoning: 'r'),
          ],
        );

    test('any High wins, whatever else is there', () {
      final v = foodVerdict(of(['High', 'Low', 'Medium', 'Low', 'High']));
      expect(v.level, 'High');
      expect(v.label, 'Watch it');
      expect(v.summary, 'High in 2 of 5 markers');
    });

    test('Medium wins when there is no High', () {
      final v = foodVerdict(of(['Low', 'Medium', 'Low', 'Low', 'Low']));
      expect(v.level, 'Medium');
      expect(v.label, 'Go easy');
      expect(v.summary, 'Medium in 1 of 5 markers');
    });

    test('all Low is the only all-clear', () {
      final v = foodVerdict(of(['Low', 'Low', 'Low', 'Low', 'Low']));
      expect(v.level, 'Low');
      expect(v.label, 'Fine for you');
      expect(v.summary, 'Low across all 5 markers');
    });

    test('an unrecognized level is never counted as an all-clear', () {
      // normalizeFoodLevel passes unknown AI levels through verbatim;
      // the verdict must not read four Lows plus "Critical" as fine.
      final v = foodVerdict(of(['Low', 'Low', 'Low', 'Low', 'Critical']));
      expect(v.label, isNot('Fine for you'));
      expect(v.level, 'Unrated');
      expect(v.summary, 'The check came back without a usable level');
    });
  });

  group('conditions', () {
    test('markersForCondition matches inside what the user typed', () {
      expect(markersForCondition('MCAS'), ['Histamine', 'Inflammation']);
      expect(markersForCondition('Suspected MCAS (2024)'),
          ['Histamine', 'Inflammation']);
      expect(markersForCondition('POTS'), ['Sugar', 'Inflammation']);
      expect(markersForCondition('IBS-D'), ['FODMAP']);
      expect(markersForCondition('Type 2 diabetes'), ['Sugar']);
      // Nothing known: no guess.
      expect(markersForCondition('broken wrist'), isEmpty);
    });

    test('markers are returned in foodCoreTopics order, deduped', () {
      expect(markersForConditions(['MCAS', 'IBS', 'kidney stones']),
          ['Histamine', 'FODMAP', 'Inflammation', 'Oxalate']);
    });

    test('the prompt names the conditions and asks for forYou', () {
      final p = buildFoodPrompt(['spinach'], conditions: ['MCAS', 'POTS']);
      expect(p, contains('MCAS, POTS'));
      expect(p, contains('"forYou"'));
      // Without conditions the native prompt is unchanged.
      expect(buildFoodPrompt(['spinach']), isNot(contains('forYou')));
    });

    test('forYou is parsed, and a food without it still parses', () {
      final raw = jsonEncode({
        'spinach': {
          'Histamine': {'level': 'High', 'reasoning': 'Rich.'},
          'forYou': {
            'MCAS': {'level': 'High', 'reasoning': 'Degranulates mast cells.'},
            'POTS': {'level': 'Low', 'reasoning': 'No volume swing.'},
          },
        },
        'rice': {
          'Sugar': {'level': 'Medium', 'reasoning': 'Fast carbs.'},
        },
      });
      final out = parseFoodAiResponse(raw);
      final spinach = out.firstWhere((r) => r.foodName == 'spinach');
      expect(spinach.conditionVerdicts.length, 2);
      expect(spinach.coveredConditions, {'mcas', 'pots'});
      expect(out.firstWhere((r) => r.foodName == 'rice').conditionVerdicts,
          isEmpty);
    });

    test('condition verdicts survive the persisted round trip', () {
      final result = FoodCheckResult(
        foodName: 'spinach',
        levels: const [
          FoodTopicLevel(
              topicName: 'Histamine', level: 'High', reasoning: 'Rich.'),
        ],
        conditionVerdicts: const [
          FoodConditionVerdict(
              conditionName: 'MCAS', level: 'High', reasoning: 'Mast cells.'),
        ],
      );
      final back =
          decodeFoodEncyclopedia(encodeFoodEncyclopedia({'spinach': result}));
      expect(back['spinach']!.conditionVerdicts.single.conditionName, 'MCAS');
      expect(back['spinach']!.conditionVerdicts.single.level, 'High');
    });

    test('history stored before this layer still decodes', () {
      final legacy = jsonEncode({
        'spinach': {
          'foodName': 'spinach',
          'levels': [
            {'topicName': 'Histamine', 'level': 'High', 'reasoning': 'Rich.'},
          ],
        },
      });
      final back = decodeFoodEncyclopedia(legacy);
      expect(back['spinach']!.levels.single.level, 'High');
      expect(back['spinach']!.conditionVerdicts, isEmpty);
    });

    FoodCheckResult food(
      Map<String, String> markers, {
      Map<String, String> forYou = const {},
    }) =>
        FoodCheckResult(
          foodName: 'x',
          levels: [
            for (final e in markers.entries)
              FoodTopicLevel(
                  topicName: e.key, level: e.value, reasoning: 'r'),
          ],
          conditionVerdicts: [
            for (final e in forYou.entries)
              FoodConditionVerdict(
                  conditionName: e.key, level: e.value, reasoning: 'r'),
          ],
        );

    const allFive = {
      'Histamine': 'High',
      'Sugar': 'Low',
      'FODMAP': 'Low',
      'Inflammation': 'Low',
      'Oxalate': 'Low',
    };

    test('with no conditions the verdict is the plain marker reading', () {
      final v = foodVerdict(food(allFive));
      expect(v.label, 'Watch it');
      expect(v.summary, 'High in 1 of 5 markers');
    });

    test("the AI's condition answer wins and names the condition", () {
      final v = foodVerdict(
        food(allFive, forYou: {'MCAS': 'High', 'POTS': 'Low'}),
        conditions: ['MCAS', 'POTS'],
      );
      expect(v.label, 'Watch it');
      expect(v.summary, 'A problem for your MCAS');
    });

    test('a food clear for every saved condition reads as fine', () {
      final v = foodVerdict(
        food(allFive, forYou: {'MCAS': 'Low', 'POTS': 'Low'}),
        conditions: ['MCAS', 'POTS'],
      );
      expect(v.label, 'Fine for you');
      expect(v.summary, 'Clear for all 2 of your conditions');
    });

    test('a condition answer for someone else is ignored', () {
      // The food was checked under MCAS; the user now has only POTS,
      // so that stale answer must not decide the verdict.
      final v = foodVerdict(
        food(allFive, forYou: {'MCAS': 'High'}),
        conditions: ['POTS'],
      );
      // POTS cares about Sugar and Inflammation, both Low here.
      expect(v.label, 'Fine for you');
    });

    test('without an AI answer only the relevant markers are read', () {
      // High histamine, and the user has only kidney stones: oxalate
      // is what matters for them, and it is Low.
      final v = foodVerdict(food(allFive), conditions: ['kidney stones']);
      expect(v.label, 'Fine for you');
      expect(v.summary, 'Low across the markers that matter for you');
    });

    test('an unknown condition falls back to all five markers', () {
      final v = foodVerdict(food(allFive), conditions: ['broken wrist']);
      expect(v.label, 'Watch it');
      expect(v.summary, 'High in 1 of 5 markers');
    });
  });

  group('FoodToolScreen widget', () {
    testWidgets('AI failure → visible error, no fake results', (tester) async {
      final backend = backendWith(
        MockClient((_) async => http.Response('boom', 500)),
token: 't',
      );
      // R68 repair: inject the in-memory history store (the R48B
      // pattern). The default secure-storage store's channel futures
      // never complete under FakeAsync, which wedged the check and
      // left timers pending at teardown.
      await tester.pumpWidget(MaterialApp(
          home: FoodToolScreen(
              backend: backend, historyStore: _MemFoodStore())));
      await tester.enterText(
          find.byType(TextField), 'spinach, coffee');
      await tester.pump(); // rebuild so the Check button enables
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not load your data'), findsOneWidget);
      // No fabricated result cards.
      expect(find.text('Spinach'), findsNothing);
      expect(find.text('Coffee'), findsNothing);
    });

    testWidgets('AI success renders parsed results', (tester) async {
      final result = {
        'spinach': {
          'Histamine': {'level': 'High', 'reasoning': 'Rich in histamine.'},
          'Sugar': {'level': 'Low', 'reasoning': 'Low sugar.'},
          'FODMAP': {'level': 'Low', 'reasoning': 'Low FODMAP.'},
          'Inflammation': {'level': 'Low', 'reasoning': 'Anti-inflammatory.'},
          'Oxalate': {'level': 'High', 'reasoning': 'High oxalate.'},
        },
      };
      final backend = backendWith(
        MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api/ai/advice');
          return http.Response(jsonEncode({'result': jsonEncode(result)}), 200);
        }),
token: 't',
      );
      await tester.pumpWidget(MaterialApp(
          home: FoodToolScreen(
              backend: backend, historyStore: _MemFoodStore())));
      await tester.enterText(find.byType(TextField), 'spinach');
      await tester.pump(); // rebuild so the Check button enables
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      // Verdict-first card: the one-word answer and the count line
      // lead, and the top result opens with its marker reasoning.
      expect(find.text('Watch it'), findsOneWidget);
      expect(find.text('High in 2 of 5 markers'), // Histamine + Oxalate
          findsOneWidget);
      expect(find.text('Rich in histamine.'), findsOneWidget);
      // The card title and the recent chip both say the food's name.
      expect(find.text('Spinach'), findsWidgets);
      // Recent searches get a chip for this session (below the fold in the
      // test viewport, so offstage must be included).
      expect(find.text('Recently Checked', skipOffstage: false),
          findsOneWidget);
    });
  });

  group('CommunityToolScreen widget', () {
    MockClient communityClient() => MockClient((request) async {
          if (request.url.path == '/api/friends/list') {
            return http.Response(
                jsonEncode({
                  'friends': [
                    {
                      'id': 'f1',
                      'nickname': 'Nudy',
                      'tag': '12345',
                      'status': 'Online',
                      'level': 42
                    },
                    {
                      'id': 'f2',
                      'nickname': 'Javin',
                      'tag': '23456',
                      'status': 'Offline',
                      'level': 60
                    },
                  ]
                }),
                200);
          }
          if (request.url.path == '/api/friends/notifications') {
            return http.Response(
                jsonEncode({
                  'notifications': [
                    {
                      'id': 7,
                      'type': 'friend_request',
                      'message': 'Nudy sent you a friend request',
                      'isRead': false,
                      'createdAt': 'Oct 10',
                      'senderNickname': 'Nudy',
                      'senderTag': '12345'
                    },
                  ]
                }),
                200);
          }
          return http.Response('{}', 404);
        });

    testWidgets('renders friends, leaderboard order, and unread badge',
        (tester) async {
      final backend = backendWith(communityClient(), token: 't');
      await tester.pumpWidget(
          MaterialApp(home: CommunityToolScreen(backend: backend)));
      await tester.pumpAndSettle();
      expect(find.text('Nudy'), findsWidgets);
      expect(find.text('#12345'), findsWidgets);
      expect(find.text('42 pts'), findsWidgets);
      // Round 18b: no presence badge is ever rendered (native never had
      // one; the server has no last-active data). "Online"/"Offline"
      // must not appear anywhere.
      expect(find.text('Online'), findsNothing);
      expect(find.text('Offline'), findsNothing);
      // Leaderboard ranks highest level first.
      expect(find.text('#1'), findsOneWidget);
      // Notification opens in the sheet with the unread message.
      await tester.tap(find.bySemanticsLabel('Notifications'));
      await tester.pumpAndSettle();
      expect(
          find.text('Nudy sent you a friend request'), findsOneWidget);
    });

    testWidgets('empty friends/notifications stay honest', (tester) async {
      final backend = backendWith(
        MockClient((_) async => http.Response('{}', 200)),
token: 't',
      );
      await tester.pumpWidget(
          MaterialApp(home: CommunityToolScreen(backend: backend)));
      await tester.pumpAndSettle();
      expect(
          find.text(
              'No friends added yet. Add friends using their Nickname#ID!'),
          findsOneWidget);
      // R68 repair (R48C supersession): the leaderboard now always
      // includes the user's own row (native parity), so the empty
      // state is the self row alone — the old "No scores yet" copy no
      // longer exists. Honest empty = friends copy above + self row.
      expect(find.text('You'), findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('0 pts'), findsOneWidget);
    });
  });

  // Round 18b: the library is bundled assets; entries filter by the
  // user's conditions. A fake AssetBundle drives the screen in tests.
  group('ResearchToolScreen widget', () {
    _TestBundle bundleWith(List<Map<String, dynamic>> entries) {
      final files = <String, String>{};
      for (var i = 0; i < entries.length; i++) {
        files['assets/research/e$i.json'] = jsonEncode(entries[i]);
      }
      return _TestBundle(files);
    }

    Map<String, dynamic> researchEntryJson({
      required String id,
      required String title,
      required List<String> takeaways,
      required List<String> conditionTags,
      String detail = 'Full detail text here.',
      String sourceUrl = 'https://example.com/source',
    }) =>
        {
          'id': id,
          'title': title,
          'summary': 'Summary of $title.',
          'takeaways': takeaways,
          'detail': detail,
          'sourceName': 'Example Source',
          'sourceUrl': sourceUrl,
          'conditionTags': conditionTags,
        };

    TabsBackend backendWithConditions(List<String> conditions) =>
        backendWith(
          MockClient((_) async => http.Response(
              jsonEncode({
                'profile': {'conditions': jsonEncode(conditions)},
              }),
              200)),
          token: 'tok',
        );

    testWidgets('entries render filtered by condition and expand',
        (tester) async {
      final bundle = bundleWith([
        researchEntryJson(
          id: 'pots-1',
          title: 'POTS overview',
          takeaways: ['Drink more fluids', 'Increase salt intake'],
          conditionTags: ['POTS'],
        ),
        researchEntryJson(
          id: 'mcas-1',
          title: 'MCAS basics',
          takeaways: ['Avoid triggers'],
          conditionTags: ['MCAS'],
        ),
      ]);
      await tester.pumpWidget(MaterialApp(
          home: ResearchToolScreen(
              backend: backendWithConditions(['POTS']), bundle: bundle)));
      await tester.pumpAndSettle();
      // Disclaimer always visible.
      expect(find.textContaining('For educational purposes only'),
          findsOneWidget);
      // Only the POTS entry shows for the POTS condition.
      expect(find.text('POTS overview'), findsOneWidget);
      expect(find.text('MCAS basics'), findsNothing);
      // Reading-list redesign (Dec 2026, option C): the list shows the
      // entry as a hero card; takeaways and detail live on its page.
      expect(find.textContaining('Drink more fluids'), findsNothing);
      await tester.tap(find.text('POTS overview'));
      await tester.pumpAndSettle();
      expect(find.text('Drink more fluids'), findsOneWidget);
      expect(find.text('Full detail text here.'), findsOneWidget);
    });

    testWidgets('no entries for condition → honest empty', (tester) async {
      final bundle = bundleWith([
        researchEntryJson(
          id: 'mcas-1',
          title: 'MCAS basics',
          takeaways: ['Avoid triggers'],
          conditionTags: ['MCAS'],
        ),
      ]);
      await tester.pumpWidget(MaterialApp(
          home: ResearchToolScreen(
              backend: backendWithConditions(['POTS']), bundle: bundle)));
      await tester.pumpAndSettle();
      expect(find.text('Nothing here yet'), findsOneWidget);
      expect(find.text('MCAS basics'), findsNothing);
    });

    testWidgets('saved conditions filter the bundled library during failed network', (tester) async {
      final disk = <String,String>{};
      final snapshot = OfflineSyncSnapshot.testInstance()..debugSetStore(
        read:(key) async => disk[key],
        write:(key,value) async { disk[key]=value; },
      );
      await snapshot.warmFromDisk(currentEmail:'reader@example.invalid');
      await snapshot.savePull({'profile':{'conditions':jsonEncode(['POTS'])}},owner:'reader@example.invalid');
      final bundle = bundleWith([
        researchEntryJson(id:'pots-1', title:'POTS overview',takeaways:[],conditionTags:['POTS']),
        researchEntryJson(id:'mcas-1', title:'MCAS basics',takeaways:[],conditionTags:['MCAS']),
      ]);
      final gate=Completer<http.Response>();
      final backend=TabsBackend(
        client: MockClient((_) => gate.future),
        sessionStore: FakeSessionStore()..token='tok'..email='reader@example.invalid',
      );
      await tester.pumpWidget(MaterialApp(home: ResearchToolScreen(
        backend:backend,bundle:bundle,snapshot:snapshot)));
      for(var i=0;i<10;i++) { await tester.pump(const Duration(milliseconds:100)); }
      expect(find.text('POTS overview'),findsOneWidget);
      expect(find.text('MCAS basics'),findsNothing);
      gate.complete(http.Response('unavailable',503));
      await tester.pumpAndSettle();
      expect(find.text('POTS overview'),findsOneWidget);
      expect(find.text('No conditions saved yet'),findsNothing);
    });

    testWidgets('no conditions → prompt to add them', (tester) async {
      final bundle = bundleWith([]);
      await tester.pumpWidget(MaterialApp(
          home: ResearchToolScreen(
              backend: backendWithConditions([]), bundle: bundle)));
      await tester.pumpAndSettle();
      expect(find.text('No conditions saved yet'), findsOneWidget);
    });
  });
}

/// In-memory [FoodHistoryStore] — the R48B pattern: IO completes
/// instantly, so no secure-storage channel future can wedge a test.
class _MemFoodStore implements FoodHistoryStore {
  String? value;

  @override
  Future<String?> loadEncyclopediaJson() async => value;

  @override
  Future<void> saveEncyclopediaJson(String json) async {
    value = json;
  }

  // VC 100110 combine fix: the interface gained this method on
  // the onboarding-no-seeds branch (with a default in the abstract
  // class, which `implements` does not inherit). The fake takes
  // the documented default: no owner enforcement in memory.
  @override
  Future<bool> clearIfOwnerMismatch(String? email) async => false;
}

/// In-memory AssetBundle for Research widget tests.
class _TestBundle extends AssetBundle {
  _TestBundle(this.strings);

  final Map<String, String> strings;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      // Serve a real binary manifest — the format production bundles
      // ship. (AssetManifest.json does not exist in a built app; the
      // old fake served one, which hid the empty-library bug.)
      final manifest = <String, Object?>{
        for (final k in strings.keys)
          if (k.startsWith('assets/'))
            k: <Map<String, Object?>>[
              <String, Object?>{'asset': k},
            ],
      };
      return const StandardMessageCodec().encodeMessage(manifest)!;
    }
    throw UnsupportedError('not needed');
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final s = strings[key];
    if (s == null) throw FlutterError('asset not found: $key');
    return s;
  }
}
