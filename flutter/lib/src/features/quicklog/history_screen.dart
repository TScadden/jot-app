import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/text_caps.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/run_store.dart';
import 'package:tabs_lab/src/data/workout_sync_store.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/water_log_mirror.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/home/feeling_checkin_card.dart';
import 'package:tabs_lab/src/features/home/flare_day_logging.dart'
    show flareTag;
import 'package:tabs_lab/src/features/home/good_day_logging.dart'
    show goodDayTag;
import 'package:tabs_lab/src/features/home/intake_logging.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

// ── Round 42 — entry editing (pure helpers, ports of native
// `EntryDetailViewModel` in EntryDetailScreen.kt) ────────────────────

/// Parses an entry's chips JSON-array string into labels. Tolerant,
/// never throws: malformed payloads render as NO chips (native decodes
/// `List<String>` and falls back to `emptyList()` on error). Raw JSON
/// is never rendered to a screen.
List<String> parseEntryChips(String chipsJson) {
  final raw = chipsJson.trim();
  if (raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded.map((c) => '$c').where((c) => c.isNotEmpty).toList();
    }
  } catch (_) {
    // Fall through: malformed chips are no chips.
  }
  return const [];
}

/// Native detail body display + edit-field initial value:
/// `body + "\n\n" + manualText` when manualText is non-blank, else body.
///
/// Dedupe (Nov 9, 2026): Quick Log's save stores body as the composed
/// text (chips + manual text) AND manualText as the same typed text,
/// so for entries saved that way the manual text is already inside
/// the body — a note-only entry has body == manualText, and a
/// chips+note entry's body ends with manualText. Joining those again
/// rendered the note twice. When the body already contains the
/// manual text (equal to it, or ending with it), the body alone is
/// the display text; only a genuine separate body/manualText pair
/// (native-style rows) is joined with "\n\n". Display only — stored
/// data is never rewritten here.
///
/// Phase 1 item 4 guard: an Intake-tagged entry's manualText is a
/// structured JSON payload, never user copy — it displays BODY ONLY,
/// so the payload can never render on screen.
///
/// Water log mirror (Dec 5, 2026): a mirrored entry's manualText is
/// the same kind of structured payload — BODY ONLY, same guard.
String entryCombinedText(QuickLogEntry entry) {
  if (isIntakeEntry(entry)) return entry.body;
  if (hasWaterMirrorTag(entry)) return entry.body;
  final manual = entry.manualText;
  if (!manual.isNotBlank) return entry.body;
  if (entry.body == manual || entry.body.endsWith(manual)) {
    return entry.body;
  }
  return '${entry.body}\n\n$manual';
}

/// Native `updateText(body, "")`: the edited combined text becomes the
/// body and manualText is cleared. Same id/timestamp/chips/category.
///
/// Intake-tagged entries never reach this helper from the UI (their
/// text-edit affordance routes to the intake editor sheet, which
/// rewrites body + payload together — see _EntryDetailDialogState).
QuickLogEntry editedEntryText(QuickLogEntry entry, String newText) =>
    entry.copyWith(body: newText, manualText: '');

/// Native `updateCategory(categoryId)`: sets the category AND replaces
/// the chips with a JSON array holding exactly the new category name
/// (`JSONArray(listOf(catName))`), or `[]` when the name is blank.
/// Same id/timestamp/body/manualText.
///
/// Phase 1 item 4 guard: for an Intake-tagged entry a category
/// change preserves the entry's chips (the reserved tag + kind) —
/// ONLY the categoryId changes, or the entry would silently stop
/// being an intake record.
QuickLogEntry editedEntryCategory(
  QuickLogEntry entry,
  QuickLogCategory category,
) {
  if (isIntakeEntry(entry)) {
    return entry.copyWith(categoryId: category.id);
  }
  // Water log mirror (Dec 5, 2026): the same chip-preservation
  // guard — a category change must never strip the mirror tag or
  // the entry silently stops being a managed mirror. (The dialog
  // hides the picker for mirrors entirely; this is defense in
  // depth for any other caller.)
  if (hasWaterMirrorTag(entry)) {
    return entry.copyWith(categoryId: category.id);
  }
  final chips =
      category.name.trim().isEmpty ? '[]' : jsonEncode([category.name]);
  return entry.copyWith(categoryId: category.id, chips: chips);
}

/// Native picker order: `CategoryDao.getAllCategories()` is
/// `ORDER BY sortOrder ASC`. Input is the account's REAL categories
/// from the sync pull — never hardcoded.
List<QuickLogCategory> sortedCategoriesForPicker(
  List<QuickLogCategory> categories,
) {
  final sorted = categories.toList();
  sorted.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  return sorted;
}

/// Candidate copy for the category-picker search field in the entry
/// detail dialog (founder-approved mock, Nov 12, 2026). Juno rules
/// the final string — this constant is the ONLY place the candidate
/// lives, so her ruling is a one-line change.
// ignore: constant_identifier_names
const String TODO_JUNO_HISTORY_CATEGORY_SEARCH_HINT = 'Search categories';

/// Pure filter for the detail dialog's category picker: a trimmed,
/// case-insensitive substring match on the category name. An empty
/// (or whitespace-only) query returns every category, in the input
/// order (the dialog passes the sortOrder-sorted picker list).
/// Display only — filtering never mutates the category list, the
/// entry, or any save path.
List<QuickLogCategory> filterCategoriesForPicker(
  List<QuickLogCategory> categories,
  String query,
) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return categories.toList();
  return categories
      .where((c) => c.name.toLowerCase().contains(q))
      .toList();
}

/// Locked check-in detection (Round 21 identity — the sync DTO has no
/// `source` field): the entry sits in the resolved Mood & Energy
/// category AND carries the reserved "Daily Ranking" chip. Native
/// locks by `source == "Energy check-in"` regardless of date, so this
/// identity check carries no date window either — the [04:00, +1d)
/// energy-day window in [hasFeelingCheckIn] only decides whether
/// TODAY already has a check-in, not whether an entry IS one.
/// ROUND 4 (F1) — display identity for a synced workout: an
/// entry presents as a synced workout when its chips carry the
/// synced marker ([isSyncedWorkoutEntry]) OR the warmed
/// [WorkoutSyncStore] holds a live, synced-origin link for its
/// id. The link store is the identity of record (DESIGN §1.5
/// R2): a History category edit replaces chips wholesale and
/// strips both markers, so chips alone would lose the Workout
/// presentation for exactly the entries the founder edited.
/// When the store is not warmed it holds no links this process
/// can know about, and chips alone decide — the same isWarmed
/// discipline as the delete hook in this file. Manual-origin
/// (adopted) links never make an entry a synced workout.
bool isSyncedWorkoutForDisplay(
  QuickLogEntry entry, {
  WorkoutSyncStore? store,
}) {
  if (isSyncedWorkoutEntry(entry)) return true;
  final s = store ?? WorkoutSyncStore.instance;
  if (!s.isWarmed) return false;
  return s.isSyncedWorkoutEntryId(entry.id);
}

bool isLockedCheckInEntry(
  QuickLogEntry entry,
  List<QuickLogCategory> categories,
) {
  final moodId = resolveFeelingCategoryId(categories);
  if (moodId == null || entry.categoryId != moodId) return false;
  return chipsContainFeelingTag(entry.chips);
}

/// Native category-change guard for medication entries:
/// `source == "Medications Tab" || chips.contains("Medication Tab")`.
/// The sync DTO carries no source, so the chips half is what Flutter
/// can check. Text editing stays allowed for these entries (native
/// `updateText` has no medication guard).
bool isMedicationTabEntry(QuickLogEntry entry) =>
    entry.chips.contains('Medication Tab');

extension _StringNotBlank on String {
  bool get isNotBlank => trim().isNotEmpty;
}

/// The ONE per-entry sync badge state model, shared by the
/// History cards and Quick Log's recent-suggestion chips (F5):
/// the states and copy live here only, so the two surfaces can
/// never diverge. A row with no outbox record AFTER the outbox's
/// disk load has landed came from (or has since been confirmed by)
/// the server pull: Synced. A staged row reads Syncing while its
/// push is pending and Not synced after a failed push. Before the
/// load lands, a row's state is genuinely unknown — a record
/// staged by a previous session may sit on disk unseen — so it
/// reads Syncing (unconfirmed), never Synced; the load's
/// completion notification corrects it immediately.
class LogEntrySyncBadge extends StatelessWidget {
  final LogEntryOutbox outbox;
  final String entryId;

  const LogEntrySyncBadge({
    super.key,
    required this.outbox,
    required this.entryId,
  });

