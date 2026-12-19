import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/tools/coach_chat_design.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';

Map<String, Object?> row({
  String source = 'logs',
  String status = 'available',
  Object? count = 0,
  String start = '2026-12-13',
  String end = '2026-12-19',
}) => {
  'source': source, 'status': status, 'recordCount': count,
  'startDate': start, 'endDate': end, 'dateBasis': 'utc',
  'truncated': false, 'coverage': 'synced_records_only',
};

void main() {
  test('validated evidence distinguishes zero from an unavailable source', () {
    final result = CoachEvidence.parse([
      row(status: 'empty'),
      row(source: 'daily_scores', status: 'unavailable', count: null),
      row(source: 'untrusted'),
    ]);
    expect(result.map((e) => e.summary), ['No synced records', 'Source unavailable']);
    expect(CoachEvidence.parse([row(start:'2026-02-31'), row(count:-1)]), isEmpty);
    expect(CoachEvidence.parse(null), isEmpty);
  });

  test('evidence round trips safe metadata for distinct local windows', () {
    final thisWeek = row(count: 4)
      ..addAll({'dateBasis': 'local', 'coveredDays': 3, 'requestedDays': 7,
        'latestRecordDate': '2026-12-18', 'ignoreText': 'not provenance'});
    final priorWeek = row(start: '2026-12-06', end: '2026-12-12', count: 3);
    final items = CoachEvidence.parse([thisWeek, priorWeek]);
    expect(items, hasLength(2));
    expect(items.first.coverageSummary, '3 of 7 days have synced records');
    expect(items.first.toJson().containsKey('ignoreText'), isFalse);
    expect(CoachEvidence.parse(items.map((e) => e.toJson()).toList()).first.dateBasis, 'local');
  });

  test('daily check-ins never imply Calendar', () {
    expect(banditExplicitCalendarRequest('Set up a daily check-in'), isFalse);
    expect(banditExplicitCalendarRequest('Add it to my Google Calendar'), isTrue);
    expect(banditTabsFirstPolicy, contains('PROPOSE_REMINDER'));
  });

  testWidgets('Bandit suggests an in-Tabs check-in reminder', (t) async {
    final drafts = <String>[];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BanditWelcome(onDraft: drafts.add, onVisitPrep: () {}),
        ),
      ),
    ));
    expect(find.byType(CoachMascotFigure), findsOneWidget);
    await t.tap(find.text('What should I log?'));
    expect(drafts.single, contains('save anything yet'));
    await t.tap(find.text('Set a daily check-in reminder'));
    expect(drafts.last, contains('inside Tabs'));
    expect(drafts.last, isNot(contains('Calendar')));
    await t.tap(find.text('How did my week compare?'));
    expect(drafts.last, contains('previous 7 days'));
  });

  testWidgets('source card displays date and honest device-data bounds', (t) async {
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: BanditSourceCard(
        evidence: CoachEvidence.parse([row(count: 5)]).single,
      )),
    ));
    await t.tap(find.text('Source: Log entries · 5 synced records'));
    await t.pumpAndSettle();
    expect(find.text('2026-12-13 to 2026-12-19 (UTC)'), findsOneWidget);
    expect(find.textContaining('only sees synced records'), findsOneWidget);
  });
}
