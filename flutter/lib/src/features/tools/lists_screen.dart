import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';
import 'package:tabs_lab/src/data/text_caps.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Round 48 — Lists tool screen, FULL read/write port of native
/// `ui/screen/ListsScreen.kt` + `ListsViewModel.kt`:
///
/// - Data: the `userLists` JSON blob in the profile sync blob (native
///   `SyncManager.pushProfileData` serializes local lists as
///   `UserListSyncDto{name, items: [strings]}` and pushes the whole
///   blob via `POST /api/sync/profile`). The `"__user_notes__"`
///   pseudo-list is filtered out exactly like native.
/// - Actions (native parity): create list, delete list (with the
///   native confirm dialog), add item, edit item (tap a row, inline
///   edit), delete item.
/// - Writes follow the identity-safe full-list rule: re-pull the
///   freshest profile (cache invalidated first), splice the change
///   into the RAW decoded rows — every other row and every unknown
///   key preserved verbatim — then push the complete blob. A failed
///   push shows an error and reloads from the server; the screen
///   never claims an unsaved state.
///
/// [UserListModel] / [visibleUserLists] / the `userListsWith*` splice
/// helpers are pure and unit-tested.

/// One list from the `userLists` profile blob (native `UserListSyncDto`).
class UserListModel {
  final String name;
  final List<String> items;

  const UserListModel({required this.name, required this.items});

  factory UserListModel.fromJson(Map<String, dynamic> json) {
    final raw = json['items'];
    final items = <String>[];
    if (raw is List) {
      for (final item in raw) {
        if (item == null) continue;
        final text = '$item'.trim();
        if (text.isNotEmpty) items.add(text);
      }
    }
    return UserListModel(name: '${json['name'] ?? ''}', items: items);
  }
}

/// The internal notes pseudo-list never shows as a user list (native
/// `ListsScreen` filters `"__user_notes__"` the same way).
const String notesPseudoListName = '__user_notes__';

/// Drops the notes pseudo-list; the rest pass through in order.
List<UserListModel> visibleUserLists(List<UserListModel> lists) =>
    lists.where((l) => l.name != notesPseudoListName).toList();

/// Parses user-list rows fail-soft: a row that throws is skipped
/// instead of killing the whole list. Never throws.
List<UserListModel> parseUserListModels(List<Map<String, dynamic>> rows) {
  final out = <UserListModel>[];
  for (final row in rows) {
    try {
      out.add(UserListModel.fromJson(row));
    } catch (_) {
      // Skip the bad row; keep the rest.
    }
  }
  return out;
}

