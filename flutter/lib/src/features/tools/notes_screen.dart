import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/text_caps.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Round 48 — Notes tool screen, FULL read/write port of native
/// `ui/screen/NotesScreen.kt` + `NotesViewModel.kt`.
///
/// REAL DATA SOURCE (fixed round 18b): the native app does NOT store
/// notes as log entries. Notes live in the `"__user_notes__"`
/// pseudo-list inside the profile `userLists` blob (each item a
/// string `"title_||_body_||_timestampMs"`), pushed whole via
/// `POST /api/sync/profile` (`SyncManager.pushProfileData`).
///
/// - Actions: search and sort notes, create and edit in a full-screen
///   editor (original timestamps preserved), and confirm deletion through
///   the note's options menu. The storage format is unchanged.
/// - Item parse mirrors native: 3 parts → (title, body, timestamp);
///   2 parts → ("New Note", parts[0], parts[1] as timestamp);
///   otherwise ("New Note", whole text, no timestamp). Sorted by
///   timestamp descending, untimestamped last (native sorts by local
///   id descending = newest first; the blob has no ids). Round 48
///   fix: a TITLE-ONLY note (native allows adding one) now renders —
///   previously an empty body dropped the note entirely.
/// - Writes follow the identity-safe full-list rule: re-pull the
///   freshest profile (cache invalidated first), splice into the RAW
///   rows — every other list, pseudo-list row, and unknown key
///   preserved verbatim — then push the complete blob. Each note
///   carries its raw (row index, item index, exact stored string);
///   a splice whose target no longer matches aborts with a visible
///   error instead of touching the wrong note. Failed pushes show
///   an error and reload from the server.
///
/// [parseUserNotes], [formatNoteDate], and the `notesWith*` splice
/// helpers are pure and unit-tested.

/// One rendered note row, parsed from a `__user_notes__` list item.
class NoteEntry {
  final String title;
  final String text;
  final int? timestampMs;

  /// Identity of the stored item inside the raw `userLists` rows:
  /// the row index, the item's index within that row, and the exact
  /// stored string. -1 / '' when parsed from a decoded view without
  /// raw identity (display-only callers).
  final int listRowIndex;
  final int itemIndex;
  final String rawText;

  const NoteEntry({
    required this.title,
    required this.text,
    required this.timestampMs,
    this.listRowIndex = -1,
    this.itemIndex = -1,
    this.rawText = '',
  });
}

/// The pseudo-list name the native app uses for real user notes
/// (native `NotesViewModel`).
const String userNotesListName = '__user_notes__';

/// The field separator inside a stored note item (native format).
const String noteFieldSeparator = '_||_';

/// Parses a stored timestamp field tolerantly: epoch-ms integer
/// (native), numeric string, or ISO-8601 string. Null when
/// unparseable.
int? parseNoteTimestamp(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final asInt = int.tryParse(trimmed);
  if (asInt != null) return asInt.abs() <= 8640000000000000 ? asInt : null;
  final asDouble = double.tryParse(trimmed);
  if (asDouble != null) return asDouble.isFinite && asDouble.abs() <= 8640000000000000 ? asDouble.toInt() : null;
  return DateTime.tryParse(trimmed)?.millisecondsSinceEpoch;
}

/// Builds the stored item string for a note, exactly like native
/// `NotesViewModel`: blank title becomes "New Note", the body is
/// trimmed, and [timestampMs] is the note's creation time (edits
/// preserve the original).
String encodeNoteItem(String title, String body, int timestampMs) {
  final finalTitle = title.trim().isEmpty ? 'New Note' : title.trim();
  return '$finalTitle$noteFieldSeparator${body.trim()}'
      '$noteFieldSeparator$timestampMs';
}

