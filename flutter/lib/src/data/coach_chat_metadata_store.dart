import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Device-local sidecar for immutable synced Coach messages. Contains only
/// validated source summaries and action states, never chat or record bodies.
class CoachChatMetadataStore {
  static final instance = CoachChatMetadataStore._();
  static const _key = 'tabs_coach_chat_metadata_v1';
  static const _maxRows = 180;
  static const _actions = {
    'note', 'file', 'list', 'reminder', 'medication', 'logEntry', 'counter',
    'calendar', 'calendarDelete', 'backfill',
  };

  CoachChatMetadataStore._()
      : _read = (() => const FlutterSecureStorage().read(key: _key)),
        _write = ((value) =>
            const FlutterSecureStorage().write(key: _key, value: value)),
        _delete = (() => const FlutterSecureStorage().delete(key: _key));

  CoachChatMetadataStore.withStorage(this._read, this._write, this._delete);

  final Future<String?> Function() _read;
  final Future<void> Function(String) _write;
  final Future<void> Function() _delete;

  Future<void> _tail = Future<void>.value();
  int _generation = 0;
  int get generation => _generation;

  Future<T> _queue<T>(Future<T> Function() perform) {
    final result = _tail.then((_) => perform());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static String _owner(String? email) => email?.trim().toLowerCase() ?? '';

  Future<Map<String, dynamic>> _readOwned(String owner) async {
    final raw = await _read();
    if (raw == null || raw.length > 900000) return {};
    try {
      final root = jsonDecode(raw);
      if (root is! Map<String, dynamic> ||
          root['owner'] != owner ||
          root['rows'] is! Map<String, dynamic>) {
        return {};
      }
      return Map<String, dynamic>.of(root['rows'] as Map<String, dynamic>);
    } catch (_) {
      return {};
    }
  }

  Future<Map<String, Map<String, dynamic>>> load({
    required int generation,
    required String? email,
    required String sessionId,
    required Iterable<String> messageIds,
  }) {
    final owner = _owner(email);
    if (owner.isEmpty || generation != _generation) return Future.value({});
    final ids = messageIds.toSet();
    return _queue(() async {
      if (generation != _generation) return {};
      try {
        final rows = await _readOwned(owner);
        if (generation != _generation) return {};
        final out = <String, Map<String, dynamic>>{};
        for (final id in ids) {
          final raw = rows[jsonEncode([sessionId, id])];
          if (raw is Map<String, dynamic>) out[id] = raw;
        }
        return out;
      } catch (_) {
        return {};
      }
    });
  }

  /// [evidence] is produced by the app's strict typed CoachEvidence parser,
  /// then serialized back to known fields. Store no unsanitized server JSON.
  Future<bool> save({
    required int generation,
    required String? email,
    required String sessionId,
    required String messageId,
    List<Map<String, Object?>>? evidence,
    String? action,
    String? resolution,
  }) {
    final owner = _owner(email);
    if (owner.isEmpty || generation != _generation ||
        sessionId.isEmpty || sessionId.length > 100 ||
        messageId.isEmpty || messageId.length > 100) {
      return Future.value(false);
    }
    final isResolution = _actions.contains(action) &&
        (resolution == 'APPROVED' || resolution == 'DENIED');
    if ((evidence == null || evidence.isEmpty) && !isResolution) {
      return Future.value(false);
    }
    return _queue(() async {
      if (generation != _generation) return false;
      try {
        final rows = await _readOwned(owner);
        if (generation != _generation) return false;
        final id = jsonEncode([sessionId, messageId]);
        final previous = rows.remove(id);
        final row = previous is Map<String, dynamic>
            ? Map<String, dynamic>.of(previous)
            : <String, dynamic>{};
        if (evidence != null && evidence.isNotEmpty) {
          row['evidence'] = evidence.take(6).toList();
        }
        if (isResolution) {
          final old = row['resolutions'];
          final resolutions = old is Map<String, dynamic>
              ? Map<String, dynamic>.of(old)
              : <String, dynamic>{};
          resolutions[action!] = resolution;
          row['resolutions'] = resolutions;
        }
        rows[id] = row;
        while (rows.length > _maxRows) {
          rows.remove(rows.keys.first);
        }
        await _write(jsonEncode({'owner': owner, 'rows': rows}));
        return generation == _generation;
      } catch (_) {
        return false;
      }
    });
  }

  /// Invalidate existing screens immediately, and serialize disk deletion
  /// after writes already in flight, so sign-out cannot resurrect old state.
  Future<void> clear() {
    _generation++;
    return _queue(() async {
      try {
        await _delete();
      } catch (_) {
        // Different-owner reads are still fenced by the envelope.
      }
    });
  }
}
