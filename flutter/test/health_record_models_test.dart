import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';

void main() {
  final now = DateTime.utc(2026, 12, 23, 20);
  HealthRecordDraft make({
    String date = '2026-12-22',
    bool completed = true,
    HealthRecordKind kind = HealthRecordKind.officeVisit,
    ImagingModality? modality,
    int? duration,
    DateTime? start,
    DateTime? end,
    String? zone,
    ClinicalSource source = ClinicalSource.manual,
  }) => HealthRecordDraft.completed(
    kind: kind,
    localDate: date,
    confirmedCompleted: completed,
    modality: modality,
    durationMinutes: duration,
    startAt: start,
    endAt: end,
    timezone: zone,
    source: source,
    now: now,
  );

  test('exact closed categories and modalities', () {
    expect(HealthRecordKind.values.map((v) => v.wire), [
      'office_visit',
      'virtual_visit',
      'urgent_care',
      'er',
      'hospital',
      'imaging',
      'procedure',
      'infusion',
    ]);
    expect(ImagingModality.values.map((v) => v.wire), [
      'xray',
      'ct',
      'mri',
      'ultrasound',
      'mammogram',
      'dexa',
      'pet',
      'nuclear',
      'fluoroscopy',
      'other',
    ]);
    expect(() => make(kind: HealthRecordKind.imaging), throwsFormatException);
    expect(() => make(modality: ImagingModality.mri), throwsFormatException);
  });
  test('confirmed date and null timing required; stable UUID', () {
    expect(() => make(completed: false), throwsFormatException);
    for (final date in ['', '2026-02-30', '2026-12-24']) {
      expect(() => make(date: date), throwsFormatException);
    }
    final d = make(source: ClinicalSource.backfill);
    expect(isUuidV4(d.clientEventId), isTrue);
    expect(d.toPayload()['client_event_id'], d.toPayload()['client_event_id']);
    expect(d.toPayload()['confirmed_completed'], true);
    expect(d.toPayload()['source'], 'backfill');
    expect(d.toPayload()['start_at'], isNull);
    expect(d.toPayload()['duration_minutes'], isNull);
  });
  test('duration bounds and complete paired actual instants', () {
    expect(() => make(duration: 0), throwsFormatException);
    expect(() => make(duration: 44641), throwsFormatException);
    final start = DateTime.utc(2026, 12, 23, 5, 30);
    final end = DateTime.utc(2026, 12, 23, 6, 30);
    expect(() => make(start: start), throwsFormatException);
    expect(() => make(start: start, end: end), throwsFormatException);
    expect(
      () => make(start: start, end: end, zone: 'America/Chicago', duration: 20),
      throwsFormatException,
    );
    expect(
      make(
        start: start,
        end: end,
        zone: 'America/Chicago',
        duration: 60,
      ).toPayload()['end_at'],
      end.toIso8601String(),
    );
    expect(() => make(zone: 'not/a/zone'), throwsFormatException);
  });
  test('DST gaps and folds are not silently guessed', () {
    expect(
      () => ClinicalTiming.wallInstant('2026-03-08', 150, 'America/Chicago'),
      throwsFormatException,
    );
    expect(
      () => ClinicalTiming.wallInstant('2026-11-01', 90, 'America/Chicago'),
      throwsFormatException,
    );
    expect(
      ClinicalTiming.wallInstant('2026-03-08', 210, 'America/Chicago'),
      DateTime.utc(2026, 3, 8, 8, 30),
    );
  });
}
