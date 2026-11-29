import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/correlation_copy.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/daily_score_circle.dart';
import 'package:tabs_lab/src/features/home/today_summary_card.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';

import 'test_helpers.dart';

/// Regression tests for the UXPeak scorecard fixes package
/// (Nov 29, 2026) — items 1, 3, 4, 5, 6 (formatter half) and the
/// Today Summary half of item 2. Every user-visible string here
/// is Juno's ruled text (JUNO-COPY.md), byte-exact.

// ── History harness (the history_search_clear_test pattern) ─────

const _categories = <Map<String, dynamic>>[
  {
    'id': 3,
    'name': 'Symptoms',
    'icon': 'circle',
    'colorHex': '#4ECDC4',
    'isDefault': true,
    'sortOrder': 1,
  },
  {
    'id': 7,
    'name': 'Medications',
    'icon': 'circle',
    'colorHex': '#A78BFA',
    'isDefault': true,
    'sortOrder': 2,
  },
  {
    'id': 9,
    'name': 'Mood',
    'icon': 'circle',
    'colorHex': '#F6BD60',
    'isDefault': true,
    'sortOrder': 3,
  },
];

int _todayAt(int hour) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, hour).millisecondsSinceEpoch;
}

int _yesterdayAt(int hour) => _todayAt(hour) - 24 * 60 * 60 * 1000;

/// Four entries: two today (Symptoms + Medications), two
/// yesterday (Symptoms + Medications). The Medications entries'
/// bodies contain neither their category name nor their chip
/// labels, so the widened-match tests isolate each match channel.
List<Map<String, dynamic>> _entries() => [
      {
        'id': 1,
        'categoryId': 3,
        'body': 'Brain fog all morning',
        'chips': '["Headache"]',
        'manualText': '',
        'timestamp': _todayAt(9),
      },
      {
        'id': 2,
        'categoryId': 7,
        'body': 'Took my dose',
        'chips': '["Vitamin D"]',
        'manualText': '',
        'timestamp': _todayAt(10),
      },
      {
        'id': 3,
        'categoryId': 3,
        'body': 'Evening walk',
        'chips': '[]',
        'manualText': '',
        'timestamp': _yesterdayAt(18),
      },
      {
        'id': 4,
        'categoryId': 7,
        'body': 'Refilled the bottle',
        'chips': '["Vitamin D"]',
        'manualText': '',
        'timestamp': _yesterdayAt(8),
      },
    ];

class _FakeServer {
  final List<Map<String, dynamic>> entries;

  _FakeServer(this.entries);

  TabsBackend backend() {
    final store = FakeSessionStore()..token = 'test-token';
    final client = MockClient((request) async {
      if (request.url.path == '/api/sync/pull') {
        return http.Response(
          jsonEncode({
            'entries': entries,
            'categories': _categories,
            'profile': <String, dynamic>{},
            'isUnlimited': true,
            'isAdmin': false,
          }),
          200,
        );
      }
      if (request.url.path == '/api/sync/entries' &&
          request.method == 'POST') {
        return http.Response('{"ok":true}', 200);
      }
      return http.Response('not found', 404);
    });
    return TabsBackend(client: client, sessionStore: store);
  }
}

LogEntryOutbox _freshOutbox() {
  final disk = <String, String>{};
  final outbox = LogEntryOutbox.instance;
  outbox.debugReset();
  outbox.debugSetStore(
    read: (key) async => disk[key],
    write: (key, value) async => disk[key] = value,
    delete: (key) async => disk.remove(key),
  );
  return outbox;
}

