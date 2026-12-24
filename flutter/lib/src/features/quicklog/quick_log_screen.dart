import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/text_caps.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/medications.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/quicklog/voice_speak_screen.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart'
    show isSyncedWorkoutEntry;
import 'package:tabs_lab/src/features/tools/trends_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';
import 'log_polish.dart';

/// Round 19 — the Quick Log screen (the log tab — pencil icon in the
/// bottom dock). A faithful Flutter port of native `QuickLogScreen.kt`
/// + `QuickLogViewModel.kt`, with the founder's four explicit changes:
///
/// 1. (Superseded in Round 19b, founder Oct 12 2026: the "Today so
///    far" top-bar icon was removed as redundant next to the history
///    button. The top bar keeps just Trends + History.)
/// 2. "Load Suggestions" calls the REAL backend endpoint
///    `POST /api/ai/suggestions` — no stubs, no fake chips.
/// 3. Membership truth: the AI tray is gated on the sync pull's real
///    `isUnlimited`/`isAdmin` fields — the same fields native
///    `SyncManager` reads (server computes
///    `isUnlimited = isAdmin || users.is_unlimited`). Without membership
///    the UI shows native's honest "Standard Access" state, never a
///    silently broken button.
/// 4. Categories come from the account's REAL category set
///    (sync-pull `categories[]`) — never hardcoded. Honest empty/error
///    states when unreachable.
///
/// Founder addendum: the circular-arrow (replay) button moved OFF this
/// screen into the history view. Per native source it is
/// `repeatLastEntry()` — it re-logs a duplicate of the most recent entry
/// (it is NOT an undo/delete); that exact behavior is preserved in its
/// new home on the history screen.
///
/// All data is real: today's count from the sync-pull entries, recent
/// suggestions derived like native
/// (`TemplateAndDefaultsRepository.getDeduplicatedRecentSuggestions`),
/// saves via `POST /api/sync/entries` (server upserts on local_id).
/// Nothing is invented; unreachable backend → honest error states.
///
/// Round 19c — instant render (founder's directive): the screen draws
/// its static shell on the first frame and NEVER shows a blocking
/// spinner on open. Last-known categories / recent suggestions /
/// today's count / membership seed synchronously from
/// [QuickLogCache] (the Home stale-while-revalidate pattern, round
/// 16); the server refresh runs quietly in the background on every
/// open and merges in without blanking. A cold start (empty cache)
/// shows skeleton loaders shaped like the real content for the
/// sections still loading. A failed refresh keeps the cached values;
/// the full error state appears only when there is nothing cached
/// to show. Membership gating renders the CACHED gate state first —
/// the wrong gate never flashes.
///
/// Round 19c fix (Vera BLOCKING 2): the cached gate state is a
/// VISUAL seed only. No live AI action — Load Suggestions, Retry, or
/// the category-tap auto-fetch — may fire until this session's first
/// fresh refresh has completed with a successful membership fetch
/// (`_freshMembershipVerified`). `_fetchSuggestions` itself refuses
/// to POST before that point, so no caller can weaken the gate.
/// Round 19's rule stands: no interaction until fresh membership
/// arrives; 19c only lets the tray *render* in the meantime.
/// Round 63 — Quick Log's active (non-archived) medication names,
/// derived from the profile `medications` blob through the ONE
/// shared model ([MedicationEntry.fromBlobRow] + [MedicationEntry.isArchived]),
/// never a raw `isArchived` key test on the blob row: the blob
/// carries no such key in either stored generation, so the raw
/// test classified every archived med as active. Rows are kept
/// only when the parsed entry is neither archived nor deleted;
/// names are lowercased to match [recentSuggestions]' body match.
/// Top-level (not a State method) so fixture tests can exercise
/// the exact computation the screen runs.
Set<String> activeMedicationNamesFromProfile(Map<String, dynamic>? profile) {
  final decoded = TabsBackend.decodeProfileList(profile?['medications']);
  final out = <String>{};
  for (final row in decoded) {
    final entry = MedicationEntry.fromBlobRow(row);
    if (entry == null || entry.isDeleted || entry.isArchived) continue;
    final name = entry.name.trim().toLowerCase();
    if (name.isNotEmpty) out.add(name);
  }
  return out;
}

// ignore: constant_identifier_names
const String TODO_JUNO_QUICKLOG_LOAD_ERROR =
    'Something went wrong loading Quick Log. Please try again.';

typedef _DraftContent = ({
  String text,
  String? categoryId,
  List<String> chips,
  bool started,
  bool usedVoice,
});

/// Kept by the signed-in shell, not stored on disk or shared across owners.
class QuickLogTabDraft extends ChangeNotifier {
  QuickLogTabDraft({required this.owner});

  final String? owner;
  _DraftContent? _content;
  bool _saving = false;
  bool _active = true;

  void invalidate() {
    _active = false;
    _content = null;
  }

  void _setSaving(bool value) {
    _saving = value;
    if (_active) notifyListeners();
  }

  void _clearIfUnchanged(_DraftContent? snapshot) {
    if (!_active || !identical(_content, snapshot)) return;
    _content = null;
    notifyListeners();
  }
}

class QuickLogScreen extends StatefulWidget {
  final TabsBackend? backend;
  final WeatherApiClient? weatherApi;
  /// Dec 2026: the mic opens the speak screen, so what a test injects
  /// is the listening session, not the one-shot recognizer.
  final VoiceSession? voiceSession;
  final LogEntryOutbox? outbox;
  final QuickLogTabDraft? tabDraft;

  /// Keep-alive tabs (Dec 22, 2026) - fires when the shell shows
  /// this already-mounted screen again, so the open-time loads
  /// re-run behind the painted (cached) UI. Null outside the shell.
  final Listenable? reentry;

  const QuickLogScreen({
    super.key,
    this.backend,
    this.weatherApi,
    this.voiceSession,
    this.outbox,
    this.tabDraft,
    this.reentry,
  });

  @override
  State<QuickLogScreen> createState() => _QuickLogScreenState();
}

class _QuickLogScreenState extends State<QuickLogScreen> {
  TabsBackend get _backend => widget.backend ?? TabsBackend();
  LogEntryOutbox get _outbox => widget.outbox ?? LogEntryOutbox.instance;

  /// Round 19c: no blocking `_loading` flag exists anymore. The first
  /// background refresh flips this when it lands; until then, any
  /// section without a cache seed shows its skeleton. [_loadError] is
  /// only surfaced when there is no cached data to show.
  bool _firstRefreshDone = false;

  /// True once real categories have been on screen (cache seed or a
  /// completed refresh). A failed refresh surfaces the error state
  /// only while this is false — afterwards it keeps what's shown.
  bool _everHadCategories = false;

  // Adding sends the complete list. A failed or malformed pull is not
  // proof that the server has no categories.
  bool _confirmedEmptyCategories = false;
  bool _categoriesFresh = false;
  bool _entriesKnown = false;
  bool _offline = false;
  int _refreshEpoch = 0;
  String? _loadError;

  List<QuickLogEntry> _entries = const [];
  List<QuickLogCategory> _categories = const [];
  QuickLogCategory? _selectedCategory;

  final Map<String, List<String>> _chipCache = {};
  List<String> _chips = const [];
  List<String> _selectedChips = const [];
  bool _chipsLoading = false;
  String? _chipsError;

  final TextEditingController _manualController = TextEditingController();
  bool _hasTypedText = false;
  String? _draftCategoryId;

  // Let the preview update independently while typing or dictating.
  final _previewText = ValueNotifier<String>('');

  List<QuickLogEntry> _recentSuggestions = const [];
  String? _medicationCategoryId;
  Set<String> _activeMedicationNamesCache = const {};

  bool _isUnlimited = false;
  bool _isAdmin = false;
  bool _membershipKnown = false;

  /// Round 19c fix (Vera BLOCKING 2): true only after THIS session's
  /// first fresh refresh completes with a successful membership
  /// fetch. Deliberately NEVER seeded from [QuickLogCache] — the
  /// cached `_isUnlimited`/`_isAdmin`/`_membershipKnown` above are a
  /// visual seed only, and every live AI action (Load Suggestions,
  /// Retry, category-tap fetch, and `_fetchSuggestions` itself) is
  /// locked until this flips. A failed refresh leaves it false, so
  /// a stale gate can never fire a real `POST /api/ai/suggestions`.
  bool _freshMembershipVerified = false;
  bool _autoAiSuggestions = false;
  String _profileUserContext = '';

