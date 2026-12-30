import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'uuid_v4.dart';

enum HealthRecordKind {
  officeVisit('office_visit', 'Office visit'),
  virtualVisit('virtual_visit', 'Virtual visit'),
  urgentCare('urgent_care', 'Urgent care'),
  er('er', 'Emergency room'),
  hospital('hospital', 'Hospital'),
  imaging('imaging', 'Imaging'),
  procedure('procedure', 'Procedure'),
  infusion('infusion', 'Infusion');

  const HealthRecordKind(this.wire, this.label);
  final String wire;
  final String label;
  static HealthRecordKind fromWire(Object? value) => values.firstWhere(
    (item) => item.wire == value,
    orElse: () => throw const FormatException('Unknown event type.'),
  );
}

enum ImagingModality {
  xray('xray', 'X-ray'),
  ct('ct', 'CT'),
  mri('mri', 'MRI'),
  ultrasound('ultrasound', 'Ultrasound'),
  mammogram('mammogram', 'Mammogram'),
  dexa('dexa', 'DEXA'),
  pet('pet', 'PET'),
  nuclear('nuclear', 'Nuclear'),
  fluoroscopy('fluoroscopy', 'Fluoroscopy'),
  other('other', 'Other');

  const ImagingModality(this.wire, this.label);
  final String wire;
  final String label;
  static ImagingModality fromWire(Object? value) => values.firstWhere(
    (item) => item.wire == value,
    orElse: () => throw const FormatException('Unknown modality.'),
  );
}

enum ClinicalSource { manual, backfill }

class ClinicalTiming {
  static bool _initialized = false;
  static tz.Location location(String name) {
    if (name.length > 64) throw const FormatException('Invalid time zone.');
    if (!_initialized) {
      tzdata.initializeTimeZones();
      _initialized = true;
    }
    try {
      return tz.getLocation(name);
    } catch (_) {
      throw const FormatException('Select a valid IANA time zone.');
    }
  }

  /// Convert a user-entered wall minute to an instant only if unambiguous.
  /// Reject a spring-forward gap or repeated fall-back minute; duration-only
  /// remains available so no instant is invented.
  static DateTime wallInstant(String day, int minute, String zone) {
    final date = HealthRecordDraft.parseDate(day);
    if (date == null || minute < 0 || minute >= 1440) {
      throw const FormatException('Invalid local date or time.');
    }
    final location = ClinicalTiming.location(zone);
    final wall = DateTime.utc(
      date.year,
      date.month,
      date.day,
      minute ~/ 60,
      minute % 60,
    );
    final offsets = <int>{};
    for (var hours = -30; hours <= 30; hours++) {
      offsets.add(
        tz.TZDateTime.from(
          wall.add(Duration(hours: hours)),
          location,
        ).timeZoneOffset.inMilliseconds,
      );
    }
    final possible = <DateTime>{};
    for (final offset in offsets) {
      final instant = wall.subtract(Duration(milliseconds: offset));
      final local = tz.TZDateTime.from(instant, location);
      if (local.year == date.year &&
          local.month == date.month &&
          local.day == date.day &&
          local.hour == minute ~/ 60 &&
          local.minute == minute % 60 &&
          local.second == 0) {
        possible.add(instant);
      }
    }
    if (possible.length != 1) {
      throw const FormatException(
        'That local time is skipped or repeated. Enter duration only or choose an unambiguous time.',
      );
    }
    return possible.single;
  }

  static DateTime local(DateTime instant, String zone) =>
      tz.TZDateTime.from(instant, location(zone));

  /// Date-only completed events follow the server's Denver fallback.
  static DateTime completedDay(DateTime instant, String? timezone) =>
      local(instant, timezone ?? 'America/Denver');
}

/// Explicitly completed event. No scheduled/reminder state. All timing fields
/// retain null vs known values. UUID minted once per draft, reused on retry.
class HealthRecordDraft {
  final String clientEventId;
  final HealthRecordKind kind;
  final String localDate;
  final ImagingModality? modality;
  final String? timezone;
  final DateTime? startAt;
  final DateTime? endAt;
  final int? durationMinutes;
  final ClinicalSource source;
  final String? providerLabel;
  final String? facilityLabel;