Future<void> _pumpHistory(
  WidgetTester tester,
  List<Map<String, dynamic>> entries,
) async {
  final server = _FakeServer(entries);
  await tester.pumpWidget(
    MaterialApp(
      home: HistoryScreen(backend: server.backend(), outbox: _freshOutbox()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => TabsBackend.debugResetSharedCaches());

  group('Item 1 — History count line + split empty states', () {
    testWidgets('count line shows the full total, then tracks '
        'search and filters live', (tester) async {
      await _pumpHistory(tester, _entries());
      expect(find.text('4 entries'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'fog');
      await tester.pumpAndSettle();
      expect(find.text('1 entry'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(find.text('4 entries'), findsOneWidget);

      // Category filter narrows the line too.
      await tester.tap(find.text('Symptoms · 2'));
      await tester.pumpAndSettle();
      expect(find.text('2 entries'), findsOneWidget);
    });

    testWidgets('zero matches: no-matches state, count line still '
        'renders, no-entries state absent', (tester) async {
      await _pumpHistory(tester, _entries());
      await tester.enterText(find.byType(TextField), 'zzzz');
      await tester.pumpAndSettle();
      expect(find.text('0 entries'), findsOneWidget);
      expect(
        find.text('No entries match your search or filters'),
        findsOneWidget,
      );
      expect(find.text('No entries yet'), findsNothing);
    });

    testWidgets('genuinely empty: no-entries state + 0 entries line',
        (tester) async {
      await _pumpHistory(tester, const []);
      expect(find.text('No entries yet'), findsOneWidget);
      expect(find.text('0 entries'), findsOneWidget);
      expect(
        find.text('No entries match your search or filters'),
        findsNothing,
      );
    });
  });

  group('Item 5 — History filter chip counts', () {
    testWidgets('every chip carries its count from the full entry '
        'list, zero counts render, counts do not move with search',
        (tester) async {
      await _pumpHistory(tester, _entries());
      expect(find.text('TODAY · 2'), findsOneWidget);
      expect(find.text('ALL · 4'), findsOneWidget);
      expect(find.text('Symptoms · 2'), findsOneWidget);
      expect(find.text('Medications · 2'), findsOneWidget);
      expect(find.text('Mood · 0'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'fog');
      await tester.pumpAndSettle();
      // The live count line moved; the chip counts did not.
      expect(find.text('1 entry'), findsOneWidget);
      expect(find.text('TODAY · 2'), findsOneWidget);
      expect(find.text('ALL · 4'), findsOneWidget);
      expect(find.text('Symptoms · 2'), findsOneWidget);
      expect(find.text('Mood · 0'), findsOneWidget);
    });
  });

  group('Item 4 — History search widening', () {
    testWidgets('hint names what can be searched (Juno ruling)',
        (tester) async {
      await _pumpHistory(tester, _entries());
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.decoration?.hintText, 'Search symptoms, meds, notes…');
    });

    testWidgets('a chip-only term now matches', (tester) async {
      await _pumpHistory(tester, _entries());
      // 'vitamin' appears ONLY in the entries' chip labels —
      // neither body nor category name contains it.
      await tester.enterText(find.byType(TextField), 'vitamin');
      await tester.pumpAndSettle();
      expect(find.text('Took my dose'), findsOneWidget);
      expect(find.text('Refilled the bottle'), findsOneWidget);
      expect(find.text('Brain fog all morning'), findsNothing);
      expect(find.text('2 entries'), findsOneWidget);
    });

    testWidgets('a category-name term now matches', (tester) async {
      await _pumpHistory(tester, _entries());
      // 'medications' appears ONLY as the category name.
      await tester.enterText(find.byType(TextField), 'medications');
      await tester.pumpAndSettle();
      expect(find.text('Took my dose'), findsOneWidget);
      expect(find.text('Refilled the bottle'), findsOneWidget);
      expect(find.text('Evening walk'), findsNothing);
    });

    testWidgets('body match still works and matching is '
        'case-insensitive', (tester) async {
      await _pumpHistory(tester, _entries());
      await tester.enterText(find.byType(TextField), 'BRAIN FOG');
      await tester.pumpAndSettle();
      expect(find.text('Brain fog all morning'), findsOneWidget);
      expect(find.text('1 entry'), findsOneWidget);
    });
  });

  group('Item 3 — Blood Pressure average line (Juno §3a–3d)', () {
    final now = DateTime(2026, 11, 29, 12).millisecondsSinceEpoch;
    const day = 24 * 60 * 60 * 1000;

    BpUiRecord rec(int sys, int dia, int ageDays) => BpUiRecord(
          record: BpRecord(
            systolic: sys,
            diastolic: dia,
            timeEpochMs: now - ageDays * day,
          ),
          source: BpSource.manual,
        );

    test('N ≥ 2: averages the in-window subset only, rounded', () {
      final line = bpAverageLine(
        [
          rec(200, 120, 40), // old manual reading: excluded
          rec(120, 80, 1),
          rec(118, 76, 2),
          rec(122, 82, 3),
        ],
        now,
      );
      expect(line, 'Average 120 / 79 mmHg · last 30 days · 3 readings');
    });

    test('a reading exactly at the 30-day cutoff is included', () {
      final line = bpAverageLine([rec(120, 80, 30), rec(118, 76, 1)], now);
      expect(line, 'Average 119 / 78 mmHg · last 30 days · 2 readings');
    });

    test('N = 1: single-reading form, never the word average', () {
      final line = bpAverageLine([rec(200, 120, 40), rec(130, 85, 1)], now);
      expect(line, 'Single reading: 130 / 85 mmHg · last 30 days');
      expect(line!.toLowerCase().contains('average'), isFalse);
    });

    test('N = 0: line absent (empty list, or only old readings)', () {
      expect(bpAverageLine(const [], now), isNull);
      expect(bpAverageLine([rec(130, 85, 31), rec(128, 84, 90)], now),
          isNull);
    });
  });

  group('Item 6 — median in the comparison sentence (Juno §6a)', () {
    test('both medians render inline — Juno\'s worked example', () {
      expect(
        correlationComparisonSentence(
          groupALabel: 'nights under 6 hours of sleep',
          groupAN: 12,
          groupAMean: 62.2,
          groupAMedian: 60,
          groupBLabel: 'nights with 6 or more hours of sleep',
          groupBN: 20,
          groupBMean: 63.6,
          groupBMedian: 63,
        ),
        'On nights under 6 hours of sleep (12 days), your Daily Score '
        'averaged 62 · middle score 60. On nights with 6 or more hours '
        'of sleep (20 days), it averaged 64 · middle score 63.',
      );
    });

    test('a null median omits only that group\'s segment', () {
      expect(
        correlationComparisonSentence(
          groupALabel: 'a',
          groupAN: 5,
          groupAMean: 70,
          groupBLabel: 'b',
          groupBN: 6,
          groupBMean: 80,
          groupBMedian: 81,
        ),
        'On a (5 days), your Daily Score averaged 70. On b (6 days), '
        'it averaged 80 · middle score 81.',
      );
    });

    test('no medians: the pre-fix shape, byte-for-byte', () {
      expect(
        correlationComparisonSentence(
          groupALabel: 'a',
          groupAN: 5,
          groupAMean: 70,
          groupBLabel: 'b',
          groupBN: 6,
          groupBMean: 80,
        ),
        'On a (5 days), your Daily Score averaged 70. On b (6 days), '
        'it averaged 80.',
      );
    });
  });

  group('Item 2 — Daily Score on the Today Summary card face', () {
    Future<SemanticsHandle> pumpCard(
      WidgetTester tester, {
      int? score,
      bool pending = false,
      VoidCallback? onTap,
    }) async {
      // The semantics finders below need the semantics tree
      // built (the daily_score_refresh_test precedent). The
      // caller disposes the returned handle at the end of the
      // test body — addTearDown runs after the framework's
      // handle verification and fails the test.
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TodaySummaryCard(
              dailyScore: score,
              dailyScorePending: pending,
              onDailyScoreTap: onTap,
            ),
          ),
        ),
      );
      await tester.pump();
      // A second frame so the semantics tree is compiled before
      // the bySemanticsLabel finders run (under parallel-suite
      // load a single frame proved not to be enough).
      await tester.pump();
      return semantics;
    }

    testWidgets('score face renders on the card at 72dp with the '
        'label, band chip, and band semantics; tap fires', (tester) async {
      var tapped = false;
      final semantics =
          await pumpCard(tester, score: 78, onTap: () => tapped = true);
      final face = find.descendant(
        of: find.byType(TodaySummaryCard),
        matching: find.byType(DailyScoreFace),
      );
      expect(face, findsOneWidget);
      expect(tester.getSize(face), const Size(72, 72));
      expect(find.text('Daily Score'), findsOneWidget);
      expect(find.text('Good'), findsOneWidget); // 78 → Good band
      // Start-anchored: the face's painted number merges into
      // the same semantics node after the label (house pattern,
      // see daily_score_r70_test).
      expect(
        find.bySemanticsLabel(RegExp(r'^Daily Score 78, Good')),
        findsOneWidget,
      );
      await tester.tap(face);
      expect(tapped, isTrue);
      semantics.dispose();
    });

    testWidgets('pending state carries the band\'s waiting semantics',
        (tester) async {
      final semantics =
          await pumpCard(tester, pending: true, onTap: () {});
      expect(find.byType(DailyScoreFace), findsOneWidget);
      expect(
        find.bySemanticsLabel(
            RegExp(r"^Daily Score, waiting for today's health data")),
        findsOneWidget,
      );
      expect(find.text('Waiting'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('standalone mount (no score seams) renders no face',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TodaySummaryCard())),
      );
      await tester.pump();
      expect(find.byType(DailyScoreFace), findsNothing);
    });
  });
}
