import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/appointment_classifier.dart';
import 'package:tabs_lab/src/data/appointment_models.dart';
import 'package:tabs_lab/src/data/appointments_repository.dart';
import 'package:tabs_lab/src/data/calendar_appointment_import.dart';
import 'package:tabs_lab/src/data/calendar_service.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';

class _FakeRepository extends AppointmentsRepository {
  _FakeRepository({this.createFailure});
  final String? createFailure;
  bool current = true;
  bool cached = false;
  int reads = 0;
  final rows = <Appointment>[];
  final dismissed = <String>{};

  @override
  bool get active => current;

  @override
  Future<AppointmentsSnapshot> read() async {
    reads++;
    return AppointmentsSnapshot(
      appointments: rows,
      dismissedKeys: dismissed,
      freshness: cached
          ? HealthRecordsFreshness.saved
          : HealthRecordsFreshness.live,
    );
  }

  @override
  Future<void> create(AppointmentDraft draft) async {
    if (createFailure != null) throw ClinicalEventException(createFailure!);
    rows.add(Appointment(id: 'row-${rows.length}', appointment: draft));
  }

  @override
  Future<void> update(Appointment appointment, AppointmentDraft draft) async {}

  @override
  Future<void> dismiss(Appointment appointment) async {
    rows.removeWhere((r) => r.id == appointment.id);
    dismissed.add(appointment.appointment.clientAppointmentId);
  }
}

/// Stands in for the Kotlin bridge.
class _FakeCalendar implements CalendarService {
  _FakeCalendar({
    this.read = true,
    this.events = const [],
    this.throwCode,
  });
  bool read;
  List<CalendarEventItem> events;
  String? throwCode;

  @override
  Future<CalendarPermissionStatus> getPermissionStatus() async =>
      CalendarPermissionStatus(read: read, write: read);

