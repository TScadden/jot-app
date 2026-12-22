import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';

/// Encrypted display snapshots of successful own-account Labs reads.
/// Never used for AI generation, sharing authorization or mutations.
/// A cache entry is valid only for the current authenticated generation.
class LabsOfflineCache {
  static const storageKey = 'labs_offline_cache_v1';
  static const _storage = FlutterSecureStorage();
  static const _listKey = '/api/labs/reports';
  static const _maxBytes = 512 * 1024;
  static const _maxEntries = 32;

  // The UI's list, opened details and opened trends are the only callers.
  static Future<PatternsCacheEpoch?> capture() async {
    try {
      return await PatternsCacheSession.capture();
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> read(String path) async {
    try {
      return await PatternsCacheSession.read<Map<String, dynamic>?>((epoch) async {
        final entries = await _readEntries(epoch);
        final entry = entries[path];
        return entry is Map<String, dynamic> ? entry : null;
      });
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>> _readEntries(
      PatternsCacheEpoch epoch) async {
    final raw = await _storage.read(key: storageKey);
    if (raw == null || raw.isEmpty) return {};
    final body = jsonDecode(raw);
    if (body is! Map ||
        body['owner'] != epoch.owner ||
        body['generation'] != epoch.generation ||
        body['entries'] is! Map<String, dynamic>) {
      return {};
    }
    return Map<String, dynamic>.of(body['entries'] as Map<String, dynamic>);
  }

  /// A failed refresh never updates the snapshot. No payload is logged.
  /// The session lock fences late responses from a departed account.
  static Future<void> record(
      PatternsCacheEpoch? epoch, String path, Map<String, dynamic> body,
      {required bool Function() isLatest}) async {
    if (epoch == null || !isLatest()) return;
    try {
      await PatternsCacheSession.runIfCurrent(epoch, () async {
        if (!isLatest()) return;
        Map<String, dynamic> entries;
        try {
          entries = await _readEntries(epoch);
        } catch (_) {
          entries = {};
        }
        if (!isLatest()) return;
        if (path == _listKey) {
          // A changed report inventory may invalidate older detail/trend
          // snapshots (e.g. deletion from another device).
          Set<String> ids(dynamic value) {
            final reports = value is Map ? value['reports'] : null;
            return reports is List
                ? {for (final report in reports) if (report is Map) '${report['id']}'}
                : {};
          }
          final before = ids(entries[path]);
          final after = ids(body);
          if (before.length != after.length || !before.containsAll(after)) {
            entries.clear();
          }
        }
        entries.remove(path);
        entries[path] = body;

        String encode() => jsonEncode({
              'owner': epoch.owner,
              'generation': epoch.generation,
              'entries': entries,
            });
        var raw = encode();
        while (entries.length > _maxEntries || utf8.encode(raw).length > _maxBytes) {
          // Preserve report inventory ahead of old detail/trend entries.
          final candidates = entries.keys.where((key) => key != _listKey);
          if (candidates.isEmpty) return;
          entries.remove(candidates.first);
          raw = encode();
        }
        if (!isLatest()) return;
        await _storage.write(key: storageKey, value: raw);
      });
    } catch (_) {
      // Optional display cache; never make a successful API read fail.
    }
  }

  static Future<void> invalidate(PatternsCacheEpoch? epoch) async {
    if (epoch == null) return;
    try {
      await PatternsCacheSession.runIfCurrent(
          epoch, () => _storage.delete(key: storageKey));
    } catch (_) {}
  }
}