/// Decodes the raw `userLists` profile value into its raw JSON rows,
/// preserving every row (and every key inside a row) exactly as
/// stored, so a later full-blob push never drops data this screen
/// does not render. Tolerates a JSON string (including
/// double-encoded), an already-decoded list, a single map, and
/// garbage (→ empty). Never throws.
List<dynamic> decodeUserListsRaw(dynamic raw) {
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

/// The display name of a raw row, or null when the row carries none.
String? userListRowName(dynamic row) {
  if (row is Map) {
    final name = row['name'];
    return name?.toString();
  }
  if (row is String) return row;
  return null;
}

/// The raw item values of a raw row (unmodified, any JSON type).
List<dynamic> userListRowRawItems(dynamic row) {
  if (row is Map) {
    final items = row['items'];
    if (items is List) return List<dynamic>.of(items);
  }
  return const [];
}

/// Visible (non-notes) list models in row order, built from raw rows.
List<UserListModel> visibleListsFromRaw(List<dynamic> rows) {
  final models = <UserListModel>[];
  for (final row in rows) {
    final name = userListRowName(row);
    if (name == null || name == notesPseudoListName) continue;
    models.add(
      UserListModel(
        name: name,
        items: [
          for (final item in userListRowRawItems(row))
            if (item != null && '$item'.trim().isNotEmpty) '$item'.trim(),
        ],
      ),
    );
  }
  return models;
}

/// Maps a VISIBLE list index (notes pseudo-list excluded) to its raw
/// row index. Null when out of range.
int? rawIndexForVisibleList(List<dynamic> rows, int visibleIndex) {
  if (visibleIndex < 0) return null;
  var seen = -1;
  for (var i = 0; i < rows.length; i++) {
    final name = userListRowName(rows[i]);
    if (name == null || name == notesPseudoListName) continue;
    seen++;
    if (seen == visibleIndex) return i;
  }
  return null;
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
  return <String, dynamic>{'name': userListRowName(row) ?? '', 'items': items};
}

List<dynamic> _spliceRow(List<dynamic> rows, int rawIndex, dynamic newRow) {
  final out = List<dynamic>.of(rows);
  out[rawIndex] = newRow;
  return out;
}

/// Splice: append a new empty list (native `createList`). Null when
/// the name is blank (native refuses blank names).
List<dynamic>? userListsWithNewList(List<dynamic> rows, String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return null;
  return [
    ...rows,
    <String, dynamic>{'name': trimmed, 'items': <String>[]},
  ];
}

/// Resolves which raw row a rendered-list operation targets: the
/// row at the visible index is trusted only when its name still
/// equals [expectedName]; otherwise a unique visible list with that
/// name wins; anything else (gone or ambiguous) returns null so the
/// caller aborts instead of touching the wrong list.
int? _resolveListRow(
  List<dynamic> rows,
  int visibleIndex,
  String expectedName,
) {
  final atIndex = rawIndexForVisibleList(rows, visibleIndex);
  if (atIndex != null && userListRowName(rows[atIndex]) == expectedName) {
    return atIndex;
  }
  final matches = <int>[];
  for (var i = 0; i < rows.length; i++) {
    final name = userListRowName(rows[i]);
    if (name != null && name != notesPseudoListName && name == expectedName) {
      matches.add(i);
    }
  }
  return matches.length == 1 ? matches.single : null;
}

/// Splice: remove the visible list at [visibleIndex] (native
/// `deleteList`). Null when the list cannot be identified with
/// certainty in the freshest rows.
List<dynamic>? userListsWithoutList(
  List<dynamic> rows,
  int visibleIndex,
  String expectedName,
) {
  final rawIndex = _resolveListRow(rows, visibleIndex, expectedName);
  if (rawIndex == null) return null;
  return List<dynamic>.of(rows)..removeAt(rawIndex);
}

/// Splice: append [text] to the visible list at [visibleIndex]
/// (native `addItem`). Null on blank text or an unresolvable list.
List<dynamic>? userListsWithAddedItem(
  List<dynamic> rows,
  int visibleIndex,
  String expectedName,
  String text,
) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final rawIndex = _resolveListRow(rows, visibleIndex, expectedName);
  if (rawIndex == null) return null;
  final items = userListRowRawItems(rows[rawIndex])..add(trimmed);
  return _spliceRow(rows, rawIndex, _rowWithItems(rows[rawIndex], items));
}

/// Locates the raw item position for an edit/delete: the rendered
/// [itemIndex] is trusted only when the value there still equals
/// [expectedText]; otherwise a unique exact match wins; anything
/// else (gone or ambiguous) returns null so the caller aborts
/// instead of touching the wrong row.
int? _locateItem(List<dynamic> items, int itemIndex, String expectedText) {
  if (itemIndex >= 0 &&
      itemIndex < items.length &&
      '${items[itemIndex]}' == expectedText) {
    return itemIndex;
  }
  final matches = <int>[
    for (var i = 0; i < items.length; i++)
      if ('${items[i]}' == expectedText) i,
  ];
  return matches.length == 1 ? matches.single : null;
}

/// Splice: replace one item's text (native `editItem`). Null when
/// the new text is blank or the target item cannot be identified
/// with certainty.
List<dynamic>? userListsWithEditedItem(
  List<dynamic> rows,
  int visibleIndex,
  String expectedName,
  int itemIndex,
  String expectedText,
  String newText,
) {
  final trimmed = newText.trim();
  if (trimmed.isEmpty) return null;
  final rawIndex = _resolveListRow(rows, visibleIndex, expectedName);
  if (rawIndex == null) return null;
  final items = userListRowRawItems(rows[rawIndex]);
  final at = _locateItem(items, itemIndex, expectedText);
  if (at == null) return null;
  items[at] = trimmed;
  return _spliceRow(rows, rawIndex, _rowWithItems(rows[rawIndex], items));
}