/// Parses one raw item list into displayable [NoteEntry]s (unsorted).
List<NoteEntry> _parseNoteItems(
    List<dynamic> rawItems, int listRowIndex) {
  final out = <NoteEntry>[];
  for (var itemIndex = 0; itemIndex < rawItems.length; itemIndex++) {
    final text = '${rawItems[itemIndex]}'.trim();
    if (text.isEmpty) continue;
    final parts = text.split(noteFieldSeparator);
    final String title;
    final String body;
    final int? ts;
    if (parts.length == 3) {
      title = parts[0].trim().isEmpty ? 'New Note' : parts[0].trim();
      body = parts[1].trim();
      ts = parseNoteTimestamp(parts[2]);
    } else if (parts.length == 2) {
      title = 'New Note';
      body = parts[0].trim();
      ts = parseNoteTimestamp(parts[1]);
    } else {
      title = 'New Note';
      body = text;
      ts = null;
    }
    // Nothing honest to show only when there is neither a real
    // title nor a body (e.g. "_||__||_123"). A title-only note —
    // which native can create — renders with an empty body.
    if (body.isEmpty && title == 'New Note') continue;
    out.add(NoteEntry(
      title: title,
      text: body,
      timestampMs: ts != null && ts > 0 ? ts : null,
      listRowIndex: listRowIndex,
      itemIndex: itemIndex,
      rawText: '${rawItems[itemIndex]}',
    ));
  }
  return out;
}

int _noteSortCompare(NoteEntry a, NoteEntry b) {
  final ta = a.timestampMs ?? -1;
  final tb = b.timestampMs ?? -1;
  final byTime = tb.compareTo(ta);
  if (byTime != 0) return byTime;
  // Deterministic tie-break on storage position (List.sort is not
  // stable): later-stored notes first, matching native's
  // id-descending order as closely as the blob allows.
  final byRow = b.listRowIndex.compareTo(a.listRowIndex);
  if (byRow != 0) return byRow;
  return b.itemIndex.compareTo(a.itemIndex);
}

/// Parses every `"__user_notes__"` list in the decoded `userLists`
/// blob into displayable [NoteEntry]s, newest first. Items that are
/// blank after parsing are dropped; malformed rows are skipped.
/// Never throws.
List<NoteEntry> parseUserNotes(List<Map<String, dynamic>> decoded) {
  final out = <NoteEntry>[];
  for (var rowIndex = 0; rowIndex < decoded.length; rowIndex++) {
    final list = decoded[rowIndex];
    if ('${list['name'] ?? ''}' != userNotesListName) continue;
    final rawItems = list['items'];
    if (rawItems is! List) continue;
    out.addAll(_parseNoteItems(rawItems, rowIndex));
  }
  out.sort(_noteSortCompare);
  return out;
}

/// Decodes the raw `userLists` profile value into its raw JSON rows,
/// preserving every row (and every key inside a row) exactly as
/// stored, so a later full-blob push never drops data. Tolerates a
/// JSON string (including double-encoded), an already-decoded list,
/// a single map, and garbage (→ empty). Never throws.
List<dynamic> decodeUserNotesRaw(dynamic raw) {
  dynamic decoded = raw;
  var guard = 0;
  while (decoded is String && decoded.trim().isNotEmpty && guard < 3) {
    guard++;
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      return const [];
    }
  }
  if (decoded is List) return List<dynamic>.of(decoded);
  if (decoded is Map) return [decoded];
  return const [];
}

/// Parses notes directly from RAW `userLists` rows (see
/// [decodeUserNotesRaw]), keeping each note's raw identity for
/// edit/delete splices. Newest first. Never throws.
List<NoteEntry> parseUserNotesFromRaw(List<dynamic> rows) {
  final out = <NoteEntry>[];
  for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) {
    final row = rows[rowIndex];
    if (row is! Map) continue;
    if ('${row['name'] ?? ''}' != userNotesListName) continue;
    final rawItems = row['items'];
    if (rawItems is! List) continue;
    out.addAll(_parseNoteItems(rawItems, rowIndex));
  }
  out.sort(_noteSortCompare);
  return out;
}

/// The raw item values of a raw row (unmodified, any JSON type).
List<dynamic> _rawRowItems(dynamic row) {
  if (row is Map) {
    final items = row['items'];
    if (items is List) return List<dynamic>.of(items);
  }
  return const [];
}

/// Returns a copy of [row] with its items replaced, preserving every
/// other key the server stored on the row.
dynamic _rowWithItems(dynamic row, List<dynamic> items) {
  if (row is Map) {
    final copy = <String, dynamic>{};
    row.forEach((k, v) => copy['$k'] = v);
    copy['items'] = items;
    return copy;
  }
  return <String, dynamic>{'name': userNotesListName, 'items': items};
}

int? _firstNotesRowIndex(List<dynamic> rows) {
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    if (row is Map && '${row['name'] ?? ''}' == userNotesListName) {
      return i;
    }
  }
  return null;
}

