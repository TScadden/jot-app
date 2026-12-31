import 'package:flutter/foundation.dart';

import 'appointment_models.dart';

/// One instance is bound to one authenticated generation, exactly like
/// [HealthRecordsRepository]. Failures surface as
/// [ClinicalEventException] codes; nothing here ever fabricates
/// success or a guessed empty list.
abstract class AppointmentsRepository extends ChangeNotifier {
  bool get active;
  Future<AppointmentsSnapshot> read();
  Future<void> create(AppointmentDraft draft);
  Future<void> update(Appointment appointment, AppointmentDraft draft);

  /// Deletes the row AND remembers its client key as dismissed, so a
  /// later calendar import does not bring it back.
  Future<void> dismiss(Appointment appointment);
}