  int _todayCount = 0;

  /// Re-entrancy guard for the brief local-persistence window only.
  /// It is deliberately not a loading state: the network push never
  /// gates the form, the confirmation, or the button's appearance.
  bool _saveInFlight = false;
  String? _saveError;

  // Analytics (Nov 28, 2026): quick_log_started fires ONCE per log
  // session, at the first genuine input path — typed text or a
  // chip (typed), a successful voice dictation (voice), or a
  // recent-suggestion re-log (template, fired in _logFromRecent).
  // _usedVoice decides the completed event's method for a save
  // whose text arrived by dictation.
  bool _quickLogStarted = false;
  bool _usedVoice = false;

  void _trackQuickLogStarted(AnalyticsQuickLogMethod method) {
    if (_quickLogStarted) return;
    _quickLogStarted = true;
    Analytics.capture(AnalyticsEvent.quickLogStarted, properties: {
      'method': method.wireName,
    });
  }

  static const _chipInk = NotelColors.onPrimary; // native LegacyDarkChipInk

  @override
  void initState() {
    super.initState();
    _outbox.addListener(_onOutboxChanged);
    widget.reentry?.addListener(_onTabReentered);
    final draft = widget.tabDraft?._content;
    if (draft != null) {
      _manualController.text = draft.text;
      _previewText.value = draft.text;
      _hasTypedText = draft.text.trim().isNotEmpty;
      _draftCategoryId = draft.categoryId;
      _selectedChips = draft.chips;
      _quickLogStarted = draft.started;
      _usedVoice = draft.usedVoice;
    }
    widget.tabDraft?.addListener(_onTabDraftChanged);
    _manualController.addListener(() {
      final text = _manualController.text;
      if (_previewText.value == text) return;
      _previewText.value = text;
      final hasText = text.trim().isNotEmpty;
      if (hasText && !_usedVoice) {
        _trackQuickLogStarted(AnalyticsQuickLogMethod.typed);
      }
      _rememberTabDraft();
      // The rest of the form only uses the empty/non-empty boundary
      // for the preview, clear button, and Log action availability.
      if (_hasTypedText != hasText) {
        setState(() => _hasTypedText = hasText);
      }
    });
    // Round 19c — stale-while-revalidate: seed synchronously from the
    // cache so the first frame already carries real last-known values
    // (cached gate state included), then refresh in the background.
    final cached = QuickLogCache.instance.snapshot;
    final owner = widget.tabDraft?.owner;
    final ownsCache = widget.tabDraft == null
        ? widget.backend != null
        : owner != null && cached.ownerEmail == owner;
    if (ownsCache && cached.categoriesLoaded) {
      _categories = cached.categories;
      _selectedCategory = _draftCategoryId == null
          ? cached.categories.firstOrNull
          : cached.categories.where((c) => c.id == _draftCategoryId).firstOrNull;
    }
    if (ownsCache && cached.recentsLoaded) {
      _recentSuggestions = cached.recentSuggestions;
    }
    if (ownsCache && cached.todayCountLoaded) _todayCount = cached.todayCount;
    if (ownsCache && cached.membershipKnown) {
      _isUnlimited = cached.isUnlimited;
      _isAdmin = cached.isAdmin;
      _membershipKnown = true;
    }
    _everHadCategories = ownsCache && cached.categoriesLoaded;
    _refresh();
  }

  void _rememberTabDraft() {
    final holder = widget.tabDraft;
    if (holder == null || !holder._active) return;
    final previous = holder._content;
    final categoryId = _draftCategoryId ?? _selectedCategory?.id;
    if (previous != null &&
        previous.text == _manualController.text &&
        previous.categoryId == categoryId &&
        identical(previous.chips, _selectedChips) &&
        previous.started == _quickLogStarted &&
        previous.usedVoice == _usedVoice) {
      return;
    }
    holder._content = (
      text: _manualController.text,
      categoryId: categoryId,
      chips: _selectedChips,
      started: _quickLogStarted,
      usedVoice: _usedVoice,
    );
  }

  void _onTabDraftChanged() {
    final holder = widget.tabDraft;
    if (!mounted || holder == null) return;
    if (holder._content == null && holder._saving) {
      // A staged save from a previous tab mount cleared the exact draft.
      _quickLogStarted = false;
      _usedVoice = false;
      _selectedChips = const [];
      _manualController.clear();
    }
    setState(() {});
  }

  /// Keep-alive tabs (Dec 22, 2026) - the shell showed this screen
  /// again. This re-runs the same open-time loads `initState`
  /// fires, which is what returning to this tab did back when
  /// every visit built a brand new screen.
  void _onTabReentered() {
    if (!mounted) return;
    _refresh();
  }

  @override
  void dispose() {
    widget.reentry?.removeListener(_onTabReentered);
    for (final cancel in _cancelMembershipCaptures.toList()) {
      cancel();
    }
    widget.tabDraft?.removeListener(_onTabDraftChanged);
    _outbox.removeListener(_onOutboxChanged);
    _manualController.dispose();
    _previewText.dispose();
    super.dispose();
  }

  // Secure-storage reads cannot be canceled, but their deadlines and
  // result delivery belong to this mount, not the next visit to Quick Log.
  final _cancelMembershipCaptures = <VoidCallback>{};

  Future<({String owner, int generation})?> _captureMembershipSession() {
    if (!mounted) return Future.value(null);
    final result = Completer<({String owner, int generation})?>();
    late final Timer deadline;
    late final VoidCallback cancel;
    void finish(({String owner, int generation})? session) {
      if (result.isCompleted) return;
      deadline.cancel();
      _cancelMembershipCaptures.remove(cancel);
      result.complete(session);
    }
    cancel = () => finish(null);
    deadline = Timer(const Duration(seconds: 2), cancel);
    _cancelMembershipCaptures.add(cancel);
    unawaited(Future.sync(_backend.captureCoachActionSession).then(
      finish,
      onError: (Object _, StackTrace _) => finish(null),
    ));
    return result.future;
  }

  // ── Load (round 19c: background refresh, never blocking) ─────────

  /// Kicks the entry-outbox disk load against the session account
  /// WITHOUT gating the refresh on it (see [_refresh]): storage
  /// latency must never hold the screen hostage. The load's
  /// completion notification applies the overlay via
  /// [_onOutboxChanged] if the pull landed first.
  void _primeOutbox() {
    unawaited(() async {
      try {
        final email = await _backend.readEmail();
        final tabDraft = widget.tabDraft;
        if (tabDraft != null && (!tabDraft._active ||
            email?.trim().toLowerCase() != tabDraft.owner)) {
          return;
        }
        await _outbox.load(ownerEmail: email);
      } catch (_) {
        if (widget.tabDraft != null) return;
        try {
          await _outbox.load();
        } catch (_) {}
      }
    }());
  }

  /// The outbox changed (its disk load landed, an entry was staged,
  /// Workout sync (Nov 27, 2026): synced entries never become
  /// recent suggestions — re-logging one from recents would copy
  /// its chips verbatim and mint a MANUAL entry falsely marked
  /// Health Connect (DESIGN §2.2). The filter lives here, on the
  /// suggestions INPUT at every recompute site, not inside the
  /// pure recentSuggestions function (its native-port contract
  /// stays clean).
  List<QuickLogEntry> _recentsInput(List<QuickLogEntry> entries) =>
      entries.where((e) => !isSyncedWorkoutEntry(e)).toList();

  /// or a background push resolved): re-apply the pending overlay
  /// over whatever the last pull put on screen.
  List<QuickLogEntry> _mergeOwnedEntries(List<QuickLogEntry> entries) {
    final draft = widget.tabDraft;
    return draft == null ||
            (draft._active && draft.owner != null && _outbox.ownerEmail == draft.owner)
        ? _outbox.merge(entries)
        : entries;
  }

  void _onOutboxChanged() {
    if (!mounted || !_entriesKnown) return;
    setState(() {
      _entries = _mergeOwnedEntries(_entries);
      _todayCount = todayEntryCount(_entries);
      _recentSuggestions = _suggestionsFor(_entries);
    });
  }

  List<QuickLogEntry> _suggestionsFor(List<QuickLogEntry> entries) =>
      recentSuggestions(
        _recentsInput(entries).where((e) =>
            _categories.any((c) => c.id == e.categoryId)).toList(),
        activeMedicationNames: _activeMedicationNamesCache,
        medicationCategoryId: _medicationCategoryId,
      );