/// Locates the item [note] refers to inside fresh rows: the stored
/// position is trusted only when the exact raw string still matches
/// there (or elsewhere in the SAME pseudo-list row); otherwise a
/// unique exact match across all pseudo-list rows wins; anything
/// else returns null so the caller aborts instead of touching the
/// wrong note.
(int, int)? _locateNote(List<dynamic> rows, NoteEntry note) {
  if (note.listRowIndex >= 0 && note.listRowIndex < rows.length &&
      rows[note.listRowIndex] is Map &&
      (rows[note.listRowIndex] as Map)['name'] == userNotesListName) {
    final items = _rawRowItems(rows[note.listRowIndex]);
    if (note.itemIndex >= 0 &&
        note.itemIndex < items.length &&
        '${items[note.itemIndex]}' == note.rawText) {
      return (note.listRowIndex, note.itemIndex);
    }
    for (var i = 0; i < items.length; i++) {
      if ('${items[i]}' == note.rawText) return (note.listRowIndex, i);
    }
  }
  final matches = <(int, int)>[];
  for (var r = 0; r < rows.length; r++) {
    final row = rows[r];
    if (row is! Map || '${row['name'] ?? ''}' != userNotesListName) {
      continue;
    }
    final items = _rawRowItems(row);
    for (var i = 0; i < items.length; i++) {
      if ('${items[i]}' == note.rawText) matches.add((r, i));
    }
  }
  return matches.length == 1 ? matches.single : null;
}

/// Splice: append a new note (native `addNote`). The note lands in
/// the FIRST `__user_notes__` row (native's repository lookup), or a
/// new pseudo-list row is appended when none exists. Null when both
/// title and body are blank (native refuses).
List<dynamic>? notesWithAddedNote(
    List<dynamic> rows, String title, String body, int nowMs) {
  if (title.trim().isEmpty && body.trim().isEmpty) return null;
  final item = encodeNoteItem(title, body, nowMs);
  final rowIndex = _firstNotesRowIndex(rows);
  if (rowIndex == null) {
    return [
      ...rows,
      <String, dynamic>{
        'name': userNotesListName,
        'items': [item],
      },
    ];
  }
  final items = _rawRowItems(rows[rowIndex])..add(item);
  final out = List<dynamic>.of(rows);
  out[rowIndex] = _rowWithItems(rows[rowIndex], items);
  return out;
}

/// Splice: replace a note's stored string with an edit that
/// preserves the note's ORIGINAL timestamp (native `editNote`).
/// Null when the note cannot be identified with certainty.
List<dynamic>? notesWithEditedNote(List<dynamic> rows, NoteEntry note,
    String newTitle, String newBody, int nowMs) {
  final at = _locateNote(rows, note);
  if (at == null) return null;
  final (rowIndex, itemIndex) = at;
  // Preserve the original creation time like native: from the
  // stored string's timestamp field (3-part or 2-part shape).
  var ts = note.timestampMs;
  if (ts == null) {
    final parts = note.rawText.split(noteFieldSeparator);
    if (parts.length == 3) ts = parseNoteTimestamp(parts[2]);
    if (parts.length == 2) ts = parseNoteTimestamp(parts[1]);
  }
  final items = _rawRowItems(rows[rowIndex]);
  items[itemIndex] = encodeNoteItem(newTitle, newBody, ts ?? nowMs);
  final out = List<dynamic>.of(rows);
  out[rowIndex] = _rowWithItems(rows[rowIndex], items);
  return out;
}

/// Splice: remove a note (native `deleteNote`). Null when the note
/// cannot be identified with certainty.
List<dynamic>? notesWithoutNote(List<dynamic> rows, NoteEntry note) {
  final at = _locateNote(rows, note);
  if (at == null) return null;
  final (rowIndex, itemIndex) = at;
  final items = _rawRowItems(rows[rowIndex])..removeAt(itemIndex);
  final out = List<dynamic>.of(rows);
  out[rowIndex] = _rowWithItems(rows[rowIndex], items);
  return out;
}

const _monthNames = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Native `SimpleDateFormat("MMM d, yyyy h:mm a")`, device-local, no intl
/// dependency in the Flutter module.
String formatNoteDate(int timestampMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(timestampMs);
  final amPm = d.hour < 12 ? 'AM' : 'PM';
  final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '${_monthNames[d.month - 1]} ${d.day}, ${d.year} '
      '$h12:${d.minute.toString().padLeft(2, '0')} $amPm';
}

