import 'package:flutter/foundation.dart';

import 'health_record_models.dart';

class ClinicalEventException implements Exception {
  final String code;
  const ClinicalEventException(this.code);
  bool get conflict => code == 'conflict';
  bool get uncertain => code == 'transport';
  @override
  String toString() => 'ClinicalEventException($code)';
}

/// One instance is bound to one authenticated generation.
abstract class HealthRecordsRepository extends ChangeNotifier {
  bool get active;
  bool get supportsIdentityPreservation => false;
  Future<HealthRecordsSnapshot> read();
  Future<void> create(HealthRecordDraft draft);
  Future<void> update(HealthRecord record, HealthRecordDraft draft);
  Future<void> delete(HealthRecord record);
  Future<ClinicalMcpGrant> readGrant();
  Future<ClinicalMcpGrant> setGrant(bool enabled);
}