  const HealthRecordDraft._({
    required this.clientEventId,
    required this.kind,
    required this.localDate,
    this.modality,
    this.timezone,
    this.startAt,
    this.endAt,
    this.durationMinutes,
    required this.source,
    this.providerLabel,
    this.facilityLabel,
  });

  static String dateKey(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
  static DateTime? parseDate(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return null;
    final date = DateTime.tryParse('${value}T00:00:00Z');
    return date != null && dateKey(date) == value ? date : null;
  }

  static String? _label(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    if (value.trim().length > 120) {
      throw const FormatException('Private label is too long.');
    }
    return value.trim();
  }

  factory HealthRecordDraft.completed({
    required HealthRecordKind kind,
    required String localDate,
    required bool confirmedCompleted,
    String? clientEventId,
    ImagingModality? modality,
    String? timezone,
    DateTime? startAt,
    DateTime? endAt,
    int? durationMinutes,
    ClinicalSource source = ClinicalSource.manual,
    String? providerLabel,
    String? facilityLabel,
    DateTime? now,
  }) {
    final day = parseDate(localDate);
    if (!confirmedCompleted) {
      throw const FormatException('Confirm this event actually took place.');
    }
    if (day == null || day.year < 1900) {
      throw const FormatException('Choose a valid completed date.');
    }
    final today = dateKey(
      ClinicalTiming.completedDay(now ?? DateTime.now(), timezone),
    );
    if (localDate.compareTo(today) > 0) {
      throw const FormatException('Choose a date that has already occurred.');
    }
    if ((kind == HealthRecordKind.imaging) != (modality != null)) {
      throw const FormatException(
        'Choose imaging modality for imaging events only.',
      );
    }
    if ((startAt == null) != (endAt == null) ||
        (startAt != null && timezone == null)) {
      throw const FormatException(
        'Actual start and end times require a time zone and both values.',
      );
    }
    if (durationMinutes != null &&
        (durationMinutes < 1 || durationMinutes > 44640)) {
      throw const FormatException('Enter 1–44640 actual minutes.');
    }
    if (startAt != null && endAt != null) {
      final span = endAt.difference(startAt);
      final endDate = dateKey(ClinicalTiming.local(endAt, timezone!));
      final tomorrow = dateKey(day.add(const Duration(days: 1)));
      if (span <= Duration.zero ||
          span > const Duration(minutes: 44640) ||
          dateKey(ClinicalTiming.local(startAt, timezone)) != localDate ||
          (endDate != localDate && endDate != tomorrow) ||
          (durationMinutes != null &&
              (span.inMilliseconds / 60000).round() - durationMinutes > 1) ||
          (durationMinutes != null &&
              durationMinutes - (span.inMilliseconds / 60000).round() > 1) ||
          endAt.isAfter(now ?? DateTime.now())) {
        throw const FormatException(
          'Actual timing must have ended and match the date and duration.',
        );
      }
    }
    final id = clientEventId ?? generateUuidV4();
    // Existing server identifiers are opaque; newly minted identifiers are v4.
    if (id.isEmpty || id.length > 128) {
      throw const FormatException('Invalid event identifier.');
    }
    return HealthRecordDraft._(
      clientEventId: id,
      kind: kind,
      localDate: localDate,
      modality: modality,
      timezone: timezone,
      startAt: startAt?.toUtc(),
      endAt: endAt?.toUtc(),
      durationMinutes: durationMinutes,
      source: source,
      providerLabel: _label(providerLabel),
      facilityLabel: _label(facilityLabel),
    );
  }

  Map<String, dynamic> toPayload({bool create = true}) => {
    if (create) 'client_event_id': clientEventId,
    'confirmed_completed': true,
    'category': kind.wire,
    'imaging_modality': modality?.wire,
    'event_date': localDate,
    'tz_id': timezone,
    'start_at': startAt?.toIso8601String(),
    'end_at': endAt?.toIso8601String(),
    'duration_minutes': durationMinutes,
    'source': source.name,
    if (providerLabel != null) 'provider': {'label': providerLabel},
    if (facilityLabel != null) 'facility': {'label': facilityLabel},
  };
}

class HealthRecord {
  final String id;
  final HealthRecordDraft event;
  final int revision;
  final bool hasProviderIdentity;
  final bool hasFacilityIdentity;
  final String? privateProviderLabel;
  final String? privateFacilityLabel;
  final int? effectiveDurationMinutes;