  @override
  Widget build(BuildContext context) {
    final status = outbox.statusFor(entryId);
    final (icon, label, color) = switch (status) {
      LogEntrySyncStatus.failed => (
          Icons.cloud_off,
          'Not synced',
          NotelColors.error,
        ),
      LogEntrySyncStatus.pending => (
          Icons.cloud_upload,
          'Syncing',
          NotelColors.primary,
        ),
      null when !outbox.isLoaded => (
          Icons.cloud_upload,
          'Syncing',
          NotelColors.primary,
        ),
      null => (Icons.cloud_done, 'Synced', NotelColors.primary),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// Round 19 — the History view (clock-arrow icon on Quick Log). A
/// faithful Flutter port of native `HistoryScreen.kt` +
/// `HistoryViewModel.kt`, plus the founder addendum: the circular-arrow
/// button moved here from the Quick Log input row.
///
/// Round 19b (founder, Oct 12 2026): the AI Insights tab was removed —
/// the backend "insights" payload turned out to be raw biometric JSON
/// blobs rendered as garbage (epoch-0 dates, "Original entry
/// unavailable"). History is LOGS only now, full width, no tab bar.
///
/// What the moved button does (traced from native source):
/// `QuickLogScreen`'s replay icon calls
/// `QuickLogViewModel.repeatLastEntry()` — it takes the single most
/// recent log entry and inserts a DUPLICATE of it (same category, body,
/// chips, new timestamp, source "Repeat Last Entry"). It is NOT an
/// undo/delete. The duplicate now requires an explicit preview and confirmation.
///
/// Data: the user's REAL history — sync-pull `entries[]` (the same
/// source native syncs into its local DB; his ~580 entries). Native
/// loads the whole list via a Room Flow with NO pagination (LazyColumn
/// renders lazily); this port mirrors that — one pull, full list.
/// Honest empty/error states; never fake entries.
// ignore: constant_identifier_names
const String TODO_JUNO_HISTORY_LOAD_ERROR =
    'Something went wrong loading history. Please try again.';

class HistoryScreen extends StatefulWidget {
  final TabsBackend? backend;

  /// Migraine log trio fix 1 (Juno ruling 2026-10-27,
  /// 2026-10-27-migraine-log-trio-juno.md §A condition 3): when
  /// set, once the initial load lands, the entry with this id is
  /// opened in its detail dialog — the Today Summary completion
  /// line's tap lands on THAT entry, not the list top.
  final String? focusEntryId;

  final LogEntryOutbox? outbox;

  const HistoryScreen({
    super.key,
    this.backend,
    this.focusEntryId,
    this.outbox,
  });

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  TabsBackend get _backend => widget.backend ?? TabsBackend();
  LogEntryOutbox get _outbox => widget.outbox ?? LogEntryOutbox.instance;

  bool _loading = true;
  bool _focusHandled = false;
  bool _repeatBusy = false;
  late final Future<({String owner, int generation})?> _repeatScreenSession;
  String? _loadError;
  List<QuickLogEntry> _entries = const [];

  /// Ids present in the most recent raw server pull, before the
  /// outbox overlay. This is how an edit knows whether its row is a
  /// server-known update or a still-local creation.
  Set<String> _serverEntryIds = const {};
  List<QuickLogCategory> _categories = const [];
  DateTime? _lastSyncAt;

  /// Offline-streak package: true while the list shows the last
  /// answered pull because the server cannot be reached.
  bool _offline = false;
  bool _refreshing = false;
  String? _cachedHistoryOwner;

  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  String? _categoryFilter;
  bool _todayOnly = false;

  /// Vera Wave A Condition 3: fetch generation guard for
  /// [_fetchIntoState]. Monotonically increasing; only the newest
  /// fetch may apply its result / setState. A stale in-flight
  /// revalidate (e.g. a delete's fetch holding a pre-Undo snapshot)
  /// landing after a newer fetch must not overwrite `_entries`
  /// with its stale pull and hide a just-restored row.
  int _fetchGeneration = 0;

  static const _chipInk = NotelColors.onPrimary; // native LegacyDarkChipInk

  @override
  void initState() {
    super.initState();
    _repeatScreenSession = _captureRepeatSession();
    _outbox.addListener(_onOutboxChanged);
    _load();
  }

  @override
  void dispose() {
    _outbox.removeListener(_onOutboxChanged);
    _searchController.dispose();
    super.dispose();
  }

  /// The outbox is the sync-state source for the cards: a background
  /// push landing (or failing) re-renders the affected badge, and a
  /// row staged elsewhere merges in over the displayed list.
  void _onOutboxChanged() {
    if (!mounted) return;
    if (_cachedHistoryOwner != null && _outbox.ownerEmail != _cachedHistoryOwner) return;
    setState(() {
      _entries = _outbox.merge(_entries);
    });
  }

  /// Kicks the outbox disk load WITHOUT gating the screen load on
  /// it. Storage reads ride a platform channel whose latency must
  /// never hold the list hostage (the app's caches all load lazily
  /// the same way): [LogEntryOutbox.merge] over a not-yet-loaded
  /// outbox is the identity, and the load's completion notification
  /// re-merges the overlay via [_onOutboxChanged] the moment it
  /// lands — a frame later in the worst case. Until it lands, rows
  /// render the unconfirmed (Syncing) badge rather than borrowing
  /// Synced for a state nobody has verified yet.
  void _primeOutbox() {
    unawaited(() async {
      try {
        await _outbox.load(ownerEmail: await _backend.readEmail());
      } catch (_) {
        try {
          await _outbox.load();
        } catch (_) {}
      }
    }());
  }

  /// Initial load (and retry from the error state).
  ///
  /// Round 19c: the initial open no longer shows a full-screen
  /// spinner either — the body renders a skeleton shaped like the
  /// real history (search field, filter chips, entry cards) while
  /// this runs (see `_buildInitialSkeleton`). `_loading` still means
  /// ONLY "initial load / error retry" — round 19b's mutation paths
  /// (optimistic delete/repeat + quiet `_revalidate()`) never touch
  /// it and are unchanged.
  Future<void> _load() async {
    setState(() {
      _loading = _lastSyncAt == null && _entries.isEmpty;
      _loadError = null;
    });
    // Migraine log trio fix 2: the initial load must NOT be served
    // by the 5-minute sync-pull TTL cache — it hid a just-saved
    // migraine entry from the founder (the entry existed; History
    // showed the cached pre-save pull). Invalidate first, exactly
    // as _revalidate() does for post-mutation refreshes.
    _backend.invalidateSyncPull();
    await _fetchIntoState();
  }

  /// Stale-while-revalidate (founder addendum #3, Oct 12 2026).
  ///
  /// ROOT CAUSE of the old "every action reloads the whole screen" bug:
  /// mutations (delete, repeat) and the old manual sync button all
  /// funnelled into `_refresh()`, which called `_load()` — and `_load()`
  /// unconditionally set `_loading = true`, swapping the whole body for
  /// a spinner and refetching everything. Mutations now update
  /// `_entries` locally (optimistically) and this quiet revalidation
  /// merges fresh server state in the background WITHOUT ever touching
  /// `_loading`/`_loadError` — what's on screen stays on screen.
  Future<void> _revalidate() async {
    _backend.invalidateSyncPull();
    await _fetchIntoState(quiet: true, retryPending: false);
  }

  /// Background push + reconcile for staged entries. A successful
  /// flush invalidates the pull (inside the outbox) and revalidates;
  /// a failed flush leaves the rows on screen with their Not synced
  /// badge — never a rollback of a durably saved local change.
  Future<void> _flushOutboxThenRevalidate() async {
    if (!_outbox.hasPending) return;
    final allOk = await _outbox.flush(_backend);
    if (!mounted) return;
    if (allOk) {
      await _revalidate();
    } else {
      setState(() {});
    }
  }

  Future<void> _fetchIntoState({
    bool quiet = false,
    bool retryPending = true,
  }) async {
    // Vera Wave A Condition 3: claim a generation; every apply
    // point below re-checks it, so only the newest fetch lands.
    final generation = ++_fetchGeneration;
    bool isNewest() => generation == _fetchGeneration;
    _primeOutbox();
    bool seeded = false;
    try {
      if (!quiet) setState(() => _refreshing = true);
      final livePull = _backend.fetchSyncPull().catchError((_) => null);
      // Start the fresh read now, but never make the last confirmed list
      // wait for the connection or its timeout. All applies are guarded.
      if (!quiet && OfflineSyncSnapshot.instance.isEnabled) {
        seeded = await _showOfflineHistory(isNewest: isNewest);
        if (seeded && mounted && isNewest() && widget.focusEntryId != null &&
            _entries.any((e) => e.id == widget.focusEntryId)) {
          _maybeOpenFocusedEntry();
        }
      }
      final pull = await livePull;
      if (!mounted) return;
      if (!isNewest()) return;
      if (pull == null || pull['entries'] is! List) {
        // Offline-streak package (Dec 19, 2026): with no connection,
        // show the history saved from the last answered pull (plus
        // anything staged since) instead of an error.
        if ((!quiet || _entries.isEmpty) &&
            OfflineSyncSnapshot.instance.isEnabled) {
          final shown = seeded || await _showOfflineHistory(isNewest: isNewest);
          if (!mounted || !isNewest()) return;
          if (shown) {
            unawaited(_outbox.flush(_backend));
            return;
          }
        }
        // Quiet failure keeps the displayed data; only the bare
        // initial load surfaces the error screen — and only when
        // there is not even a locally staged entry to show.
        if (!quiet) {
          setState(() {
            _entries = _outbox.merge(_entries);
            _loading = false;
            _loadError = _entries.isEmpty && _lastSyncAt == null
                ? "Couldn't reach the Tabs server. "
                    'Check your connection and retry.'
                : null;
          });
          unawaited(_outbox.flush(_backend));
        }
        return;
      }
      final serverEntries = _sorted(pull);
      setState(() {
        _serverEntryIds = {for (final e in serverEntries) e.id};
        _entries = _outbox.merge(serverEntries);
        _lastSyncAt = DateTime.now();
        _offline = false;
        _cachedHistoryOwner = null;
        _loading = false;
        _loadError = null;
      });
      // Categories ride the same cached pull (no extra fetch).
      final cats = await _backend.fetchLogCategories();
      if (mounted && isNewest()) {
        setState(() {
          _categories = cats;
        });
      }
      if (!quiet && mounted && isNewest()) _maybeOpenFocusedEntry();
      // History opening is a normal sync trigger: rows staged by an
      // earlier session (including one killed before its push) retry
      // here, behind the already-rendered list.
      if (retryPending && mounted && isNewest()) {
        unawaited(_flushOutboxThenRevalidate());
      }
    } catch (_) {
      if (!mounted) return;
      if (!isNewest()) return;
      if (!quiet) {
        setState(() {
          _loading = false;
          _loadError = seeded || _lastSyncAt != null || _entries.isNotEmpty
              ? null : TODO_JUNO_HISTORY_LOAD_ERROR;
        });
      }
      // Quiet failure: keep what's on screen; the next action retries.
    } finally {
      if (mounted && isNewest() && _refreshing) setState(() => _refreshing = false);
    }
  }

  /// Fix 1 focus: open the focused entry's detail dialog exactly
  /// once, after the initial load (entries AND categories) is in
  /// state, so the dialog titles itself with the real category.
  /// Absent entry → nothing opens; the list stands as-is.
  void _maybeOpenFocusedEntry() {
    final focusId = widget.focusEntryId;
    if (focusId == null || _focusHandled) return;
    _focusHandled = true;
    final entry = _entries.where((e) => e.id == focusId).firstOrNull;
    if (entry == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showEntryDetail(entry);
    });
  }

  /// Fills the list from [OfflineSyncSnapshot]. False when no saved
  /// history exists for this account.
  Future<bool> _showOfflineHistory({required bool Function() isNewest}) async {
    try {
      final snap = OfflineSyncSnapshot.instance;
      final session = await _backend.captureCoachActionSession();
      final email = await _backend.readEmail();
      if (session == null || email == null || email.isEmpty) return false;
      final saved = await snap.entries(owner: email);
      if (saved == null) return false;
      final cats = await snap.categories(owner: email);
      final current = await _backend.captureCoachActionSession();
      if (!mounted || !isNewest() || session != current ||
          await _backend.readEmail() != email) {
        return false;
      }
      if (!mounted || !isNewest()) return false;
      final sorted = [...saved]
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      setState(() {
        _serverEntryIds = {for (final e in sorted) e.id};
        _cachedHistoryOwner = email.trim().toLowerCase();
        _entries = _outbox.ownerEmail == _cachedHistoryOwner ? _outbox.merge(sorted) : sorted;
        if (cats != null) _categories = cats;
        _lastSyncAt = snap.savedAt;
        _offline = true;
        _loading = false;
        _loadError = null;
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  List<QuickLogEntry> _sorted(Map<String, dynamic> pull) {
    final raw = pull['entries'];
    final out = <QuickLogEntry>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map<String, dynamic>) {
          try {
            out.add(QuickLogEntry.fromJson(e));
          } catch (_) {}
        }
      }
    }
    out.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return out;
  }

  // Share one render snapshot across the chip counts, result count and list.
  ({List<QuickLogEntry> entries, int todayCount, Map<String, int> categoryCounts})
      _logView() {
    final now = DateTime.now();
    final midnight =
        DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final categoryCounts = <String, int>{};
    final filtered = <QuickLogEntry>[];
    final query = _searchQuery.trim().toLowerCase();
    final categoryNames = <String, String>{};
    if (query.isNotEmpty) {
      for (final category in _categories) {
        categoryNames.putIfAbsent(category.id, () => category.name.toLowerCase());
      }
    }
    var todayCount = 0;
    for (final entry in _entries) {
      final isToday = entry.timestamp >= midnight;
      if (isToday) todayCount++;
      categoryCounts.update(entry.categoryId, (n) => n + 1, ifAbsent: () => 1);
      if ((_todayOnly && !isToday) ||
          (_categoryFilter != null && entry.categoryId != _categoryFilter)) {
        continue;
      }
      if (query.isEmpty ||
          entry.body.toLowerCase().contains(query) ||
          (categoryNames[entry.categoryId]?.contains(query) ?? false) ||
          parseEntryChips(entry.chips)
              .any((chip) => chip.toLowerCase().contains(query))) {
        filtered.add(entry);
      }
    }
    return (entries: filtered, todayCount: todayCount, categoryCounts: categoryCounts);
  }

  void _clearLogFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _categoryFilter = null;
      _todayOnly = false;
    });
  }