/// Splice: remove one item (native `deleteItem`). Null when the
/// target item cannot be identified with certainty.
List<dynamic>? userListsWithoutItem(
  List<dynamic> rows,
  int visibleIndex,
  String expectedName,
  int itemIndex,
  String expectedText,
) {
  final rawIndex = _resolveListRow(rows, visibleIndex, expectedName);
  if (rawIndex == null) return null;
  final items = userListRowRawItems(rows[rawIndex]);
  final at = _locateItem(items, itemIndex, expectedText);
  if (at == null) return null;
  items.removeAt(at);
  return _spliceRow(rows, rawIndex, _rowWithItems(rows[rawIndex], items));
}

/// Round 48 — full Lists screen (see file header).
///
/// [backend] is injectable so widget tests can drive the screen with
/// a mock client; production defaults to a real [TabsBackend].
class ListsScreen extends StatefulWidget {
  final TabsBackend? backend;

  final OfflineSyncSnapshot? snapshot;

  const ListsScreen({super.key, this.backend, this.snapshot});

  @override
  State<ListsScreen> createState() => _ListsScreenState();
}

class _ListsScreenState extends State<ListsScreen> {
  late final TabsBackend _backend;
  bool _loading = true;
  bool _fetching = false;
  bool _readOnly = false;
  bool get _canWrite =>
      !_writing && !_readOnly && !_loading && !_failed && !_loadFailed;
  bool _failed = false;
  bool _loadFailed = false; // profile itself was null (auth/network)
  ToolProfileRead? _liveRead;
  bool _writing = false;
  List<dynamic> _rows = const [];
  final Set<int> _expanded = {};
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  // (listIndex, itemIndex) currently in inline-edit mode, if any.
  (int, int)? _editing;

  List<UserListModel> get _lists => visibleListsFromRaw(_rows);

