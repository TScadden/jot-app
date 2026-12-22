import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';

LabReportSummary _report(String id, bool reports, bool friends) =>
    LabReportSummary(
      id: id,
      drawDate: '2026-02-04',
      reportedDate: '2026-02-12',
      orderingClinician: 'Canary Clinician',
      source: 'labcorp_pdf',
      panelCount: 1,
      resultCount: 2,
      flaggedCount: 1,
      panelNames: const ['Canary Panel'],
      includeInReports: reports,
      includeInFriendSharing: friends,
    );

class FakeLabsApi extends LabsApi {
  // This fixture supplies live DTOs, not an authenticated device
  // storage session. Explicitly model a cache miss; the separate Labs
  // offline suite exercises the real owner-bound cache.
  @override
  Future<List<LabReportSummary>?> lastKnownReports() async => null;

  @override
  Future<LabReportDetail?> lastKnownReport(String id) async => null;

  @override
  Future<LabTrend?> lastKnownTrend(String id) async => null;

  List<LabReportSummary> reports;
  final calls = <(String, bool)>[];
  int listCalls = 0;
  bool failBulk = false;

  FakeLabsApi(this.reports);

  @override
  Future<List<LabReportSummary>> listReports() async {
    listCalls++;
    return List.of(reports);
  }

  @override
  Future<int> setAllIncludeInReports(bool enabled) async {
    calls.add(('reports', enabled));
    if (failBulk) throw const LabsApiException('SERVER');
    reports = [
      for (final report in reports)
        _report(report.id, enabled, report.includeInFriendSharing),
    ];
    return reports.length;
  }

  @override
  Future<int> setAllIncludeInFriendSharing(bool enabled) async {
    calls.add(('friends', enabled));
    if (failBulk) throw const LabsApiException('SERVER');
    reports = [
      for (final report in reports)
        _report(report.id, report.includeInReports, enabled),
    ];
    return reports.length;
  }
}

Future<void> _pumpLabs(WidgetTester tester, FakeLabsApi api) async {
  await tester.pumpWidget(MaterialApp(home: LabsScreen(api: api)));
  await tester.pumpAndSettle();
}

Future<void> _tapSwitch(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  final reportsSwitch = find.byKey(const ValueKey('labs_master_reports_switch'));
  final friendsSwitch = find.byKey(const ValueKey('labs_master_friends_switch'));

  testWidgets('S5: all-on shows both master switches on and the helper',
      (tester) async {
    final api = FakeLabsApi([_report('1', true, true), _report('2', true, true)]);
    await _pumpLabs(tester, api);

    expect(find.text(LabsCopy.sharingAllSection), findsOneWidget);
    expect(find.text(LabsCopy.sharingAllInReports), findsOneWidget);
    expect(find.text(LabsCopy.sharingAllInFriendSharing), findsOneWidget);
    expect(find.text(LabsCopy.sharingAllHelper), findsOneWidget);
    expect(tester.widget<Switch>(reportsSwitch).value, isTrue);
    expect(tester.widget<Switch>(friendsSwitch).value, isTrue);
    expect(find.text(LabsCopy.masterMixedNote), findsNothing);
  });

  testWidgets('S5: all-off shows both master switches off', (tester) async {
    final api =
        FakeLabsApi([_report('1', false, false), _report('2', false, false)]);
    await _pumpLabs(tester, api);

    expect(tester.widget<Switch>(reportsSwitch).value, isFalse);
    expect(tester.widget<Switch>(friendsSwitch).value, isFalse);
    expect(find.text(LabsCopy.masterMixedNote), findsNothing);
  });

  testWidgets('S5: mixed reports shows one note and an off reports switch',
      (tester) async {
    final api = FakeLabsApi([_report('1', true, true), _report('2', false, true)]);
    await _pumpLabs(tester, api);

    expect(find.text(LabsCopy.masterMixedNote), findsOneWidget);
    expect(tester.widget<Switch>(reportsSwitch).value, isFalse);
    expect(tester.widget<Switch>(friendsSwitch).value, isTrue);
  });

  testWidgets('S5: enabling report PDFs reloads and confirms the affected count',
      (tester) async {
    final api =
        FakeLabsApi([_report('1', false, false), _report('2', false, false)]);
    await _pumpLabs(tester, api);
    await _tapSwitch(tester, reportsSwitch);

    expect(api.calls, [('reports', true)]);
    expect(api.listCalls, 2);
    expect(api.reports.map((r) => r.includeInReports), [true, true]);
    expect(tester.widget<Switch>(reportsSwitch).value, isTrue);
    expect(tester.widget<Switch>(friendsSwitch).value, isFalse);
    expect(find.text(LabsCopy.masterReportsOn(2)), findsOneWidget);
  });

  testWidgets('S5: enabling friend sharing for one report uses singular copy',
      (tester) async {
    final api = FakeLabsApi([_report('1', false, false)]);
    await _pumpLabs(tester, api);
    await _tapSwitch(tester, friendsSwitch);

    expect(api.calls, [('friends', true)]);
    expect(find.text('Include in friend sharing turned on for 1 report.'),
        findsOneWidget);
  });

  testWidgets('S5: a failed bulk change shows only the failure snackbar',
      (tester) async {
    final api = FakeLabsApi([_report('1', false, false)])..failBulk = true;
    await _pumpLabs(tester, api);
    await _tapSwitch(tester, reportsSwitch);

    expect(find.text(LabsCopy.toggleFailed), findsOneWidget);
    expect(find.text(LabsCopy.masterReportsOn(1)), findsNothing);
    expect(tester.widget<Switch>(reportsSwitch).value, isFalse);
  });
}
