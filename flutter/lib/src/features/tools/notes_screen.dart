import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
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
/// - Actions (native parity): add a note (title optional + body,
///   from the compose card at the top), edit a note (tap a card →
///   native's edit dialog; the original timestamp is preserved),
///   delete a note (the card's ✕, immediate like native).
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
  if (asInt != null) return asInt;
  final asDouble = double.tryParse(trimmed);
  if (asDouble != null) return asDouble.toInt();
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
  if (note.listRowIndex >= 0 && note.listRowIndex < rows.length) {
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

  const NotesScreen({super.key, this.backend});

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

typedef _NotesSession = ({String owner, int generation});

enum _EditSaveOutcome { saved, retry, stale, sessionChanged }

class _NotesScreenState extends State<NotesScreen> {
  late final TabsBackend _backend;
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _bodyController = TextEditingController();
  bool _loading = true;
  bool _failed = false;
  bool _loadFailed = false; // profile itself was null (auth/network)
  bool _writing = false;
  bool _editorOpen = false;
  _NotesSession? _notesSession;
  List<dynamic> _rows = const [];

  List<NoteEntry> get _notes => parseUserNotesFromRaw(_rows);
  bool get _canAdd =>
      _titleController.text.trim().isNotEmpty ||
      _bodyController.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _titleController.addListener(_onComposeChanged);
    _bodyController.addListener(_onComposeChanged);
    _load();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  void _onComposeChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
      _loadFailed = false;
    });
    try {
      // Use the existing authenticated owner/generation fence for any
      // note draft we allow to open from this snapshot.
      final session = await _backend.captureCoachActionSession();
      final profile = session == null
          ? await _backend.fetchProfile()
          : await TabsBackend.forSession(
              session.generation, _backend.fetchProfile);
      final current = await _backend.captureCoachActionSession();
      if (!mounted) return;
      if (profile == null || session != current) {
        setState(() {
          _loading = false;
          _loadFailed = true;
          _notesSession = null;
          if (session != current) _rows = const [];
        });
        return;
      }
      // Real notes live in the "__user_notes__" pseudo-list(s) of the
      // userLists blob — never in sync-pull log entries.
      setState(() {
        _rows = decodeUserNotesRaw(profile['userLists']);
        _notesSession = session;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _showSaveError() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        duration: kAppSnackBarDuration,
        content: Text(
            'Could not save that change. Check your connection and try again.')));
  }

  /// Identity-safe write: re-pull the freshest blob, splice the
  /// change into it, push the WHOLE blob back. On any failure the
  /// error is shown and the screen reloads from the server.
  Future<bool> _mutate(
      List<dynamic>? Function(List<dynamic> freshRows) splice) async {
    if (_writing) return false;
    setState(() => _writing = true);
    try {
      _backend.invalidateSyncPull();
      final profile = await _backend.fetchProfile();
      if (profile == null) {
        _showSaveError();
        await _load();
        return false;
      }
      final fresh = decodeUserNotesRaw(profile['userLists']);
      final next = splice(fresh);
      if (next == null) {
        _showSaveError();
        if (mounted) setState(() => _rows = fresh);
        return false;
      }
      final ok = await _backend
          .postSyncProfile({'userLists': jsonEncode(next)});
      if (!mounted) return false;
      if (ok) {
        _backend.invalidateSyncPull();
        setState(() => _rows = next);
        return true;
      }
      _showSaveError();
      await _load();
      return false;
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _addNote() async {
    final title = _titleController.text;
    final body = _bodyController.text;
    if (title.trim().isEmpty && body.trim().isEmpty) return;
    final ok = await _mutate((fresh) => notesWithAddedNote(
        fresh, title, body, DateTime.now().millisecondsSinceEpoch));
    if (ok && mounted) {
      _titleController.clear();
      _bodyController.clear();
    }
  }

  void _discardOldSessionView() {
    if (!mounted) return;
    setState(() {
      _notesSession = null;
      _rows = const [];
      _loadFailed = true;
    });
  }

  Future<_EditSaveOutcome> _saveEdit(
      _NotesSession session, NoteEntry note, String title, String body) async {
    if (!mounted) return _EditSaveOutcome.sessionChanged;
    if (_writing) return _EditSaveOutcome.retry;
    setState(() => _writing = true);
    try {
      final current = await _backend.captureCoachActionSession();
      if (!mounted || current != session || _notesSession != session) {
        _discardOldSessionView();
        return _EditSaveOutcome.sessionChanged;
      }
      final result = await TabsBackend.forSession(session.generation, () async {
        _backend.invalidateSyncPull();
        final profile = await _backend.fetchProfile();
        final beforeWrite = await _backend.captureCoachActionSession();
        if (!mounted || beforeWrite != session || _notesSession != session) {
          return (outcome: _EditSaveOutcome.sessionChanged, rows: null);
        }
        if (profile == null) {
          return (outcome: _EditSaveOutcome.retry, rows: null);
        }
        final fresh = decodeUserNotesRaw(profile['userLists']);
        final next = notesWithEditedNote(
            fresh, note, title, body, DateTime.now().millisecondsSinceEpoch);
        if (next == null) {
          return (outcome: _EditSaveOutcome.stale, rows: fresh);
        }
        final ok = await _backend
            .postSyncProfile({'userLists': jsonEncode(next)});
        return (
          outcome: ok ? _EditSaveOutcome.saved : _EditSaveOutcome.retry,
          rows: ok ? next : null
        );
      });
      final latest = await _backend.captureCoachActionSession();
      if (!mounted ||
          latest != session ||
          result.outcome == _EditSaveOutcome.sessionChanged) {
        _discardOldSessionView();
        return _EditSaveOutcome.sessionChanged;
      }
      final rows = result.rows;
      if (rows != null) setState(() => _rows = rows);
      if (result.outcome == _EditSaveOutcome.saved) {
        _backend.invalidateSyncPull();
      }
      return result.outcome;
    } catch (_) {
      return _EditSaveOutcome.retry;
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _showEditDialog(NoteEntry note) async {
    if (_editorOpen || _writing) return;
    _editorOpen = true;
    try {
      final session = _notesSession;
      final current = await _backend.captureCoachActionSession();
      if (!mounted) return;
      if (session == null || session != current) {
        _discardOldSessionView();
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _EditNoteDialog(
          // Preserve native's blank placeholder title for legacy notes.
          initialTitle: note.title == 'New Note' &&
                  note.rawText.split(noteFieldSeparator).length < 3
              ? ''
              : note.title,
          initialBody: note.text,
          onSave: (title, body) => _saveEdit(session, note, title, body),
        ),
      );
    } catch (_) {
      _showSaveError();
    } finally {
      _editorOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back,
            color: NotelColors.textPrimary,
            semanticLabel: 'Back',
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Notes',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const SkeletonGroup(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 110),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SkeletonBox(height: 120, radius: 16),
              SizedBox(height: 16),
              SkeletonBox(height: 84, radius: 16),
              SizedBox(height: 16),
              SkeletonBox(height: 84, radius: 16),
            ],
          ),
        ),
      );
    }
    if (_failed || _loadFailed) {
      return _failureState();
    }
    final notes = _notes;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: _composeCard(),
        ),
        const SizedBox(height: 20),
        Expanded(
          child: notes.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('📝', style: TextStyle(fontSize: 48)),
                      SizedBox(height: 16),
                      Text(
                        'No notes yet',
                        style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        'Write your first note above',
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 13,
                          height: 1.5,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                  itemCount: notes.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, i) => _noteCard(notes[i]),
                ),
        ),
      ],
    );
  }

  /// Native compose card: optional title, body, round add button
  /// (enabled when either field has text, exactly like native).
  Widget _composeCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: NotelColors.surfaceHigh.withValues(alpha: 0.05),
        border: Border.all(color: NotelColors.legacyDarkHairlineFaint),
      ),
      child: Column(
        children: [
          TextField(
            controller: _titleController,
            enabled: !_writing,
            textCapitalization: TextCapitalization.words,
            // GAP-9 (Juno §1d): note title cap 200, label
            // counter rules (CapCounter under the body field
            // carries both fields' counters).
            maxLength: TextCaps.noteTitle,
            inputFormatters: [
              LengthLimitingTextInputFormatter(TextCaps.noteTitle),
            ],
            style: TextStyle(
                color: NotelColors.textPrimary, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Title (optional)...',
              hintStyle:
                  TextStyle(color: NotelColors.textSecondary, fontSize: 14),
              border: InputBorder.none,
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              counterText: '',
            ),
          ),
          CapCounter(
            controller: _titleController,
            cap: TextCaps.noteTitle,
            labelStyle: true,
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _bodyController,
                  enabled: !_writing,
                  textCapitalization: TextCapitalization.sentences,
                  maxLines: 4,
                  // GAP-9 (Juno §1c3): note body cap 10,000,
                  // prose counter rules.
                  maxLength: TextCaps.noteBody,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(TextCaps.noteBody),
                  ],
                  style: TextStyle(
                      color: NotelColors.textPrimary, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Write a note...',
                    hintStyle: TextStyle(
                        color: NotelColors.textSecondary, fontSize: 14),
                    border: InputBorder.none,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    counterText: '',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: (_canAdd && !_writing) ? _addNote : null,
                style: FilledButton.styleFrom(
                  backgroundColor: NotelColors.primary,
                  disabledBackgroundColor:
                      NotelColors.surfaceHigh.withValues(alpha: 0.3),
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(11),
                ),
                child: const Icon(Icons.add,
                    size: 20, semanticLabel: 'Add Note'),
              ),
            ],
          ),
          CapCounter(
            controller: _bodyController,
            cap: TextCaps.noteBody,
          ),
        ],
      ),
    );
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
              'Check your connection and try again.',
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
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: NotelColors.surfaceHigh.withValues(alpha: 0.08),
        border: Border.all(
          color: NotelColors.legacyDarkHairlineFaint,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _writing ? null : () => _showEditDialog(note),
        child: Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      note.title,
                      style: const TextStyle(
                        color: NotelColors.primary,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      note.text,
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 13,
                        height: 18 / 13,
                      ),
                    ),
                    if (note.timestampMs != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        formatNoteDate(note.timestampMs!),
                        style: TextStyle(
                          color: NotelColors.textSecondary
                              .withValues(alpha: 0.6),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                icon: Icon(Icons.close,
                    size: 14,
                    color:
                        NotelColors.textSecondary.withValues(alpha: 0.4),
                    semanticLabel: 'Delete Note'),
                constraints:
                    const BoxConstraints(minWidth: 28, minHeight: 28),
                padding: EdgeInsets.zero,
                onPressed: _writing
                    ? null
                    : () => _mutate(
                        (fresh) => notesWithoutNote(fresh, note)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Native "Edit Note" dialog: title + body fields, Save/Cancel.
class _EditNoteDialog extends StatefulWidget {
  final String initialTitle;
  final String initialBody;
  final Future<_EditSaveOutcome> Function(String title, String body) onSave;

  const _EditNoteDialog({
    required this.initialTitle,
    required this.initialBody,
    required this.onSave,
  });

  @override
  State<_EditNoteDialog> createState() => _EditNoteDialogState();
}

class _EditNoteDialogState extends State<_EditNoteDialog> {
  late final TextEditingController _titleController;
  late final TextEditingController _bodyController;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.initialTitle);
    _bodyController = TextEditingController(text: widget.initialBody);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final outcome =
        await widget.onSave(_titleController.text, _bodyController.text);
    if (!mounted) return;
    if (outcome == _EditSaveOutcome.saved ||
        outcome == _EditSaveOutcome.sessionChanged) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = false;
      _error = outcome == _EditSaveOutcome.stale
          ? 'This note changed or was removed elsewhere. Your edits are still here to copy.'
          : 'Could not save this note. Your edits are still here. Try again.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        backgroundColor: NotelColors.surface,
        title: Text('Edit Note',
            style: TextStyle(
                color: NotelColors.textPrimary,
                fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _titleController,
              enabled: !_saving,
              textCapitalization: TextCapitalization.words,
              // GAP-9 (Juno §1d): note title cap 200.
              maxLength: TextCaps.noteTitle,
              inputFormatters: [
                LengthLimitingTextInputFormatter(TextCaps.noteTitle),
              ],
              style: TextStyle(color: NotelColors.textPrimary),
              decoration: InputDecoration(
                hintText: 'Title (optional)...',
                hintStyle: TextStyle(color: NotelColors.textSecondary),
                counterText: '',
              ),
            ),
            CapCounter(
              controller: _titleController,
              cap: TextCaps.noteTitle,
              labelStyle: true,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _bodyController,
              enabled: !_saving,
              textCapitalization: TextCapitalization.sentences,
              maxLines: 6,
              // GAP-9 (Juno §1c3): note body cap 10,000.
              maxLength: TextCaps.noteBody,
              inputFormatters: [
                LengthLimitingTextInputFormatter(TextCaps.noteBody),
              ],
              style: TextStyle(color: NotelColors.textPrimary),
              decoration: InputDecoration(
                hintText: 'Note content...',
                hintStyle: TextStyle(color: NotelColors.textSecondary),
                counterText: '',
              ),
            ),
            CapCounter(
              controller: _bodyController,
              cap: TextCaps.noteBody,
            ),
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(_error!, style: TextStyle(color: NotelColors.error)),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: Text('Cancel',
                style: TextStyle(color: NotelColors.textSecondary)),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            style: FilledButton.styleFrom(
                backgroundColor: NotelColors.primary),
            child: Text(_saving ? 'Saving…' : 'Save'),
          ),
        ],
      ),
    );
  }
}