  /// The floating "New list" button only earns its place once there
  /// are lists to scroll past; every other state keeps the app-bar +.
  bool get _showsNewListButton =>
      !_loading && !_failed && !_loadFailed && _lists.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_fetching) return;
    setState(() {
      _fetching = true;
      _loading = true;
      _readOnly = false;
      _failed = false;
      _loadFailed = false;
      _liveRead = null;
      _rows = const [];
      _expanded.clear();
      _editing = null;
      _searchController.clear();
      _query = '';
    });
    void show(Object? value, {required bool cached}) {
      setState(() {
        _rows = decodeUserListsRaw(value);
        _expanded.clear();
        _editing = null;
        if (_lists.isNotEmpty) _expanded.add(0);
        _loading = false;
        _readOnly = cached;
      });
    }

    ToolProfileRead? read;
    try {
      read = await ToolProfileRead.start(_backend, snapshot: widget.snapshot);
      if (!mounted) return;
      final saved = read.cached;
      if (ToolProfileRead.hasSavedList(saved, 'userLists') &&
          await read.isCurrent) {
        if (!mounted) return;
        show(saved!['userLists'], cached: true);
      }
      final profile = await read.fetch();
      final current = await read.isCurrent;
      if (!mounted) return;
      if (!current) {
        setState(() {
          _rows = const [];
          _expanded.clear();
          _editing = null;
          _readOnly = false;
          _loading = false;
          _loadFailed = true;
        });
        return;
      }
      if (profile == null ||
          !profile.containsKey('userLists') ||
          decodeConfirmedUserLists(profile['userLists']) == null) {
        throw StateError('Profile unavailable');
      }

      _liveRead = read;
      show(profile['userLists'], cached: false);
    } catch (_) {
      final current = read == null ? false : await read.isCurrent;
      if (!mounted) return;
      setState(() {
        if (!current) {
          _rows = const [];
          _expanded.clear();
          _editing = null;
          _readOnly = false;
        }
        _loading = false;
        _loadFailed = !_readOnly;
      });
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  void _showSaveError() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        duration: kAppSnackBarDuration,
        content: Text(
          'Could not save that change. Check your connection and try again.',
        ),
      ),
    );
  }

  /// Identity-safe write: re-pull the freshest blob, splice the
  /// change into it, push the WHOLE blob back. On any failure the
  /// error is shown and the screen reloads from the server — no
  /// phantom success. [expandIndex] re-expands a list after the
  /// write lands (list indices can shift across a reload).
  Future<void> _mutate(
    List<dynamic>? Function(List<dynamic> freshRows) splice, {
    int? expandIndex,
  }) async {
    if (!_canWrite) return;
    final read = _liveRead;
    setState(() => _writing = true);
    try {
      if (read == null || !await read.isCurrent) {
        if (mounted) await _load();
        return;
      }
      _backend.invalidateSyncPull();
      final profile = await read.fetch();
      if (!mounted || !await read.isCurrent) {
        if (mounted) await _load();
        return;
      }
      final fresh = profile == null || !profile.containsKey('userLists')
          ? null
          : decodeConfirmedUserLists(profile['userLists']);
      if (fresh == null) {
        _showSaveError();
        await _load();
        return;
      }
      final next = splice(fresh);
      if (next == null) {
        // The target moved or vanished in the freshest data — abort
        // rather than guess, show the error, render the fresh data.
        _showSaveError();
        if (mounted) {
          setState(() {
            _rows = fresh;
            _editing = null;
          });
        }
        return;
      }
      Future<bool> write() =>
          _backend.postSyncProfile({'userLists': jsonEncode(next)});
      final session = read.session;
      if (!await read.isCurrent) {
        if (mounted) await _load();
        return;
      }
      final ok = session == null
          ? await write()
          : await TabsBackend.forSession(session.generation, write);
      if (!mounted || !await read.isCurrent) {
        if (mounted) await _load();
        return;
      }
      if (ok) {
        _backend.invalidateSyncPull();
        setState(() {
          _rows = next;
          _editing = null;
          if (expandIndex != null) _expanded.add(expandIndex);
        });
      } else {
        _showSaveError();
        await _load();
      }
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  Future<void> _showNewListDialog() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _NewListDialog(),
    );
    if (name == null || !mounted) return;
    final newVisibleIndex = _lists.length;
    await _mutate(
      (fresh) => userListsWithNewList(fresh, name),
      expandIndex: newVisibleIndex,
    );
  }

  Future<void> _confirmDeleteList(int index, UserListModel list) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          'Delete "${list.name}"?',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'This will permanently delete the list and all its items.',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              'Cancel',
              style: TextStyle(color: NotelColors.textSecondary),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(backgroundColor: NotelColors.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _mutate((fresh) => userListsWithoutList(fresh, index, list.name));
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
          'Lists',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          // The + only carries the action while the New list button
          // is away (loading, failure, empty).
          if (!_showsNewListButton)
            IconButton(
              icon: Icon(
                Icons.add,
                color: NotelColors.textPrimary,
                semanticLabel: 'New List',
              ),
              onPressed: !_canWrite ? null : _showNewListDialog,
            ),
        ],
      ),
      floatingActionButton: !_showsNewListButton
          ? null
          : FloatingActionButton.extended(
              onPressed: !_canWrite ? null : _showNewListDialog,
              backgroundColor: NotelColors.primary,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add, size: 20),
              label: const Text(
                'New list',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
      body: _readOnly
          ? Column(
              children: [
                SavedToolBanner(refreshing: _fetching, onRetry: () => _load()),
                Expanded(child: _buildBody()),
              ],
            )
          : _buildBody(),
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
              SkeletonBox(height: 84, radius: 16),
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
    final lists = _lists;
    if (lists.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('📋', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 16),
            Text(
              'No lists yet',
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Tap + in the top right to create your first list',
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: !_canWrite ? null : _showNewListDialog,
              style: FilledButton.styleFrom(
                backgroundColor: NotelColors.primary,
              ),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('New List'),
            ),
          ],
        ),
      );
    }
    final query = _query.trim().toLowerCase();
    final shown = <(int, UserListModel)>[
      for (var i = 0; i < lists.length; i++)
        if (query.isEmpty || _matches(lists[i], query)) (i, lists[i]),
    ];
    final searchable = lists.length >= _searchThreshold;
    if (shown.isEmpty) {
      return Column(
        children: [
          _searchField(),
          Expanded(
            child: Center(
              child: Text(
                'No lists or items match "${_query.trim()}"',
                style: TextStyle(
                  color: NotelColors.textSecondary,
                  fontSize: 14,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      );
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(16, searchable ? 0 : 8, 16, 110),
      itemCount: shown.length + (searchable ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        if (searchable && i == 0) return _searchField();
        final entry = shown[i - (searchable ? 1 : 0)];
        return _listCard(entry.$2, entry.$1, highlight: query);
      },
    );
  }

  Widget _failureState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('📋', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 16),
            Text(
              'Couldn\'t load lists',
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
                backgroundColor: NotelColors.primary,
              ),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }

  /// Search shows up only once there are enough lists for it to
  /// earn its place.
  static const int _searchThreshold = 5;

  bool _matches(UserListModel list, String query) {
    if (list.name.toLowerCase().contains(query)) return true;
    for (final item in list.items) {
      if (item.toLowerCase().contains(query)) return true;
    }
    return false;
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 2),
      child: TextField(
        controller: _searchController,
        style: TextStyle(color: NotelColors.textPrimary, fontSize: 14),
        onChanged: (v) => setState(() {
          _query = v;
          final q = v.trim().toLowerCase();
          if (q.isEmpty) return;
          // Open whatever matched, so the hit is on screen.
          final lists = _lists;
          for (var i = 0; i < lists.length; i++) {
            if (_matches(lists[i], q)) _expanded.add(i);
          }
        }),
        decoration: InputDecoration(
          isDense: true,
          hintText: 'Search lists and items',
          hintStyle: TextStyle(color: NotelColors.textSecondary, fontSize: 14),
          prefixIcon: Icon(
            Icons.search,
            size: 20,
            color: NotelColors.textSecondary,
          ),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: Icon(
                    Icons.clear,
                    size: 18,
                    color: NotelColors.textSecondary,
                    semanticLabel: 'Clear search',
                  ),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                ),
          filled: true,
          fillColor: NotelColors.surfaceHigh.withValues(alpha: 0.10),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: NotelColors.surfaceHigh.withValues(alpha: 0.2),
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: NotelColors.surfaceHigh.withValues(alpha: 0.2),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: NotelColors.primary.withValues(alpha: 0.6),
            ),
          ),
        ),
      ),
    );
  }

  Widget _listCard(UserListModel list, int index, {String highlight = ''}) {
    final expanded = _expanded.contains(index);
    final count = list.items.length;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: expanded
            ? NotelColors.primary.withValues(alpha: 0.06)
            : NotelColors.surfaceHigh.withValues(alpha: 0.12),
        border: Border.all(
          color: expanded
              ? NotelColors.primary.withValues(alpha: 0.45)
              : NotelColors.primary.withValues(alpha: 0.18),
        ),
      ),
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(() {
              if (expanded) {
                _expanded.remove(index);
              } else {
                _expanded.add(index);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: NotelColors.primary.withValues(alpha: 0.14),
                    ),
                    child: Icon(
                      listIconFor(list.name),
                      size: 20,
                      color: NotelColors.primaryText,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          list.name,
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.bold,
                            letterSpacing: -0.1,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (count == 0) ...[
                          const SizedBox(height: 3),
                          Text(
                            'No items yet',
                            style: TextStyle(
                              color: NotelColors.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (count > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: NotelColors.primary.withValues(alpha: 0.14),
                      ),
                      child: Text(
                        '$count',
                        style: TextStyle(
                          color: NotelColors.primaryText,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  if (expanded)
                    IconButton(
                      icon: Icon(
                        Icons.delete_outline,
                        color: NotelColors.error.withValues(alpha: 0.7),
                        size: 20,
                        semanticLabel: 'Delete list',
                      ),
                      onPressed: !_canWrite
                          ? null
                          : () => _confirmDeleteList(index, list),
                    ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    color: NotelColors.textSecondary,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: NotelColors.legacyDarkDivider),
            if (count == 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'This list is empty',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
              )
            else
              Column(
                children: [
                  for (
                    var itemIndex = 0;
                    itemIndex < list.items.length;
                    itemIndex++
                  )
                    _itemRow(
                      list,
                      index,
                      itemIndex,
                      first: itemIndex == 0,
                      highlight: highlight,
                    ),
                ],
              ),
            Divider(height: 1, color: NotelColors.legacyDarkDivider),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
              child: _AddItemField(
                enabled: _canWrite,
                onAdd: (text) => _mutate(
                  (fresh) =>
                      userListsWithAddedItem(fresh, index, list.name, text),
                  expandIndex: index,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _itemRow(
    UserListModel list,
    int listIndex,
    int itemIndex, {
    bool first = false,
    String highlight = '',
  }) {
    final text = list.items[itemIndex];
    if (_editing == (listIndex, itemIndex)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
        child: _EditItemField(
          initial: text,
          onSave: (newText) => _mutate(
            (fresh) => userListsWithEditedItem(
              fresh,
              listIndex,
              list.name,
              itemIndex,
              text,
              newText,
            ),
            expandIndex: listIndex,
          ),
          onCancel: () => setState(() => _editing = null),
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        border: first
            ? null
            : Border(
                top: BorderSide(color: NotelColors.legacyDarkHairlineFaint),
              ),
      ),
      child: InkWell(
        onTap: !_canWrite
            ? null
            : () => setState(() => _editing = (listIndex, itemIndex)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 9, 8, 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsets.only(top: 7),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: NotelColors.primary.withValues(alpha: 0.75),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(child: _highlighted(text, highlight)),
              IconButton(
                icon: Icon(
                  Icons.close,
                  size: 14,
                  color: NotelColors.textSecondary.withValues(alpha: 0.4),
                  semanticLabel: 'Delete item',
                ),
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                padding: EdgeInsets.zero,
                onPressed: !_canWrite
                    ? null
                    : () => _mutate(
                        (fresh) => userListsWithoutItem(
                          fresh,
                          listIndex,
                          list.name,
                          itemIndex,
                          text,
                        ),
                        expandIndex: listIndex,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The item text with any search match tinted. Falls back to plain
  /// text when nothing is being searched.
  Widget _highlighted(String text, String query) {
    final style = TextStyle(
      color: NotelColors.textPrimary,
      fontSize: 14.5,
      height: 20 / 14.5,
    );
    final at = query.isEmpty
        ? -1
        : text.toLowerCase().indexOf(query.trim().toLowerCase());
    if (at < 0) return Text(text, style: style);
    final end = at + query.trim().length;
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: text.substring(0, at)),
          TextSpan(
            text: text.substring(at, end),
            style: TextStyle(
              color: NotelColors.primaryText,
              fontWeight: FontWeight.bold,
            ),
          ),
          TextSpan(text: text.substring(end)),
        ],
      ),
      style: style,
    );
  }
}

/// A glanceable icon for a list, picked from its name so lists are
/// told apart at a glance. Pure; unit-tested.
IconData listIconFor(String name) {
  final n = name.toLowerCase();
  bool has(List<String> words) => words.any(n.contains);
  if (has(['grocer', 'shop', 'buy', 'store', 'cart'])) {
    return Icons.shopping_cart_outlined;
  }
  if (has(['food', 'eat', 'meal', 'recipe', 'snack', 'diet'])) {
    return Icons.restaurant_outlined;
  }
  if (has(['question', 'doctor', 'dr.', 'ask', 'appointment'])) {
    return Icons.chat_bubble_outline;
  }
  if (has(['med', 'supplement', 'pill', 'vitamin'])) {
    return Icons.medication_outlined;
  }
  if (has(['symptom', 'trigger', 'flare'])) {
    return Icons.monitor_heart_outlined;
  }
  if (has(['workout', 'gym', 'exercise', 'run', 'stretch'])) {
    return Icons.fitness_center_outlined;
  }
  if (has(['travel', 'trip', 'pack', 'flight'])) {
    return Icons.luggage_outlined;
  }
  if (has(['book', 'read', 'watch', 'listen'])) {
    return Icons.menu_book_outlined;
  }
  if (has(['goal', 'habit', 'routine'])) {
    return Icons.flag_outlined;
  }
  return Icons.checklist_rounded;
}

/// Native "New List" dialog: name field + Create (disabled while
/// the name is blank, exactly like native).
class _NewListDialog extends StatefulWidget {
  const _NewListDialog();

  @override
  State<_NewListDialog> createState() => _NewListDialogState();
}

class _NewListDialogState extends State<_NewListDialog> {
  final TextEditingController _controller = TextEditingController();
  String _text = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NotelColors.surface,
      title: Text(
        'New List',
        style: TextStyle(
          color: NotelColors.textPrimary,
          fontWeight: FontWeight.bold,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        style: TextStyle(color: NotelColors.textPrimary),
        decoration: InputDecoration(
          hintText: 'e.g. Foods good for MCAS',
          hintStyle: TextStyle(color: NotelColors.textSecondary),
        ),
        onChanged: (v) => setState(() => _text = v),
        onSubmitted: (v) {
          if (v.trim().isNotEmpty) Navigator.of(context).pop(v);
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            'Cancel',
            style: TextStyle(color: NotelColors.textSecondary),
          ),
        ),
        FilledButton(
          onPressed: _text.trim().isEmpty
              ? null
              : () => Navigator.of(context).pop(_text),
          style: FilledButton.styleFrom(backgroundColor: NotelColors.primary),
          child: const Text('Create'),
        ),
      ],
    );
  }
}

/// Native add-item row: text field + round add button (enabled only
/// with non-blank text, exactly like native).
class _AddItemField extends StatefulWidget {
  final bool enabled;
  final ValueChanged<String> onAdd;

  const _AddItemField({required this.enabled, required this.onAdd});

  @override
  State<_AddItemField> createState() => _AddItemFieldState();
}

class _AddItemFieldState extends State<_AddItemField> {
  final TextEditingController _controller = TextEditingController();
  String _text = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_text.trim().isEmpty || !widget.enabled) return;
    widget.onAdd(_text);
    _controller.clear();
    setState(() => _text = '');
  }

  @override
  Widget build(BuildContext context) {
    final canAdd = widget.enabled && _text.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                enabled: widget.enabled,
                textCapitalization: TextCapitalization.sentences,
                // GAP-9 (Juno §1f): custom item name cap 100,
                // label counter rules (CapCounter below the row).
                maxLength: TextCaps.itemName,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(TextCaps.itemName),
                ],
                style: TextStyle(color: NotelColors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: 'Add an item...',
                  hintStyle: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 14,
                  ),
                  filled: true,
                  fillColor: NotelColors.surfaceHigh.withValues(alpha: 0.08),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: NotelColors.surfaceHigh.withValues(alpha: 0.2),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: NotelColors.surfaceHigh.withValues(alpha: 0.2),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: NotelColors.primary.withValues(alpha: 0.6),
                    ),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                ),
                onChanged: (v) => setState(() => _text = v),
                onSubmitted: (_) => _submit(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: canAdd ? _submit : null,
              style: FilledButton.styleFrom(
                backgroundColor: NotelColors.primary,
                disabledBackgroundColor: NotelColors.surfaceHigh.withValues(
                  alpha: 0.3,
                ),
                shape: const CircleBorder(),
                padding: const EdgeInsets.all(12),
              ),
              child: const Icon(Icons.add, size: 20, semanticLabel: 'Add item'),
            ),
          ],
        ),
        CapCounter(
          controller: _controller,
          cap: TextCaps.itemName,
          labelStyle: true,
        ),
      ],
    );
  }
}

