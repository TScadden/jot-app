import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';

/// Labs total count (build-labs-total-count, ACCEPTANCE §3/§8):
/// one lab test = one stored result row; the header total is the
/// sum of the per-report counts the list already carries.
LabReportSummary _summary(String id, int resultCount, {String? drawDate}) =>
    LabReportSummary(
      id: id,
      drawDate: drawDate,
      reportedDate: null,
      orderingClinician: null,
      source: 'labcorp_pdf',
      panelCount: 1,
      resultCount: resultCount,
      flaggedCount: 0,
      panelNames: const ['Canary Panel'],
      includeInReports: true,
      includeInFriendSharing: true,
    );

void main() {
  group('labTotalResultCount (ACCEPTANCE §3 counting rule)', () {
    test('golden shape: 108-result report + 23-result panel = 131', () {
      final reports = [
        _summary('golden', 108, drawDate: '2026-02-04'),
        _summary('pneumo', 23, drawDate: '2026-11-19'),
      ];
      expect(labTotalResultCount(reports), 131);
    });

    test('founder anchor shape: his 8 reports sum to 279', () {
      const counts = [5, 48, 75, 11, 51, 23, 43, 23];
      final reports = [
        for (var i = 0; i < counts.length; i++)
          _summary('r$i', counts[i], drawDate: '2026-01-0${i + 1}'),
      ];
      expect(labTotalResultCount(reports), 279);
    });

    test('empty list totals 0', () {
      expect(labTotalResultCount(const []), 0);
    });

    test('zero-count summaries total 0 (defensive; server stores >= 1)',
        () {
      final reports = [_summary('a', 0), _summary('b', 0)];
      expect(labTotalResultCount(reports), 0);
    });

    test('single report totals its own count', () {
      expect(labTotalResultCount([_summary('only', 42)]), 42);
    });
  });

  group('Labs header total line (JUNO-STRING-PASS, Dec 7, 2026)', () {
    Future<void> pumpLabs(WidgetTester tester, List<LabReportSummary> reports) async {
      await tester.pumpWidget(
          MaterialApp(home: LabsScreen(api: _FakeLabsApi(reports))));
      await tester.pumpAndSettle();
    }

    testWidgets('anchor shape: 8 reports show "279 results on file"',
        (tester) async {
      const counts = [5, 48, 75, 11, 51, 23, 43, 23];
      final reports = [
        for (var i = 0; i < counts.length; i++)
          _summary('r$i', counts[i], drawDate: '2026-01-0${i + 1}'),
      ];
      await pumpLabs(tester, reports);

      expect(find.text(LabsCopy.reportsOnFile(8)), findsOneWidget);
      expect(find.text(LabsCopy.totalResultsOnFile(279)), findsOneWidget);
      expect(find.text('279 results on file'), findsOneWidget);
    });

    testWidgets('total line renders when no report carries a draw date',
        (tester) async {
      await pumpLabs(tester, [_summary('a', 23), _summary('b', 11)]);

      expect(find.text('34 results on file'), findsOneWidget);
    });

    testWidgets('singular: one report of one result reads "1 result on file"',
        (tester) async {
      await pumpLabs(tester, [_summary('only', 1, drawDate: '2026-02-04')]);

      expect(find.text('1 result on file'), findsOneWidget);
    });

    testWidgets('empty state shows no total line', (tester) async {
      await pumpLabs(tester, const []);

      expect(find.text(LabsCopy.emptyTitle), findsOneWidget);
      expect(find.text(LabsCopy.totalResultsOnFile(0)), findsNothing);
    });
  });
}

class _FakeLabsApi extends LabsApi {
  // This fixture supplies live DTOs, not an authenticated device
  // storage session. Explicitly model a cache miss; the separate Labs
  // offline suite exercises the real owner-bound cache.
  @override
  Future<List<LabReportSummary>?> lastKnownReports() async => null;

  @override
  Future<LabReportDetail?> lastKnownReport(String id) async => null;

  @override
  Future<LabTrend?> lastKnownTrend(String id) async => null;

  final List<LabReportSummary> reports;
  _FakeLabsApi(this.reports);

  @override
  Future<List<LabReportSummary>> listReports() async => List.of(reports);
}