  bool _isCurrentRefresh(int epoch) =>
      mounted && epoch == _refreshEpoch && (widget.tabDraft?._active ?? true);

  bool _ownsSession(({String owner, int generation}) session) =>
      widget.tabDraft == null || widget.tabDraft!.owner == session.owner;

  // Use the existing encrypted sync snapshot, even if QuickLogCache
  // has never been populated by opening this particular tab. Cached
  // categories are display and entry-queue input ONLY: full-list
  // category mutations still require a successful fresh read.
  Future<void> _seedOffline(({String owner, int generation}) session, int epoch) async {
    final snap = OfflineSyncSnapshot.instance;
    if (!snap.isEnabled || !_ownsSession(session) || _entriesKnown) return;
    try {
      final saved = await snap.entries(owner: session.owner);
      final cats = await snap.categories(owner: session.owner);
      final profile = await snap.profile(owner: session.owner);
      final verified = await _captureMembershipSession();
      if (!_isCurrentRefresh(epoch) || verified != session) return;
      if (cats == null && saved == null) return;
      final known = cats?.where((c) => c.id.isNotEmpty && c.name.trim().isNotEmpty).toList();
      final entries = saved == null ? null : _mergeOwnedEntries(saved);
      final wanted = _draftCategoryId ?? _selectedCategory?.id;
      setState(() {
        if (known != null) {
          _categories = rankCategories(known, entries ?? _entries);
          _selectedCategory = _categories.where((c) => c.id == wanted).firstOrNull ??
              _categories.firstOrNull;
          if (wanted != null && _selectedCategory?.id != wanted) {
            _draftCategoryId = _selectedCategory?.id;
            _selectedChips = const [];
            _chips = const [];
          }
          _everHadCategories = true;
        }
        if (profile != null) {
          _activeMedicationNamesCache = _activeMedicationNames(profile);
        }
        _medicationCategoryId = _categories.where((c) =>
          c.name.trim().toLowerCase() == 'medication' ||
          c.name.trim().toLowerCase() == 'medications').firstOrNull?.id;
        if (entries != null) {
          _entries = entries;
          _entriesKnown = true;
          _todayCount = todayEntryCount(entries);
          // Without the saved medication profile, don't suggest a drug
          // which may have been archived after a prior app session.
          _recentSuggestions = _suggestionsFor(profile == null
              ? entries.where((e) => e.categoryId != _medicationCategoryId).toList()
              : entries);
        }
        _offline = true;
        _firstRefreshDone = true;
        _loadError = null;
      });
      _rememberTabDraft();
    } catch (_) {
      // No usable local snapshot; the live read still gets its chance.
    }
  }

  void _showRefreshFailure(String message) {
    setState(() {
      _firstRefreshDone = true;
      _confirmedEmptyCategories = false;
      _categoriesFresh = false;
      _freshMembershipVerified = false;
      _offline = true;
      _loadError = _everHadCategories && _categories.isNotEmpty ? null : message;
    });
  }

  /// Stale-while-revalidate refresh. Runs on every open (and on
  /// pull-to-refresh / retry / category mutations, as `_load` did in
  /// round 19). NEVER blanks the screen: state is swapped atomically
  /// when the fresh data lands, a failed refresh keeps whatever is on
  /// screen (cached seed or previous data), and the error state is
  /// surfaced only when nothing has ever been shown.
  Future<void> _refresh() async {
    // Local-first reconciliation: the outbox load is kicked first
    // and its records are overlaid over the pull below (and again
    // via the outbox listener if the load lands after the pull), so
    // a stale pull cannot erase a not-yet-pushed log or edit — and
    // the refresh never waits on the storage channel to do it.
    final epoch = ++_refreshEpoch;
    _categoriesFresh = false;
    _freshMembershipVerified = false;
    _primeOutbox();
    try {
      // Bind the membership verification to the same authenticated
      // generation at both ends of this completed Quick Log pull.
      final membershipSession = widget.backend == null ||
              widget.tabDraft != null || OfflineSyncSnapshot.instance.isEnabled
          ? await _captureMembershipSession()
          : null;
      if (!_isCurrentRefresh(epoch)) return;
      if (widget.tabDraft != null &&
          (membershipSession == null || !_ownsSession(membershipSession))) {
        _showRefreshFailure("Couldn't verify your account. Try again.");
        return;
      }
      final live = (membershipSession == null
          ? _backend.fetchSyncPull()
          : TabsBackend.forSession(
              membershipSession.generation, _backend.fetchSyncPull))
          .catchError((Object _) => null);
      if (membershipSession != null) {
        await _seedOffline(membershipSession, epoch);
      }
      final pull = await live;
      if (!_isCurrentRefresh(epoch)) return;
      if (pull == null || pull['categories'] is! List || pull['entries'] is! List) {
        _showRefreshFailure("Couldn't reach the Tabs server. "
                'Check your connection and pull down to retry.');
        // Opening/refreshing Quick Log is a normal sync trigger:
        // retry anything an earlier session staged but could not
        // push, without making this refresh wait on the network.
        unawaited(_outbox.flush(_backend));
        return;
      }
      // Parse the one completed pull, not a second session's returned
      // body. No malformed category list may become an empty write source.
      final serverEntries = <QuickLogEntry>[];
      for (final row in pull['entries'] as List) {
        if (row is! Map<String, dynamic>) continue;
        try {
          serverEntries.add(QuickLogEntry.fromJson(row));
        } catch (_) {}
      }
      final entries = _mergeOwnedEntries(serverEntries);
      final rawCategories = <QuickLogCategory>[];
      for (final row in pull['categories'] as List) {
        if (row is! Map<String, dynamic>) continue;
        try {
          final category = QuickLogCategory.fromJson(row);
          if (category.id.isNotEmpty && category.name.trim().isNotEmpty) {
            rawCategories.add(category);
          }
        } catch (_) {}
      }
      if (rawCategories.length != (pull['categories'] as List).length) {
        _showRefreshFailure(TODO_JUNO_QUICKLOG_LOAD_ERROR);
        return;
      }
      final membership = (isUnlimited: pull['isUnlimited'] == true ||
          pull['isAdmin'] == true, isAdmin: pull['isAdmin'] == true);
      final profile = pull['profile'] is Map<String, dynamic>
          ? pull['profile'] as Map<String, dynamic> : null;
      final verifiedSession = membershipSession != null
          ? await _captureMembershipSession()
          : null;
      if (!_isCurrentRefresh(epoch)) return;
      if (membershipSession != null &&
          (verifiedSession != membershipSession ||
            !_ownsSession(membershipSession))) {
        return;
      }
      if (!_isCurrentRefresh(epoch)) return;
      final verifiedOwner = verifiedSession != null &&
          verifiedSession == membershipSession &&
          membership.isUnlimited == (pull['isUnlimited'] == true || pull['isAdmin'] == true) &&
          membership.isAdmin == (pull['isAdmin'] == true)
          ? verifiedSession.owner : null;

      final ranked = rankCategories(rawCategories, entries);
      final medCat = rawCategories
          .where(
            (c) =>
                c.name.trim().toLowerCase() == 'medication' ||
                c.name.trim().toLowerCase() == 'medications',
          )
          .firstOrNull;
      final medNames = _activeMedicationNames(profile);
      final recents = recentSuggestions(
        _recentsInput(entries).where((e) => rawCategories.any((c) => c.id == e.categoryId)).toList(),
        activeMedicationNames: medNames,
        medicationCategoryId: medCat?.id,
      );
      final auto = profile?['autoAiSuggestions'] == true;
      final userContext = '${profile?['userContext'] ?? ''}'.trim();

      final wantedCategoryId = _draftCategoryId ?? _selectedCategory?.id;
      final selected = ranked.where((c) => c.id == wantedCategoryId).firstOrNull ??
          ranked.firstOrNull;
      final categoryChanged = wantedCategoryId != null &&
          selected?.id != wantedCategoryId;
      // Never attach a removed subject's saved chips to a different subject.
      final categoryPayload = pull['categories'];
      if (wantedCategoryId != null && categoryChanged && categoryPayload is! List) {
        return;
      }

      if (!mounted) return;
      setState(() {
        _entries = entries;
        _entriesKnown = true;
        _categories = ranked;
        _categoriesFresh = true;
        _offline = false;
        _confirmedEmptyCategories =
            ranked.isEmpty && categoryPayload is List && categoryPayload.isEmpty;
        _selectedCategory = selected;
        if (categoryChanged) {
          _draftCategoryId = selected?.id;
          _selectedChips = const [];
          _chips = const [];
        }
        _isUnlimited = membership.isUnlimited;
        _isAdmin = membership.isAdmin;
        _membershipKnown = pull['isUnlimited'] is bool &&
            pull['isAdmin'] is bool;
        // Vera BLOCKING 2: reaching this line means the sync pull
        // succeeded above and fetchMembership() read real membership
        // from it in THIS session — only now may live AI actions
        // fire. The pull==null and catch paths below never set this.
        _freshMembershipVerified = pull['isUnlimited'] is bool &&
            pull['isAdmin'] is bool;
        _autoAiSuggestions = auto;
        _profileUserContext = userContext;
        _medicationCategoryId = medCat?.id;
        _activeMedicationNamesCache = medNames;
        _recentSuggestions = recents;
        _todayCount = todayEntryCount(entries);
        _firstRefreshDone = true;
        _everHadCategories = true;
        _loadError = null;
      });
      if (categoryChanged) _rememberTabDraft();
      // Round 19c: this completed load becomes the next open's seed.
      final cache = QuickLogCache.instance;
      if (_membershipKnown &&
          (widget.tabDraft == null || verifiedOwner == widget.tabDraft!.owner)) {
        cache.applyLoad(
          categories: ranked,
          recentSuggestions: recents,
          todayCount: _todayCount,
          isUnlimited: membership.isUnlimited,
          isAdmin: membership.isAdmin,
          ownerEmail: verifiedOwner,
        );
        unawaited(cache.persist());
      }
      // A completed refresh is also a retry trigger for the entry
      // outbox; the push runs behind the already-rendered data.
      unawaited(_outbox.flush(_backend));

      // Native auto-fetch: Auto Ping on + category + access + no chips.
      if (auto &&
          (_isUnlimited || _isAdmin) &&
          selected != null &&
          _chips.isEmpty &&
          !_chipsLoading &&
          _chipsError == null) {
        _fetchSuggestions();
      }
    } catch (_) {
      if (!_isCurrentRefresh(epoch)) return;
      _showRefreshFailure(TODO_JUNO_QUICKLOG_LOAD_ERROR);
    }
  }