/// Round 48 — full Notes screen (see file header).
///
/// [backend] is injectable so widget tests can drive the screen with
/// a mock client; production defaults to a real [TabsBackend].
class NotesScreen extends StatefulWidget {
  final TabsBackend? backend;
  final OfflineSyncSnapshot? snapshot;

  const NotesScreen({super.key, this.backend, this.snapshot});

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

typedef _NotesSession = ({String owner, int generation});

enum NotesSaveOutcome { saved, retry, stale, sessionChanged }

enum _NoteSort { newest, oldest, title }

class _NotesScreenState extends State<NotesScreen> {
  late final TabsBackend _backend;
  final _search = TextEditingController();
  bool _loading = true;
  bool _failed = false;
  bool _loadFailed = false;
  bool _syncing = false;
  bool _readOnly = false;
  bool _writing = false;
  bool _editorOpen = false;
  _NotesSession? _notesSession;
  List<dynamic> _rows = const [];
  _NoteSort _sort = _NoteSort.newest;

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_syncing) return;
    setState(() {
      _syncing = true;
      _loading = !_readOnly;
      _failed = false;
      _loadFailed = false;
    });
    try {
      final session = await _backend.captureCoachActionSession();
      if (!mounted) return;
      if (session == null) {
        _discardOldSessionView();
        return;
      }
      // Paint a same-account encrypted snapshot without waiting for the
      // entire sync pull. It is explicitly read-only until a fresh answer.
      List<dynamic>? cached;
      try {
        cached = await _backend.readNotesSnapshot(
          owner: session.owner, generation: session.generation,
          snapshot: widget.snapshot,
        );
      } catch (_) {
        // An unavailable local cache must never prevent the live read.
      }
      final ownerAfterCache = await _backend.captureCoachActionSession();
      if (!mounted) return;
      if (ownerAfterCache != session) {
        _discardOldSessionView();
        return;
      }
      if (_notesSession != null && _notesSession != session) {
        setState(() {
          _rows = const [];
          _notesSession = null;
          _readOnly = false;
          _loading = true;
        });
      }
      final savedRows = cached;
      if (savedRows != null) {
        setState(() {
          _rows = savedRows;
          _notesSession = session;
          _readOnly = true;
          _loading = false;
        });
      }
      Map<String, dynamic>? profile;
      List<dynamic>? rows;
      for (var attempt = 0; attempt < 2; attempt++) {
        profile = await TabsBackend.forSession(session.generation, _backend.fetchProfile);
        final current = await _backend.captureCoachActionSession();
        if (!mounted) return;
        if (current != session) {
          _discardOldSessionView();
          return;
        }
        if (profile != null) rows = decodeConfirmedUserLists(profile['userLists']);
        if (rows != null) break;
        // Retry once, not an endless network loop. A null pull is not
        // cached; an invalid blob needs a genuinely fresh response.
        if (profile != null) _backend.invalidateSyncPull();
      }
      final confirmedRows = rows;
      if (confirmedRows == null) {
        setState(() {
          _loading = false;
          _loadFailed = !_readOnly;
        });
        return;
      }
      setState(() {
        _rows = confirmedRows;
        _notesSession = session;
        _readOnly = false;
        _loading = false;
      });
      await _remember(confirmedRows, session);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = !_readOnly;
      });
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _remember(List<dynamic> rows, _NotesSession session) async {
    try {
      await _backend.saveNotesSnapshot(rows, owner: session.owner,
        generation: session.generation, snapshot: widget.snapshot);
    } catch (_) {
      // Readability and a confirmed save never depend on disk cache I/O.
    }
  }

  void _discardOldSessionView() {
    if (!mounted) return;
    setState(() {
      _notesSession = null;
      _rows = const [];
      _readOnly = false;
      _loading = false;
      _search.clear();
      _loadFailed = true;
    });
  }

  // New, edited and deleted notes all use the same owner/generation fence.
  // Re-read the raw profile and splice only the intended note.
  Future<NotesSaveOutcome> _mutate(
      _NotesSession session,
      List<dynamic>? Function(List<dynamic> rows) splice) async {
    if (!mounted) return NotesSaveOutcome.sessionChanged;
    if (_writing || _readOnly) return NotesSaveOutcome.retry;
    setState(() => _writing = true);
    try {
      final current = await _backend.captureCoachActionSession();
      if (!mounted || current != session || _notesSession != session) {
        _discardOldSessionView();
        return NotesSaveOutcome.sessionChanged;
      }
      final result = await TabsBackend.forSession(session.generation, () async {
        _backend.invalidateSyncPull();
        final profile = await _backend.fetchProfile();
        final beforeWrite = await _backend.captureCoachActionSession();
        if (!mounted || beforeWrite != session || _notesSession != session) {
          return (outcome: NotesSaveOutcome.sessionChanged, rows: null);
        }
        if (profile == null) {
          return (outcome: NotesSaveOutcome.retry, rows: null);
        }
        final fresh = decodeConfirmedUserLists(profile['userLists']);
        if (fresh == null) {
          return (outcome: NotesSaveOutcome.retry, rows: null);
        }
        final next = splice(fresh);
        if (next == null) {
          return (outcome: NotesSaveOutcome.stale, rows: fresh);
        }
        final ok = await _backend
            .postSyncProfile({'userLists': jsonEncode(next)});
        return (
          outcome: ok ? NotesSaveOutcome.saved : NotesSaveOutcome.retry,
          rows: ok ? next : null
        );
      });
      final latest = await _backend.captureCoachActionSession();
      if (!mounted || latest != session ||
          result.outcome == NotesSaveOutcome.sessionChanged) {
        _discardOldSessionView();
        return NotesSaveOutcome.sessionChanged;
      }
      final rows = result.rows;
      if (rows != null) {
        setState(() => _rows = rows);
        await _remember(rows, session);
      }
      if (result.outcome == NotesSaveOutcome.saved) {
        _backend.invalidateSyncPull();
      }
      return result.outcome;
    } catch (_) {
      return NotesSaveOutcome.retry;
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<_NotesSession?> _verifiedSession() async {
    final session = _notesSession;
    final current = await _backend.captureCoachActionSession();
    if (!mounted) return null;
    if (session == null || current != session) {
      _discardOldSessionView();
      return null;
    }
    return session;
  }

  Future<void> _openEditor(NoteEntry? note) async {
    if (_editorOpen || _writing || (_readOnly && note == null)) return;
    _editorOpen = true;
    try {
      final session = await _verifiedSession();
      if (!mounted || session == null) return;
      final creationTime = DateTime.now().millisecondsSinceEpoch;
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => NotesEditorScreen(
          note: note,
          readOnly: _readOnly,
          onSave: (title, body) => _mutate(session, (fresh) => note == null
              ? notesWithAddedNote(fresh, title, body, creationTime)
              : notesWithEditedNote(fresh, note, title, body, creationTime)),
        ),
      ));
    } catch (_) {
      _showError('Could not open this note. Try again.');
    } finally {
      _editorOpen = false;
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: kAppSnackBarDuration, content: Text(message),
    ));
  }

  Future<void> _confirmDelete(NoteEntry note) async {
    if (_writing || _editorOpen || _readOnly) return;
    _editorOpen = true;
    try {
      final session = await _verifiedSession();
      if (!mounted || session == null) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Delete note?'),
          content: const Text('This will permanently remove this note.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true),
                style: FilledButton.styleFrom(backgroundColor: NotelColors.error),
                child: const Text('Delete')),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      final result = await _mutate(session, (fresh) => notesWithoutNote(fresh, note));
      if (result == NotesSaveOutcome.retry) {
        _showError('Could not delete this note. Try again.');
      } else if (result == NotesSaveOutcome.stale) {
        _showError('This note changed or was removed elsewhere.');
      }
    } catch (_) {
      _showError('Could not delete this note. Try again.');
    } finally {
      _editorOpen = false;
    }
  }

  List<NoteEntry> _filteredNotes(List<NoteEntry> notes) {
    final query = _search.text.trim().toLowerCase();
    final filtered = notes.where((note) =>
      note.title.toLowerCase().contains(query) ||
      note.text.toLowerCase().contains(query)).toList();
    switch (_sort) {
      case _NoteSort.newest:
        break;
      case _NoteSort.oldest:
        filtered.sort((a, b) {
          if (a.timestampMs == null || b.timestampMs == null) {
            return _noteSortCompare(a, b);
          }
          return -_noteSortCompare(a, b);
        });
      case _NoteSort.title:
        filtered.sort((a, b) {
          final title = a.title.toLowerCase().compareTo(b.title.toLowerCase());
          return title != 0 ? title : _noteSortCompare(a, b);
        });
    }
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final available = !_loading && !_failed && !_loadFailed && !_readOnly && _notesSession != null;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: NotelColors.textPrimary,
              semanticLabel: 'Back'),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Notes', style: TextStyle(fontSize: 22,
            fontWeight: FontWeight.bold, color: NotelColors.textPrimary)),
      ),
      floatingActionButton: available ? FloatingActionButton.extended(
        onPressed: _writing ? null : () => _openEditor(null),
        backgroundColor: NotelColors.primary,
        foregroundColor: const Color(0xFF101014),
        icon: const Icon(Icons.add),
        label: const Text('New note', style: TextStyle(
            fontWeight: FontWeight.bold, fontSize: 16)),
      ) : null,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const SkeletonGroup(child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 110),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SkeletonBox(height: 56, radius: 22),
          SizedBox(height: 20),
          SkeletonBox(height: 124, radius: 18),
          SizedBox(height: 12),
          SkeletonBox(height: 124, radius: 18),
        ]),
      ));
    }
    if (_failed || _loadFailed) return _failureState();
    final all = parseUserNotesFromRaw(_rows);
    final notes = _filteredNotes(all);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (_readOnly)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(children: [
            Expanded(child: Text(_syncing ? 'Syncing notes… Showing last synced notes.' :
                'Showing last synced notes. Reconnect to edit.',
                style: TextStyle(color: NotelColors.textSecondary, fontSize: 13))),
            if (!_syncing) TextButton(onPressed: _load, child: const Text('Retry')),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _search.text.isEmpty ? null : IconButton(
              tooltip: 'Clear search',
              onPressed: () => setState(_search.clear),
              icon: const Icon(Icons.close),
            ),
            hintText: 'Search notes',
            filled: true,
            fillColor: NotelColors.surface,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(22),
              borderSide: BorderSide(color: NotelColors.legacyDarkHairlineFaint)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(22),
              borderSide: BorderSide(color: NotelColors.legacyDarkHairlineFaint)),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(child: Text('${notes.length} ${notes.length == 1 ? "NOTE" : "NOTES"}',
            style: TextStyle(color: NotelColors.textSecondary, fontWeight: FontWeight.w700,
                fontSize: 12, letterSpacing: 1.4))),
          PopupMenuButton<_NoteSort>(
            tooltip: 'Sort notes',
            onSelected: (sort) => setState(() => _sort = sort),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _NoteSort.newest, child: Text('Newest')),
              PopupMenuItem(value: _NoteSort.oldest, child: Text('Oldest')),
              PopupMenuItem(value: _NoteSort.title, child: Text('Title A–Z')),
            ],
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(switch (_sort) {
                _NoteSort.newest => 'Newest',
                _NoteSort.oldest => 'Oldest',
                _NoteSort.title => 'Title A–Z',
              }, style: TextStyle(color: NotelColors.textSecondary, fontSize: 13)),
              const SizedBox(width: 6),
              Icon(Icons.keyboard_arrow_down, size: 18, color: NotelColors.textSecondary),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      Expanded(child: notes.isEmpty
        ? Center(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.description_outlined, size: 48, color: NotelColors.textSecondary),
              const SizedBox(height: 16),
              Text(all.isEmpty ? (_readOnly ? 'No notes in last sync' : 'No notes yet') : 'No matching notes',
                  style: TextStyle(color: NotelColors.textPrimary,
                      fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(all.isEmpty ? (_readOnly ? 'Reconnect to load your latest notes.' : 'Tap New note to write your first note.') : 'Try a different search.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: NotelColors.textSecondary)),
            ]),
          ))
        : ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 95),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: notes.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, i) => _noteCard(notes[i]),
          )),
    ]);
  }

  Widget _failureState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('📝', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 16),
            Text(
              'Couldn\'t load notes',
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Tabs couldn’t retrieve your notes. Try again to reconnect; saved notes have not been changed.',
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _load,
              style: FilledButton.styleFrom(
                  backgroundColor: NotelColors.primary),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }


  Widget _noteCard(NoteEntry note) {
    return InkWell(
      onTap: _writing ? null : () => _openEditor(note),
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 8, 16),
        decoration: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: NotelColors.legacyDarkHairlineFaint),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(width: 36, height: 36,
            decoration: BoxDecoration(color: NotelColors.primary.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.description_outlined,
                color: NotelColors.primary, size: 20)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(note.title, style: TextStyle(color: NotelColors.textPrimary,
                fontSize: 16, fontWeight: FontWeight.w700),
              maxLines: 2, overflow: TextOverflow.ellipsis),
            if (note.text.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(note.text, style: TextStyle(color: NotelColors.textSecondary,
                fontSize: 14, height: 1.42), maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
            if (note.timestampMs != null) ...[
              const SizedBox(height: 12),
              Text(formatNoteDate(note.timestampMs!), style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 11)),
            ],
          ])),
          if (!_readOnly) PopupMenuButton<String>(
            enabled: !_writing,
            tooltip: 'Note options',
            icon: Icon(Icons.more_vert, color: NotelColors.textSecondary, size: 20),
            onSelected: (action) {
              if (action == 'edit') {
                _openEditor(note);
              } else if (action == 'delete') {
                _confirmDelete(note);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('Edit')),
              PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        ]),
      ),
    );
  }
}

