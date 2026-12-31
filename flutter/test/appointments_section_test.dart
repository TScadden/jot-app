import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/appointment_models.dart';
import 'package:tabs_lab/src/data/appointments_repository.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/features/tools/appointments_section.dart';

class _Repository extends AppointmentsRepository {
  bool current = true;
  bool fail = false;
  bool cached = false;
  final rows = <Appointment>[];
  final dismissed = <String>{};
  int dismissals = 0;

  @override
  bool get active => current;

  @override
  Future<AppointmentsSnapshot> read() async {
    if (fail) throw const ClinicalEventException('transport');
    return AppointmentsSnapshot(
      appointments: rows,
      dismissedKeys: dismissed,
      freshness: cached
          ? HealthRecordsFreshness.saved
          : HealthRecordsFreshness.live,
    );
  }

  @override
  Future<void> create(AppointmentDraft draft) async {}

  @override
  Future<void> update(Appointment appointment, AppointmentDraft draft) async {}

  @override
  Future<void> dismiss(Appointment appointment) async {
    dismissals++;
    rows.removeWhere((r) => r.id == appointment.id);
    dismissed.add(appointment.appointment.clientAppointmentId);
  }
}

Appointment _row(
  String id,
  String title, {
  String date = '2027-01-07',
  HealthRecordKind? kind = HealthRecordKind.officeVisit,
  DateTime? startAt,
}) => Appointment(
  id: id,
  appointment: AppointmentDraft.create(
    clientAppointmentId: 'key-$id',
    title: title,
    localDate: date,
    startAt: startAt,
    timezone: startAt == null ? null : 'America/Denver',
    allDay: startAt == null,
    kind: kind,
    source: AppointmentSource.calendar,
  ),
);

Future<void> _pump(WidgetTester tester, _Repository repo) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ListView(
          children: [
            AppointmentsSection(repository: repo, autoImport: false),
          ],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('no repository renders nothing', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AppointmentsSection(repository: null)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Appointments'), findsNothing);
  });

  testWidgets('upcoming appointments list in date order', (tester) async {
    final repo = _Repository()
      ..rows.addAll([
        _row('b', 'Knee MRI', date: '2027-01-09'),
        _row(
          'a',
          'Cardiologist appointment',
          date: '2027-01-07',
          startAt: DateTime.utc(2027, 1, 7, 16, 30),
        ),
      ]);
    await _pump(tester, repo);

    expect(find.text('Appointments'), findsOneWidget);
    final titles = tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.title! as Text).data)
        .toList();
    expect(titles, ['Cardiologist appointment', 'Knee MRI']);
    expect(find.textContaining('From calendar'), findsNWidgets(2));
    expect(find.textContaining('all day'), findsOneWidget);
  });

  testWidgets('an uncategorised row reads as Appointment', (tester) async {
    final repo = _Repository()..rows.add(_row('a', '3pm appt', kind: null));
    await _pump(tester, repo);
    expect(find.textContaining('· Appointment ·'), findsOneWidget);
  });

  testWidgets('empty list says so', (tester) async {
    await _pump(tester, _Repository());
    expect(find.text('No upcoming appointments.'), findsOneWidget);
  });

  testWidgets('a read failure offers a retry, never an empty list', (
    tester,
  ) async {
    final repo = _Repository()..fail = true;
    await _pump(tester, repo);
    expect(find.text('Appointments are unavailable.'), findsOneWidget);
    expect(find.text('No upcoming appointments.'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('removing confirms first and dismisses the key', (tester) async {
    final repo = _Repository()..rows.add(_row('a', 'Dentist appointment'));
    await _pump(tester, repo);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('Remove appointment?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repo.dismissals, 0);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(repo.dismissals, 1);
    expect(repo.dismissed, {'key-a'});
    expect(find.text('No upcoming appointments.'), findsOneWidget);
  });

  testWidgets('a saved (non-live) list cannot be edited', (tester) async {
    final repo = _Repository()
      ..cached = true
      ..rows.add(_row('a', 'Dentist appointment'));
    await _pump(tester, repo);
    final button = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.close),
        matching: find.byType(IconButton),
      ),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a departed owner clears the list', (tester) async {
    final repo = _Repository()..rows.add(_row('a', 'Dentist appointment'));
    await _pump(tester, repo);
    expect(find.byType(ListTile), findsOneWidget);

    repo.current = false;
    repo.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
  });
}