  /// Active (non-archived) medication names from the profile
  /// `medications` blob — mirrors the native recent-suggestions filter.
  /// Round 63: delegates to [activeMedicationNamesFromProfile],
  /// which classifies rows through the shared [MedicationEntry]
  /// model (see its doc) instead of a raw blob-key test.
  Set<String> _activeMedicationNames(Map<String, dynamic>? profile) =>
      activeMedicationNamesFromProfile(profile);

  // ── Suggestions ───────────────────────────────────────────────────

  /// Native `QuickLogViewModel.fetchSuggestions`, hitting the real
  /// `POST /api/ai/suggestions` endpoint. Membership is checked first,
  /// exactly like native `LogRepository.getChipSuggestions` (which fails
  /// with "Unlimited membership required for AI features.").
  Future<void> _fetchSuggestions({bool forceRefresh = false}) async {
    // Vera BLOCKING 2: refuse to POST on a stale cache gate. Until
    // this session's first fresh refresh has verified membership
    // against the server, the cached flags are visual-only and this
    // method is a no-op — no caller (Load, Retry, category tap, or
    // the refresh's own auto-fetch, which runs only after the flag
    // is set) can reach `POST /api/ai/suggestions` before that.
    if (!_freshMembershipVerified) return;
    final cat = _selectedCategory;
    if (cat == null) return;
    if (!_isUnlimited && !_isAdmin) {
      setState(
        () => _chipsError =
            'Unlimited membership required for AI features. Please check Membership in Settings.',
      );
      return;
    }
    if (!forceRefresh) {
      final cached = _chipCache[cat.id];
      if (cached != null) {
        setState(() {
          _chips = cached;
          _chipsLoading = false;
          _chipsError = null;
        });
        return;
      }
    }
    setState(() {
      _chipsLoading = true;
      _chipsError = null;
    });
    try {
      final recent =
          _entries.where((e) => e.categoryId == cat.id).take(20).toList();
      final weather = await _weatherContext();
      final chips = await _backend.postSuggestions(
        category: cat,
        recentEntries: recent,
        userContext: _buildUserContext(cat),
        weatherContext: weather,
      );
      if (chips == null) {
        setState(() {
          _chipsLoading = false;
          _chipsError =
              "Couldn't load suggestions. Check your connection and retry.";
        });
        return;
      }
      final cleaned = cleanChips(chips, cat.name);
      _chipCache[cat.id] = cleaned;
      setState(() {
        _chips = cleaned;
        _chipsLoading = false;
        _chipsError = null;
      });
    } catch (_) {
      setState(() {
        _chipsLoading = false;
        _chipsError =
            "Couldn't load suggestions. Check your connection and retry.";
      });
    }
  }

  /// Native appends its suggestion-engine rules to the enriched user
  /// context; the profile's `userContext` + demographics stand in for
  /// the native DataStore-backed enriched context here.
  String _buildUserContext(QuickLogCategory cat) {
    final sb = StringBuffer();
    if (_profileUserContext.isNotEmpty) {
      sb.writeln('USER BACKGROUND CONTEXT:');
      sb.writeln(_profileUserContext);
      sb.writeln();
    }
    sb.writeln('[SYSTEM: SUGGESTION_ENGINE_RULES]');
    sb.writeln("Return 6-10 'Quick Note' chips. Rules:");
    sb.writeln(
      '1. STRICTURE: Each chip MUST BE 20 CHARACTERS OR LESS (including spaces).',
    );
    sb.writeln('2. Each chip MUST be 1-3 words total.');
    sb.writeln(
      "3. Focus only on specific symptoms, actions, or status updates appropriate for the category '${cat.name}'.",
    );
    sb.writeln(
      "4. NO full sentences. NO punctuation. NO trailing conjunctions ('and', 'with', 'for').",
    );
    sb.writeln(
      "5. Use clear health abbreviations if necessary (e.g., 'RLS', 'POTs', 'OI', 'MCAS').",
    );
    sb.writeln(
      '6. Priorities matching current user data (HR spikes, sleep debt, past logs).',
    );
    sb.writeln(
      "Example: 'Brain Fog', 'Chest Pain', 'High HR Spike', 'Restless Legs'.",
    );
    return sb.toString();
  }

  Future<String?> _weatherContext() async {
    try {
      final w = await widget.weatherApi?.getCurrentWeather();
      final temp = w?.temp;
      if (temp == null) return null;
      return 'Current weather: $temp°F';
    } catch (_) {
      return null;
    }
  }

