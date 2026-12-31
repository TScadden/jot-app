import 'package:flutter_timezone/flutter_timezone.dart';

import 'appointment_classifier.dart';
import 'appointment_models.dart';
import 'appointments_repository.dart';
import 'calendar_service.dart';
import 'health_record_models.dart';
import 'health_records_repository.dart';

/// Why an import run produced nothing, when it produced nothing.
enum AppointmentImportStatus {
  /// Rows were read and the new healthcare ones were written.
  imported,

  /// READ_CALENDAR is not granted, so nothing was read. NEVER reported
  /// as "no appointments found" — same discipline as the coach's
  /// calendar context: a permission gap must not read as an empty
  /// calendar.
  permissionMissing,

  /// The bridge failed (no channel, provider error). Nothing was read.
  unavailable,

  /// The appointments route refused the write.
  writeFailed,
}

class AppointmentImportResult {
  final AppointmentImportStatus status;

  /// Calendar events that classified as healthcare.
  final int matched;

  /// Rows actually created this run.
  final int created;

  /// Matched events skipped because they were already imported or had
  /// been dismissed.
  final int skipped;

  /// The failure code from the appointments route, when one stopped
  /// the run.
  final String? failureCode;

  const AppointmentImportResult({
    required this.status,
    this.matched = 0,
    this.created = 0,
    this.skipped = 0,
    this.failureCode,
  });

  bool get ok => status == AppointmentImportStatus.imported;
}

/// Reads the device calendar and files healthcare appointments into
/// the Appointments section of Health Records.
///
/// Rules, deliberately narrow:
/// - It never asks for calendar permission itself. The screen asks,
///   after the disclosure ([calendarCoachDisclosure]'s sibling copy),
///   and the importer only runs once read permission is already
///   granted — so an automatic refresh can never raise a system
///   prompt out of nowhere.
/// - Only titles the [AppointmentClassifier] calls healthcare are
///   imported. Everything else on the calendar is ignored and never
///   leaves the device.
/// - A row already present (same client key) or dismissed is skipped,
///   so running the import twice changes nothing.
/// - Past events are not imported; the Appointments section is
///   upcoming care only.
class CalendarAppointmentImporter {
  CalendarAppointmentImporter({
    required AppointmentsRepository repository,
    CalendarService? calendar,
    AppointmentClassifier classifier = const AppointmentClassifier(),
    DateTime Function()? now,
    Future<String?> Function()? timezoneName,
  }) : _repository = repository, // ignore: prefer_initializing_formals
       _calendar = calendar ?? CalendarService(),
       // ignore: prefer_initializing_formals
       _classifier = classifier,
       _now = now ?? DateTime.now,
       _timezoneName = timezoneName ?? _deviceZoneName;

  final AppointmentsRepository _repository;
  final CalendarService _calendar;
  final AppointmentClassifier _classifier;
  final DateTime Function() _now;
  final Future<String?> Function()? _timezoneName;

