import 'dart:convert';

/// Cursor protocol reducer. This is independent of transport/session storage.
/// Only a complete snapshot followed by its first complete delta (or a
/// subsequent complete delta) is returned to the existing pull consumers.
typedef SyncJson = Map<String, dynamic>;
typedef SyncPage = ({int status, SyncJson? body});

const syncCollections = [
  'entries', 'categories', 'insights', 'coachSessions', 'coachMessages',
  'documents',
];

class CursorPullCheckpoint {
  final String cursor;
  final bool snapshot;
  final int? profileRevision;
  final SyncJson _body;

  CursorPullCheckpoint._(this.cursor, this.snapshot, this.profileRevision,
      this._body);

  factory CursorPullCheckpoint.start() => CursorPullCheckpoint._(
      'START', true, null, {
        for (final name in syncCollections) name: <SyncJson>[],
      });

  static SyncJson _object(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Invalid sync object');
    }
    return value;
  }

  static SyncJson _copy(SyncJson value) =>
      _object(jsonDecode(jsonEncode(value)));

  /// IDs are never parsed numerically for entries, or collapsed across
  /// different identity schemes for categories.
  static String _key(String collection, SyncJson row) {
    if (collection == 'categories') {
      final clientId = row['clientId'];
      if (clientId is String && clientId.isNotEmpty) return 'u:$clientId';
      final id = row['id'];
      if (id is int) return 'i:$id';
      throw const FormatException('Invalid category identity');
    }
    final id = row['id'];
    if (id is String && id.isNotEmpty) return id;
    if (collection != 'entries' && id is int) return id.toString();
    throw const FormatException('Missing sync identity');
  }

  static List<SyncJson> _rows(SyncJson value, String name) {
    final raw = value[name];
    if (raw is! List) throw const FormatException('Missing sync collection');
    final rows = <SyncJson>[];
    final keys = <String>{};
    for (final item in raw) {
      final row = _object(item);
      if (!keys.add(_key(name, row))) {
        throw const FormatException('Duplicate sync identity');
      }
      rows.add(row);
    }
    return rows;
  }

  static void _validateAccountFlags(SyncJson value) {
    if (value['isUnlimited'] is! bool || value['isAdmin'] is! bool) {
      throw const FormatException('Missing entitlement flags');
    }
    for (final field in ['nickname', 'tag']) {
      if (value[field] != null && value[field] is! String) {
        throw const FormatException('Invalid account flag');
      }
    }
  }

  /// A durable checkpoint contains data and the exact opaque cursor together.
  /// Never serialize an auth token. Scope is an account ID plus backend origin.
  SyncJson toJson(String scope) => {
    'schema': 1, 'scope': scope, 'cursor': cursor, 'snapshot': snapshot,
    'profileRevision': profileRevision, 'body': _copy(_body),
  };

  static CursorPullCheckpoint? restore(SyncJson json, String scope) {
    try {
      if (json['schema'] != 1 || json['scope'] != scope) return null;
      final cursor = json['cursor'];
      final snapshot = json['snapshot'];
      final revision = json['profileRevision'];
      if (cursor is! String || cursor.isEmpty || cursor == 'START' ||
          snapshot is! bool || revision is! int || revision < 0) {
        return null;
      }
      final body = _copy(_object(json['body']));
      for (final name in syncCollections) {
        _rows(body, name);
      }
      _validateAccountFlags(body);
      if (!body.containsKey('profile') ||
          (body['profile'] != null &&
              body['profile'] is! Map<String, dynamic>)) {
        return null;
      }
      return CursorPullCheckpoint._(cursor, snapshot, revision, body);
    } catch (_) {
      return null;
    }
  }

  CursorPullCheckpoint apply(SyncJson page) {
    if (page['resetRequired'] != false ||
        page['syncMode'] != (snapshot ? 'snapshot' : 'delta')) {
      throw const FormatException('Unexpected sync page');
    }
    final next = page['nextCursor'];
    final more = page['hasMore'];
    if (next is! String || next.isEmpty || next == 'START' ||
        more is! bool || (more && next == cursor) ||
        (snapshot && next == cursor)) {
      throw const FormatException('Invalid next cursor');
    }
    _validateAccountFlags(page);
    final body = _copy(_body);
    final indexed = <String, Map<String, SyncJson>>{
      for (final name in syncCollections)
        name: {for (final row in _rows(body, name)) _key(name, row): row},
    };
    final tombstones = page['tombstones'];
    if (tombstones is! List || (snapshot && tombstones.isNotEmpty)) {
      throw const FormatException('Invalid tombstones');
    }
    for (final item in tombstones) {
      final tombstone = _object(item);
      final collection = tombstone['collection'];
      if (collection is! String || !indexed.containsKey(collection)) {
        throw const FormatException('Unknown sync collection');
      }
      indexed[collection]!.remove(_key(collection, tombstone));
    }
    for (final name in syncCollections) {
      for (final row in _rows(page, name)) {
        indexed[name]![_key(name, row)] = _copy(row);
      }
      body[name] = indexed[name]!.values.toList();
    }
    var revision = profileRevision;
    final pageRevision = page['profileRevision'];
    if (pageRevision != null && (pageRevision is! int || pageRevision < 0)) {
      throw const FormatException('Invalid profile revision');
    }
    if (page.containsKey('profile')) {
      if (pageRevision is! int) {
        throw const FormatException('Missing profile revision');
      }
      final profile = page['profile'];
      if (profile != null && profile is! Map<String, dynamic>) {
        throw const FormatException('Invalid profile');
      }
      if (revision == null || pageRevision >= revision) {
        body['profile'] = profile == null ? null : _copy(_object(profile));
        revision = pageRevision;
      }
    } else if (cursor == 'START' || revision == null) {
      throw const FormatException('Snapshot has no profile');
    }
    for (final name in ['isUnlimited', 'isAdmin', 'nickname', 'tag']) {
      body[name] = page[name];
    }
    return CursorPullCheckpoint._(next, snapshot && more, revision, body);
  }

  /// Match the legacy pull's specified ORDER BYs. Deterministic ties avoid
  /// unexpected list movement; documents have no server ordering guarantee.
  SyncJson legacyBody() {
    final body = _copy(_body);
    const sorts = {
      'entries': ('timestamp', -1),
      'categories': ('sortOrder', 1),
      'insights': ('timestamp', -1),
      'coachSessions': ('updatedAt', -1),
      'coachMessages': ('timestamp', 1),
    };
    int value(Object? v) => v is num ? v.toInt() :
        int.tryParse(v?.toString() ?? '') ??
        DateTime.tryParse(v?.toString() ?? '')?.millisecondsSinceEpoch ?? 0;
    for (final name in syncCollections) {
      final rows = _rows(body, name);
      final order = sorts[name];
      if (order != null) {
        rows.sort((a, b) {
          final cmp = value(a[order.$1]).compareTo(value(b[order.$1])) * order.$2;
          return cmp != 0 ? cmp : _key(name, a).compareTo(_key(name, b));
        });
      }
      body[name] = rows;
    }
    // Explicit profile removal clears previous fields. Existing legacy
    // consumers expect a map; an empty default profile is not a stale copy.
    if (body['profile'] == null) body['profile'] = <String, dynamic>{};
    return body;
  }
}