  @override
  Future<List<CalendarEventItem>> getUpcomingEvents() async {
    final code = throwCode;
    if (code != null) throw CalendarException(code, 'bridge says no');
    return events;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('not used in this test');
}

CalendarEventItem _event(String title, DateTime start, {bool allDay = false}) =>
    CalendarEventItem(
      title: title,
      startMillis: start.millisecondsSinceEpoch,
      allDay: allDay,
    );

void main() {
  final now = DateTime.utc(2027, 1, 5, 17);
  DateTime fixedNow() => now;

  CalendarAppointmentImporter build(
    _FakeRepository repo,
    _FakeCalendar calendar,
  ) => CalendarAppointmentImporter(
    repository: repo,
    calendar: calendar,
    now: fixedNow,
    timezoneName: () async => 'America/Denver',
  );

  group('classifier', () {
    const classifier = AppointmentClassifier();

    test('healthcare titles match with a category', () {
      expect(
        classifier.match('Cardiologist follow-up')?.kind,
        HealthRecordKind.officeVisit,
      );
      expect(classifier.match('Knee MRI')?.kind, HealthRecordKind.imaging);
      expect(
        classifier.match('IVIG infusion at the center')?.kind,
        HealthRecordKind.infusion,
      );
      expect(
        classifier.match('Telehealth with Dr. Ruiz')?.kind,
        HealthRecordKind.virtualVisit,
      );
      expect(classifier.match('Urgent care')?.kind, HealthRecordKind.urgentCare);
    });

    test('a bare appointment matches with no category', () {
      final hit = classifier.match('3pm appointment');
      expect(hit, isNotNull);
      expect(hit!.kind, isNull);
    });

    test('ordinary calendar events never match', () {
      for (final title in [
        'Lunch with Sam',
        'Standup',
        'Flight to Denver',
        'Gym',
        'Doctor Who marathon',
        'Retail therapy',
        '',
      ]) {
        expect(classifier.match(title), isNull, reason: title);
      }
    });

    test('a healthcare word inside another word does not match', () {
      expect(classifier.match('Collaboration sync'), isNull);
      expect(classifier.match('Echoes album listen'), isNull);
    });
  });

  group('calendar key', () {
    test('is stable for the same event and differs across events', () {
      final a = AppointmentDraft.calendarKey(
        title: ' Cardiology   Appointment ',
        startMillis: 1000,
      );
      final b = AppointmentDraft.calendarKey(
        title: 'cardiology appointment',
        startMillis: 1000,
      );
      final c = AppointmentDraft.calendarKey(
        title: 'cardiology appointment',
        startMillis: 2000,
      );
      expect(a, b);
      expect(a, isNot(c));
      expect(a.length, lessThanOrEqualTo(128));
    });
  });

  group('importer', () {
    test('imports only the healthcare events', () async {
      final repo = _FakeRepository();
      final calendar = _FakeCalendar(
        events: [
          _event('Lunch with Sam', now.add(const Duration(days: 1))),
          _event('Cardiologist appointment', now.add(const Duration(days: 2))),
          _event('Knee MRI', now.add(const Duration(days: 3))),
        ],
      );
      final result = await build(repo, calendar).run();

      expect(result.status, AppointmentImportStatus.imported);
      expect(result.matched, 2);
      expect(result.created, 2);
      expect(repo.rows.map((r) => r.appointment.title), [
        'Cardiologist appointment',
        'Knee MRI',
      ]);
      expect(
        repo.rows.last.appointment.kind,
        HealthRecordKind.imaging,
      );
      expect(
        repo.rows.first.appointment.source,
        AppointmentSource.calendar,
      );
    });

    test('a second run creates nothing', () async {
      final repo = _FakeRepository();
      final calendar = _FakeCalendar(
        events: [
          _event('Dentist appointment', now.add(const Duration(days: 2))),
        ],
      );
      expect((await build(repo, calendar).run()).created, 1);
      final again = await build(repo, calendar).run();
      expect(again.created, 0);
      expect(again.skipped, 1);
      expect(repo.rows, hasLength(1));
    });

    test('a removed appointment is never re-imported', () async {
      final repo = _FakeRepository();
      final calendar = _FakeCalendar(
        events: [
          _event('Dentist appointment', now.add(const Duration(days: 2))),
        ],
      );
      await build(repo, calendar).run();
      await repo.dismiss(repo.rows.single);
      expect(repo.rows, isEmpty);

      final again = await build(repo, calendar).run();
      expect(again.created, 0);
      expect(again.skipped, 1);
      expect(repo.rows, isEmpty);
    });

    test('past timed events are left out, all-day days are kept', () async {
      final repo = _FakeRepository();
      final calendar = _FakeCalendar(
        events: [
          _event('Dentist appointment', now.subtract(const Duration(days: 1))),
          _event(
            'Lab work',
            DateTime.utc(2027, 1, 5),
            allDay: true,
          ),
        ],
      );
      final result = await build(repo, calendar).run();
      expect(result.created, 1);
      expect(repo.rows.single.appointment.title, 'Lab work');
      expect(repo.rows.single.appointment.allDay, isTrue);
      expect(repo.rows.single.appointment.startAt, isNull);
      expect(repo.rows.single.appointment.localDate, '2027-01-05');
    });

    test('a missing permission is reported as such, never as empty', () async {
      final repo = _FakeRepository();
      final result = await build(repo, _FakeCalendar(read: false)).run();
      expect(result.status, AppointmentImportStatus.permissionMissing);
      expect(result.created, 0);
      expect(repo.reads, 0);
    });

    test('a denied bridge read is a permission gap, not unavailable', () async {
      final repo = _FakeRepository();
      final result = await build(
        repo,
        _FakeCalendar(throwCode: 'PERMISSION_DENIED'),
      ).run();
      expect(result.status, AppointmentImportStatus.permissionMissing);
    });

    test('any other bridge failure is unavailable', () async {
      final repo = _FakeRepository();
      final result = await build(
        repo,
        _FakeCalendar(throwCode: 'NO_CHANNEL'),
      ).run();
      expect(result.status, AppointmentImportStatus.unavailable);
      expect(result.created, 0);
    });

    test('a write failure is reported with its code', () async {
      final repo = _FakeRepository(createFailure: 'transport');
      final calendar = _FakeCalendar(
        events: [
          _event('Dentist appointment', now.add(const Duration(days: 2))),
        ],
      );
      final result = await build(repo, calendar).run();
      expect(result.status, AppointmentImportStatus.writeFailed);
      expect(result.failureCode, 'transport');
      expect(result.created, 0);
    });

    test('a saved (non-live) list refuses the import', () async {
      final repo = _FakeRepository()..cached = true;
      final calendar = _FakeCalendar(
        events: [
          _event('Dentist appointment', now.add(const Duration(days: 2))),
        ],
      );
      final result = await build(repo, calendar).run();
      expect(result.status, AppointmentImportStatus.writeFailed);
      expect(result.failureCode, 'stale');
      expect(repo.rows, isEmpty);
    });

    test('a timed import carries the device zone and instant', () async {
      final repo = _FakeRepository();
      final start = DateTime.utc(2027, 1, 7, 16, 30); // 09:30 Denver
      final result = await build(
        repo,
        _FakeCalendar(events: [_event('Allergist appointment', start)]),
      ).run();
      expect(result.created, 1);
      final row = repo.rows.single.appointment;
      expect(row.timezone, 'America/Denver');
      expect(row.startAt, start);
      expect(row.localDate, '2027-01-07');
      expect(row.allDay, isFalse);
    });

    test('without a device zone the row keeps its date only', () async {
      final repo = _FakeRepository();
      final importer = CalendarAppointmentImporter(
        repository: repo,
        calendar: _FakeCalendar(
          events: [
            _event('Allergist appointment', DateTime.utc(2027, 1, 7, 16, 30)),
          ],
        ),
        now: fixedNow,
        timezoneName: () async => null,
      );
      expect((await importer.run()).created, 1);
      expect(repo.rows.single.appointment.startAt, isNull);
      expect(repo.rows.single.appointment.timezone, isNull);
    });
  });
}
