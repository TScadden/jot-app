import 'package:flutter/foundation.dart';

import 'health_record_models.dart';

/// One repository instance is bound to one authenticated generation.
/// Production adapter intentionally deferred pending the API contract.
/// Adapter must fence each read/write and response by captured owner epoch;
/// notify synchronously on invalidation (or dispose the route), never expose
/// another session's cached data, and never trust an owner id from the UI.
/// Return a saved snapshot only for a successful same-owner cached read.
/// Throws mean unavailable, not empty; no offline write queue in this draft.
abstract class HealthRecordsRepository extends ChangeNotifier {
  bool get active;

  Future<HealthRecordsSnapshot> read();
  Future<void> create(HealthRecordDraft draft);
  Future<void> update(String id, HealthRecordDraft draft);
  Future<void> delete(String id);
}
