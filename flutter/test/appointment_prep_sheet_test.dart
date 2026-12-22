import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/appointment_prep.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/report_generation_journal.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/progress_reports_page.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';

import 'test_helpers.dart';

/// The page's human appointment label for [day]: `{Mon D}`, with
/// the year appended when it differs from the current year
/// (Juno §5 flag 2 — the form the row/armed-row titles now use).
String expectedAppointmentLabel(DateTime day) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec'
  ];
  final base = '${months[day.month - 1]} ${day.day}';
  return day.year != DateTime.now().year ? '$base, ${day.year}' : base;
}

// Appointment Prep Automation (Package B) — sheet widget tests:
// B1 (no Generate Report button in the sheet; the main New
// Report → Generate is intact) and B2 (picking a date arms
// immediately, reopening lists it, per-day delete removes it).

class SheetFakeBackend extends TabsBackend {
  SheetFakeBackend() : super(sessionStore: FakeSessionStore());

  List<Map<String, dynamic>> counters = [];
  int profilePushes = 0;

  @override
  Future<Map<String, dynamic>?> fetchSyncPull() async => <String, dynamic>{
        'isUnlimited': true,
        'isAdmin': false,
        'profile': <String, dynamic>{'eventCounters': jsonEncode(counters)}
      };

  @override
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async {
    profilePushes++;
    counters = (jsonDecode(fields['eventCounters'] as String) as List)
        .cast<Map<String, dynamic>>();
    return true;
  }

  @override
  Future<List<QuickLogCategory>> fetchLogCategories() async => const [];

  @override
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async => const [];
}

class SheetFakeHc extends HealthConnectService {
  @override
  Future<bool> isConnected() async => true;

  @override
  Future<bool> hasBackgroundAccess() async => false;
}

void main() {
  setUp(() {
    final mem = <String, String>{};
    HealthHistoryStore.instance.debugSetStore(
        read: (k) async => mem[k],
        write: (k, v) async => mem[k] = v,
        delete: (k) async => mem.remove(k));
    HealthHistoryStore.instance.debugReset();
  });

  SettingsStore storeFor(Map<String, String> mem) => SettingsStore.withStorage(
      read: (k) async => mem[k],
      write: (k, v) async => mem[k] = v,
      delete: (k) async => mem.remove(k));

  Future<
      ({
        SheetFakeBackend backend,
        SettingsStore store,
        Map<String, String> mem
      })> pumpPage(WidgetTester tester, {SettingsStore? store}) async {
    final mem = <String, String>{};
    store ??= storeFor(mem);
    final backend = SheetFakeBackend();
    final notifs = FakeReminderNotificationService();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(children: [
      ProgressReportsPage(
          profileData: const SettingsProfileData(isUnlimited: true),
          backend: backend,
          store: store,
          healthConnectService: SheetFakeHc(),
          notificationService: notifs,
          savePdf: (bytes, name) async => '/tmp/$name',
          sharePdf: (bytes, name) async {})
    ]))));
    await tester.pumpAndSettle();
    return (backend: backend, store: store, mem: mem);
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester
        .ensureVisible(find.byKey(const Key('progress_appointment_row')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('progress_appointment_row')));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'B1: the prep sheet has NO Generate Report button; the '
      'main New Report Generate stays', (tester) async {
    await pumpPage(tester);
    // The main flow's Generate button exists on the page.
    expect(find.byKey(const Key('progress_generate_button')), findsWidgets);
    await openSheet(tester);
    expect(find.text('Prepare for an appointment'), findsWidgets);
    expect(
        find.text('On Premium, your report is prepared automatically '
            'before your visit. Otherwise you get a reminder to export it.'),
        findsOneWidget);
    // No Generate button of any kind inside the sheet.
    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('Generate Report')),
        findsNothing);
    expect(find.descendant(of: sheet, matching: find.text('Generate')),
        findsNothing);
    // The legacy single-date actions are gone too.
    expect(find.descendant(of: sheet, matching: find.text('Clear appointment')),
        findsNothing);
  });

  testWidgets(
      'B2: picking a date arms it immediately (no further taps), '
      'the sheet lists it, per-day delete removes it', (tester) async {
    final h = await pumpPage(tester);
    await openSheet(tester);
    await tester.tap(find.text('Pick the appointment date'));
    await tester.pumpAndSettle();
    // The picker's default is 7 days out; OK arms it at once.
    final now = DateTime.now();
    final appt = DateTime(now.year, now.month, now.day + 7);
    final apptIso = appointmentIsoDay(appt);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    // Persisted with no further taps.
    final raw = await h.store.getReportAppointmentsV1();
    expect(raw, isNotNull);
    final entries = AppointmentPrepStore.decodeEntries(raw);
    expect(entries, hasLength(1));
    expect(entries.single.dateIso, apptIso);
    expect(entries.single.state, AppointmentPrepEntry.stateArmed);
    // The Events link ran on arm: the canonical counter exists.
    expect(h.backend.counters, hasLength(1));
    expect(h.backend.counters.single['name'], 'Appointment');
    expect(entries.single.eventCounterId,
        h.backend.counters.single['id'].toString());

    // The sheet lists the armed day.
    expect(find.text('Appointment on ${expectedAppointmentLabel(appt)}'),
        findsWidgets);

    // Per-day delete removes the entry (and only the entry).
    final deleteKey = Key('appointment_delete_${entries.single.id}');
    await tester.tap(find.byKey(deleteKey));
    await tester.pumpAndSettle();
    final after = AppointmentPrepStore.decodeEntries(
        await h.store.getReportAppointmentsV1());
    expect(after, isEmpty);
    expect(find.text('Appointment on ${expectedAppointmentLabel(appt)}'),
        findsNothing);
    // The Event stays (prep delete never touches Events).
    expect(h.backend.counters, hasLength(1));
  });

  testWidgets('B2: reopening the sheet lists previously armed days',
      (tester) async {
    // Pre-arm a day directly in a store the page will share.
    final mem = <String, String>{};
    final sharedStore = storeFor(mem);
    final prepStore = AppointmentPrepStore(sharedStore);
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day + 3);
    await prepStore.arm(
        day: day,
        identity: const ReportRequestIdentity(
            kind: 'standard',
            focusKey: 'health',
            last30Days: false,
            categoryIds: []),
        now: now);
    await pumpPage(tester, store: sharedStore);
    await openSheet(tester);
    expect(find.text('Appointment on ${expectedAppointmentLabel(day)}'),
        findsWidgets);
  });
}