/// Full-screen editor. Private draft is never sent until Save is pressed.
/// Provided only by a verified server implementation that can save a note
/// and its consent together, against the current note revision. A missing
/// contract hides the toggle rather than presenting a nonfunctional switch.
class NoteAiContextEdit {
  final bool initialEnabled;
  final Future<NotesSaveOutcome> Function(String title, String body, bool enabled) save;

  const NoteAiContextEdit({required this.initialEnabled, required this.save});
}

class NotesEditorScreen extends StatefulWidget {
  final NoteEntry? note;
  final Future<NotesSaveOutcome> Function(String title, String body) onSave;
  final bool readOnly;
  final NoteAiContextEdit? aiContext;
  const NotesEditorScreen({super.key, required this.note, required this.onSave,
    this.readOnly = false, this.aiContext});

  @override
  State<NotesEditorScreen> createState() => _NotesEditorScreenState();
}

class _NotesEditorScreenState extends State<NotesEditorScreen> {
  late final String _initialTitle = widget.note == null ||
      (widget.note!.title == 'New Note' &&
          widget.note!.rawText.split(noteFieldSeparator).length < 3)
      ? '' : widget.note!.title;
  late final String _initialBody = widget.note?.text ?? '';
  late final bool _initialAiContext = widget.note != null && (widget.aiContext?.initialEnabled ?? false);
  late bool _useInAiContext = _initialAiContext;
  bool get _showAiContext => widget.aiContext != null && !widget.readOnly;
  late final _title = TextEditingController(text: _initialTitle);
  late final _body = TextEditingController(text: _initialBody);
  bool _saving = false;
  bool _allowPop = false;
  bool _confirming = false;
  String? _error;

