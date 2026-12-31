import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'health_record_models.dart';

/// Upcoming (not yet completed) healthcare appointments — the
/// Appointments section of Health Records.
///
/// These are deliberately a SEPARATE entity from [HealthRecord]:
/// clinical events are completed-only by contract ("Appointments and
/// reminders do not count automatically"), and nothing here ever
/// writes a completed event. An appointment can be marked done, which
/// opens the prefilled completed-event editor; the user still confirms
/// it took place.
enum AppointmentSource {
  /// Imported from the device calendar by Bandit AI.
  calendar('calendar'),

  /// Typed in by the owner.
  manual('manual');

  const AppointmentSource(this.wire);
  final String wire;
  static AppointmentSource fromWire(Object? value) => values.firstWhere(
    (item) => item.wire == value,
    orElse: () => throw const FormatException('Unknown appointment source.'),
  );
}

/// One upcoming appointment.
class AppointmentDraft {
  /// Stable client key. For a calendar import this is derived from the
  /// event's start instant and title ([calendarKey]) so re-running the
  /// import never duplicates a row, and a dismissal can be remembered
  /// after the row is deleted.
  final String clientAppointmentId;

  /// Display title, as the calendar had it (or typed).
  final String title;

  /// The appointment day, `yyyy-MM-dd`, in [timezone] when known.
  final String localDate;

  /// Start instant (UTC). Null for an all-day event, which has a day
  /// but no honest instant.
  final DateTime? startAt;
  final bool allDay;
  final String? timezone;

  /// Guessed care category. Null when the title did not say.
  final HealthRecordKind? kind;
  final AppointmentSource source;

  const AppointmentDraft({
    required this.clientAppointmentId,
    required this.title,
    required this.localDate,
    required this.startAt,
    required this.allDay,
    required this.timezone,
    required this.kind,
    required this.source,
  });

  static String _title(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) throw const FormatException('Enter a title.');
    if (trimmed.length > 200) {
      throw const FormatException('Title is too long.');
    }
    return trimmed;
  }

  /// Builds a draft, validating the same way the server route does.
  factory AppointmentDraft.create({
    required String title,
    required String localDate,
    DateTime? startAt,
    bool allDay = false,
    String? timezone,
    HealthRecordKind? kind,
    AppointmentSource source = AppointmentSource.manual,
    String? clientAppointmentId,
  }) {
    final day = HealthRecordDraft.parseDate(localDate);
    if (day == null || day.year < 1900) {
      throw const FormatException('Choose a valid appointment date.');
    }
    if (allDay && startAt != null) {
      throw const FormatException('An all-day appointment has no start time.');
    }
    if (startAt != null && timezone == null) {
      throw const FormatException('A start time requires a time zone.');
    }
    if (startAt != null &&
        HealthRecordDraft.dateKey(
              ClinicalTiming.local(startAt, timezone!),
            ) !=
            localDate) {
      throw const FormatException('Start time must fall on the date.');
    }
    final id =
        clientAppointmentId ??
        calendarKey(title: title, startMillis: day.millisecondsSinceEpoch);
    if (id.isEmpty || id.length > 128) {
      throw const FormatException('Invalid appointment identifier.');
    }
    return AppointmentDraft(
      clientAppointmentId: id,
      title: _title(title),
      localDate: localDate,
      startAt: startAt?.toUtc(),
      allDay: allDay,
      timezone: timezone,
      kind: kind,
      source: source,
    );
  }

  /// Deterministic key for a calendar row. The bridge gives only a
  /// title, a start instant and an all-day flag — no provider event id
  /// — so the key hashes those. Same event, same key, every run.
  static String calendarKey({
    required String? title,
    required int startMillis,
  }) {
    final normalized = (title ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
    final digest = sha256.convert(utf8.encode(normalized)).toString();
    return 'cal-$startMillis-${digest.substring(0, 16)}';
  }

  Map<String, dynamic> toPayload({bool create = true}) => {
    if (create) 'client_appointment_id': clientAppointmentId,
    'title': title,
    'appointment_date': localDate,
    'start_at': startAt?.toIso8601String(),
    'all_day': allDay,
    'tz_id': timezone,
    'category': kind?.wire,
    'source': source.wire,
  };
}

class Appointment {
  final String id;
  final AppointmentDraft appointment;
  final int revision;

  const Appointment({
    required this.id,
    required this.appointment,
    this.revision = 1,
  });

  factory Appointment.fromJson(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('Invalid appointment response.');
    }
    String requireString(String key) {
      final v = raw[key];
      if (v is! String || v.isEmpty) {
        throw const FormatException('Invalid appointment response.');
      }
      return v;
    }

    String? optionalString(String key) {
      final v = raw[key];
      if (v != null && v is! String) {
        throw const FormatException('Invalid appointment response.');
      }
      return v as String?;
    }

    final revision = raw['revision'];
    final allDay = raw['all_day'];
    if (revision is! int || revision < 1 || allDay is! bool) {
      throw const FormatException('Invalid appointment response.');
    }
    final category = optionalString('category');
    final start = optionalString('start_at');
    return Appointment(
      id: requireString('id'),
      revision: revision,
      appointment: AppointmentDraft.create(
        clientAppointmentId: requireString('client_appointment_id'),
        title: requireString('title'),
        localDate: requireString('appointment_date'),
        startAt: start == null ? null : DateTime.parse(start),
        allDay: allDay,
        timezone: optionalString('tz_id'),
        kind: category == null ? null : HealthRecordKind.fromWire(category),
        source: AppointmentSource.fromWire(raw['source']),
      ),
    );
  }
}

/// A read of the Appointments section.
class AppointmentsSnapshot {
  final List<Appointment> appointments;

  /// Client keys the owner has dismissed. The calendar import skips
  /// these forever, so a deleted import never walks back in.
  final Set<String> dismissedKeys;
  final HealthRecordsFreshness freshness;
  final DateTime? asOf;

  AppointmentsSnapshot({
    required Iterable<Appointment> appointments,
    required Iterable<String> dismissedKeys,
    required this.freshness,
    this.asOf,
  }) : appointments = List.unmodifiable(appointments),
       dismissedKeys = Set.unmodifiable(dismissedKeys);

  bool get editable => freshness == HealthRecordsFreshness.live;
}
