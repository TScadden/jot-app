import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';

void main() {
  final now = DateTime(2026, 12, 23);
  HealthRecordDraft validate({
    String date = '2026-12-22',
    bool completed = true,
    int? duration,
    int? time,
    String? zone,
    String? category,
  }) => HealthRecordDraft.completed(
    kind: HealthRecordKind.visit,
    localDate: date,
    confirmedCompleted: completed,
    durationMinutes: duration,
    minuteOfDay: time,
    timezone: zone,
    category: category,
    now: now,
  );

  test('manual completion and civil date both required', () {
    expect(() => validate(completed: false), throwsFormatException);
    for (final date in ['', '2026-02-30', '2026-12-24', '2026-12-01T00:00Z']) {
      expect(() => validate(date: date), throwsFormatException);
    }
    expect(validate().localDate, '2026-12-22');
  });

  test('missing timing or duration stays missing, not midnight or zero', () {
    final value = validate();
    expect(value.minuteOfDay, isNull);
    expect(value.timezone, isNull);
    expect(value.durationMinutes, isNull);
    final midnight = validate(time: 0, zone: 'America/Chicago', duration: 5);
    expect(midnight.minuteOfDay, 0);
    expect(midnight.durationMinutes, 5);
  });

  test('rejects implausible enum and invalid optional values', () {
    expect(() => validate(duration: 0), throwsFormatException);
    expect(() => validate(time: 1440), throwsFormatException);
    expect(() => validate(zone: 'free text'), throwsFormatException);
    expect(() => validate(category: 'MRI'), throwsFormatException);
  });

  test('saved empty does not grant write authority', () {
    expect(
      HealthRecordsSnapshot(
        records: const [],
        freshness: HealthRecordsFreshness.saved,
      ).editable,
      isFalse,
    );
    expect(
      HealthRecordsSnapshot(
        records: const [],
        freshness: HealthRecordsFreshness.live,
      ).editable,
      isTrue,
    );
  });
}