  bool get _dirty => _title.text != _initialTitle || _body.text != _initialBody ||
      (_showAiContext && _useInAiContext != _initialAiContext);
  bool get _canSave => !widget.readOnly && !_saving &&
    (_title.text.trim().isNotEmpty || _body.text.trim().isNotEmpty);

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  void _exit() {
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _back() async {
    if (_saving || _confirming) return;
    if (!_dirty) {
      _exit();
      return;
    }
    _confirming = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your unsaved changes will be lost.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep editing')),
          TextButton(onPressed: () => Navigator.pop(context, true),
              child: const Text('Discard')),
        ],
      ),
    );
    if (!mounted) return;
    _confirming = false;
    if (discard == true) _exit();
  }

  Future<void> _save() async {
    if (!_canSave) return;
    if (_title.text.contains(noteFieldSeparator) ||
        _body.text.contains(noteFieldSeparator)) {
      setState(() => _error = 'This note contains an unsupported character sequence. Remove _||_ and try again.');
      return;
    }
    setState(() { _saving = true; _error = null; });
    NotesSaveOutcome outcome;
    try {
      final consentEdit = _showAiContext ? widget.aiContext : null;
      outcome = consentEdit == null
          ? await widget.onSave(_title.text, _body.text)
          : await consentEdit.save(_title.text, _body.text, _useInAiContext);
    } catch (_) {
      outcome = NotesSaveOutcome.retry;
    }
    if (!mounted) return;
    if (outcome == NotesSaveOutcome.saved ||
        outcome == NotesSaveOutcome.sessionChanged) {
      _exit();
      return;
    }
    setState(() {
      _saving = false;
      _error = outcome == NotesSaveOutcome.stale
          ? 'This note changed or was removed elsewhere. Your edits are still here to copy.'
          : _showAiContext
              ? 'Could not save this note or its AI permission. Your changes are still here. Try again.'
              : 'Could not save this note. Your edits are still here. Try again.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) _back(); },
      child: Scaffold(
        backgroundColor: NotelColors.palette.background,
        appBar: AppBar(
          backgroundColor: NotelColors.palette.background,
          elevation: 0,
          leading: IconButton(onPressed: _saving ? null : _back,
            tooltip: 'Back', icon: const Icon(Icons.arrow_back)),
          title: Text(widget.readOnly ? 'View note' : widget.note == null ? 'New note' : 'Edit note',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20)),
          actions: [if (!widget.readOnly) Padding(padding: const EdgeInsets.only(right: 16),
            child: FilledButton(onPressed: _canSave ? _save : null,
              child: Text(_saving ? 'Saving…' : 'Save',
                style: const TextStyle(fontWeight: FontWeight.bold))))],
        ),
        body: SafeArea(child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (widget.note?.timestampMs != null)
              Text('Created ${formatNoteDate(widget.note!.timestampMs!)}',
                style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
            const SizedBox(height: 14),
            Expanded(child: ListView(children: [
              if (_showAiContext) ...[
                Material(
                  color: NotelColors.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: NotelColors.legacyDarkHairlineFaint),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    title: Text('Use in AI context', style: TextStyle(
                      color: NotelColors.textPrimary, fontWeight: FontWeight.w700,
                      fontSize: 15)),
                    subtitle: Text(
                      _useInAiContext
                          ? (_initialAiContext
                              ? 'Bandit and AI insights or reports can use this note.'
                              : 'Save to allow Bandit, AI insights and reports to use this note.')
                          : (_initialAiContext
                              ? 'Save to stop future AI use. Until saved, the previous permission remains active.'
                              : 'Private from AI. Turn on and save to include this note in AI insights and reports.'),
                      style: TextStyle(color: NotelColors.textSecondary, fontSize: 12, height: 1.35),
                    ),
                    value: _useInAiContext,
                    onChanged: _saving ? null : (enabled) => setState(() => _useInAiContext = enabled),
                    activeThumbColor: NotelColors.primary,
                    activeTrackColor: NotelColors.primary.withValues(alpha: .35),
                  ),
                ),
                const SizedBox(height: 18),
              ],
              TextField(
                controller: _title, enabled: !_saving, readOnly: widget.readOnly,
                onChanged: (_) => setState(() {}),
                textCapitalization: TextCapitalization.words,
                minLines: 1, maxLines: 3,
                maxLength: TextCaps.noteTitle,
                inputFormatters: [LengthLimitingTextInputFormatter(TextCaps.noteTitle)],
                style: TextStyle(color: NotelColors.textPrimary, fontSize: 27,
                  fontWeight: FontWeight.bold, height: 1.24),
                decoration: const InputDecoration(hintText: 'Title (optional)',
                  border: InputBorder.none, contentPadding: EdgeInsets.zero, counterText: ''),
              ),
              if (!widget.readOnly) CapCounter(controller: _title, cap: TextCaps.noteTitle, labelStyle: true),
              const SizedBox(height: 12),
              Divider(color: NotelColors.legacyDarkHairlineFaint),
              const SizedBox(height: 12),
              TextField(
                controller: _body, enabled: !_saving, readOnly: widget.readOnly,
                onChanged: (_) => setState(() {}),
                textCapitalization: TextCapitalization.sentences,
                minLines: 8, maxLines: null,
                maxLength: TextCaps.noteBody,
                inputFormatters: [LengthLimitingTextInputFormatter(TextCaps.noteBody)],
                style: TextStyle(color: NotelColors.textPrimary, fontSize: 17, height: 1.6),
                decoration: const InputDecoration(hintText: 'Write a note…',
                  border: InputBorder.none, contentPadding: EdgeInsets.zero, counterText: ''),
              ),
              if (_error != null)
                Semantics(liveRegion: true, child: Text(_error!,
                  style: TextStyle(color: NotelColors.error))),
            ])),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text('Personal note', style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 12)),
              if (!widget.readOnly && _body.text.length >= TextCaps.noteBody * .9)
                CapCounter(controller: _body, cap: TextCaps.noteBody),
            ]),
          ]),
        )),
      ),
    );
  }
}