  /// The device's IANA zone, or null when the plugin cannot name one.
  static Future<String?> _deviceZoneName() async {
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      final name = info.identifier;
      return name.isEmpty ? null : name;
    } catch (_) {
      return null;
    }
  }

  /// Runs one import pass. Safe to call on every screen open.
  Future<AppointmentImportResult> run() async {
    if (!_repository.active) {
      return const AppointmentImportResult(
        status: AppointmentImportStatus.writeFailed,
        failureCode: 'session',
      );
    }
    final List<CalendarEventItem> events;
    try {
      final status = await _calendar.getPermissionStatus();
      if (!status.read) {
        return const AppointmentImportResult(
          status: AppointmentImportStatus.permissionMissing,
        );
      }
      events = await _calendar.getUpcomingEvents();
    } on CalendarException catch (e) {
      return AppointmentImportResult(
        status: e.code == 'PERMISSION_DENIED'
            ? AppointmentImportStatus.permissionMissing
            : AppointmentImportStatus.unavailable,
        failureCode: e.code,
      );
    } catch (_) {
      return const AppointmentImportResult(
        status: AppointmentImportStatus.unavailable,
      );
    }

    final AppointmentsSnapshot snapshot;
    try {
      snapshot = await _repository.read();
    } on ClinicalEventException catch (e) {
      return AppointmentImportResult(
        status: AppointmentImportStatus.writeFailed,
        failureCode: e.code,
      );
    }
    if (!snapshot.editable) {
      return const AppointmentImportResult(
        status: AppointmentImportStatus.writeFailed,
        failureCode: 'stale',
      );
    }
    final known = {
      for (final row in snapshot.appointments)
        row.appointment.clientAppointmentId,
    };

    final drafts = <AppointmentDraft>[];
    var matched = 0, skipped = 0;
    final nowMs = _now().millisecondsSinceEpoch;
    for (final event in events) {
      final hit = _classifier.match(event.title);
      if (hit == null) continue;
      matched++;
      final key = AppointmentDraft.calendarKey(
        title: event.title,
        startMillis: event.startMillis,
      );
      if (known.contains(key) || snapshot.dismissedKeys.contains(key)) {
        skipped++;
        continue;
      }
      // An all-day row's instant is the UTC midnight of its day; a
      // timed row that already ended is past care, not upcoming.
      if (!event.allDay && event.startMillis < nowMs) {
        skipped++;
        continue;
      }
      final draft = await _draft(event, hit.kind, key);
      if (draft == null) {
        skipped++;
        continue;
      }
      drafts.add(draft);
      known.add(key);
    }

    var created = 0;
    for (final draft in drafts) {
      try {
        // Each write needs a fresh read in front of it: the repository
        // refuses a create off a stale snapshot by design.
        if (created > 0) await _repository.read();
        await _repository.create(draft);
        created++;
      } on ClinicalEventException catch (e) {
        return AppointmentImportResult(
          status: AppointmentImportStatus.writeFailed,
          matched: matched,
          created: created,
          skipped: skipped,
          failureCode: e.code,
        );
      }
    }
    return AppointmentImportResult(
      status: AppointmentImportStatus.imported,
      matched: matched,
      created: created,
      skipped: skipped,
    );
  }

  /// Builds the draft for one calendar row, or null when the row
  /// cannot be expressed honestly (an unparseable time zone, say).
  Future<AppointmentDraft?> _draft(
    CalendarEventItem event,
    HealthRecordKind? kind,
    String key,
  ) async {
    try {
      if (event.allDay) {
        final utc = DateTime.fromMillisecondsSinceEpoch(
          event.startMillis,
          isUtc: true,
        );
        return AppointmentDraft.create(
          clientAppointmentId: key,
          title: event.title ?? 'Appointment',
          localDate: HealthRecordDraft.dateKey(utc),
          allDay: true,
          kind: kind,
          source: AppointmentSource.calendar,
        );
      }
      final start = DateTime.fromMillisecondsSinceEpoch(
        event.startMillis,
        isUtc: true,
      );
      final zone = await _zone();
      final local = zone == null ? start.toLocal() : ClinicalTiming.local(
        start,
        zone,
      );
      return AppointmentDraft.create(
        clientAppointmentId: key,
        title: event.title ?? 'Appointment',
        localDate: HealthRecordDraft.dateKey(local),
        startAt: zone == null ? null : start,
        allDay: false,
        timezone: zone,
        kind: kind,
        source: AppointmentSource.calendar,
      );
    } on FormatException {
      return null;
    }
  }

  /// The IANA zone to stamp a timed appointment with, or null when the
  /// device cannot name one — then the row keeps its date only rather
  /// than inventing an instant in a guessed zone.
  Future<String?> _zone() async {
    final name = await _timezoneName?.call();
    if (name == null || name.isEmpty) return null;
    try {
      ClinicalTiming.location(name);
      return name;
    } on FormatException {
      return null;
    }
  }
}
