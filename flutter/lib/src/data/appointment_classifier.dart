import 'health_record_models.dart';

/// Decides whether a calendar event is a healthcare appointment, and
/// which care category it looks like.
///
/// Deliberately conservative: the import only ever creates a row for a
/// title that matches a healthcare term. A lunch, a flight or a
/// standup never becomes a health appointment, and a non-match is
/// never "imported as Other" — it is simply left alone. A match whose
/// category is ambiguous imports with a null category, which the
/// Appointments card shows as "Appointment".
class AppointmentClassifier {
  const AppointmentClassifier();

  /// Terms that make an event healthcare at all, mapped to the
  /// category they imply. Order matters: the first matching entry
  /// wins, so specific terms sit above general ones.
  static const List<({String term, HealthRecordKind? kind})> _terms = [
    // Emergency / hospital
    (term: 'emergency room', kind: HealthRecordKind.er),
    (term: 'er visit', kind: HealthRecordKind.er),
    (term: 'urgent care', kind: HealthRecordKind.urgentCare),
    (term: 'hospital', kind: HealthRecordKind.hospital),
    (term: 'admission', kind: HealthRecordKind.hospital),
    // Imaging
    (term: 'mri', kind: HealthRecordKind.imaging),
    (term: 'ct scan', kind: HealthRecordKind.imaging),
    (term: 'cat scan', kind: HealthRecordKind.imaging),
    (term: 'x-ray', kind: HealthRecordKind.imaging),
    (term: 'xray', kind: HealthRecordKind.imaging),
    (term: 'ultrasound', kind: HealthRecordKind.imaging),
    (term: 'mammogram', kind: HealthRecordKind.imaging),
    (term: 'dexa', kind: HealthRecordKind.imaging),
    (term: 'pet scan', kind: HealthRecordKind.imaging),
    (term: 'imaging', kind: HealthRecordKind.imaging),
    (term: 'echocardiogram', kind: HealthRecordKind.imaging),
    (term: 'echo', kind: HealthRecordKind.imaging),
    // Procedures
    (term: 'surgery', kind: HealthRecordKind.procedure),
    (term: 'procedure', kind: HealthRecordKind.procedure),
    (term: 'colonoscopy', kind: HealthRecordKind.procedure),
    (term: 'endoscopy', kind: HealthRecordKind.procedure),
    (term: 'biopsy', kind: HealthRecordKind.procedure),
    (term: 'injection', kind: HealthRecordKind.procedure),
    (term: 'nerve block', kind: HealthRecordKind.procedure),
    (term: 'blood draw', kind: HealthRecordKind.procedure),
    (term: 'lab work', kind: HealthRecordKind.procedure),
    (term: 'labs', kind: HealthRecordKind.procedure),
    (term: 'phlebotomy', kind: HealthRecordKind.procedure),
    // Infusion
    (term: 'infusion', kind: HealthRecordKind.infusion),
    (term: 'iv therapy', kind: HealthRecordKind.infusion),
    (term: 'saline', kind: HealthRecordKind.infusion),
    (term: 'chemo', kind: HealthRecordKind.infusion),
    // Virtual
    (term: 'telehealth', kind: HealthRecordKind.virtualVisit),
    (term: 'telemedicine', kind: HealthRecordKind.virtualVisit),
    (term: 'virtual visit', kind: HealthRecordKind.virtualVisit),
    (term: 'video visit', kind: HealthRecordKind.virtualVisit),
    // Office visits and the people who hold them
    (term: 'appointment', kind: null),
    (term: 'appt', kind: null),
    (term: 'follow-up', kind: null),
    (term: 'follow up', kind: null),
    (term: 'check-up', kind: HealthRecordKind.officeVisit),
    (term: 'checkup', kind: HealthRecordKind.officeVisit),
    (term: 'physical', kind: HealthRecordKind.officeVisit),
    (term: 'doctor', kind: HealthRecordKind.officeVisit),
    (term: 'dr.', kind: HealthRecordKind.officeVisit),
    (term: 'clinic', kind: HealthRecordKind.officeVisit),
    (term: 'dentist', kind: HealthRecordKind.officeVisit),
    (term: 'dental', kind: HealthRecordKind.officeVisit),
    (term: 'orthodontist', kind: HealthRecordKind.officeVisit),
    (term: 'optometrist', kind: HealthRecordKind.officeVisit),
    (term: 'ophthalmologist', kind: HealthRecordKind.officeVisit),
    (term: 'eye exam', kind: HealthRecordKind.officeVisit),
    (term: 'dermatologist', kind: HealthRecordKind.officeVisit),
    (term: 'cardiologist', kind: HealthRecordKind.officeVisit),
    (term: 'neurologist', kind: HealthRecordKind.officeVisit),
    (term: 'rheumatologist', kind: HealthRecordKind.officeVisit),
    (term: 'gastroenterologist', kind: HealthRecordKind.officeVisit),
    (term: 'allergist', kind: HealthRecordKind.officeVisit),
    (term: 'immunologist', kind: HealthRecordKind.officeVisit),
    (term: 'endocrinologist', kind: HealthRecordKind.officeVisit),
    (term: 'pulmonologist', kind: HealthRecordKind.officeVisit),
    (term: 'urologist', kind: HealthRecordKind.officeVisit),
    (term: 'obgyn', kind: HealthRecordKind.officeVisit),
    (term: 'ob/gyn', kind: HealthRecordKind.officeVisit),
    (term: 'pediatrician', kind: HealthRecordKind.officeVisit),
    (term: 'psychiatrist', kind: HealthRecordKind.officeVisit),
    (term: 'therapist', kind: HealthRecordKind.officeVisit),
    (term: 'therapy', kind: HealthRecordKind.officeVisit),
    (term: 'counseling', kind: HealthRecordKind.officeVisit),
    (term: 'physical therapy', kind: HealthRecordKind.officeVisit),
    (term: 'chiropractor', kind: HealthRecordKind.officeVisit),
    (term: 'acupuncture', kind: HealthRecordKind.officeVisit),
    (term: 'massage therapy', kind: HealthRecordKind.officeVisit),
    (term: 'vaccine', kind: HealthRecordKind.officeVisit),
    (term: 'vaccination', kind: HealthRecordKind.officeVisit),
    (term: 'immunization', kind: HealthRecordKind.officeVisit),
    (term: 'flu shot', kind: HealthRecordKind.officeVisit),
    (term: 'screening', kind: HealthRecordKind.officeVisit),
    (term: 'consult', kind: HealthRecordKind.officeVisit),
    (term: 'specialist', kind: HealthRecordKind.officeVisit),
    (term: 'medical', kind: HealthRecordKind.officeVisit),
  ];