  Future<({String owner, int generation})?> _captureRepeatSession() async {
    try {
      return await _backend.captureCoachActionSession();
    } catch (_) {
      return null;
    }
  }

  void _repeatFailed() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        duration: kAppSnackBarDuration,
        content: Text("Couldn't repeat that entry — try again."),
      ),
    );
  }

  Future<void> _repeatLastEntry() async {
    if (_repeatBusy || _entries.isEmpty) return;
    // Snapshot exactly what the dialog previews, even if a newer entry
    // arrives from sync or the outbox while the dialog is open.
    final last = _entries.first;
    final category = _categories
        .where((category) => category.id == last.categoryId)
        .firstOrNull
        ?.name;
    setState(() => _repeatBusy = true);
    try {
      final session = await _repeatScreenSession;
      if (!mounted) return;
      if (session == null || await _captureRepeatSession() != session) {
        _repeatFailed();
        return;
      }
      if (!mounted) return;
      final description =
          last.body.trim().isNotEmpty ? last.body.trim() : last.manualText.trim();
      final chips = parseEntryChips(last.chips);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Repeat entry?'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('This creates a new log with the current time.'),
              const SizedBox(height: 12),
              if (category != null) Text(category),
              Text('Originally logged: ${_formatDateTime(last.timestamp)}'),
              if (description.isNotEmpty) Text(description),
              if (chips.isNotEmpty) Text(chips.join(' · ')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Repeat entry'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      if (await _captureRepeatSession() != session || !mounted) return;
      final id = await _outbox.allocateEntryId(
        ownerEmail: session.owner,
        requireOwnerMatch: true,
      );
      if (await _captureRepeatSession() != session || !mounted) return;
      final dupe = QuickLogEntry(
        id: id,
        categoryId: last.categoryId,
        body: last.body,
        chips: last.chips,
        manualText: last.manualText,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      );
      final staged = await _outbox.stage(
        dupe,
        ownerEmail: session.owner,
        serverKnown: false,
        requireOwnerMatch: true,
      );
      if (!mounted || await _captureRepeatSession() != session || !mounted) {
        return;
      }
      if (!staged) {
        _repeatFailed();
        return;
      }
      setState(() => _entries = _outbox.merge([dupe, ..._entries]));
      final today = todayEntryCount(_entries);
      _syncHomeEntryCount(today);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: kAppSnackBarDuration,
          content: Text('Entry repeated · $today today'),
        ),
      );
      unawaited(TabsBackend.forSession(
        session.generation,
        _flushOutboxThenRevalidate,
      ));
    } catch (_) {
      _repeatFailed();
    } finally {
      if (mounted) setState(() => _repeatBusy = false);
    }
  }

  /// Round 59 — entry creation/deletion here changes today's count,
  /// which the Home strip + home-screen widget render from
  /// [HomeDataCache]. Mirror + persist (persist pushes the widget),
  /// exactly as the Quick Log save path does. Fire-and-forget;
  /// neither call can throw.
  void _syncHomeEntryCount(int todayCount) {
    HomeDataCache.instance.applyLogCountToday(todayCount);
    unawaited(HomeDataCache.instance.persist());
  }

  /// Wave A remainder (SCORECARD-9 #5): the "Entry removed" toast
  /// for a successful delete, carrying Undo (strings signed by
  /// Juno verbatim). [index] is the row's captured position;
  /// [cancelledRecord] is the pending outbox record the delete
  /// cancelled, if any — Undo restores it exactly (the same
  /// machinery the server-failure path below uses), otherwise it
  /// re-stages the entry through the outbox upsert on its original
  /// id, so a server-deleted row is recreated in place by the same
  /// idempotent write the edit path reuses — never duplicated.
  /// [priorWorkoutLink] is the workout-sync link the delete
  /// tombstoned, if any — Undo restores it via
  /// [WorkoutSyncStore.restoreLink] so the restored entry keeps
  /// its live link and the next workout sync treats it as the
  /// live entry it is, not as a deleted one.
  void _showRemovedSnackBar(
    QuickLogEntry entry,
    int index, {
    LogEntryOutboxRecord? cancelledRecord,
    ({String key, WorkoutLink link})? priorWorkoutLink,
    RunRecord? priorRunRecord,
  }) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: kAppSnackBarDuration,
        persist: false,
        content: const Text('Entry removed'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => unawaited(
            _undoDelete(
              entry,
              index,
              cancelledRecord,
              priorWorkoutLink: priorWorkoutLink,
              priorRunRecord: priorRunRecord,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _undoDelete(
    QuickLogEntry entry,
    int index,
    LogEntryOutboxRecord? cancelledRecord, {
    ({String key, WorkoutLink link})? priorWorkoutLink,
    RunRecord? priorRunRecord,
  }) async {
    // Vera Wave A Condition 1 (BLOCKING, data loss): the outbox
    // stage/restore bool is the contract — false means the local
    // write itself failed, no outbox record exists, and the entry
    // must NOT be presented as restored. Reinserting it anyway
    // rendered it with no outbox record (read as Synced) while
    // the server row stayed deleted, so it vanished permanently
    // on the next load after a visibly successful Undo. On false:
    // keep it out of `_entries`, do not restore the workout link
    // (the tombstone stands — the entry stays deleted), do not
    // sync the Home count or flush, and surface the honest
    // try-again error so the user knows the entry stays deleted.
    final bool restoredOk;
    if (cancelledRecord != null) {
      restoredOk =
          await _outbox.restoreForBackend(cancelledRecord, backend: _backend);
    } else {
      restoredOk = await _outbox.stageForBackend(
        entry,
        backend: _backend,
        serverKnown: true,
      );
    }
    if (!mounted) return;
    if (!restoredOk) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: kAppSnackBarDuration,
          content: Text("Couldn't undo that delete — try again."),
        ),
      );
      return;
    }
    // The entry is back, so its workout link is restored with it —
    // the delete's tombstone is lifted exactly (DESIGN §1.4
    // failure symmetry, same restore the delete-failure exits use).
    final prior = priorWorkoutLink;
    if (prior != null) {
      await WorkoutSyncStore.instance.restoreLink(prior.key, prior.link);
      if (!mounted) return;
    }
    // Runs tool (Nov 29, 2026): the run's tombstone is lifted
    // with the entry, exactly like the workout link above.
    // Vera condition 2: the restore's persist bool is handled
    // like the entry restore's above — a false means the lift
    // is not durable, so the undo is reported honestly with the
    // try-again error instead of a silent memory-only success.
    final priorRun = priorRunRecord;
    if (priorRun != null) {
      final runRestored =
          await RunStore.instance.restoreRecord(priorRun);
      if (!mounted) return;
      if (!runRestored) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text("Couldn't undo that delete — try again."),
          ),
        );
        return;
      }
    }
    setState(() {
      if (_entries.any((e) => e.id == entry.id)) return;
      final restored = [..._entries];
      restored.insert(
        index > restored.length ? restored.length : index,
        entry,
      );
      _entries = restored;
    });
    _syncHomeEntryCount(todayEntryCount(_entries));
    unawaited(_flushOutboxThenRevalidate());
  }

  Future<void> _deleteEntry(QuickLogEntry entry) async {
    // Juno ruling (PR #190 merge condition): NO confirmation
    // dialog precedes this delete. Every successful path below
    // offers Undo via the "Entry removed" snackbar
    // (_showRemovedSnackBar), so the old dialog's "This cannot be
    // undone." copy was false on every path that reached it. This
    // is the only History single-entry delete flow — both entry
    // points (the card delete button and the intake editor
    // sheet's delete action, via _EntryDetailDialog.onDeleteEntry)
    // funnel here, and no non-Undo irreversible variant exists in
    // this screen — so the dialog is removed entirely and the
    // delete proceeds directly.
    // In-flight interplay: a push already on the wire may be
    // carrying this very row. Deleting underneath it would let the
    // push resurrect the row server-side after the delete (a
    // local-only create would land as a brand-new row; a server
    // DELETE could land first and the upsert recreate the row).
    // So: mark the row deleting (pushes starting now skip it), join
    // the in-flight push, and only then classify — a create that
    // just landed has left the queue and takes the server DELETE
    // path below; one whose push failed is back in the queue as a
    // local-only record and takes the cancel-only path.
    _outbox.markDeleting(entry.id);
    try {
      await _outbox.settleInFlightPush();
      if (!mounted) return;
      final index = _entries.indexWhere((e) => e.id == entry.id);
      if (index < 0) return;
      // Workout-sync tombstone (DESIGN §1.4): there is no server
      // tombstone, so a deleted synced workout would be
      // re-created by the next workout sync unless the link is
      // tombstoned LOCALLY first. Written here — after
      // markDeleting/settle, before the cancel/DELETE branch —
      // so a crash mid-delete leaves the safe state (workout
      // stays gone; a row that later reappears from the pull is
      // a normal entry whose second delete finds the link
      // already tombstoned). The tombstone applies the decision-4
      // strip: the record keeps only {state}. On every failure
      // exit below that restores the entry, the prior link state
      // is restored with it, mirroring the cancelledRecord
      // discipline.
      //
      // Warmed-store gate: the store is warmed owner-bound at
      // bootstrap (main.dart) before any screen exists, so a
      // live delete always finds it loaded. The hook must never
      // AWAIT a cold disk warm inline — a storage future that
      // cannot complete in the caller's async zone would park
      // the delete forever (the outbox's own deadlock lesson).
      // An unwarmed store holds no links this process can know
      // about (a failed warm is the C-01 state: links are
      // unreadable, and the next capture's warm retries).
      final priorWorkoutLink = WorkoutSyncStore.instance.isWarmed
          ? await WorkoutSyncStore.instance.tombstoneForEntry(entry.id)
          : null;
      if (!mounted) return;
      Future<void> restoreWorkoutLink() async {
        final prior = priorWorkoutLink;
        if (prior == null) return;
        await WorkoutSyncStore.instance.restoreLink(prior.key, prior.link);
      }
      // Runs tool tombstone (Nov 29, 2026, SPEC decision 3):
      // same discipline as the workout tombstone above — when
      // the deleted entry is an imported run's linked entry,
      // tombstone the run's link LOCALLY first (the record stays
      // in Runs, marked tombstoned, so neither a re-upload nor a
      // later first HC sync recreates the entry; the workout
      // sync consult reads these windows). Same warmed-store
      // gate, same restore symmetry on every failure exit.
      final runTombstone = RunStore.instance.isWarmed
          ? await RunStore.instance.tombstoneForEntry(entry.id)
          : null;
      if (!mounted) return;
      if (runTombstone != null && !runTombstone.persisted) {
        // Vera condition 2: the run tombstone did not durably
        // persist (the store rolled its memory back to match
        // disk, so the run still claims its live link). Deleting
        // the entry now would reopen the HC-resurrection path
        // the tombstone exists to close. Abort the delete
        // honestly — the same shape as the cancel-null exit
        // below: restore the workout link and surface the
        // try-again error with the entry kept.
        await restoreWorkoutLink();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text("Couldn't delete that entry — try again."),
          ),
        );
        return;
      }
      final priorRunRecord = runTombstone?.prior;
      Future<void> restoreRunRecord() async {
        final prior = priorRunRecord;
        if (prior == null) return;
        await RunStore.instance.restoreRecord(prior);
      }
      // Pending-outbox interplay: a queued upsert for this row must be
      // cancelled BEFORE any server delete, or a later flush would
      // resurrect the row. A local-only creation never reached the
      // server, so cancelling its upsert IS the whole delete. A
      // server-known row still needs the server DELETE below; if that
      // fails, the cancelled edit is restored with the row.
      final pendingRecord = _outbox.recordFor(entry.id);
      LogEntryOutboxRecord? cancelledRecord;
      if (pendingRecord != null) {
        cancelledRecord =
            await _outbox.cancelForBackend(entry.id, backend: _backend);
        if (!mounted) return;
        if (cancelledRecord == null) {
          // The delete did not happen — the entry stays, so its
          // workout link is restored too.
          await restoreWorkoutLink();
          await restoreRunRecord();
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              duration: kAppSnackBarDuration,
              content: Text("Couldn't delete that entry — try again."),
            ),
          );
          return;
        }
        if (!pendingRecord.serverKnown) {
          setState(() => _entries = [..._entries]..removeAt(index));
          _syncHomeEntryCount(todayEntryCount(_entries));
          _showRemovedSnackBar(
            entry,
            index,
            cancelledRecord: cancelledRecord,
            priorWorkoutLink: priorWorkoutLink,
            priorRunRecord: priorRunRecord,
          );
          return;
        }
      }
      // Optimistic delete: the entry disappears immediately — no reload,
      // no loading flash. Restored at its original position if the
      // server DELETE fails.
      setState(() => _entries = [..._entries]..removeAt(index));
      final ok = await _backend.deleteLogEntry(entry.id);
      if (!mounted) return;
      if (ok) {
        // Round 59: deleting a today entry lowers the strip/widget
        // count the same way creating one raises it.
        _syncHomeEntryCount(todayEntryCount(_entries));
        _showRemovedSnackBar(
          entry,
          index,
          cancelledRecord: cancelledRecord,
          priorWorkoutLink: priorWorkoutLink,
          priorRunRecord: priorRunRecord,
        );
        // Quiet background reconcile — never blanks the screen.
        unawaited(_revalidate());
      } else {
        if (cancelledRecord != null) {
          await _outbox.restoreForBackend(cancelledRecord, backend: _backend);
          if (!mounted) return;
        }
        // The row is being restored, so the workout link is
        // restored with it — the entry was never deleted.
        await restoreWorkoutLink();
        await restoreRunRecord();
        if (!mounted) return;
        setState(() {
          final restored = [..._entries];
          restored.insert(
            index > restored.length ? restored.length : index,
            entry,
          );
          _entries = restored;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text("Couldn't delete that entry — try again."),
          ),
        );
      }
    } finally {
      _outbox.unmarkDeleting(entry.id);
    }
  }

  /// Round 42 — save path for entry edits (native `LogRepository
  /// .updateEntry` + sync push): POST the edited entry through the
  /// existing entries upsert, REUSING its existing id, so the server
  /// updates the row in place — never a new id, never a duplicate.
  ///
  /// Local-first semantics: the edit is staged durably in the
  /// outbox, the History row is replaced in place at once, and the
  /// server push runs in the background. The returned bool means
  /// "durably accepted locally" — the only failure that returns
  /// false is a local persistence failure (or a lock guard above),
  /// in which case the list is NOT touched and the caller surfaces
  /// the honest error. A background push failure never rolls the
  /// row back: the card's sync badge reads Not synced and the
  /// outbox retries on the next sync trigger.
  Future<bool> _saveEntryEdit(QuickLogEntry updated) async {
    final original = _entries.where((e) => e.id == updated.id).firstOrNull;
    if (original == null) return false;
    // Belt-and-suspenders lock guards, mirroring the native view
    // model early-returns: check-in entries never save at all, and
    // medication-tab entries never change category.
    if (isLockedCheckInEntry(original, _categories)) return false;
    if (isMedicationTabEntry(original) &&
        updated.categoryId != original.categoryId) {
      return false;
    }
    final serverKnown = _outbox.recordFor(updated.id)?.serverKnown ??
        (_serverEntryIds.contains(updated.id) ||
            _outbox.isServerKnown(updated.id));
    final staged = await _outbox.stageForBackend(
      updated,
      backend: _backend,
      serverKnown: serverKnown,
    );
    if (!mounted) return staged;
    if (!staged) return false;
    setState(() {
      _entries = _entries.map((e) => e.id == updated.id ? updated : e).toList();
    });
    // Background push + quiet reconcile — never blanks the screen.
    unawaited(_flushOutboxThenRevalidate());
    return true;
  }

  void _showEntryDetail(QuickLogEntry entry) {
    showDialog(
      context: context,
      builder: (context) => _EntryDetailDialog(
        entry: entry,
        categories: _categories,
        formatDateTime: _formatDateTime,
        onSave: _saveEntryEdit,
        onDeleteEntry: _deleteEntry,
      ),
    );
  }

  String _formatDateTime(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final amPm = d.hour < 12 ? 'AM' : 'PM';
    final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final min = d.minute.toString().padLeft(2, '0');
    return '${months[d.month - 1]} ${d.day}, ${d.year} · $h12:$min $amPm';
  }

  String _formatSyncTime(DateTime d) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final amPm = d.hour < 12 ? 'AM' : 'PM';
    final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final min = d.minute.toString().padLeft(2, '0');
    return '${months[d.month - 1]} ${d.day} · $h12:$min $amPm';
  }

  @override
  Widget build(BuildContext context) {
    final logs = _loading || _loadError != null ? null : _logView();
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          // Audit 6d (Oct 27, 2026) — house label.
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back),
          color: NotelColors.textSecondary,
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'History',
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 20,
              ),
            ),
            Text(
              _offline
                  ? (_refreshing ? 'Showing saved logs · syncing…' : _lastSyncAt != null
                      ? 'Offline · last synced ${_formatSyncTime(_lastSyncAt!)}'
                      : 'Offline · saved on this phone')
                  : _lastSyncAt != null
                      ? 'Last synced: ${_formatSyncTime(_lastSyncAt!)}'
                      : 'Saved locally',
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 11,
              ),
            ),
          ],
        ),
        actions: [
          if (_offline && !_refreshing)
            IconButton(tooltip: 'Retry sync', onPressed: _load, icon: const Icon(Icons.refresh)),
          if (_entries.isNotEmpty)
            TextButton.icon(
              onPressed: _repeatBusy ? null : _repeatLastEntry,
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: const Text('Repeat entry'),
            ),
        ],
      ),
      body: _loading
          ? _buildInitialSkeleton()
          : _loadError != null
              ? _buildLoadError()
              : Column(
                  children: [
                    _buildSearchBar(),
                    _buildCategoryFilterRow(logs!.todayCount, logs.categoryCounts),
                    _buildEntryCountLine(logs.entries.length),
                    Expanded(child: _buildLogsTab(logs.entries)),
                  ],
                ),
    );
  }

  /// Round 19c — initial-load skeleton, shaped like the real history:
  /// a search-field block, a filter-chip row, and entry cards (chip
  /// line, two body lines, timestamp line) in the real list's padding.
  /// Shown only for the initial load / error retry — never for 19b's
  /// quiet revalidations.
  Widget _buildInitialSkeleton() {
    return SkeletonGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: SkeletonBox(height: 48, radius: 14),
          ),
          const SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                SkeletonBox(width: 64, height: 36, radius: 12),
                SizedBox(width: 8),
                SkeletonBox(width: 52, height: 36, radius: 12),
                SizedBox(width: 8),
                SkeletonBox(width: 96, height: 36, radius: 12),
                SizedBox(width: 8),
                SkeletonBox(width: 84, height: 36, radius: 12),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemCount: 4,
              itemBuilder: (_, _) => Container(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  color: NotelColors.surface,
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonBox(width: 72, height: 18, radius: 8),
                    SizedBox(height: 10),
                    SkeletonBox(height: 15, radius: 4),
                    SizedBox(height: 6),
                    SkeletonBox(width: 180, height: 15, radius: 4),
                    SizedBox(height: 10),
                    SkeletonBox(width: 110, height: 11, radius: 4),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadError() {
    // R53 S11: Pattern A error state (was Pattern B).
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 56,
              color: NotelColors.textSecondary,
            ),
            const SizedBox(height: 16),
            Text(
              _loadError!,
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                color: NotelColors.textSecondary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _load,
              style: ElevatedButton.styleFrom(
                backgroundColor: NotelColors.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: TextField(
        controller: _searchController,
        onChanged: (v) => setState(() => _searchQuery = v),
        style: TextStyle(color: NotelColors.textPrimary, fontSize: 14),
        decoration: InputDecoration(
          hintText: 'Search symptoms, meds, notes…',
          hintStyle: TextStyle(color: NotelColors.textSecondary),
          prefixIcon: Icon(
            Icons.search,
            color: NotelColors.textSecondary,
          ),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _searchQuery = '');
                  },
                  // Audit 6d (Oct 27, 2026) — house label.
                  tooltip: 'Clear search',
                  icon: Icon(
                    Icons.clear,
                    color: NotelColors.textSecondary,
                  ),
                )
              : null,
          filled: true,
          fillColor: NotelColors.surface,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 12,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: NotelColors.primary.withValues(alpha: 0.25),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: NotelColors.primary),
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryFilterRow(int todayCount, Map<String, int> categoryCounts) {
    return SizedBox(
      height: 52,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemCount: _categories.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            // "Today" filter chip.
            final on = _todayOnly;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _todayOnly = !on),
              // R49 HI1: 48dp hit area around the 36dp visual chip.
              child: SizedBox(
                height: 48,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: on ? NotelColors.primary : NotelColors.surface,
                      border: Border.all(
                        color: on
                            ? NotelColors.primary
                            : NotelColors.primary.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Text(
                      'TODAY · $todayCount',
                      style: TextStyle(
                        color: on ? _chipInk : NotelColors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          if (index == 1) {
            final allSelected = _categoryFilter == null;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _categoryFilter = null),
              // R49 HI1: 48dp hit area around the 36dp visual chip.
              child: SizedBox(
                height: 48,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: allSelected
                          ? NotelColors.primary
                          : NotelColors.surface,
                      border: Border.all(
                        color: allSelected
                            ? NotelColors.primary
                            : NotelColors.primary.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Text(
                      'ALL · ${_entries.length}',
                      style: TextStyle(
                        color:
                            allSelected ? _chipInk : NotelColors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          final cat = _categories[index - 2];
          final selected = _categoryFilter == cat.id;
          final catColor = cat.color;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () =>
                setState(() => _categoryFilter = selected ? null : cat.id),
            // R49 HI1: 48dp hit area around the 36dp visual chip.
            child: SizedBox(
              height: 48,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: selected ? catColor : NotelColors.surface,
                    border: Border.all(
                      color: selected
                          ? catColor
                          : catColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '${cat.name} · ${categoryCounts[cat.id] ?? 0}',
                    style: TextStyle(
                      color: selected ? _chipInk : NotelColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// UXPeak fix (Nov 29, 2026; Juno item 1a): the live set size,
  /// directly under the filter chip row. Renders in EVERY list
  /// state (including both empty states) and updates from
  /// the visible log list as search/filters change. Ruled format: `1 entry`
  /// / `{N} entries` — no prefix, no suffix, no period.
  Widget _buildEntryCountLine(int n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          n == 1 ? '1 entry' : '$n entries',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
        ),
      ),
    );
  }

  Widget _buildLogsTab(List<QuickLogEntry> filtered) {
    if (filtered.isEmpty) {
      // UXPeak fix (Nov 29, 2026; Juno items 1b/1c): the empty
      // state is split — genuinely no entries vs. entries exist
      // but none match the current search/filters. One ruled
      // string per state, with recovery only when entries are filtered out.
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CoachMascotFigure(height: 96),
            SizedBox(height: 12),
            Text(
              _entries.isEmpty
                  ? 'No entries yet'
                  : 'No entries match your search or filters',
              style: TextStyle(color: NotelColors.textSecondary),
            ),
            if (_entries.isNotEmpty)
              TextButton(
                onPressed: _clearLogFilters,
                child: const Text('Clear filters'),
              ),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemCount: filtered.length,
      itemBuilder: (context, index) => _buildEntryCard(filtered[index]),
    );
  }

  /// Per-entry sync badge, in the same slot the card has always
  /// rendered its sync state — delegates to the shared
  /// [LogEntrySyncBadge] so History and Quick Log can never drift
  /// apart in states or copy (F5).
  Widget _entrySyncBadge(QuickLogEntry entry) =>
      LogEntrySyncBadge(outbox: _outbox, entryId: entry.id);

  /// Native `EntryCard`: 16dp card, accent-color border,
  /// category chip, body (max 4 lines), timestamp + sync badge,
  /// delete (no confirmation dialog — the delete offers Undo;
  /// Juno ruling, PR #190). (Left accent strip removed
  /// Oct 27, 2026 at the founder's direction; the border stays.)
  Widget _buildEntryCard(QuickLogEntry entry) {
    final cat = _categories.where((c) => c.id == entry.categoryId).firstOrNull;
    final accent = cat?.color ?? NotelColors.primary;
    // Native HistoryScreen EntryCard: check-in entries show their
    // locked "Daily Ranking" tag on the card instead of the category
    // chip. All other entries keep the category chip.
    final lockedCheckIn = isLockedCheckInEntry(entry, _categories);
    // ROUND 4 (F1): a synced workout presents as Workout — the
    // same override shape as the lockedCheckIn precedent above
    // (special entry class overrides chipLabel + chipColor).
    // Detection is chips OR the warmed link store, so the 65
    // already-imported entries (filed under the founder's
    // default category by the §5 chain) and category-edited,
    // chip-stripped entries all present identically. The border
    // accent above stays the real category's colour.
    final syncedWorkout = isSyncedWorkoutForDisplay(entry);
    final chipLabel = lockedCheckIn
        ? feelingCheckInTag
        : syncedWorkout
            ? kWorkoutChip
            : cat?.name;
    final chipColor =
        (lockedCheckIn || syncedWorkout) ? NotelColors.primary : accent;
    // R53 HI5: chip label ink. Primary case (incl. the locked
    // check-in tag, which shares this builder) uses primaryText on
    // its @15%-over-surface tint (5.92:1). For all other category
    // colors, the label keeps chipColor only where chipColor on its
    // own @15%-over-surface tint computes >= 4.5:1 per skill §2;
    // otherwise it falls back to textPrimary. Tint and border are
    // unchanged.
    Color chipLabelColor(Color color) {
      if (color == NotelColors.primary) return NotelColors.primaryText;
      double linearize(double c) => c <= 0.03928
          ? c / 12.92
          : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
      double luminance(double r, double g, double b) =>
          0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b);
      final bg = NotelColors.surface;
      final tintLum = luminance(
        color.r * 0.15 + bg.r * 0.85,
        color.g * 0.15 + bg.g * 0.85,
        color.b * 0.15 + bg.b * 0.85,
      );
      final chipLum = luminance(color.r, color.g, color.b);
      final light = math.max(chipLum, tintLum);
      final dark = math.min(chipLum, tintLum);
      final ratio = (light + 0.05) / (dark + 0.05);
      return ratio >= 4.5 ? color : NotelColors.textPrimary;
    }

    final chipLabelColorValue = chipLabelColor(chipColor);
    return GestureDetector(
      onTap: () => _showEntryDetail(entry),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: NotelColors.surface,
          border: Border.all(color: accent.withValues(alpha: 0.20)),
        ),
        child: Padding(
            // R49 HI6: vertical card padding 14→16 (the right-4
            // delete-button inset is construction; kept).
            padding: const EdgeInsets.fromLTRB(16, 16, 4, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: chipLabel != null
                          ? Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: chipColor.withValues(alpha: 0.15),
                                  border: Border.all(
                                    color: chipColor.withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Text(
                                  chipLabel,
                                  style: TextStyle(
                                    color: chipLabelColorValue,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    SizedBox(
                      // R49 HI2: 48dp target (was 28×28). R53: glyph
                      // 16->18, full-opacity textSecondary.
                      width: 48,
                      height: 48,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        onPressed: () => _deleteEntry(entry),
                        // Audit 6d (Oct 27, 2026) — house label
                        // (destructive action; top of the Low list).
                        tooltip: 'Delete entry',
                        icon: const Icon(Icons.delete, size: 18),
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  entry.body,
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    height: 1.45,
                  ),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
                // Workout sync (Nov 27, 2026): the provenance
                // marker for entries synced from Health Connect
                // (Juno-ruled string, JUNO-STRINGS.md §1.1).
                // Manual entries show nothing.
                if (isSyncedWorkoutEntry(entry)) ...[
                  const SizedBox(height: 6),
                  Row(
                    key: ValueKey('synced_workout_marker'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.sync,
                        size: 12,
                        color: NotelColors.textSecondary,
                      ),
                      SizedBox(width: 4),
                      Text(
                        kSyncedWorkoutCardMarker,
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Text(
                      _formatDateTime(entry.timestamp),
                      style: const TextStyle(
                        // R49 HI3: full-opacity primary = 4.82:1
                        // on surface (was α0.55 = 2.32:1).
                        color: NotelColors.primary,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0.3,
                      ),
                    ),
                    // Honest per-entry status from the outbox:
                    // Synced only when no unconfirmed local
                    // version of this row exists.
                    _entrySyncBadge(entry),
                  ],
                ),
              ],
            ),
          ),
      ),
    );
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// Round 42 — entry detail dialog. Port of native `EntryDetailScreen`:
/// - NORMAL entries: a "CHANGE CATEGORY" row (account categories in
///   native sortOrder order; a tap saves IMMEDIATELY, exactly like
///   native — there is no category save button) and an Edit affordance
///   opening the text editor. Chips render as parsed tiles, never raw
///   JSON; the only chips mutation native allows is the category
///   change replacing them with `[newCategoryName]`.
/// - Check-in entries (Round 21 identity): NO edit affordance and NO
///   category row — the native lock note stands in their place, and
///   the "Daily Ranking" tile carries its lock icon + note.
/// - Medication-tab entries: the native banner replaces the category
///   row (category locked); text editing stays available.
/// Saves go through [onSave], which now reports LOCAL acceptance:
/// the dialog adopts a category the moment it is tapped, and only a
/// local persistence failure (onSave false) restores the old values
/// with an honest inline error. A later server-push failure does not
/// revert anything — the History card's badge reads Not synced while
/// the outbox keeps retrying.
class _EntryDetailDialog extends StatefulWidget {
  final QuickLogEntry entry;
  final List<QuickLogCategory> categories;
  final String Function(int timestamp) formatDateTime;
  final Future<bool> Function(QuickLogEntry updated) onSave;

  /// Phase 1 item 4 — the History delete flow (outbox-aware
  /// delete, no confirmation dialog — Undo is offered instead;
  /// Juno ruling, PR #190), handed to the intake editor sheet's
  /// delete action when an intake entry is edited from here.
  final Future<void> Function(QuickLogEntry entry)? onDeleteEntry;

  const _EntryDetailDialog({
    required this.entry,
    required this.categories,
    required this.formatDateTime,
    required this.onSave,
    this.onDeleteEntry,
  });

  @override
  State<_EntryDetailDialog> createState() => _EntryDetailDialogState();
}

class _EntryDetailDialogState extends State<_EntryDetailDialog> {
  late QuickLogEntry _entry;
  bool _saving = false;
  String? _error;

  /// Category-picker search (approved mock, Nov 12, 2026): filters
  /// the picker chips as the user types via [filterCategoriesForPicker].
  /// Purely a view filter — it never touches the save path.
  final TextEditingController _categorySearchController =
      TextEditingController();
  String _categoryQuery = '';

  @override
  void dispose() {
    _categorySearchController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _entry = widget.entry;
  }

  bool get _isCheckIn => isLockedCheckInEntry(_entry, widget.categories);
  bool get _isMedTab => isMedicationTabEntry(_entry);

  /// ROUND 4 (F1): display detection for the title row + the
  /// provenance banner — chips OR the warmed link store, so a
  /// category-edited, chip-stripped synced entry keeps both via
  /// its link. The category picker below keeps showing/using
  /// the REAL category (a functional control, not a label).
  bool get _isSyncedWorkout => isSyncedWorkoutForDisplay(_entry);

  /// Phase 1 item 4: an Intake-tagged entry's text edit routes to
  /// the intake editor sheet — never the free-text editor, which
  /// would clear the structured payload (editedEntryText semantics).
  bool get _isIntake => isIntakeEntry(_entry);

  /// Water log mirror (Dec 5, 2026): a mirrored entry is managed
  /// on the Water screen — the dialog shows the Juno note instead
  /// of the category picker and no Edit button (the free-text
  /// editor would clear the mirror payload).
  bool get _isWaterMirror => hasWaterMirrorTag(_entry);

  QuickLogCategory? get _category =>
      widget.categories.where((c) => c.id == _entry.categoryId).firstOrNull;

  Future<void> _changeCategory(QuickLogCategory cat) async {
    if (_saving || cat.id == _entry.categoryId) return;
    final previous = _entry;
    final updated = editedEntryCategory(_entry, cat);
    // Optimistic: the tapped category is adopted on this frame,
    // before any persistence or network future can complete. The
    // founder's dead-tap ("click it, nothing happens, takes a
    // minute, then it switches") was the old success-gated adoption.
    setState(() {
      _saving = true;
      _error = null;
      _entry = updated;
    });
    final ok = await widget.onSave(updated);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) {
        _entry = previous;
        _error = "Couldn't save that change — try again.";
      }
    });
  }

  Future<void> _editText() async {
    if (_isIntake) {
      await _editIntake();
      return;
    }
    // Water log mirror (Dec 5, 2026; Vera F3): defense in depth —
    // the Edit button is already hidden for mirrors, and the
    // handler itself refuses too, so a mirrored entry can never
    // reach the free-text editor that would clear its payload.
    if (_isWaterMirror) return;
    final updated = await showDialog<QuickLogEntry>(
      context: context,
      builder: (context) =>
          _EditEntryTextDialog(entry: _entry, onSave: widget.onSave),
    );
    if (updated != null && mounted) {
      setState(() => _entry = updated);
    }
  }

  /// Phase 1 item 4 — the intake editor route: the sheet is
  /// prefilled from the entry's payload and its save rewrites body
  /// + payload together through the ordinary History save path
  /// (same id; timestamp changes only when the user edits Time).
  /// The payload is never cleared and never rendered as copy.
  Future<void> _editIntake() async {
    QuickLogEntry? updated;
    await showIntakeEditorSheet(
      context: context,
      existing: _entry,
      onSave: (draft, existing) async {
        final u = editIntakeEntry(_entry, draft: draft);
        final ok = await widget.onSave(u);
        if (ok) updated = u;
        return ok;
      },
      onDelete: widget.onDeleteEntry == null
          ? null
          : () async {
              final entry = _entry;
              // Close this detail dialog first; the delete flow
              // (its own outbox semantics, no confirmation dialog)
              // runs against the History list underneath.
              Navigator.of(context).pop();
              await widget.onDeleteEntry!(entry);
            },
    );
    if (updated != null && mounted) {
      setState(() => _entry = updated!);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Juno Item 6 / Vera F2: the reserved data tags (`Flare Day`,
    // `Good Day`) are NOT display copy and never render as chips on
    // any surface. They are filtered out of the RENDERED list only
    // — the entry's stored chips are unchanged, and the user's own
    // option chips (Energy, a severity, a kind, …) still render.
    final chips = parseEntryChips(_entry.chips)
        .where((chip) => chip != flareTag && chip != goodDayTag)
        .toList();
    final pickerCats = filterCategoriesForPicker(
      sortedCategoriesForPicker(widget.categories),
      _categoryQuery,
    );
    // Approved mock (founder, Nov 12, 2026): a sheet-style dialog —
    // drag handle, 28dp corners, category colour dot beside the
    // title, wrapping picker chips under a search field, a divider
    // before the entry body, and filled Edit / ghost Close actions
    // side by side. Layout only: sections, labels, the category
    // save-on-tap path and Edit behaviour are unchanged.
    final sectionLabelStyle = TextStyle(
      color: NotelColors.primaryText,
      fontSize: 12,
      fontWeight: FontWeight.w800,
      letterSpacing: 2.2,
    );
    return Dialog(
      backgroundColor: NotelColors.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: NotelColors.legacyDarkHairline),
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Drag handle (mock: 38x4, white @ 18%, fully rounded).
              Center(
                child: Container(
                  key: const ValueKey('history_detail_drag_handle'),
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    color: NotelColors.legacyDarkDivider,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              // Title row: the category's colour dot + its name.
              Row(
                children: [
                  if (_category != null) ...[
                    Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _category!.color,
                        boxShadow: [
                          BoxShadow(
                            color: _category!.color.withValues(alpha: 0.14),
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 11),
                  ],
                  Expanded(
                    child: Text(
                      // ROUND 4 (F1): a synced workout's title-row
                      // name reads Workout; the dot beside it stays
                      // the real category's colour, and the picker
                      // below keeps the real category.
                      _isSyncedWorkout
                          ? kWorkoutChip
                          : _category?.name ?? 'Entry',
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 27,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 26),
            if (_isCheckIn)
              // Native locked note in place of every edit affordance.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock, size: 12, color: NotelColors.textSecondary),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'This entry was logged automatically and cannot '
                      'be edited.',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              )
            else if (_isWaterMirror)
              // Water log mirror (Dec 5, 2026): the Juno note in
              // place of the category picker — the entry is edited
              // on the Water screen, never here.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock, size: 12, color: NotelColors.textSecondary),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      WaterStrings.mirrorManagedNote,
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              )
            else if (_isMedTab)
              Text(
                'LOGGED VIA MEDICATIONS TAB',
                style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.8,
                ),
              )
            else ...[
              // Workout sync (Nov 27, 2026): provenance banner in
              // the LOGGED VIA MEDICATIONS TAB slot/register
              // (Juno-ruled string, JUNO-STRINGS.md §1.2).
              // Provenance ONLY — the entry stays editable and
              // deletable like any log entry, so the picker and
              // Edit affordance below render unchanged.
              if (_isSyncedWorkout) ...[
                const Text(
                  kSyncedWorkoutDetailBanner,
                  style: TextStyle(
                    color: NotelColors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 20),
              ],
              Text('CHANGE CATEGORY', style: sectionLabelStyle),
              const SizedBox(height: 12),
              // Search field (approved mock): directly under the
              // label, styled after History's own 'Search entries…'
              // field (filled surface, search prefix icon, 14dp
              // radius, primary border). Filters the chips below as
              // the user types; the hint is Juno-pending candidate
              // copy (see TODO_JUNO_HISTORY_CATEGORY_SEARCH_HINT).
              TextField(
                key: const ValueKey('history_category_search_field'),
                controller: _categorySearchController,
                onChanged: (v) => setState(() => _categoryQuery = v),
                style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontSize: 14,
                ),
                decoration: InputDecoration(
                  hintText: TODO_JUNO_HISTORY_CATEGORY_SEARCH_HINT,
                  hintStyle: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 15,
                  ),
                  prefixIcon: Icon(
                    Icons.search,
                    size: 20,
                    color: NotelColors.textSecondary,
                  ),
                  suffixIcon: _categoryQuery.isNotEmpty
                      ? IconButton(
                          onPressed: () {
                            _categorySearchController.clear();
                            setState(() => _categoryQuery = '');
                          },
                          tooltip: 'Clear search',
                          icon: Icon(
                            Icons.clear,
                            color: NotelColors.textSecondary,
                          ),
                        )
                      : null,
                  filled: true,
                  fillColor: NotelColors.surfaceHigh,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: NotelColors.primary.withValues(alpha: 0.35),
                      width: 1.5,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: NotelColors.primary,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              // Approved mock: chips WRAP to new rows inside the
              // dialog — the old horizontal scroll row clipped the
              // third chip at the dialog's right edge (founder
              // screenshot, Nov 12, 2026). The current category is
              // filled Tabs purple with a check mark; the rest keep
              // their subtle per-category tinted borders. A tap still
              // saves immediately via _changeCategory — unchanged.
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  for (final cat in pickerCats)
                    Builder(
                      builder: (context) {
                        final selected = cat.id == _entry.categoryId;
                        final color = cat.color;
                        return GestureDetector(
                          onTap: _saving ? null : () => _changeCategory(cat),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: selected
                                  ? NotelColors.primary
                                  : NotelColors.surfaceHigh,
                              border: Border.all(
                                color: selected
                                    ? NotelColors.primary
                                    : color.withValues(alpha: 0.35),
                                width: 1.5,
                              ),
                              boxShadow: selected
                                  ? [
                                      BoxShadow(
                                        color: NotelColors.primary
                                            .withValues(alpha: 0.35),
                                        blurRadius: 18,
                                        offset: const Offset(0, 6),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (selected) ...[
                                  const Icon(
                                    Icons.check,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Text(
                                  cat.name.toUpperCase(),
                                  style: TextStyle(
                                    color: selected
                                        ? Colors.white
                                        : NotelColors.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ],
            // Divider between the picker and the entry body (mock).
            const SizedBox(height: 24),
            Divider(
              height: 1,
              thickness: 1,
              color: NotelColors.legacyDarkHairlineFaint,
            ),
            const SizedBox(height: 20),
            Text(
              entryCombinedText(_entry),
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 21,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 9),
            Row(
              children: [
                Icon(
                  Icons.access_time,
                  size: 16,
                  color: NotelColors.textSecondary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    'Logged on ${widget.formatDateTime(_entry.timestamp)}',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
            if (chips.isNotEmpty) ...[
              SizedBox(height: 22),
              Text('ASSOCIATED TILES', style: sectionLabelStyle),
              const SizedBox(height: 12),
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  for (final chip in chips)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: NotelColors.primary.withValues(alpha: 0.55),
                          width: 1.5,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_isCheckIn && chip == feelingCheckInTag) ...[
                            Icon(
                              Icons.lock,
                              size: 12,
                              color: NotelColors.textSecondary,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            chip,
                            style: TextStyle(
                              color: NotelColors.primaryText,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              if (_isCheckIn) ...[
                const SizedBox(height: 8),
                Text(
                  'This tag was added automatically and cannot be '
                  'changed.',
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: NotelColors.error, fontSize: 13),
              ),
            ],
            // Actions (approved mock): filled purple Edit + quiet
            // ghost Close, side by side, equal width. Same handlers
            // as before — Edit opens the text editor (or the intake
            // sheet), Close pops the dialog.
            const SizedBox(height: 28),
            Row(
              children: [
                if (!_isCheckIn && !_isWaterMirror) ...[
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _saving ? null : _editText,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: NotelColors.primary,
                        disabledBackgroundColor:
                            NotelColors.primary.withValues(alpha: 0.5),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.edit, size: 16, color: Colors.white),
                          SizedBox(width: 6),
                          Text(
                            'Edit',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 11),
                ],
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    style: TextButton.styleFrom(
                      backgroundColor: NotelColors.legacyDarkHairlineFaint,
                      foregroundColor: NotelColors.textPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: NotelColors.legacyDarkHairline,
                        ),
                      ),
                    ),
                    child: const Text(
                      'Close',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Native "Edit Entry Text" dialog: one field labelled "Note Content"
/// holding the combined text (no empty-text validation — native has
/// none), Save / Cancel. GAP-9 (Juno §1c1): the combined text is
/// capped at the log-entry body cap of 10,000 with the prose
/// counter + at-cap line. Save calls
/// [onSave] with `updateText(edited, "")` semantics; on a LOCAL
/// persistence failure the dialog stays open with the error shown
/// and nothing is adopted. On local acceptance the dialog closes at
/// once and the server push continues in the background.
class _EditEntryTextDialog extends StatefulWidget {
  final QuickLogEntry entry;
  final Future<bool> Function(QuickLogEntry updated) onSave;

  const _EditEntryTextDialog({required this.entry, required this.onSave});

  @override
  State<_EditEntryTextDialog> createState() => _EditEntryTextDialogState();
}

class _EditEntryTextDialogState extends State<_EditEntryTextDialog> {
  late final TextEditingController _controller;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: entryCombinedText(widget.entry));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final updated = editedEntryText(widget.entry, _controller.text);
    final ok = await widget.onSave(updated);
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, updated);
    } else {
      setState(() {
        _saving = false;
        _error = "Couldn't save that edit — try again.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NotelColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        'Edit Entry Text',
        style: TextStyle(
          color: NotelColors.textPrimary,
          fontWeight: FontWeight.bold,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 250,
              child: TextField(
                key: const ValueKey('entry_text_editor'),
                controller: _controller,
                maxLines: null,
                expands: true,
                maxLength: TextCaps.logEntryBody,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(TextCaps.logEntryBody),
                ],
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(color: NotelColors.textPrimary),
                decoration: InputDecoration(
                  counterText: '',
                  labelText: 'Note Content',
                  labelStyle: TextStyle(color: NotelColors.textSecondary),
                  enabledBorder: OutlineInputBorder(
                    borderSide: BorderSide(
                      color: NotelColors.primary.withValues(alpha: 0.5),
                    ),
                  ),
                  focusedBorder: const OutlineInputBorder(
                    borderSide: BorderSide(color: NotelColors.primary),
                  ),
                ),
              ),
            ),
            CapCounter(
              controller: _controller,
              cap: TextCaps.logEntryBody,
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: TextStyle(
                    color: NotelColors.error,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(
            'Cancel',
            style: TextStyle(color: NotelColors.textSecondary),
          ),
        ),
        TextButton(
          onPressed: _saving ? null : _save,
          child: const Text(
            'Save',
            style: TextStyle(
              color: NotelColors.primary,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ],
    );
  }
}
