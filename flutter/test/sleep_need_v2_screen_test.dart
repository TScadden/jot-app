import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_queries.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/sleep_screen.dart';

import 'test_helpers.dart';

/// Sleep Need v2 — the Sleep screen section (ACCEPTANCE N3 +
/// the founder one-number decision): ONE headline number,
/// tonight's target; the baseline only in the detail block with
/// its range; the word "need" never labels a target figure.

String _key(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _ago(int n) => _key(DateTime.now().subtract(Duration(days: n)));

class _NeedHc extends HealthConnectService {
  _NeedHc({required this.history, required this.perDay, this.sessions = const []});

  /// Full sleep history the range read serves (date → minutes).
  final Map<String, int> history;

  /// Per-day minutes the per-day reads serve.
  final Map<String, int> perDay;

  /// Raw sessions the session read serves (nap classification).
  final List<({int startMs, int endMs, int asleepMinutes})> sessions;

  @override
  Future<bool> isConnected() async => true;

  @override
  Future<int?> readSleepMinutes(String dateStr) async => perDay[dateStr];

  @override
  Future<SleepStages?> readSleepStages(String dateStr) async => null;

  @override
  Future<List<({String date, int mins, int deep})>> readSleepHistory(
      int days) async {
    final dates = history.keys.toList()..sort();
    return [
      for (final d in dates) (date: d, mins: history[d]!, deep: 60),
    ];
  }

  @override
  Future<List<({int startMs, int endMs, int asleepMinutes})>>
      readSleepSessions(int days) async => sessions;
}

TabsBackend _backend() {
  final store = FakeSessionStore()..token = 'tok';
  return TabsBackend(
    client: MockClient(
        (_) async => http.Response(jsonEncode({'profile': {}}), 200)),
    sessionStore: store,
  );
}

class _MemStore {
  final Map<String, String> values = {};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  Future<void> pumpNeed(
    WidgetTester tester, {
    required Map<String, int> history,
    required Map<String, int> perDay,
    List<({int startMs, int endMs, int asleepMinutes})> sessions = const [],
  }) async {
    tester.view.physicalSize = const Size(1080, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final mem = _MemStore();
    final store = HealthHistoryStore.testInstance();
    store.debugSetStore(read: mem.read, write: mem.write, delete: mem.delete);
    store.debugReset();
    final hc = _NeedHc(history: history, perDay: perDay, sessions: sessions);
    await tester.pumpWidget(MaterialApp(
      home: SleepScreen(
        backend: _backend(),
        healthConnect: hc,
        historyQueries: HealthHistoryQueries(hc: hc, store: store),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// 27 nights at 8h + last night 7h: baseline 8h0m, one hour of
  /// slow debt, tonight's target 8h15m at display rounding.
  Map<String, int> baseHistory() => <String, int>{
        for (var i = 28; i >= 2; i--) _ago(i): 480,
        _ago(1): 420,
      };

  testWidgets('v2 section: one headline number (tonight\'s '
      'target), baseline in the detail block with its range',
      (tester) async {
    final history = baseHistory();
    final perDay = <String, int>{
      for (var i = 13; i >= 2; i--) _ago(i): 480,
      _ago(1): 420,
    };
    await pumpNeed(tester, history: history, perDay: perDay);

    // Sleep redesign (Dec 19, 2026), option A: THE headline is
    // tonight's target, on the TONIGHT tile (SPEC §8.5 — one
    // number); the ruled long copy moved, byte-exact, into the
    // "How Tabs figures these numbers" sheet.
    expect(find.text('TONIGHT'), findsOneWidget);
    expect(find.text('8h15m'), findsOneWidget);
    expect(find.text('target'), findsOneWidget);
    // R70's second/third need figures stay gone.
    expect(find.text('That night\'s need'), findsNothing);
    expect(find.text('Tonight\'s need'), findsNothing);
    // Last night's actual sleep (not a need figure) leads the hero,
    // against that night's target.
    expect(find.text('LAST NIGHT'), findsOneWidget);
    expect(find.text('7h0m'), findsWidgets);
    expect(find.text('-1h0m vs target'), findsOneWidget);
    // Debt: the slow ledger, on its tile.
    expect(find.text('SLEEP DEBT'), findsOneWidget);
    expect(find.text('1h0m'), findsOneWidget);
    // Week chart in target language; per-row status words are gone.
    expect(find.text('each night\'s target'), findsOneWidget);
    expect(find.text('Below target'), findsNothing);
    expect(find.text('Below need'), findsNothing);
    // The long copy is off the screen until the sheet opens.
    const model = 'Sleep debt is a model, not a measurement. It tracks '
        'the pattern of your short nights, not a substance in your body.';
    expect(find.text(model), findsNothing);
    await tester.tap(find.byKey(const Key('sleep_info_row')));
    await tester.pumpAndSettle();
    expect(find.text(model), findsOneWidget);
    // Detail: the baseline, with its range, 15-min rounded,
    // provisional tag, and the v2 inferred-not-measured footnote.
    expect(
      find.text('Your estimated sleep need: 8h0m '
          '(likely between 7h0m and 9h0m)'),
      findsOneWidget,
    );
    expect(
      find.text('Still learning — this estimate gets firmer as '
          'Tabs sees more of your nights.'),
      findsOneWidget,
    );
    expect(
      find.text('Sleep need can\'t be measured directly — by Tabs '
          'or by any wearable. Tabs estimates it from your sleep '
          'patterns over time, including nights when nothing wakes you.'),
      findsOneWidget,
    );
    expect(
      find.text('If you still feel unrefreshed after two weeks of '
          'meeting your target, or you snore loudly or stop breathing '
          'in your sleep, talk to a clinician. No app can rule out a '
          'sleep disorder.'),
      findsOneWidget,
    );
  });

  testWidgets('N3 scan: no rendered text labels a target figure '
      'with the word "need"', (tester) async {
    final history = baseHistory();
    await pumpNeed(tester, history: history, perDay: history);
    // Scan the screen AND the explanation sheet (Sleep redesign,
    // Dec 19, 2026: the long copy lives there now).
    await tester.tap(find.byKey(const Key('sleep_info_row')));
    await tester.pumpAndSettle();
    // Every rendered Text containing "need" (any case) must be
    // one of the ruled baseline/feature strings — never a label
    // on tonight's target or a per-night target.
    const allowed = {
      'Sleep need',
      'Still learning — this estimate gets firmer as Tabs sees more of your nights.',
    };
    for (final e in find.byType(Text).evaluate()) {
      final data = (e.widget as Text).data ?? '';
      if (!data.toLowerCase().contains('need')) continue;
      final ok = allowed.contains(data) ||
          data.startsWith('Your estimated sleep need:') ||
          data.startsWith('Sleep need can\'t be measured') ||
          data.startsWith('Feeling fine on short sleep isn\'t proof you need less');
      expect(ok, isTrue, reason: 'unruled "need" text rendered: "$data"');
      expect(data.contains('target') && data.contains('need'), isFalse,
          reason: 'a target figure labeled with "need": "$data"');
    }
  });

  testWidgets('late nap: banner renders by tonight\'s target '
      'and the credit stands in the number', (tester) async {
    final now = DateTime.now();
    final napStart = DateTime(now.year, now.month, now.day, 15, 0);
    final napEnd = DateTime(now.year, now.month, now.day, 17, 30);
    final sessions = <({int startMs, int endMs, int asleepMinutes})>[
      (
        startMs: napStart.millisecondsSinceEpoch,
        endMs: napEnd.millisecondsSinceEpoch,
        asleepMinutes: 60,
      ),
    ];
    final history = baseHistory();
    await pumpNeed(tester, history: history, perDay: history, sessions: sessions);
    expect(
      find.text('That late nap may make it harder to fall asleep tonight.'),
      findsOneWidget,
    );
    // 8h15m of target minus the full 60-min nap credit = 7h15m:
    // the banner never reduces the credit.
    expect(
      find.descendant(
        of: find.byKey(const Key('sleep_tonight_tile')),
        matching: find.text('7h15m'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('insufficient data: honest still-learning state, '
      'no invented number', (tester) async {
    final history = <String, int>{
      _ago(3): 480,
      _ago(2): 470,
      _ago(1): 460,
    };
    await pumpNeed(tester, history: history, perDay: history);
    expect(find.text('TONIGHT'), findsOneWidget);
    // Juno build addendum §4: the v2 cold-state copy, verbatim
    // (14 nights, and the figure that comes is the target).
    expect(
      find.text('Still learning your pattern. Your sleep target will '
          'show here once at least 14 nights are recorded.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('sleep_tonight_tile')), findsNothing);
    expect(find.byKey(const Key('sleep_debt_tile')), findsNothing);
  });

  group('classifyNapSessions', () {
    int ms(DateTime d) => d.millisecondsSinceEpoch;
    final today = DateTime.now();
    DateTime at(int h, [int m = 0]) =>
        DateTime(today.year, today.month, today.day, h, m);

    test('window bounds: start in [10:00, 19:00) counts', () {
      final r = classifyNapSessions([
        (startMs: ms(at(9, 59)), endMs: ms(at(11)), asleepMinutes: 60),
        (startMs: ms(at(10)), endMs: ms(at(11)), asleepMinutes: 45),
        (startMs: ms(at(18, 59)), endMs: ms(at(20)), asleepMinutes: 30),
        (startMs: ms(at(19)), endMs: ms(at(20)), asleepMinutes: 30),
        (startMs: ms(at(23)), endMs: ms(at(23, 30)), asleepMinutes: 30),
      ]);
      expect(r.napMinutesByDate[_key(today)], 45 + 30);
    });

    test('late flag: a nap ending at or after 17:00', () {
      final early = classifyNapSessions([
        (startMs: ms(at(13)), endMs: ms(at(16, 59)), asleepMinutes: 60),
      ]);
      expect(early.lateNapDates, isEmpty);
      final late = classifyNapSessions([
        (startMs: ms(at(15)), endMs: ms(at(17)), asleepMinutes: 60),
      ]);
      expect(late.lateNapDates, {_key(today)});
    });

    test('zero-asleep sessions carry no nap (founder zero rule)',
        () {
      final r = classifyNapSessions([
        (startMs: ms(at(14)), endMs: ms(at(18)), asleepMinutes: 0),
      ]);
      expect(r.napMinutesByDate, isEmpty);
      expect(r.lateNapDates, isEmpty);
    });
  });
}