  /// Titles that carry a healthcare word but are plainly not care.
  /// Checked before the term list.
  static const List<String> _excluded = [
    'doctor who',
    'doctor strange',
    'therapy session with the team',
    'retail therapy',
    'appointment setter',
    'pt meeting',
  ];

  /// True when the title reads like a healthcare appointment.
  bool isHealthcare(String? title) => match(title) != null;

  /// The matching term and its implied category, or null for a title
  /// that is not healthcare. The returned `kind` can itself be null
  /// when the term says "appointment" without saying what kind.
  ({String term, HealthRecordKind? kind})? match(String? title) {
    final text = (title ?? '').toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (text.trim().isEmpty) return null;
    for (final bad in _excluded) {
      if (text.contains(bad)) return null;
    }
    ({String term, HealthRecordKind? kind})? vague;
    for (final entry in _terms) {
      if (!_contains(text, entry.term)) continue;
      // A term that names a category wins over a bare "appointment",
      // wherever the two sit in the list.
      if (entry.kind != null) return entry;
      vague ??= entry;
    }
    return vague;
  }

  /// Word-boundary-ish containment, so "labs" does not match
  /// "collaboration" and "echo" does not match "echoes".
  static bool _contains(String text, String term) {
    var index = text.indexOf(term);
    while (index >= 0) {
      final beforeOk = index == 0 || !_isWord(text.codeUnitAt(index - 1));
      final end = index + term.length;
      final afterOk = end >= text.length || !_isWord(text.codeUnitAt(end));
      if (beforeOk && afterOk) return true;
      index = text.indexOf(term, index + 1);
    }
    return false;
  }

  static bool _isWord(int unit) =>
      (unit >= 97 && unit <= 122) || // a-z
      (unit >= 65 && unit <= 90) || // A-Z
      (unit >= 48 && unit <= 57); // 0-9
}