/// Drive one complete, bounded pull. The caller owns the per-account
/// credential fence and supplies atomic checkpoint operations. Old visible
/// display snapshots and the unsent outbox are separate and never touched.
class CursorPullDriver {
  final Future<SyncPage?> Function(String cursor) readPage;
  final Future<SyncJson?> Function() readCheckpoint;
  final Future<bool> Function(SyncJson checkpoint) commitCheckpoint;
  final Future<bool> Function() clearCheckpoint;
  final Future<bool> Function() stillCurrent;
  final String scope;
  final int maxPages;

  const CursorPullDriver({
    required this.readPage, required this.readCheckpoint,
    required this.commitCheckpoint, required this.clearCheckpoint,
    required this.stillCurrent, required this.scope, this.maxPages = 100,
  });

  Future<SyncJson?> pull() async {
    try {
      if (!await stillCurrent()) {
        return null;
      }
      final stored = await readCheckpoint();
      final restored = stored == null ? null : CursorPullCheckpoint.restore(stored, scope);
      if (stored != null && restored == null) {
        if (!await clearCheckpoint()) return null;
      }
      var state = restored ?? CursorPullCheckpoint.start();
      var resets = 0;
      for (var i = 0; i < maxPages; i++) {
        if (!await stillCurrent()) return null;
        final response = await readPage(state.cursor);
        if (response == null || !await stillCurrent()) return null;
        final body = response.body;
        final invalid = response.status == 400 && body?['error'] == 'SYNC_CURSOR_INVALID';
        if (invalid ||
            (response.status == 200 && body?['resetRequired'] == true)) {
          if (!await clearCheckpoint()) return null;
          // An account mismatch is not an invitation to change identity.
          // Do not fetch anything else in that possibly departing session.
          if (!invalid && !['cursor_expired', 'snapshot_expired', 'cursor_pruned']
              .contains(body?['reason'])) {
            return null;
          }
          if (++resets > 1) return null;
          state = CursorPullCheckpoint.start();
          continue;
        }
        if (response.status != 200 || body == null) return null;
        final wasSnapshot = state.snapshot;
        final next = state.apply(body);
        if (!await stillCurrent() ||
            !await commitCheckpoint(next.toJson(scope)) ||
            !await stillCurrent()) {
          return null;
        }
        state = next;
        // Every completed snapshot must catch up on writes that occurred
        // during paging before any consumer treats it as fresh.
        if (!wasSnapshot && body['hasMore'] == false) {
          return state.legacyBody();
        }
      }
      return null;
    } catch (_) {
      // Malformed/failed pages never advance the previous checkpoint.
      return null;
    }
  }
}
