/// Local view model only. Server wire names and enumerations belong to the
/// authenticated adapter once the server contract is approved.
enum HealthRecordKind { visit, imaging, procedure, infusion }

extension HealthRecordKindLabel on HealthRecordKind {
  String get label => switch (this) {
    HealthRecordKind.visit => 'Visit',
    HealthRecordKind.imaging => 'Imaging',
    HealthRecordKind.procedure => 'Procedure',
    HealthRecordKind.infusion => 'Infusion',
  };

  List<String> get categories => switch (this) {
    HealthRecordKind.visit => const [
      'Office',
      'Telehealth',
      'Urgent care',
      'Emergency',
      'Other',
    ],
    HealthRecordKind.imaging => const [
      'MRI',
      'CT',
      'X-ray',
      'Ultrasound',
      'Other',
    ],
    HealthRecordKind.procedure => const ['Other'],
    HealthRecordKind.infusion => const ['Other'],
  };
}

/// A manually confirmed completed healthcare event. No scheduled, inferred,
/// or reminder-derived rows. A date is a local civil date, not an instant.
class HealthRecordDraft {
  final HealthRecordKind kind;
  final String localDate;
  final String? category;
  final int? minuteOfDay;
  final String? timezone;
  final int? durationMinutes;

  const HealthRecordDraft._({
    required this.kind,
    required this.localDate,
    this.category,
    this.minuteOfDay,
    this.timezone,
    this.durationMinutes,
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

  factory HealthRecordDraft.completed({
    required HealthRecordKind kind,
    required String localDate,
    required bool confirmedCompleted,
    String? category,
    int? minuteOfDay,
    String? timezone,
    int? durationMinutes,
    DateTime? now,
  }) {
    final day = parseDate(localDate);
    final today = dateKey(now ?? DateTime.now());
    if (!confirmedCompleted) {
      throw const FormatException('Confirm this event actually took place.');
    }
    if (day == null || day.year < 1900 || localDate.compareTo(today) > 0) {
      throw const FormatException('Choose a valid completed date.');
    }
    if (category != null && !kind.categories.contains(category)) {
      throw const FormatException('Choose a listed category.');
    }
    if (minuteOfDay != null && (minuteOfDay < 0 || minuteOfDay >= 1440)) {
      throw const FormatException('Choose a valid actual time.');
    }
    // Never silently convert an unzoned wall time to the current device zone.
    // The server adapter must validate this optional identifier against tzdb.
    if (timezone != null &&
        (timezone.length > 80 ||
            !RegExp(r'^(UTC|[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)+)$')
                .hasMatch(timezone))) {
      throw const FormatException(
        'Enter an IANA time zone, or leave it blank.',
      );
    }
    if (durationMinutes != null &&
        (durationMinutes <= 0 || durationMinutes > 525600)) {
      throw const FormatException('Enter a positive duration in minutes.');
    }
    return HealthRecordDraft._(
      kind: kind,
      localDate: localDate,
      category: category,
      minuteOfDay: minuteOfDay,
      timezone: timezone,
      durationMinutes: durationMinutes,
    );
  }
}

/// Stable opaque id assigned by the repository, never guessed by the UI.
class HealthRecord {
  final String id;
  final HealthRecordDraft event;
  const HealthRecord({required this.id, required this.event});
}

enum HealthRecordsFreshness { live, saved }

/// Saved data is an owner-fenced display snapshot, not a write authority.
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