  void _selectCategory(QuickLogCategory cat) {
    final cached = _chipCache[cat.id];
    setState(() {
      _selectedCategory = cat;
      _draftCategoryId = cat.id;
      _selectedChips = const [];
      _chips = cached ?? const [];
      // Vera BLOCKING 2: no AI fetch (and no fetch spinner) from a
      // category tap until fresh membership is verified this session.
      _chipsLoading =
          cached == null && _autoAiSuggestions && _freshMembershipVerified;
      _chipsError = null;
    });
    _rememberTabDraft();
    if (cached != null) return;
    if (!_autoAiSuggestions) return;
    if (!_freshMembershipVerified) return;
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted && _selectedCategory?.id == cat.id) _fetchSuggestions();
    });
  }

  void _toggleChip(String chip) {
    _trackQuickLogStarted(AnalyticsQuickLogMethod.typed);
    final current = _selectedChips.toList();
    if (current.contains(chip)) {
      current.remove(chip);
    } else {
      current.add(chip);
    }
    setState(() => _selectedChips = current);
    _rememberTabDraft();
  }

  // ── Save ──────────────────────────────────────────────────────────

  bool get _isLogEnabled =>
      !_saveInFlight &&
      !(widget.tabDraft?._saving ?? false) &&
      _selectedCategory != null &&
      (_selectedChips.isNotEmpty || _hasTypedText);

  String _composedText() {
    final parts = <String>[];
    if (_selectedChips.isNotEmpty) parts.add(_selectedChips.join(' · '));
    final manual = _manualController.text.trim();
    if (manual.isNotEmpty) parts.add(manual);
    return parts.join(' · ');
  }

  /// F1 + GAP-18: the id is allocated by the outbox AFTER its
  /// disk load settles (see [LogEntryOutbox.allocateEntryId]) —
  /// a client-generated random v4 UUID, so two devices logging
  /// offline can never allocate the same id.
  Future<String> _nextEntryId() async {
    final draft = widget.tabDraft;
    if (draft == null) {
      return _outbox.allocateEntryIdForBackend(backend: _backend);
    }
    final session = await _captureMembershipSession();
    final owner = draft.owner;
    if (!draft._active || session == null || owner == null ||
        session.owner != owner) {
      throw StateError('Account changed');
    }
    return _outbox.allocateEntryId(ownerEmail: owner);
  }

  Future<bool> _stageLocalEntry(QuickLogEntry entry) async {
    final draft = widget.tabDraft;
    if (draft == null) {
      return _outbox.stageForBackend(entry, backend: _backend, serverKnown: false);
    }
    final session = await _captureMembershipSession();
    final owner = draft.owner;
    if (!draft._active || session == null || owner == null ||
        session.owner != owner) {
      return false;
    }
    // Never bind the outbox to a later session in between validating
    // the category and staging. Allocation already loaded this owner's
    // encrypted queue, so require that exact owner at the write itself.
    return _outbox.stage(entry, ownerEmail: owner, serverKnown: false,
        requireOwnerMatch: true);
  }

  /// Round 59 — after any successful entry creation on this screen,
  /// today's count changed, and the Home strip + home-screen widget
  /// render that count from [HomeDataCache]. Mirror the fresh count
  /// there and persist: persist() is the widget-push choke point, so
  /// the widget refreshes on entry creation itself, not on Home's
  /// next reload. Fire-and-forget; neither call can throw.
  void _syncHomeEntryCount() {
    HomeDataCache.instance.applyLogCountToday(_todayCount);
    unawaited(HomeDataCache.instance.persist());
  }

  /// Applies an already-durably-staged entry to every local surface
  /// and starts its server push behind them. The push result never
  /// gates this method: the per-entry pending/failed presentation
  /// for an unconfirmed row lives on the entry's recent-suggestion
  /// chip (F5) and on its History card, both fed by the outbox.
  void _applyLocalEntry(QuickLogEntry entry) {
    setState(() {
      _entries = _mergeOwnedEntries([..._entries, entry]);
      if (_entriesKnown) {
        _todayCount = todayEntryCount(_entries);
        _recentSuggestions = _suggestionsFor(_entries);
      } else {
        // Only the new durable row is known; preserve existing recents
        // rather than treating a partial list as today's full history.
        _recentSuggestions = [entry, ..._recentSuggestions.where((e) => e.id != entry.id)];
      }
      _saveError = null;
    });
    if (_entriesKnown) {
      final cache = QuickLogCache.instance;
      final owner = widget.tabDraft?.owner;
      if (widget.tabDraft == null ||
          (owner != null && owner == cache.ownerEmail)) {
        cache.applyCounts(
          todayCount: _todayCount,
          recentSuggestions: _recentSuggestions,
        );
        unawaited(cache.persist());
      }
      _syncHomeEntryCount();
    }
    unawaited(_outbox.flush(_backend));
  }

  /// Native `saveEntry()`: chipless manual notes file under the
  /// "general" category (native `findCategoryIdBySlug("general",
  /// defaultId = 7)`); here resolved against the real category set.
  Future<void> _saveEntry() async {
    final cat = _selectedCategory;
    if (cat == null || !_isLogEnabled) return;
    final draftText = _manualController.text;
    final draftChips = _selectedChips;
    final usedVoice = _usedVoice;
    final body = _composedText();
    if (body.isEmpty) return;
    final tabDraft = widget.tabDraft;
    final snapshot = tabDraft?._content;
    _saveInFlight = true;
    tabDraft?._setSaving(true);
    setState(() => _saveError = null);
    final categoryId = draftChips.isEmpty
        ? _categories
                .where((c) => c.name.trim().toLowerCase() == 'general')
                .firstOrNull
                ?.id ??
            cat.id
        : cat.id;
    try {
      // C-01: the id allocation lives inside the try — the outbox
      // allocator now fails loudly when its disk load never
      // succeeded, and that failure must land in the catch below
      // (and reset _saveInFlight in the finally), not escape.
      final entry = QuickLogEntry(
        id: await _nextEntryId(),
        categoryId: categoryId,
        body: body,
        chips: draftChips.join(', '),
        manualText: draftText.trim(),
        timestamp: DateTime.now().millisecondsSinceEpoch,
      );
      // Local persistence FIRST. The form completes as soon as the
      // entry is durable on device; the server POST follows in the
      // background through the outbox.
      if (tabDraft != null) {
        if (!tabDraft._active) return;
        final owner = tabDraft.owner;
        if (owner != null) {
          final email = await _backend.readEmail();
          if (!tabDraft._active || email?.trim().toLowerCase() != owner) return;
        }
      }
      final staged = await _stageLocalEntry(entry);
      if (staged) {
        if (!mounted && (tabDraft?._active ?? false)) {
          unawaited(_outbox.flush(_backend));
        }
        tabDraft?._clearIfUnchanged(snapshot);
      }
      if (!mounted || !(tabDraft?._active ?? true)) return;
      if (!staged) {
        setState(() {
          _saveError = "Couldn't save that entry on this device. "
              'Try again.';
        });
        return;
      }
      _applyLocalEntry(entry);
      // Wave D (D2b): bounded haptic — the streak screen's exact
      // call, confirming the user's deliberate quick-log submit.
      // Fires ONLY here, on the staged-success path: the failed
      // stage above and the catch below never reach it.
      HapticFeedback.lightImpact();
      // Analytics (Nov 28, 2026): a log save succeeded (the entry
      // is durable on device). Method only — never the content.
      Analytics.capture(AnalyticsEvent.quickLogCompleted, properties: {
        'method': (usedVoice
                ? AnalyticsQuickLogMethod.voice
                : AnalyticsQuickLogMethod.typed)
            .wireName,
      });
      // Keep edits typed after tapping Log instead of clearing a newer draft.
      if (_manualController.text == draftText &&
          identical(_selectedChips, draftChips) &&
          _selectedCategory?.id == cat.id) {
        _usedVoice = false;
        _quickLogStarted = false;
        setState(() => _selectedChips = const []);
        _manualController.clear();
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(duration: kAppSnackBarDuration, content: Text(_offline || !_entriesKnown
            ? 'Entry saved on device · Pending sync'
            : 'Entry logged · $_todayCount today')),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _saveError =
          "Couldn't save that entry on this device. Try again.");
    } finally {
      tabDraft?._setSaving(false);
      if (mounted) setState(() => _saveInFlight = false);
    }
  }

  /// Native `logFromRecent()`: taps a recent-suggestion chip to
  /// immediately re-log that entry's content.
  Future<void> _logFromRecent(QuickLogEntry entry) async {
    if (!_categories.any((c) => c.id == entry.categoryId)) return;
    final draft = widget.tabDraft;
    if (draft != null && (!draft._active || draft.owner == null ||
        (await _backend.readEmail())?.trim().toLowerCase() != draft.owner)) {
      return;
    }
    // C-01: the outbox allocator fails loudly when its disk load
    // never succeeded — surface that as the try-again snackbar
    // below instead of an uncaught throw.
    final QuickLogEntry dupe;
    try {
      dupe = QuickLogEntry(
        id: await _nextEntryId(),
        categoryId: entry.categoryId,
        body: entry.body,
        chips: entry.chips,
        manualText: entry.manualText,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't log that entry — try again.")),
      );
      return;
    }
    if (draft != null && (!draft._active ||
        (await _backend.readEmail())?.trim().toLowerCase() != draft.owner)) {
      return;
    }
    final staged = await _stageLocalEntry(dupe);
    if (!mounted || !(draft?._active ?? true)) return;
    if (staged) {
      _applyLocalEntry(dupe);
      // Wave D (D2b, Vera condition): bounded haptic — the same
      // confirmation as the _saveEntry submit, because a one-tap
      // re-log IS a quick-log submit. Fires ONLY here, on the
      // staged-success path: the failed stage below never reaches
      // it.
      HapticFeedback.lightImpact();
      // Analytics (Nov 28, 2026): a recent-suggestion re-log both
      // starts and completes a log, with the template method.
      Analytics.capture(AnalyticsEvent.quickLogStarted, properties: {
        'method': AnalyticsQuickLogMethod.template.wireName,
      });
      Analytics.capture(AnalyticsEvent.quickLogCompleted, properties: {
        'method': AnalyticsQuickLogMethod.template.wireName,
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(duration: kAppSnackBarDuration, content: Text(_offline || !_entriesKnown
            ? 'Entry saved on device · Pending sync'
            : 'Entry logged · $_todayCount today')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't log that entry — try again.")),
      );
    }
  }

  // ── Mic ───────────────────────────────────────────────────────────

  /// Native mic launches `VoiceLogActivity`; here the system recognizer
  /// fills the details field (the user then taps Log — same data path
  /// as typed text). Errors surface their `[CODE]` visibly (team rule:
  /// no silent channel failures).
  Future<void> _mic() async {
    // Dec 2026: the mic opens the Tabs speak screen, which listens with
    // the recognizer headless and sorts what was said.
    final outcome = await Navigator.of(context).push<VoiceSpeakOutcome>(
      MaterialPageRoute(
        builder: (_) => VoiceSpeakScreen(
          categories: {for (final c in _categories) c.id: c.name},
          backend: widget.backend,
          session: widget.voiceSession,
        ),
        fullscreenDialog: true,
      ),
    );
    if (!mounted || outcome == null) return;
    final parse = outcome.parse;
    // Analytics (Nov 28, 2026): dictation delivered text — this
    // log session's method is voice.
    _usedVoice = true;
    _trackQuickLogStarted(AnalyticsQuickLogMethod.voice);
    final matched = parse.categoryId == null
        ? null
        : _categories.where((c) => c.id == parse.categoryId).firstOrNull;

    // Dec 24, 2026 (Tyson, on the first build): "Add to log" means log
    // it. It saves the entry under the category the sorter chose rather
    // than parking the words in the details field. Two things still
    // send it to the field instead: Edit, which is the user asking to
    // work on the words by hand, and a parse with no category we know,
    // which nobody can file for them.
    if (outcome.confirmed && matched != null) {
      await _saveVoiceEntry(parse, matched);
      return;
    }
    if (matched != null && matched.id != _selectedCategory?.id) {
      _selectCategory(matched);
    }
    final current = _manualController.text.trim();
    _manualController.text =
        current.isEmpty ? parse.text : '$current ${parse.text}';
    if (outcome.confirmed && matched == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        duration: kAppSnackBarDuration,
        content: Text('Pick a category and tap Log.'),
      ));
    }
  }

  /// Saves a confirmed voice entry straight away, leaving whatever is
  /// in the details field alone — a spoken entry is its own entry, not
  /// an edit of the draft.
  ///
  /// The durable path is `_logFromRecent`'s, not `_saveEntry`'s: the
  /// same allocate → stage → apply → haptic → snackbar, but without
  /// `_saveEntry`'s chipless-note rule, which files a manual note under
  /// "general" and would throw away the category the sorter chose.
  Future<void> _saveVoiceEntry(
      VoiceLogParse parse, QuickLogCategory category) async {
    final body = parse.text.trim();
    if (body.isEmpty) return;
    final draft = widget.tabDraft;
    if (draft != null &&
        (!draft._active ||
            draft.owner == null ||
            (await _backend.readEmail())?.trim().toLowerCase() !=
                draft.owner)) {
      return;
    }
    final QuickLogEntry entry;
    try {
      // C-01: the outbox allocator fails loudly when its disk load
      // never succeeded — surface that as the try-again snackbar
      // below instead of an uncaught throw.
      entry = QuickLogEntry(
        id: await _nextEntryId(),
        categoryId: category.id,
        body: body,
        chips: '',
        manualText: body,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text("Couldn't log that entry — try again.")),
      );
      return;
    }
    if (draft != null &&
        (!draft._active ||
            (await _backend.readEmail())?.trim().toLowerCase() !=
                draft.owner)) {
      return;
    }
    final staged = await _stageLocalEntry(entry);
    if (!mounted || !(draft?._active ?? true)) return;
    if (!staged) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text("Couldn't log that entry — try again.")),
      );
      return;
    }
    _applyLocalEntry(entry);
    if (_selectedCategory?.id != category.id) _selectCategory(category);
    // Wave D (D2b): the same bounded haptic as the other two submits.
    HapticFeedback.lightImpact();
    Analytics.capture(AnalyticsEvent.quickLogCompleted, properties: {
      'method': AnalyticsQuickLogMethod.voice.wireName,
    });
    _usedVoice = false;
    _quickLogStarted = false;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          duration: kAppSnackBarDuration,
          content: Text(_offline || !_entriesKnown
              ? 'Logged to ${category.name} on device · Pending sync'
              : 'Logged to ${category.name} · $_todayCount today')),
    );
  }

  // ── Categories: add / delete ──────────────────────────────────────

  /// Native "Add" opens the AI category-ideas dialog; the Lab port keeps
  /// the honest subset — a manual name via the real
  /// `POST /api/sync/categories` full-list write. (AI ideas deferred.)
  Future<void> _addCategory() async {
    if (!_categoriesFresh) return;
    final nameController = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'New category',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              // GAP-9 (Juno §1e): custom category name cap 100,
              // label counter rules.
              maxLength: TextCaps.categoryName,
              inputFormatters: [
                LengthLimitingTextInputFormatter(TextCaps.categoryName),
              ],
              style: TextStyle(color: NotelColors.textPrimary),
              decoration: InputDecoration(
                hintText: 'Category name…',
                hintStyle: TextStyle(color: NotelColors.textSecondary),
                counterText: '',
              ),
            ),
            CapCounter(
              controller: nameController,
              cap: TextCaps.categoryName,
              labelStyle: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Cancel',
              style: TextStyle(color: NotelColors.textPrimary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, nameController.text.trim()),
            child: const Text(
              'Add',
              style: TextStyle(
                color: NotelColors.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !_categoriesFresh) return;
    const palette = [
      '#FF6B6B',
      '#FFB347',
      '#6BCB77',
      '#4ECDC4',
      '#4D96FF',
      '#A566FF',
      '#FFD93D',
    ];
    final nextSort =
        _categories.fold<int>(0, (m, c) => c.sortOrder > m ? c.sortOrder : m) +
            1;
    final updated = [
      ..._categories,
      QuickLogCategory(
        // GAP-18: a new custom category gets a client-generated
        // random v4 UUID (never maxId+1 — two devices creating
        // categories offline allocated the same int id and
        // clobbered each other) and a real updatedAt stamp for
        // the server's conflict guard.
        id: generateUuidV4(),
        name: name[0].toUpperCase() + name.substring(1),
        icon: 'circle',
        colorHex: palette[_categories.length % palette.length],
        isDefault: false,
        sortOrder: nextSort,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    ];
    final ok = await _backend.postLogCategories(updated);
    if (!mounted) return;
    if (ok) {
      _backend.invalidateSyncPull();
      await _refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text('Added "$name"')));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't add that category.")),
      );
    }
  }

  /// Native `confirmDeleteCategory()` with its confirmation dialog.
  /// The server has no single-row category DELETE, so delete = full-list
  /// POST minus the removed row (the server prunes missing ids).
  Future<void> _confirmDeleteCategory(QuickLogCategory cat) async {
    if (!_categoriesFresh || cat.id == '7' || cat.isDefault) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Delete Subject?',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          "Are you sure you want to delete '${cat.name}'? This will remove the subject from your quick logging list.",
          style: TextStyle(color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: NotelColors.textPrimary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Delete',
              style: TextStyle(
                color: NotelColors.error,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !_categoriesFresh) return;
    final updated = _categories.where((c) => c.id != cat.id).toList();
    final ok = await _backend.postLogCategories(updated);
    if (!mounted) return;
    if (ok) {
      _backend.invalidateSyncPull();
      await _refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text('Deleted "${cat.name}"')));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text("Couldn't delete that category.")),
      );
    }
  }

  // ── Navigation ────────────────────────────────────────────────────

  // Round 22 — SlidePageRoute, not MaterialPageRoute: Material 3's
  // default fade transition ghosted against the Quick Log screen
  // underneath (the founder's recording). Every push in the app now
  // uses the one shared slide-in-from-right.
  void _openHistory() {
    Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => HistoryScreen(backend: widget.backend),
      ),
    );
  }

  void _openTrends() {
    Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => TrendsScreen(backend: widget.backend),
      ),
    );
  }

  /// Founder change #3: without membership the AI tray shows native's
  /// honest "Standard Access" state. The link opens an explainer —
  /// membership signup lives in the main Tabs app / Play Store, which
  /// the Lab build cannot provision. Takeover review fix (Juno): the
  /// link label must not itself claim a free trial — no trial is
  /// verified here — so it reads "Learn about Tabs Premium"; the
  /// explainer it opens is unchanged.
  void _showMembershipExplainer() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NotelColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Tabs Premium',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'AI suggestions need Tabs Premium. Manage your membership in Settings under Membership — subscriptions are purchased and managed through Google Play.',
          style: TextStyle(color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text(
              'Got it',
              style: TextStyle(
                color: NotelColors.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final activeCatColor = _selectedCategory?.color ?? NotelColors.primary;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          'Quick Log',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.3,
            fontSize: 28, // Log polish (Dec 19): Home/Tools title size
          ),
        ),
        titleSpacing: 18,
        toolbarHeight: 64,
        actions: [
          // Round 19b (founder, Oct 12 2026): the "Today so far"
          // calendar icon that sat here was removed — redundant next
          // to the History button. Top bar is Trends + History only.
          // Log polish (Dec 19): round glass buttons (Tools parity).
          LogRoundButton(
            onPressed: _openTrends,
            icon: Icons.trending_up,
            tooltip: 'Trends',
          ),
          const SizedBox(width: 4),
          LogRoundButton(
            onPressed: () => _openHistory(),
            icon: Icons.history,
            tooltip: 'History',
          ),
          const SizedBox(width: 12),
        ],
      ),
      // Round 19c: the shell (details field, labels, Log flow) draws
      // on the FIRST frame — no blocking spinner branch exists. The
      // error body appears only when a refresh failed AND nothing
      // cached was ever shown; otherwise sections render their cache
      // seed or their skeleton while the refresh runs behind them.
      body: RefreshIndicator(
              color: NotelColors.primary,
              onRefresh: () async {
                _backend.invalidateSyncPull();
                await _refresh();
              },
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(top: 8, bottom: 110),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_offline || _loadError != null) _buildLoadError(),
                    _buildDetailsRow(activeCatColor),
                    _buildCategoriesLabel(),
                    _buildCategoryRow(),
                    if (_recentSuggestions.isNotEmpty)
                      _buildRecentSuggestions()
                    else if (!_firstRefreshDone)
                      _buildRecentSuggestionsSkeleton(),
                    const LogSectionTitle(
                      'Suggestions',
                      padding: EdgeInsets.only(
                          left: 18, right: 18, top: 14, bottom: 2),
                    ),
                    _buildAiTray(activeCatColor),
                    _buildQuickNoteCard(activeCatColor),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildLoadError() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, color: NotelColors.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _loadError ?? 'Showing saved data. New logs sync when connected.',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: () {
              _backend.invalidateSyncPull();
              _refresh();
            },
            child: const Text('Try again'),
          ),
        ],
      ),
    );
  }

  /// Details text field. Native trailing-icon behavior: saving →
  /// spinner; typed text → Add (saves); empty → Mic (voice input).
  /// The circular-arrow replay button is NOT here — founder addendum
  /// moved it into the history view.
  Widget _buildDetailsRow(Color activeCatColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _manualController,
            // GAP-9 (Juno §1c2): manual text cap 10,000, prose
            // counter rules (CapCounter below the field).
            maxLength: TextCaps.logEntryManualText,
            inputFormatters: [
              LengthLimitingTextInputFormatter(TextCaps.logEntryManualText),
            ],
            // SCORECARD-3 #5 (from release): Enter saves the entry —
            // _saveEntry is already fully guarded (re-checks
            // _isLogEnabled, which folds in _saveInFlight), so the
            // keyboard path cannot double-post.
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _saveEntry(),
            style: TextStyle(color: NotelColors.textPrimary, fontSize: 16),
            cursorColor: activeCatColor,
            decoration: InputDecoration(
              counterText: '',
              hintText: 'Add details about how you feel…',
          hintStyle: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 16,
          ),
          filled: true,
          fillColor: NotelColors.surface,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 18,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(18),
            borderSide: BorderSide(color: NotelColors.cardBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(18),
            borderSide: BorderSide(color: NotelColors.primary),
          ),
          // SCORECARD-3 #1 (cosmetic): honour this field's own doc
          // comment — while a save is in flight the suffix is a
          // spinner (and no tappable Add), ahead of the typed/empty
          // states below.
          suffixIcon: _saveInFlight
              ? Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: activeCatColor,
                    ),
                  ),
                )
              : _hasTypedText
              ? Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: IconButton.filled(
                    onPressed: _isLogEnabled ? _saveEntry : null,
                    icon: const Icon(Icons.add),
                    tooltip: 'Log typed note',
                    style: IconButton.styleFrom(
                      backgroundColor: NotelColors.primary,
                      foregroundColor: Colors.white,
                    ),
                  ),
                )
              // Voice input has no iOS handler — hide the mic where
              // VoiceInput.isSupported is false (Juno sweep A-S1).
              : VoiceInput.isSupported
                  ? Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: IconButton.filled(
                        onPressed: _mic,
                        icon: const Icon(Icons.mic),
                        tooltip: 'Voice Input',
                        style: IconButton.styleFrom(
                          backgroundColor: NotelColors.primary,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    )
                  : null,
            ),
          ),
          // Log polish (Dec 19): the counter only shows near the cap.
          CapCounter(
            controller: _manualController,
            cap: TextCaps.logEntryManualText,
            showFrom: (TextCaps.logEntryManualText * 0.9).round(),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoriesLabel() {
    return const LogSectionTitle(
      'Categories',
      padding: EdgeInsets.only(left: 18, right: 18, top: 14, bottom: 6),
    );
  }

  /// The REAL category set (sync pull) — never hardcoded. Honest empty
  /// state when the pull carried none.
  ///
  /// Round 19c: while the first refresh is still running and no cache
  /// seed exists, the row is chip-shaped skeletons (same 48dp row
  /// height, same 12dp chip radius) — never a spinner.
  Widget _buildCategoryRow() {
    if (_categories.isEmpty) {
      if (!_firstRefreshDone) return _buildCategorySkeleton();
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _categoriesFresh
                  ? 'No categories found on your account.'
                  : 'Saved categories unavailable. Connect to load them before logging.',
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
            ),
            if (_confirmedEmptyCategories)
              OutlinedButton(
                onPressed: _addCategory,
                child: const Text('Add category'),
              ),
          ],
        ),
      );
    }
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemCount: _categories.length + (_categoriesFresh ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == _categories.length) return _buildAddCategoryBox();
          final cat = _categories[index];
          final selected = cat.id == _selectedCategory?.id;
          final catColor = cat.color;
          final deletable = !(cat.id == '7' || cat.isDefault);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _selectCategory(cat),
            onLongPress: deletable && _categoriesFresh
                ? () => _confirmDeleteCategory(cat) : null,
            // R49 Q1: the full 48dp row height is the hit area
            // (was a 36dp chip inside v6 list padding).
            child: SizedBox(
              height: 48,
              child: Center(
                // Log polish (Dec 19): uniform pill; the category
                // colour is a dot until selected, then the fill.
                child: LogPill(
                  label: cat.name,
                  dotColor: catColor,
                  selected: selected,
                  selectedColor: catColor,
                  selectedInk: _chipInk,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Chip-shaped skeleton row for the category area (cold start).
  Widget _buildCategorySkeleton() {
    return const SkeletonGroup(
      child: SizedBox(
        height: 48,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: NeverScrollableScrollPhysics(),
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: [
              SkeletonBox(width: 92, height: 36, radius: 12),
              SizedBox(width: 8),
              SkeletonBox(width: 118, height: 36, radius: 12),
              SizedBox(width: 8),
              SkeletonBox(width: 74, height: 36, radius: 12),
              SizedBox(width: 8),
              SkeletonBox(width: 96, height: 36, radius: 12),
            ],
          ),
        ),
      ),
    );
  }

  /// Label + chip-shaped skeleton row for recent suggestions (cold
  /// start, first refresh pending). Mirrors the real section's label
  /// position and 48dp chip row.
  Widget _buildRecentSuggestionsSkeleton() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(left: 16, top: 8, bottom: 4),
          child: SkeletonGroup(
            child: SkeletonBox(width: 130, height: 14, radius: 4),
          ),
        ),
        SkeletonGroup(
          child: SizedBox(
            height: 48,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: NeverScrollableScrollPhysics(),
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  SkeletonBox(width: 120, height: 36, radius: 12),
                  SizedBox(width: 8),
                  SkeletonBox(width: 96, height: 36, radius: 12),
                  SizedBox(width: 8),
                  SkeletonBox(width: 110, height: 36, radius: 12),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAddCategoryBox() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _addCategory,
      // R49 Q1: same 48dp hit area as the category chips it sits
      // beside (visual box unchanged, centered in the row).
      // R53: visual padding v10->v8 (row-chip tier).
      child: SizedBox(
        height: 48,
        child: Center(
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: logFlatDecoration(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add, size: 16, color: NotelColors.primary),
                SizedBox(width: 4),
                Text(
                  'Add',
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecentSuggestions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const LogSectionTitle(
          'Recent',
          padding: EdgeInsets.only(left: 18, right: 18, top: 14, bottom: 6),
        ),
        SizedBox(
          // R49 Q2: row 44→48 so the chips' hit area reaches 48dp
          // (was 36dp); visual chip unchanged, centered in the row.
          // R53: visual chip v8->v6, radius 12->10 (compact-chip tier).
          height: 48,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemCount: _recentSuggestions.length,
            itemBuilder: (context, index) {
              final entry = _recentSuggestions[index];
              final label = entry.body.length > 25
                  ? entry.body.substring(0, 25)
                  : entry.body;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _logFromRecent(entry),
                child: SizedBox(
                  height: 48,
                  child: Center(
                    child: Container(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: logFlatDecoration(),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.replay,
                            size: 16,
                            color: NotelColors.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            label,
                            style: TextStyle(
                              color: NotelColors.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          // F5: a staged (not yet server-confirmed)
                          // entry carries the SAME per-entry sync
                          // badge History uses — same state model,
                          // same copy — so a failed push is visible
                          // here, not only in History. Confirmed
                          // entries carry no badge: this strip is a
                          // shortcut row, not a status list.
                          if (_outbox.statusFor(entry.id) != null) ...[
                            const SizedBox(width: 6),
                            LogEntrySyncBadge(
                              outbox: _outbox,
                              entryId: entry.id,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// AI chip tray with native's exact state machine + the membership
  /// gate on the real `isUnlimited`/`isAdmin` fields.
  Widget _buildAiTray(Color activeCatColor) {
    Widget body;
    if (!_membershipKnown && _offline) {
      body = Text(
        'AI suggestions require a connection.',
        style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
      );
    } else if (!_membershipKnown) {
      // Round 19c: gate state unknown (no cache seed, first refresh
      // pending) → shaped skeleton, NEVER a guessed gate. A cached
      // gate state renders here instead, from the first frame.
      body = const SkeletonGroup(
        child: Column(
          children: [
            SkeletonBox(width: 140, height: 16, radius: 4),
            SizedBox(height: 12),
            SkeletonBox(width: 190, height: 14, radius: 4),
          ],
        ),
      );
    } else if (!_isUnlimited && !_isAdmin) {
      body = Column(
        children: [
          Text(
            'Standard Access',
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: _showMembershipExplainer,
            child: const Text(
              'Learn about Tabs Premium',
              style: TextStyle(
                color: NotelColors.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      );
    } else if (_chipsLoading) {
      body = Column(
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(color: NotelColors.primary),
          ),
          SizedBox(height: 12),
          Text(
            'Getting suggestions…',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 14),
          ),
        ],
      );
    } else if (_chipsError != null) {
      body = Column(
        children: [
          Text(
            _chipsError!,
            textAlign: TextAlign.center,
            style: TextStyle(color: NotelColors.error, fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextButton(
            // Vera BLOCKING 2: rendered from the cache seed, but
            // disabled until fresh membership is verified this
            // session (`_fetchSuggestions` also refuses pre-refresh).
            onPressed: _freshMembershipVerified
                ? () => _fetchSuggestions(forceRefresh: true)
                : null,
            child: const Text(
              'Retry',
              style: TextStyle(
                color: NotelColors.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      );
    } else if (!_autoAiSuggestions && _chips.isEmpty && _selectedChips.isEmpty) {
      // Log polish (Dec 19): one card with a Load button replaces
      // the bare "No suggestions loaded" line + text link.
      final catName = _selectedCategory?.name;
      body = Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        decoration: logCardDecoration(radius: 20),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: NotelColors.primary.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(Icons.auto_awesome, color: NotelColors.primaryText),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    catName == null ? 'Quick notes' : 'Quick notes for $catName',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Made from what you usually log',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              // Vera BLOCKING 2: rendered from the cache seed, but
              // disabled until fresh membership is verified this
              // session (`_fetchSuggestions` also refuses pre-refresh).
              onPressed: _freshMembershipVerified
                  ? () => _fetchSuggestions(forceRefresh: true)
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: NotelColors.primary,
                foregroundColor: Colors.white,
                minimumSize: const Size(64, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text(
                'Load',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      );
    } else {
      body = _buildChipGrid(activeCatColor);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: body,
    );
  }

  Widget _buildChipGrid(Color activeCatColor) {
    final rows = <Widget>[];
    final visibleChips = <String>{..._chips, ..._selectedChips}.toList();
    for (var i = 0; i < visibleChips.length; i += 2) {
      final rowChips = visibleChips.sublist(
        i,
        i + 2 > visibleChips.length ? visibleChips.length : i + 2,
      );
      rows.add(
        Row(
          children: [
            for (final chip in rowChips)
              Expanded(child: _buildChip(chip, activeCatColor)),
            if (rowChips.length == 1) const Expanded(child: SizedBox()),
          ],
        ),
      );
      rows.add(const SizedBox(height: 10));
    }
    return Column(
      children: [
        ...rows,
        Padding(
          padding: EdgeInsets.only(top: 4, bottom: 8),
          child: Text(
            'Quick notes are generated with AI using your data, so they may not always represent exactly what you are looking for.',
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 10,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChip(String chip, Color activeCatColor) {
    final selected = _selectedChips.contains(chip);
    return GestureDetector(
      onTap: () => _toggleChip(chip),
      child: Container(
        // R49 Q4: min height 48 (was ≈41 from v12 padding + 13sp).
        constraints: const BoxConstraints(minHeight: 48),
        alignment: Alignment.centerLeft,
        margin: const EdgeInsets.only(right: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: selected
            ? logFlatDecoration(
                radius: 14, color: activeCatColor, border: activeCatColor)
            : logFlatDecoration(radius: 14),
        child: Text(
          chip,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            // R49 Q3/S1: selected ink is the in-file _chipInk
            // precedent (5.21:1 on primary), not white (3.80:1).
            color: selected ? _chipInk : NotelColors.textPrimary,
            fontSize: 13,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  /// "Your quick note" card — visible when chips are selected, text is
  /// typed, or a save error exists (native AnimatedVisibility rule).
  Widget _buildQuickNoteCard(Color activeCatColor) {
    final visible =
        _selectedChips.isNotEmpty || _hasTypedText || _saveError != null;
    if (!visible) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(16),
      decoration: logCardDecoration(radius: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Your quick note',
                style: TextStyle(
                  color: NotelColors.textSecondary,
                  fontSize: 12,
                ),
              ),
              SizedBox(
                height: 48,
                child: ElevatedButton(
                  onPressed: _isLogEnabled ? _saveEntry : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: activeCatColor,
                    disabledBackgroundColor: activeCatColor.withValues(
                      alpha: 0.35,
                    ),
                    foregroundColor: Colors.white,
                    disabledForegroundColor: Colors.white.withValues(
                      alpha: 0.5,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check, size: 14),
                      SizedBox(width: 4),
                      Text(
                        'Log',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<String>(
            valueListenable: _previewText,
            builder: (context, _, _) => Text(
              _composedText(),
              style: TextStyle(
                color: NotelColors.textPrimary,
                // R49 HI7: entry-body role is 15sp (History parity).
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (_saveError != null) ...[
            const SizedBox(height: 8),
            Text(
              _saveError!,
              style: TextStyle(
                color: NotelColors.error,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
