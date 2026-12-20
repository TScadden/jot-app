// Fix 3 gate (Vera, Dec 6): the custom report range sheet reads
// the page's injected weekly clock.
//
// Drives the ACTUAL custom-range sheet through ProgressReportsPage
// with `weeklyClock` pinned to each of the 11 A2 seasonal dates —
// taken verbatim from the `_minSpanPick` helper proof in
// unified_report_app_test.dart (month and year rollover, non-leap
// and leap February, both America/Denver DST transitions). The
// clock is pinned at local midnight, the helper proof's
// convention (`DateTime(y, m, d)`).
//
// At each date: the rendered END is the clock's calendar date,
// the default range is 30 calendar days (start = end − 29), and a
// four-day pick (start = end − 3), driven from the RENDERED dates
// through the real date picker (no hard-coded day tap), shows the
// min-span message with the Use button disabled.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/weekly_automation.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

import 'test_helpers.dart';

/// The 11 A2 dates, verbatim from the `_minSpanPick` helper-proof
/// table in unified_report_app_test.dart (same order).
final _a2Dates = <DateTime>[
  DateTime(2026, 12, 3),
  DateTime(2026, 12, 4),
  DateTime(2026, 12, 31),
  DateTime(2027, 1, 1),
  DateTime(2027, 1, 4),
  DateTime(2027, 3, 1),
  DateTime(2028, 2, 29),
  DateTime(2027, 3, 16),
  DateTime(2026, 11, 3),
  DateTime(2026, 3, 9),
  DateTime(2026, 11, 2),
];

class _Backend extends TabsBackend {
  _Backend() : super(sessionStore: FakeSessionStore());

  @override
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      (isUnlimited: true, isAdmin: false);

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => <String, dynamic>{};
}

class _SilentReadyNotifier implements ReportReadyNotifier {
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> showReportReady() async => true;
}

final _isoPattern = RegExp(r'\d{4}-\d{2}-\d{2}');

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

void main() {
  late Map<String, String> settingsMem;

  setUp(() => settingsMem = <String, String>{});

  SettingsStore store() => SettingsStore.withStorage(
        read: (k) async => settingsMem[k],
        write: (k, v) async => settingsMem[k] = v,
        delete: (k) async => settingsMem.remove(k),
      );

  Future<void> pumpPageAt(WidgetTester tester, DateTime clock) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // Seed the automation's due week for this clock as already
    // generated, so the first-open check is a pure no-op.
    final due = weeklyDueWeek(clock);
    final weeklyStore = WeeklyReportStore.inMemory({});
    await weeklyStore.upsert(WeeklyArchiveRecord(
      weekStartKey: due.startKey,
      weekEndKey: due.endKey,
      generatedAtMs: clock.millisecondsSinceEpoch,
      fileName: 'weekly.pdf',
      savedPath: '/tmp/weekly.pdf',
      label: WeeklyCompleteness.complete,
      blockedSections: const [],
      dailyScoreDays: 7,
      sleepNights: 7,
      loggedDays: 5,
      completeDays: 6,
      avgScoreCompleteDays: 60.0,
    ));
    final backend = _Backend();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ProgressReportsPage(
              profileData: const SettingsProfileData(isUnlimited: true),
              backend: backend,
              store: store(),
              reportReadyNotifier: _SilentReadyNotifier(),
              healthConnectService: HealthConnectService(),
              savePdf: (bytes, name) async => '/tmp/$name',
              saveToDownloads: (bytes, name) async => true,
              sharePdf: (bytes, name) async {},
              weeklyStore: weeklyStore,
              weeklyNotifier: WeeklySilentNotifier(),
              weeklyBackgroundAccessCheck: () async => true,
              weeklyClock: () => clock,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String labelOf(WidgetTester tester, String key) => tester
      .widget<Text>(find.descendant(
        of: find.byKey(Key(key)),
        matching: find.byType(Text),
      ))
      .data!;

  DateTime renderedDate(WidgetTester tester, String key) {
    final label = labelOf(tester, key);
    final match = _isoPattern.firstMatch(label);
    expect(match, isNotNull, reason: 'no ISO date in "$label"');
    return DateTime.parse(match!.group(0)!);
  }

  group('custom range sheet reads the injected weekly clock '
      '(Fix 3 gate, 11 A2 dates)', () {
    for (final clock in _a2Dates) {
      testWidgets('clock ${_iso(clock)}', (tester) async {
        await pumpPageAt(tester, clock);

        // 1. Open the custom range sheet.
        await tester.tap(find.byKey(const Key('progress_range_custom')));
        await tester.pumpAndSettle();
        expect(find.text('Custom range'), findsOneWidget);

        // 2. Parse BOTH rendered fields.
        final start = renderedDate(tester, 'progress_custom_start');
        final end = renderedDate(tester, 'progress_custom_end');

        // 3. Rendered END is the injected clock's calendar date.
        expect(_iso(end), _iso(clock),
            reason: 'rendered end vs injected clock');

        // 4. Default range spans 30 calendar days: start = end − 29.
        expect(_iso(start), _iso(DateTime(end.year, end.month, end.day - 29)),
            reason: 'rendered start vs end − 29 days');
        final defaultDays = DateTime.utc(end.year, end.month, end.day)
                .difference(DateTime.utc(start.year, start.month, start.day))
                .inDays +
            1;
        expect(defaultDays, 30);
        expect(find.textContaining('· 30 days'), findsOneWidget);

        // 5. Four-day pick (start = end − 3), navigated from the
        // RENDERED dates: the picker opens on the rendered start's
        // month; page forward by the month difference to the target.
        final target = DateTime(end.year, end.month, end.day - 3);
        final monthDelta =
            (target.year - start.year) * 12 + (target.month - start.month);
        expect(monthDelta, inInclusiveRange(0, 1));
        await tester.tap(find.byKey(const Key('progress_custom_start')));
        await tester.pumpAndSettle();
        expect(find.byType(CalendarDatePicker), findsOneWidget);
        for (var i = 0; i < monthDelta; i++) {
          await tester.tap(find.byTooltip('Next month'));
          await tester.pumpAndSettle();
        }
        final dayFinder = find.descendant(
          of: find.byType(CalendarDatePicker),
          matching: find.text('${target.day}'),
        );
        expect(dayFinder, findsOneWidget);
        await tester.tap(dayFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        // The sheet now renders the four-day range.
        expect(_iso(renderedDate(tester, 'progress_custom_start')),
            _iso(target));
        expect(_iso(renderedDate(tester, 'progress_custom_end')), _iso(end));
        expect(find.textContaining('· 4 days'), findsOneWidget);

        expect(find.text('Pick at least 7 days.'), findsOneWidget);
        final useButton = tester.widget<ElevatedButton>(
            find.byKey(const Key('progress_custom_use')));
        expect(useButton.onPressed, isNull);
      });
    }
  });
}
