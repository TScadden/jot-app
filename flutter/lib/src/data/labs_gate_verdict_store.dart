import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Persisted Labs DISPLAY-gate verdict (Dec 7, 2026 — the Labs
/// tile instant-paint fix; diagnosis in
/// ~/workspace/build-labs-tile-delay/DIAGNOSIS.md).
///
/// DISPLAY CACHE ONLY. This record remembers the last DEFINITIVE
/// [LabsGate] verdict — one derived from an actual sync-pull body —
/// so the Tools tile and the Settings Labs entry can paint on the
/// first frame instead of waiting for the full sync pull, the
/// heaviest fetch in the app. It is NEVER an authorization:
///
/// - it does not open Labs data,
/// - it does not satisfy or skip any Labs API call (every Labs
///   request still goes out through the client's normal authed
///   path and is decided by the server gate, jot-server
///   src/middleware/labsAccess.js),
/// - and it never feeds the gate itself — [LabsGate] still derives
///   every decision from the pull, exactly as before. The worst a
///   stale "on" can do is paint an entry point whose screen then
///   loads — or fails to load — under the server's own verdict.
///
/// The record is `{account, on, decidedAtMs}`: the account
/// identity is supplied by [LabsGate] (the session's server user
/// ID, else its email), and a record whose account does not match
/// the signed-in account is ignored — a different account on the
/// same device never inherits the previous account's verdict.
/// The record is deleted wherever the session is destroyed:
/// SessionStore.clear() deletes this key alongside the session
/// keys, and the app flow's logout funnel clears it beside the
/// sync-pull cache invalidation.
class LabsGateVerdictStore {
  static const String storageKey = 'labs_gate_verdict_v1';

  /// The production instance (secure storage), shared by
  /// [LabsGate] and the app flow's logout funnel.
  static final LabsGateVerdictStore shared = LabsGateVerdictStore();

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
          const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  /// Test seam (the ToolOrderStore pattern): replaces the storage
  /// legs so tests never touch platform channels.
  void debugSetIO({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
    Future<void> Function(String key)? delete,
  }) {
    if (read != null) _read = read;
    if (write != null) _write = write;
    if (delete != null) _delete = delete;
  }

  /// Records a definitive verdict for [account]. Failure-isolated:
  /// a storage hiccup only costs the next cold paint its head
  /// start, so this never throws.
  Future<void> record({required String account, required bool on}) async {
    try {
      await _write(
        storageKey,
        jsonEncode({
          'account': account,
          'on': on,
          'decidedAtMs': DateTime.now().millisecondsSinceEpoch,
        }),
      );
    } catch (_) {
      // Display cache; never break the gate over it.
    }
  }

  /// The persisted verdict iff the record belongs to [account];
  /// null when there is no record, the record is malformed, or it
  /// belongs to a different account.
  Future<bool?> readForAccount(String account) async {
    try {
      final raw = await _read(storageKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if (decoded['account'] != account) return null;
      final on = decoded['on'];
      return on is bool ? on : null;
    } catch (_) {
      return null;
    }
  }

  /// Deletes the record. Failure-isolated per key, like
  /// SessionStore.clear().
  Future<void> clear() async {
    try {
      await _delete(storageKey);
    } catch (_) {}
  }
}