  const HealthRecord({
    required this.id,
    required this.event,
    this.revision = 1,
    this.hasProviderIdentity = false,
    this.hasFacilityIdentity = false,
    this.privateProviderLabel,
    this.privateFacilityLabel,
    this.effectiveDurationMinutes,
  });

  // PATCH is full replacement; do not attempt to reconstruct a private key
  // from a label or drop a sealed identity. Delete is explicit and safe.
  bool get hasIdentity => hasProviderIdentity || hasFacilityIdentity;
  bool get canEdit => !hasIdentity;
  bool canEditWith(bool preservationSupported) =>
      !hasIdentity || preservationSupported;

  factory HealthRecord.fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('Invalid event response.');
    String requireString(String key) {
      final v = raw[key];
      if (v is! String || v.isEmpty) {
        throw const FormatException('Invalid event response.');
      }
      return v;
    }

    String? optionalString(String key) {
      final v = raw[key];
      if (v != null && v is! String) {
        throw const FormatException('Invalid event response.');
      }
      return v as String?;
    }

    int? optionalInt(String key) {
      final v = raw[key];
      if (v != null && v is! int) {
        throw const FormatException('Invalid event response.');
      }
      return v as int?;
    }

    final revision = optionalInt('revision');
    final provider = raw['has_provider_identity'];
    final facility = raw['has_facility_identity'];
    if (revision == null ||
        revision < 1 ||
        provider is! bool ||
        facility is! bool) {
      throw const FormatException('Invalid event response.');
    }
    final modality = optionalString('imaging_modality');
    final start = optionalString('start_at');
    final end = optionalString('end_at');
    final event = HealthRecordDraft.completed(
      kind: HealthRecordKind.fromWire(raw['category']),
      localDate: requireString('event_date'),
      clientEventId: requireString('client_event_id'),
      confirmedCompleted: true,
      modality: modality == null ? null : ImagingModality.fromWire(modality),
      timezone: optionalString('tz_id'),
      startAt: start == null ? null : DateTime.parse(start),
      endAt: end == null ? null : DateTime.parse(end),
      durationMinutes: optionalInt('duration_minutes'),
      source: ClinicalSource.values.firstWhere(
        (v) => v.name == raw['source'],
        orElse: () => throw const FormatException('Invalid event response.'),
      ),
      // Owner labels are stored separately for the private editor only.
      // The replacement payload never reconstructs an opaque key.
    );
    return HealthRecord(
      id: requireString('id'),
      event: event,
      revision: revision,
      hasProviderIdentity: provider,
      hasFacilityIdentity: facility,
      privateProviderLabel: optionalString('provider_label'),
      privateFacilityLabel: optionalString('facility_label'),
      effectiveDurationMinutes: optionalInt('effective_duration_minutes'),
    );
  }
}

enum HealthRecordsFreshness { live, saved }

class HealthRecordsSnapshot {
  final List<HealthRecord> records;
  final HealthRecordsFreshness freshness;
  final DateTime? asOf;
  HealthRecordsSnapshot({
    required Iterable<HealthRecord> records,
    required this.freshness,
    this.asOf,
  }) : records = List.unmodifiable(records);
  bool get editable => freshness == HealthRecordsFreshness.live;
}

class ClinicalMcpGrant {
  final bool enabled;
  final int version;
  final bool identityPreservationSupported;
  const ClinicalMcpGrant(
    this.enabled,
    this.version, {
    this.identityPreservationSupported = false,
  });
  factory ClinicalMcpGrant.fromJson(Map<String, dynamic> body) {
    final enabled = body['enabled'], version = body['grant_version'];
    if (enabled is! bool || version is! int || version < 0) {
      throw const FormatException('Invalid grant response.');
    }
    return ClinicalMcpGrant(
      enabled,
      version,
      identityPreservationSupported:
          body['identity_preservation_supported'] == true,
    );
  }
}