/// Native inline item edit row: text field + save/cancel buttons.
class _EditItemField extends StatefulWidget {
  final String initial;
  final ValueChanged<String> onSave;
  final VoidCallback onCancel;

  const _EditItemField({
    required this.initial,
    required this.onSave,
    required this.onCancel,
  });

  @override
  State<_EditItemField> createState() => _EditItemFieldState();
}

class _EditItemFieldState extends State<_EditItemField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _controller,
                autofocus: true,
                // GAP-9 (Juno §1f): custom item name cap 100,
                // label counter rules (CapCounter below the row).
                maxLength: TextCaps.itemName,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(TextCaps.itemName),
                ],
                style: TextStyle(color: NotelColors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  counterText: '',
                  filled: true,
                  fillColor: NotelColors.surfaceHigh.withValues(alpha: 0.08),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: NotelColors.primary),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: NotelColors.surfaceHigh.withValues(alpha: 0.2),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: NotelColors.primary),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                onSubmitted: (v) {
                  if (v.trim().isNotEmpty) widget.onSave(v);
                },
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              icon: const Icon(
                Icons.check,
                size: 18,
                color: NotelColors.primary,
                semanticLabel: 'Save',
              ),
              onPressed: () {
                final v = _controller.text;
                if (v.trim().isNotEmpty) widget.onSave(v);
              },
            ),
            IconButton(
              icon: Icon(
                Icons.close,
                size: 18,
                color: NotelColors.textSecondary,
                semanticLabel: 'Cancel',
              ),
              onPressed: widget.onCancel,
            ),
          ],
        ),
        CapCounter(
          controller: _controller,
          cap: TextCaps.itemName,
          labelStyle: true,
        ),
      ],
    );
  }
}
