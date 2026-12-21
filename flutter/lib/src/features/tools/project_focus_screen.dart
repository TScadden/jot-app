import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/focus_test.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:url_launcher/url_launcher.dart';

/// The pure focus-test model (FocusTest, collectFocusTests,
/// defaultSelectedTestId) lives in the data layer
/// (`data/focus_test.dart`) so data-layer consumers such as the
/// reminder projection never import this screen. Re-exported here
/// so every existing import site and test keeps compiling
/// unchanged.
export 'package:tabs_lab/src/data/focus_test.dart';

/// Round 48 (Team B) — Project Focus tool, FULL port of native
/// `ProjectFocusScreen.kt` + `ProjectFocusViewModel.kt`.
///
/// Data source: `decodeProfileList((await fetchProfile())['focusState'])`
/// — the server-synced `FocusStateDto` JSON blob. Every write mirrors
/// native `saveCurrentState`: the WHOLE state object is re-encoded
/// and pushed via `POST /api/sync/profile {focusState}`.
///
/// Round 48 fix (Vera F1) — writes now follow the Lists/Notes/BP
/// standard: every push RE-PULLS the freshest blob first (sync-pull
/// cache invalidated), splices only the FocusState keys this screen
/// owns over it (unknown keys preserved), and applies its test-list
/// change to the FRESH test list, so a server-side focus change
/// landing after this screen opened is never reverted by a check-in,
/// a flow step, a selection, a lock-in, or a cancel built from
/// load-time state. ALL pushes (flow steps included — they were
/// fire-and-forget and unguarded) serialize through the single
/// push chain in [_pushState], so two whole-blob pushes can never
/// run concurrently and land out of order.
///
/// Round 18 shipped the details view read-only. Round 48 wires the
/// rest of native's surface:
/// - Creation flow: struggle input → `POST /api/ai/focus-suggestions`
///   → select a suggestion → target metric → duration (3–30 days) +
///   start today/tomorrow → "Lock it In" → splash → details.
/// - Daily check-in logging ("Yes, I did it" / "Not today") + Undo.
/// - Cancel Experiment (with native's confirm dialog).
/// - Selector chips persist the selection; "Create Project" in the
///   app bar; the help dialog; the completed-test results link and
///   the "Manage projects on jottracker.com" link.
/// Write failures are honest: the visible state only changes after
/// the server push succeeds, and a visible error is shown otherwise.


/// One AI focus suggestion — mirrors native `FocusSuggestion`
/// (`{title, desc}` from `POST /api/ai/focus-suggestions`).
class FocusSuggestion {
  final String title;
  final String desc;

  const FocusSuggestion({required this.title, required this.desc});

  Map<String, dynamic> toJson() => {'title': title, 'desc': desc};

  static FocusSuggestion? fromJson(dynamic raw) {
    if (raw is! Map<String, dynamic>) return null;
    final title = '${raw['title'] ?? ''}'.trim();
    if (title.isEmpty) return null;
    return FocusSuggestion(title: title, desc: '${raw['desc'] ?? ''}'.trim());
  }
}

/// Parses the `result` list of a focus-suggestions response.
/// Skips malformed rows; never throws.
List<FocusSuggestion> parseFocusSuggestions(dynamic raw) {
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (FocusSuggestion.fromJson(item) != null)
        FocusSuggestion.fromJson(item)!,
  ];
}

/// Native's target-metric options (ProjectFocusScreen.kt "measure"
/// step), in native's order: (key, label). The empty key is
/// "None / Subjective".
const List<(String, String)> focusMeasureMetrics = [
  ('sleepMins', 'Sleep Duration 🛌'),
  ('deepSleepMins', 'Deep Sleep 🌌'),
  ('avgHr', 'Heart Rate ❤️'),
  ('hrv', 'HRV ⚡'),
  ('calories', 'Calories 🍏'),
  ('spikes', 'HR Spikes 📈'),
  ('jots', 'Number of Tabs 📝'),
  ('', 'None / Subjective 🧠'),
];

String _dateStr(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _lockDayStr(DateTime d) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];
  return '${days[d.weekday - 1]} ${months[d.month - 1]} '
      '${d.day.toString().padLeft(2, '0')} ${d.year}';
}

class ProjectFocusScreen extends StatefulWidget {
  /// Injectable for tests.
  final TabsBackend? backend;

  final ReminderNotificationService? notificationService;

  final OfflineSyncSnapshot? snapshot;

  const ProjectFocusScreen({super.key, this.backend, this.notificationService, this.snapshot});

  @override
  State<ProjectFocusScreen> createState() => _ProjectFocusScreenState();
}

class _ProjectFocusScreenState extends State<ProjectFocusScreen> {
  late final TabsBackend _backend;
  bool _loading = true;
  bool _fetching = false;
  bool _readOnly = false;
  bool _loadFailed = false;
  ({String owner, int generation})? _session;
  Timer? _draftTimer;
  Future<void> _notificationTail = Future<void>.value();
  int _notificationRevision = 0;
  late final ReminderNotificationService? _notifications;
  List<FocusTest> _tests = const [];
  String? _selectedId;

  /// The decoded focusState blob as of the last load or the last
  /// successful push, retained for load-time flow-state restoration
  /// (suggestions, setup duration, selected metric). It is NOT a
  /// write source: every push re-pulls the freshest blob from the
  /// server and splices over THAT (Vera F1 — an earlier comment
  /// here called this retained copy "the freshest blob", which was
  /// exactly the stale-snapshot defect: it is only as fresh as the
  /// last load/push, and any server-side change since then would
  /// have been silently reverted by building a push from it).
  Map<String, dynamic> _rawBlob = const {};

  /// The single serialized push chain (Vera F1): every
  /// [_pushState] call appends its work to this future's tail, so
  /// at most one whole-blob Focus push is ever in flight and
  /// pushes land in call order. A queued push re-pulls when its
  /// turn comes — after every earlier push has landed — so it
  /// always splices over the newest server state.
  Future<void> _pushChain = Future<void>.value();

  /// Native sub-view: input | suggestions | measure | setup |
  /// splash | details.
  String _subView = 'input';
  List<FocusSuggestion> _suggestions = const [];
  FocusSuggestion? _selectedSuggestion;
  String _measureMetric = '';
  int _setupDuration = 7;
  bool _startTomorrow = false;
  bool _suggestionsLoading = false;
  bool _saving = false;
  String? _flowError;
  String? _writeError;
  final TextEditingController _struggleController =
      TextEditingController();

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _notifications = widget.notificationService ??
        (widget.backend == null ? LocalReminderNotificationService() : null);
    _load();
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _struggleController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_fetching) return;
    setState(() {
      _fetching = true;
      _loading = true;
      _readOnly = false;
      _loadFailed = false;
      _session = null;
      _tests = const [];
      _selectedId = null;
    });
    ({String owner, int generation})? captured;
    try {
      final session = await _backend.captureCoachActionSession();
      if (session == null) throw StateError('Not signed in');
      captured = session;
      final saved = (widget.snapshot ?? OfflineSyncSnapshot.instance)
          .peekSnapshotProfile(session.owner);
      if (ToolProfileRead.hasSavedList(saved, 'focusState')) {
        List<FocusTest>? cachedTests;
        try {
          cachedTests = collectFocusTests(_decodeFocus(saved!['focusState']));
        } catch (_) {
          // A malformed cached blob must not prevent a fresh server read.
        }
        if (await _backend.captureCoachActionSession() != session) {
          throw StateError('Account changed');
        }
        if (!mounted) return;
        if (cachedTests != null) {
          final visible = cachedTests;
          setState(() {
            _tests = visible;
            _readOnly = true;
            _loading = false;
          });
        }
      }
      final profile = await TabsBackend.forSession(
          session.generation, _backend.fetchProfile);
      if (profile == null || !profile.containsKey('focusState') ||
          await _backend.captureCoachActionSession() != session) {
        throw StateError('Project data unavailable');
      }
      final decoded = _decodeFocus(profile['focusState']);
      final tests = collectFocusTests(decoded);
      if (!mounted) return;
      setState(() {
        _session = session;
        _readOnly = false;
        _loadFailed = false;
        _rawBlob = decoded.isNotEmpty ? decoded.first : const {};
        _tests = tests;
        // Founder-directed: an in-progress test is selected; with none,
        // the screen opens in the new-project/empty flow (completed tests
        // stay reachable via the selector chips).
        _selectedId = defaultSelectedTestId(decoded, tests);
        // Restore the persisted creation-flow state like native.
        _suggestions = parseFocusSuggestions(_rawBlob['suggestions']);
        _selectedSuggestion =
            FocusSuggestion.fromJson(_rawBlob['selectedSuggestion']);
        final duration = _rawBlob['setupDuration'];
        _setupDuration = (duration is num
            ? duration.toInt()
            : int.tryParse('$duration') ?? 7).clamp(3, 30);
        _measureMetric =
            _rawBlob['selectedMeasureMetric']?.toString() ?? '';
        // Native opens on details when a test is selected, else the
        // creation flow's input step.
        _subView = _selectedId != null ? 'details' : 'input';
        _loading = false;
      });
    } catch (_) {
      var current = false;
      try {
        current = captured != null && await _backend.captureCoachActionSession() == captured;
      } catch (_) {}
      if (!mounted) return;
      // A failed load is not an empty account. Preserve saved projects only
      // for their still-current owner; no edits use the saved state.
      setState(() {
        if (!current) {
          _tests = const [];
          _readOnly = false;
        }
        _selectedId = null;
        _session = null;
        _loadFailed = !_readOnly;
        _loading = false;
      });
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  static List<Map<String, dynamic>> _decodeFocus(dynamic raw) {
    // The profile's null/blank value is a genuine new-account state.
    // Invalid nonblank JSON is not: never overwrite it with an empty list.
    dynamic decoded = raw;
    for (var depth = 0; depth < 2 && decoded is String; depth++) {
      if (decoded.trim().isEmpty) return const [];
      decoded = jsonDecode(decoded);
    }
    if (decoded == null) return const [];
    if (decoded is! Map && decoded is! List) {
      throw const FormatException('Invalid Project Focus state');
    }
    if (decoded is List && decoded.any((row) => row is! Map)) {
      throw const FormatException('Invalid Project Focus rows');
    }
    return TabsBackend.decodeProfileList(decoded);
  }

  Future<bool> _isCurrent(({String owner, int generation})? session) async {
    try {
      return session != null && await _backend.captureCoachActionSession() == session;
    } catch (_) {
      return false;
    }
  }

  FocusTest? get _selected {
    final id = _selectedId;
    if (id == null) return null; // new-project/empty flow
    for (final t in _tests) {
      if ((t.id ?? t.title) == id) return t;
    }
    return null;
  }

  bool get _inCreationFlow =>
      const ['input', 'suggestions', 'measure', 'setup']
          .contains(_subView);

  /// Pushes the whole focus state, mirroring native
  /// `saveCurrentState` → `POST /api/sync/profile {focusState}`.
  ///
  /// Serialized: the push is appended to [_pushChain] and runs
  /// only after every earlier Focus push has finished — flow
  /// steps, test selection, check-in, undo, cancel, and lock-in
  /// all funnel through here, so no two whole-blob pushes can
  /// interleave or land out of order (Vera F1: the flow-step push
  /// was fire-and-forget/unguarded and selection pushed without
  /// `_saving`, so a slower push built from older state could
  /// land last and revert a check-in or cancel).
  ///
  /// The returned future completes with the push's outcome once
  /// its turn runs: `ok` plus the test list that was actually
  /// pushed (fresh-derived), so callers can sync their local
  /// state to what the server now holds.
  Future<({bool ok, List<FocusTest> tests})> _pushState({
    required String? selectedId,
    required String subView,
    required List<FocusTest>? Function(List<FocusTest> freshTests)
        spliceTests,
    bool refreshReminders = false,
  }) {
    final session = _session;
    final draft = <String, dynamic>{
      'suggestions': [for (final s in _suggestions) s.toJson()],
      'selectedSuggestion': _selectedSuggestion?.toJson(),
      'setupDuration': _setupDuration,
      'selectedMeasureMetric': _measureMetric,
    };
    final run = _pushChain.then((_) async {
      if (!await _isCurrent(session)) return (ok: false, tests: _tests);
      return TabsBackend.forSession(session!.generation, () => _pushStateNow(
        selectedId: selectedId, subView: subView, spliceTests: spliceTests,
        draft: draft, refreshReminders: refreshReminders, session: session));
    });
    _pushChain = run.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return run;
  }

  /// One serialized push, run only by [_pushState]'s chain.
  /// Re-pulls the FRESHEST blob (cache invalidated first),
  /// applies [spliceTests] to the FRESH test list (null refuses
  /// the push: failure, nothing posted), then overwrites only
  /// the FocusState keys this screen owns — every other key in
  /// the fresh blob survives verbatim. A failed pull is a failed
  /// push: nothing is posted from stale state.
  Future<({bool ok, List<FocusTest> tests})> _pushStateNow({
    required String? selectedId,
    required String subView,
    required List<FocusTest>? Function(List<FocusTest> freshTests)
        spliceTests,
    required Map<String, dynamic> draft,
    required bool refreshReminders,
    required ({String owner, int generation}) session,
  }) async {
    try {
      _backend.invalidateSyncPull();
      final profile = await _backend.fetchProfile();
      if (profile == null || !profile.containsKey('focusState') ||
          !await _isCurrent(session)) {
        return (ok: false, tests: _tests);
      }
      final decoded = _decodeFocus(profile['focusState']);
      final freshBlob = decoded.isNotEmpty
          ? Map<String, dynamic>.of(decoded.first)
          : <String, dynamic>{};
      final tests = spliceTests(collectFocusTests(decoded));
      if (tests == null) return (ok: false, tests: _tests);
      final blob = freshBlob;
      blob['activeTests'] = [for (final t in tests) t.toJson()];
      FocusTest? active;
      for (final t in tests) {
        if ((t.id ?? t.title) == selectedId) active = t;
      }
      blob['activeTest'] = active?.toJson();
      blob['selectedTestId'] = selectedId;
      blob['currentSubView'] = subView;
      blob.addAll(draft);
      blob['lastUpdated'] = DateTime.now().millisecondsSinceEpoch;
      final ok =
          await _backend.postSyncProfile({'focusState': jsonEncode(blob)});
      if (!await _isCurrent(session)) return (ok: false, tests: _tests);
      if (ok) {
        _rawBlob = blob;
        if (refreshReminders) {
          _queueReminderSync(session, tests,
              SettingsProfileData.fromPull({'profile': profile}).projectReminderEnabled);
        }
      }
      return (ok: ok, tests: tests);
    } catch (_) {
      return (ok: false, tests: _tests);
    }
  }

  /// Best-effort push for intermediate flow steps (native saves
  /// them fire-and-forget; a failure never traps the user
  /// mid-flow). Still serialized through [_pushState]'s chain and
  /// built from the freshest blob: the test list passes through
  /// untouched, so a flow step can never revert a check-in, a
  /// cancel, or a server-side change.
  void _pushFlowStep() {
    _draftTimer?.cancel();
    _pushState(
        selectedId: _selectedId,
        subView: _subView,
        spliceTests: (freshTests) => freshTests);
  }

  void _setSubView(String subView) {
    setState(() => _subView = subView);
    _pushFlowStep();
  }

  // ── Creation flow actions (native ProjectFocusViewModel) ────────────────

  Future<void> _submitStruggle() async {
    final struggle = _struggleController.text.trim();
    if (struggle.isEmpty || _suggestionsLoading) return;
    if (struggle.length > 1000) {
      setState(() => _flowError = 'Keep your focus to 1,000 characters or fewer.');
      return;
    }
    setState(() {
      _suggestionsLoading = true;
      _flowError = null;
    });
    try {
      final session = _session;
      if (!await _isCurrent(session)) throw StateError('Account changed');
      final res = await TabsBackend.forSession(
          session!.generation,
          () => _backend.postAiDetailed(
                '/api/ai/focus-suggestions',
                {'struggle': struggle},
                timeoutOverride: const Duration(seconds: 30),
              ));
      if (!await _isCurrent(session)) throw StateError('Account changed');
      final parsed = res.statusCode == 200
          ? parseFocusSuggestions(res.body?['result'])
          : const <FocusSuggestion>[];
      if (!mounted) return;
      if (parsed.isEmpty) {
        setState(() {
          _suggestionsLoading = false;
          _flowError = _focusSuggestionError(
              res.statusCode, res.serverError, res.transportFailure);
        });
        return;
      }
      setState(() {
        _suggestions = parsed;
        _suggestionsLoading = false;
        _subView = 'suggestions';
      });
      _pushFlowStep();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _suggestionsLoading = false;
        _flowError =
            'Could not load suggestions. Check your connection and try again.';
      });
    }
  }

  // Do not render arbitrary server/model error text. Match only known
  // server contract values; unknown refusals remain generic.
  String _focusSuggestionError(int? status, String? code,
      AiTransportFailure? transport) {
    if (status == 403) {
      if (code == 'AUTH_FORBIDDEN') {
        return 'AI consent is required. Review your AI settings and try again.';
      }
      if (code == 'Premium membership required for this feature.') {
        return 'New Focus suggestions require Tabs Premium.';
      }
      if (code == 'Email verification required.') {
        return 'Verify your email before requesting Focus suggestions.';
      }
      return 'Focus suggestions are not available for your account. Check your membership and AI settings.';
    }
    if (status == 401 || transport == AiTransportFailure.noSession) {
      return 'Your session needs attention. Sign in again and retry.';
    }
    if (status == 429) {
      return 'Focus suggestions are busy right now. Try again in a few minutes.';
    }
    if (status == 504 || transport == AiTransportFailure.timeout) {
      return 'Focus suggestions timed out. Your goal is still here; try again.';
    }
    if (status == 400) {
      return 'Check your focus and try again.';
    }
    if (status == 503) {
      return 'Focus suggestions are temporarily unavailable. Try again later.';
    }
    if (status != null || transport == AiTransportFailure.preDispatch) {
      return 'Could not generate Focus suggestions right now. Try again.';
    }
    return 'Could not load suggestions. Check your connection and try again.';
  }

  void _selectSuggestion(FocusSuggestion suggestion) {
    setState(() {
      _selectedSuggestion = suggestion;
      _measureMetric = '';
      _startTomorrow = false;
      _subView = 'measure';
    });
    _pushFlowStep();
  }

  void _selectMeasureMetric(String metric) {
    setState(() {
      _measureMetric = metric;
      _subView = 'setup';
    });
    _pushFlowStep();
  }

  void _changeDuration(bool increment) {
    setState(() {
      _setupDuration = increment
          ? (_setupDuration + 1).clamp(3, 30)
          : (_setupDuration - 1).clamp(3, 30);
    });
    // Repeated +/- taps update immediately and coalesce into one web sync.
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 350), _pushFlowStep);
  }

  Future<void> _lockInProject() async {
    final suggestion = _selectedSuggestion;
    if (suggestion == null || _saving) return;
    _draftTimer?.cancel();
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    final startMs = _startTomorrow
        ? DateTime(now.year, now.month, now.day + 1, now.hour, now.minute)
            .millisecondsSinceEpoch
        : nowMs;
    final test = FocusTest(
      id: 'test_${nowMs}_${Random().nextInt(10000)}',
      title: suggestion.title,
      desc: suggestion.desc.isEmpty ? null : suggestion.desc,
      durationDays: _setupDuration,
      startTimestamp: startMs,
      lockDayStr: _lockDayStr(now),
      logs: const {},
      measureMetric: _measureMetric.isEmpty ? null : _measureMetric,
    );
    setState(() => _saving = true);
    // The new test is APPENDED to the fresh server list when the
    // serialized push runs — never spliced into the stale local
    // list (Vera F1).
    final result = await _pushState(
        selectedId: test.id,
        subView: 'details',
        refreshReminders: true,
        spliceTests: (freshTests) => [...freshTests, test]);
    if (!mounted) return;
    setState(() => _saving = false);
    if (!result.ok) {
      setState(() {
        _flowError =
            'Could not save your project. Check your connection and try again.';
      });
      return;
    }
    setState(() {
      _tests = result.tests;
      _selectedId = test.id;
      _subView = 'splash';
      _flowError = null;
    });
    // Native shows the splash for 2 seconds, then opens details.
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _subView == 'splash') {
        setState(() => _subView = 'details');
      }
    });
  }

  // ── Details actions ─────────────────────────────────────────────────────

  Future<void> _selectTest(String key) async {
    setState(() {
      _selectedId = key;
      _subView = 'details';
    });
    // Serialized through the same push chain as every other
    // write (Vera F1: selection pushed unguarded, without
    // `_saving`), and built from the freshest blob with the test
    // list untouched — a selection can never revert a check-in.
    final result = await _pushState(
        selectedId: key,
        subView: 'details',
        spliceTests: (freshTests) => freshTests);
    if (!mounted) return;
    if (result.ok) setState(() => _tests = result.tests);
  }

  Future<void> _applyLog(FocusTest test, String day, bool? response) async {
    if (_saving) return;
    final key = test.id ?? test.title;
    setState(() => _saving = true);
    // The log change is spliced into the FRESH copy of this test
    // when the serialized push runs; a test that no longer exists
    // server-side refuses the push (honest error, no phantom
    // check-in) instead of resurrecting the stale list.
    final result = await _pushState(
        selectedId: _selectedId,
        subView: 'details',
        refreshReminders: true,
        spliceTests: (freshTests) {
          var found = false;
          final out = <FocusTest>[];
          for (final t in freshTests) {
            if ((t.id ?? t.title) == key) {
              found = true;
              if (t.isCompleted || DateTime.now().millisecondsSinceEpoch < t.startTimestamp) return null;
              final logs = Map<String, bool>.of(t.logs);
              if (response == null) {
                logs.remove(day);
              } else {
                logs[day] = response;
              }
              out.add(t.copyWith(logs: logs));
            } else {
              out.add(t);
            }
          }
          return found ? out : null;
        });
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (result.ok) {
        _tests = result.tests;
        _writeError = null;
      } else {
        _writeError =
            'Could not save your check-in. Check your connection and try again.';
      }
    });
  }

  Future<void> _checkIn(bool didIt) async {
    final test = _selected;
    if (test == null) return;
    final todayStr = _dateStr(DateTime.now());
    await _applyLog(test, todayStr, didIt);
  }

  Future<void> _undoCheckIn() async {
    final test = _selected;
    if (test == null) return;
    final todayStr = _dateStr(DateTime.now());
    await _applyLog(test, todayStr, null);
  }

  Future<void> _cancelTest() async {
    final test = _selected;
    if (test == null || _saving) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text('Cancel Experiment',
            style: TextStyle(color: NotelColors.textPrimary)),
        content: Text(
          'Are you sure you want to cancel this experiment? This will delete all logged progress for it.',
          style: TextStyle(color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text('No',
                style: TextStyle(color: NotelColors.textPrimary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text('Yes',
                style: TextStyle(
                    color: NotelColors.error,
                    fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final targetKey = test.id ?? test.title;
    final staleRemaining = [
      for (final t in _tests)
        if ((t.id ?? t.title) != targetKey) t,
    ];
    final staleFallback =
        staleRemaining.isNotEmpty ? staleRemaining.first : null;
    final staleFallbackId =
        staleFallback == null ? null : (staleFallback.id ?? staleFallback.title);
    setState(() => _saving = true);
    // The removal is spliced into the FRESH server list when the
    // serialized push runs — tests added server-side after load
    // survive the cancel (Vera F1).
    final result = await _pushState(
      selectedId: staleFallbackId,
      subView: staleFallback != null ? 'details' : 'input',
      refreshReminders: true,
      spliceTests: (freshTests) => [
        for (final t in freshTests)
          if ((t.id ?? t.title) != targetKey) t,
      ],
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (result.ok) {
        _tests = result.tests;
        // Selection follows the list that was actually pushed:
        // the precomputed fallback when it survived, else the
        // first remaining test, else the empty flow.
        final remaining = result.tests;
        final fallback = remaining.isEmpty
            ? null
            : remaining.firstWhere(
                (t) => (t.id ?? t.title) == staleFallbackId,
                orElse: () => remaining.first,
              );
        _selectedId =
            fallback == null ? null : (fallback.id ?? fallback.title);
        _subView = fallback != null ? 'details' : 'input';
        _suggestions = const [];
        _selectedSuggestion = null;
        _writeError = null;
      } else {
        _writeError =
            'Could not cancel this experiment. Check your connection and try again.';
      }
    });
  }

  void _queueReminderSync(
    ({String owner, int generation}) session, List<FocusTest> tests, bool enabled,
  ) {
    final notifications = _notifications;
    if (notifications == null) return;
    final revision = ++_notificationRevision;
    Future<bool> current() async =>
        revision == _notificationRevision && await _isCurrent(session);
    _notificationTail = _notificationTail.then((_) async {
      if (!await current()) return;
      try {
        await ReminderSync(notifications).syncProjectOnly(
          projectEnabled: enabled, focusTests: tests, stillCurrent: current,
        );
      } catch (_) {
        if (mounted && await current()) {
          setState(() => _writeError =
              'Project saved. Reminder sync could not finish; check notification settings.');
        }
      }
    });
  }

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NotelColors.surface,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Text('About Project Focus',
            style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary)),
        content: Text(
          'Project Focus helps you run self-experiments to tackle personal struggles (like improving sleep, managing stress, or optimizing productivity) by generating custom AI suggestions and tracking your progress over time.\n\nOur core goal is to use data to generate outcomes.',
          style: TextStyle(
              fontSize: 14, height: 1.45, color: NotelColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Got it',
                style: TextStyle(
                    color: NotelColors.primary,
                    fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _openJotTracker() async {
    final uri = Uri.parse('https://jottracker.com/login');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Link is informational; a failed launch is silent like the
      // research screen's source links.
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
          onPressed: () {
            // Native: back from a creation step returns to details
            // when tests exist; otherwise it leaves the screen.
            if (!_readOnly && _tests.isNotEmpty && _inCreationFlow) {
              _setSubView('details');
            } else {
              Navigator.of(context).pop();
            }
          },
        ),
        title: Text(
          'Project Focus',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          if (!_loading && !_readOnly && _subView == 'details' && _selected != null)
            TextButton(
              onPressed: () => _setSubView('input'),
              child: const Text('Create Project',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.primary)),
            ),
          if (!_loading && !_readOnly && _subView == 'input')
            IconButton(
              icon: Icon(Icons.help_outline,
                  color: NotelColors.textPrimary, semanticLabel: 'Help'),
              onPressed: _showHelp,
            ),
        ],
      ),
      body: _loading
          ? const SkeletonGroup(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 110),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBox(height: 150, radius: 20),
                  SizedBox(height: 16),
                  SkeletonBox(height: 110, radius: 20),
                  SizedBox(height: 16),
                  SkeletonBox(height: 110, radius: 20),
                ],
              ),
            ),
          )
          : _readOnly
              ? Column(children: [
                  SavedToolBanner(refreshing: _fetching, onRetry: () {
                    _backend.invalidateSyncPull();
                    _load();
                  }),
                  Expanded(child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (_tests.isEmpty) const Text('No projects in your last saved data.'),
                      for (final test in _tests.take(100)) ...[
                        _headerCard(test),
                        const SizedBox(height: 8),
                        if (test.isCompleted) _resultSummary(test) else _logCalendar(test),
                        const SizedBox(height: 24),
                      ],
                    ],
                  )),
                ])
          : _loadFailed
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('Could not load Project Focus', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: NotelColors.textPrimary)),
                    const SizedBox(height: 12),
                    Text('Your saved projects have not been changed.', textAlign: TextAlign.center, style: TextStyle(color: NotelColors.textSecondary)),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: () {setState(() { _loading = true; _loadFailed = false; }); _backend.invalidateSyncPull(); _load();}, child: const Text('Try again')),
                  ]),
                ))
              : _subView == 'details' && _selected != null
              ? _detailsView(_selected!)
              : _creationFlow(),
    );
  }

  /// The creation flow (native's centered glass card): input →
  /// suggestions → measure → setup → splash. Completed tests stay
  /// reachable via the selector chips above the card (founder
  /// direction).
  Widget _creationFlow() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_tests.isNotEmpty) ...[
            _testSelector(),
            const SizedBox(height: 16),
          ],
          if (_inCreationFlow) ...[
            _focusSteps(),
            const SizedBox(height: 16),
          ],
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: NotelColors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: NotelColors.legacyDarkHairline,
              ),
            ),
            child: switch (_subView) {
              'suggestions' => _suggestionsView(),
              'measure' => _measureView(),
              'setup' => _setupView(),
              'splash' => _splashView(),
              _ => _inputView(),
            },
          ),
          if (_subView == 'input') _focusHowItWorks(),
        ],
      ),
    );
  }

  Widget _inputView() {
    final canSubmit = _struggleController.text.trim().isNotEmpty &&
        !_suggestionsLoading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: NotelColors.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.track_changes, color: NotelColors.primary,
                  size: 24),
            ),
            const SizedBox(width: 10),
            Text('YOUR GOAL', style: TextStyle(
                color: NotelColors.primaryText, fontSize: 11,
                letterSpacing: 1.1, fontWeight: FontWeight.w800)),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'What are you trying to work towards?',
          style: TextStyle(fontSize: 22, height: 1.17,
              fontWeight: FontWeight.w800, color: NotelColors.textPrimary),
        ),
        const SizedBox(height: 8),
        Text(
          'Set a goal and try one small change at a time.',
          style: TextStyle(fontSize: 14, height: 1.4,
              color: NotelColors.textSecondary),
        ),
        const SizedBox(height: 20),
        Text('START WITH AN IDEA',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
                letterSpacing: 1.1, color: NotelColors.textSecondary)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _focusIdea(Icons.bedtime_outlined, 'Sleep',
                'I want to improve my sleep routine.'),
            _focusIdea(Icons.bolt_outlined, 'Energy',
                'I want to understand my energy throughout the day.'),
            _focusIdea(Icons.self_improvement, 'Stress',
                'I want to build a more calming daily routine.'),
            _focusIdea(Icons.directions_walk, 'Movement',
                'I want to make movement part of my routine.'),
          ],
        ),
        const SizedBox(height: 18),
        Text('YOUR FOCUS',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
                letterSpacing: 1.1, color: NotelColors.textSecondary)),
        const SizedBox(height: 8),
        TextField(
          controller: _struggleController,
          minLines: 2,
          maxLines: 5,
          textCapitalization: TextCapitalization.sentences,
          style: TextStyle(fontSize: 15, color: NotelColors.textPrimary),
          decoration: InputDecoration(
            hintText: 'e.g. Build a consistent bedtime routine',
            hintStyle: TextStyle(fontSize: 14, color: NotelColors.textSecondary),
            filled: true,
            fillColor: NotelColors.legacyDarkHairlineFaint,
            contentPadding: const EdgeInsets.all(14),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: NotelColors.legacyDarkHairline),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: NotelColors.primary),
            ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: ElevatedButton.icon(
            onPressed: canSubmit ? _submitStruggle : null,
            icon: _suggestionsLoading
                ? const SizedBox(width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send, size: 18),
            label: Text(_suggestionsLoading ? 'Finding ideas…' : 'Find my focus',
                style: const TextStyle(fontWeight: FontWeight.w800,
                    fontSize: 15)),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.primary,
              foregroundColor: NotelColors.onPrimary,
              disabledBackgroundColor: NotelColors.primary.withValues(alpha: 0.20),
              disabledForegroundColor: NotelColors.textSecondary,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ),
        if (_flowError != null) ...[
          const SizedBox(height: 12),
          Text(_flowError!, style: TextStyle(fontSize: 12,
              color: NotelColors.error)),
        ],
        if (_tests.isNotEmpty) ...[
          const SizedBox(height: 12),
          Center(child: TextButton(
            onPressed: () => _setSubView('details'),
            child: const Text('Cancel'),
          )),
        ],
      ],
    );
  }

  Widget _focusIdea(IconData icon, String label, String prompt) {
    final selected = _struggleController.text == prompt;
    return ChoiceChip(
      showCheckmark: false,
      avatar: Icon(icon, size: 18, color: NotelColors.primaryText),
      label: Text(label),
      selected: selected,
      backgroundColor: NotelColors.surface,
      selectedColor: NotelColors.primary.withValues(alpha: 0.16),
      side: BorderSide(color: selected ? NotelColors.primary :
          NotelColors.legacyDarkHairline),
      labelStyle: TextStyle(color: NotelColors.textPrimary,
          fontSize: 13, fontWeight: FontWeight.w600),
      onSelected: _suggestionsLoading ? null : (_) {
        setState(() {
          _struggleController.text = prompt;
          _struggleController.selection =
              TextSelection.collapsed(offset: prompt.length);
          _flowError = null;
        });
      },
    );
  }

  Widget _focusSteps() {
    final step = switch (_subView) {
      'suggestions' => 2, 'measure' => 3, 'setup' => 4, _ => 1,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('STEP $step OF 4', style: TextStyle(
              color: NotelColors.primaryText, fontSize: 11,
              letterSpacing: 1.1, fontWeight: FontWeight.w800)),
            const Spacer(),
            Text(const ['Choose goal', 'Choose change', 'Measure', 'Schedule'][step - 1],
              style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
          ],
        ),
        const SizedBox(height: 10),
        Row(children: [
          for (var i = 1; i <= 4; i++) ...[
            if (i > 1) const SizedBox(width: 6),
            Expanded(child: Container(height: 4,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                color: i <= step ? NotelColors.primary :
                    NotelColors.legacyDarkHairline,
              ),
            )),
          ],
        ]),
      ],
    );
  }

  Widget _focusHowItWorks() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('How it works', style: TextStyle(fontSize: 16,
              fontWeight: FontWeight.w700, color: NotelColors.textPrimary)),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _focusHowItem(Icons.auto_awesome_outlined, 'Pick a change')),
              const SizedBox(width: 8),
              Expanded(child: _focusHowItem(Icons.fact_check_outlined, 'Check in daily')),
              const SizedBox(width: 8),
              Expanded(child: _focusHowItem(Icons.insights_outlined, 'Review progress')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _focusHowItem(IconData icon, String title) => Column(
    children: [
      Container(width: 36, height: 36,
        decoration: BoxDecoration(color: NotelColors.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12)),
        child: Icon(icon, size: 20, color: NotelColors.primaryText)),
      const SizedBox(height: 8),
      Text(title, textAlign: TextAlign.center,
        style: TextStyle(fontWeight: FontWeight.w600,
          fontSize: 12, color: NotelColors.textSecondary)),
    ],
  );

  Widget _suggestionsView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Select a Test',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          'Choose one small change you’d like to try.',
          style: TextStyle(
            fontSize: 13,
            color: NotelColors.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        for (final s in _suggestions) ...[
          _flowOptionCard(
            title: s.title,
            subtitle: s.desc,
            onTap: () => _selectSuggestion(s),
          ),
          const SizedBox(height: 12),
        ],
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => _setSubView('input'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.legacyDarkHairline,
              foregroundColor: NotelColors.textPrimary,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: const Text('Back'),
          ),
        ),
      ],
    );
  }

  Widget _measureView() {
    final selected = _selectedSuggestion;
    if (selected == null) return _inputView();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Target Metric',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          'What metric do you want to measure to track success?',
          style: TextStyle(
            fontSize: 13,
            color: NotelColors.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        for (final (key, label) in focusMeasureMetrics) ...[
          _flowOptionCard(
            title: label,
            onTap: () => _selectMeasureMetric(key),
          ),
          const SizedBox(height: 10),
        ],
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => _setSubView('suggestions'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.legacyDarkHairline,
              foregroundColor: NotelColors.textPrimary,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: const Text('Back'),
          ),
        ),
      ],
    );
  }

  Widget _setupView() {
    final selected = _selectedSuggestion;
    if (selected == null) return _inputView();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Test Duration',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        Text(
          selected.title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: NotelColors.primary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          selected.desc,
          style: TextStyle(
            fontSize: 13,
            height: 1.4,
            color: NotelColors.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            OutlinedButton(
              onPressed: () => _changeDuration(false),
              style: OutlinedButton.styleFrom(
                foregroundColor: NotelColors.textPrimary,
                side: BorderSide(
                    color: NotelColors.legacyDarkHairline),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('- Remove Day',
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(width: 12),
            Text(
              '$_setupDuration Days',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: () => _changeDuration(true),
              style: OutlinedButton.styleFrom(
                foregroundColor: NotelColors.textPrimary,
                side: BorderSide(
                    color: NotelColors.legacyDarkHairline),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('+ Add Day',
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Text(
          'Start Date',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: NotelColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _startOption(
                label: 'Today',
                selected: !_startTomorrow,
                onTap: () => setState(() => _startTomorrow = false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _startOption(
                label: 'Tomorrow',
                selected: _startTomorrow,
                onTap: () => setState(() => _startTomorrow = true),
              ),
            ),
          ],
        ),
        if (_flowError != null) ...[
          const SizedBox(height: 12),
          Text(_flowError!,
              style: TextStyle(
                  fontSize: 12, color: NotelColors.error),
              textAlign: TextAlign.center),
        ],
        const SizedBox(height: 32),
        Row(
          children: [
            Expanded(
              child: ElevatedButton(
                onPressed: () => _setSubView('measure'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: NotelColors.legacyDarkHairline,
                  foregroundColor: NotelColors.textPrimary,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                child: const Text('Back'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _saving ? null : _lockInProject,
                style: ElevatedButton.styleFrom(
                  backgroundColor: NotelColors.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2),
                      )
                    : const Text('Lock it In'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _splashView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('🔒', style: TextStyle(fontSize: 64)),
        SizedBox(height: 16),
        Text(
          'Test Locked In!',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w900,
            color: NotelColors.textPrimary,
          ),
          textAlign: TextAlign.center,
        ),
        SizedBox(height: 8),
        Text(
          "Your wellness experiment has been synced. Let's get to work!",
          style: TextStyle(
            fontSize: 14,
            height: 1.45,
            color: NotelColors.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _flowOptionCard({
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: NotelColors.legacyDarkHairlineFaint,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: NotelColors.legacyDarkHairline,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _startOption({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? NotelColors.primary.withValues(alpha: 0.2)
              : NotelColors.legacyDarkHairlineFaint,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? NotelColors.primary
                : NotelColors.legacyDarkHairline,
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: selected ? NotelColors.primary : NotelColors.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _detailsView(FocusTest test) {
    final isCompleted = test.isCompleted;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 110),
      children: [
        if (_tests.length > 1) _testSelector(),
        if (_tests.length > 1) const SizedBox(height: 16),
        _headerCard(test),
        if (_writeError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: NotelColors.error.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: NotelColors.error.withValues(alpha: 0.4)),
            ),
            child: Text(_writeError!,
                style: TextStyle(
                    fontSize: 13, color: NotelColors.textPrimary)),
          ),
        ],
        if (isCompleted) ...[
          const SizedBox(height: 16),
          _resultSummary(test),
          const SizedBox(height: 12),
          _resultsLink(),
        ],
        if (!isCompleted) ...[
          const SizedBox(height: 16),
          Text(
            "Today's Check-In",
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              letterSpacing: 1,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          _checkInCard(test),
        ],
        const SizedBox(height: 16),
        Text(
          'Log History',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w900,
            letterSpacing: 1,
            color: NotelColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        _logCalendar(test),
        const SizedBox(height: 12),
        _legend(),
        const SizedBox(height: 24),
        OutlinedButton(
          onPressed: _saving ? null : _cancelTest,
          style: OutlinedButton.styleFrom(
            backgroundColor: NotelColors.error.withValues(alpha: 0.1),
            side: BorderSide(
                color: NotelColors.error.withValues(alpha: 0.35)),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
            padding: const EdgeInsets.symmetric(vertical: 14),
          ),
          child: Text('Cancel Experiment',
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: NotelColors.error)),
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: _openJotTracker,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: NotelColors.primary.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                  color: NotelColors.primary.withValues(alpha: 0.2)),
            ),
            child: Row(
              children: [
                Icon(Icons.open_in_browser,
                    size: 18,
                    color: NotelColors.primary.withValues(alpha: 0.7)),
                const SizedBox(width: 10),
                Text(
                  'Manage projects on jottracker.com',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: NotelColors.primary.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _resultSummary(FocusTest test) {
    final start = DateTime.fromMillisecondsSinceEpoch(test.startTimestamp);
    final first = _dateStr(start);
    final end = _dateStr(DateTime(start.year, start.month, start.day + test.durationDays));
    final recorded = test.logs.entries.where((row) =>
        row.key.compareTo(first) >= 0 && row.key.compareTo(end) < 0 &&
        DateTime.tryParse(row.key) != null).toList();
    final yes = recorded.where((row) => row.value).length;
    final no = recorded.length - yes;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: NotelColors.surface,
          borderRadius: BorderRadius.circular(18), border: Border.all(color: NotelColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Your check-in summary', style: TextStyle(fontSize: 16,
            fontWeight: FontWeight.bold, color: NotelColors.textPrimary)),
        const SizedBox(height: 12),
        Text('${recorded.length} of ${test.durationDays} days logged', style: TextStyle(
            fontWeight: FontWeight.w700, color: NotelColors.textPrimary)),
        const SizedBox(height: 8),
        Text('$yes completed · $no not today · ${(test.durationDays - recorded.length).clamp(0, test.durationDays)} not logged',
            style: TextStyle(fontSize: 13, color: NotelColors.textSecondary)),
        const SizedBox(height: 8),
        Text('These are your recorded responses, not proof that a change caused a health outcome.',
            style: TextStyle(fontSize: 12, color: NotelColors.textSecondary)),
      ]),
    );
  }

  /// Native's completed-test results card.
  Widget _resultsLink() {
    return InkWell(
      onTap: _openJotTracker,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: NotelColors.success.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: NotelColors.success.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(Icons.open_in_browser,
                size: 28, color: NotelColors.success),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'View Your Results',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: NotelColors.success,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Tap to open jottracker.com and see your full analysis',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right,
                size: 20,
                color: NotelColors.success.withValues(alpha: 0.7)),
          ],
        ),
      ),
    );
  }

  Widget _testSelector() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final t in _tests) ...[
            _testChip(t),
            const SizedBox(width: 10),
          ],
        ],
      ),
    );
  }

  Widget _testChip(FocusTest t) {
    final key = t.id ?? t.title;
    final selected = key == _selectedId;
    return GestureDetector(
      onTap: () => _selectTest(key),
      child: Container(
        constraints: const BoxConstraints(minWidth: 120, maxWidth: 180),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? NotelColors.primary.withValues(alpha: 0.20)
              : NotelColors.legacyDarkHairlineFaint,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? NotelColors.primary
                : NotelColors.legacyDarkHairline,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${t.durationDays} Days',
              style: TextStyle(
                fontSize: 10,
                color: NotelColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerCard(FocusTest test) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final startMs = test.startTimestamp;
    final durationMs = test.durationDays * 24 * 60 * 60 * 1000;
    final elapsedMs = nowMs - startMs;
    final leftMs =
        elapsedMs < 0 ? durationMs : (durationMs - elapsedMs).clamp(0, durationMs);
    final isCompleted = leftMs <= 0;
    final daysLeft = elapsedMs < 0
        ? test.durationDays
        : (leftMs / (24 * 60 * 60 * 1000)).ceil();
    final daysElapsed = elapsedMs < 0
        ? 0
        : (elapsedMs ~/ (24 * 60 * 60 * 1000) + 1).clamp(0, test.durationDays);
    final progress = test.durationDays > 0
        ? (daysElapsed / test.durationDays).clamp(0.0, 1.0)
        : 1.0;

    final badgeColor = isCompleted ? NotelColors.success : NotelColors.primary;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            NotelColors.primary.withValues(alpha: 0.08),
            Colors.transparent,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: NotelColors.primary.withValues(alpha: 0.4),
          width: 2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isCompleted
                      ? '✅ Complete'
                      : '⏳ In Progress',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.5,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            test.title,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              height: 1.27,
              color: NotelColors.textPrimary,
            ),
          ),
          if (test.desc != null && test.desc!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              test.desc!,
              style: TextStyle(
                fontSize: 13,
                height: 1.38,
                color: NotelColors.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Day $daysElapsed of ${test.durationDays}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: NotelColors.textSecondary,
                ),
              ),
              Text(
                isCompleted
                    ? 'Done!'
                    : '$daysLeft day${daysLeft == 1 ? '' : 's'} left',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: isCompleted
                      ? NotelColors.success
                      : NotelColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: NotelColors.legacyDarkHairlineFaint,
              valueColor: AlwaysStoppedAnimation<Color>(
                isCompleted ? NotelColors.success : NotelColors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _checkInCard(FocusTest test) {
    final now = DateTime.now();
    final todayStr = _dateStr(now);
    final startMs = test.startTimestamp;
    final elapsedMs = now.millisecondsSinceEpoch - startMs;
    final isFirstDay = test.lockDayStr == _lockDayStr(now);
    final checkedInToday =
        test.logs.containsKey(todayStr) || isFirstDay;

    if (elapsedMs < 0) {
      return _statusCard(
        emoji: '🔒',
        title: 'Day 0: Waiting to start',
        subtitle: 'Your experiment will begin tomorrow. Get ready!',
        accent: NotelColors.primary,
      );
    }
    if (checkedInToday) {
      return _statusCard(
        emoji: isFirstDay ? '🔒' : '✅',
        title: isFirstDay
            ? 'New test locked in!'
            : 'Response logged for today!',
        subtitle: isFirstDay
            ? 'Your check-in opens at midnight (12:00 AM) so you have time to perform the experiment first.'
            : 'Resets at midnight (12:00 AM)',
        accent: isFirstDay ? NotelColors.primary : NotelColors.success,
        // Native offers Undo on a logged response (not on lock-in day).
        trailing: isFirstDay
            ? null
            : TextButton(
                onPressed: _saving ? null : _undoCheckIn,
                child: Text('Undo',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.error)),
              ),
      );
    }
    // Native's Yes/No check-in buttons.
    final isYes = test.logs[todayStr] == true;
    final isNo = test.logs[todayStr] == false;
    return Row(
      children: [
        Expanded(
          child: _checkInOption(
            emoji: '✅',
            label: 'Yes, I did it',
            selected: isYes,
            accent: NotelColors.primary,
            onTap: _saving ? null : () => _checkIn(true),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _checkInOption(
            emoji: '😞',
            label: 'Not today',
            selected: isNo,
            accent: NotelColors.error,
            onTap: _saving ? null : () => _checkIn(false),
          ),
        ),
      ],
    );
  }

  Widget _checkInOption({
    required String emoji,
    required String label,
    required bool selected,
    required Color accent,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.2)
              : NotelColors.legacyDarkHairlineFaint,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected
                ? accent
                : NotelColors.legacyDarkHairline,
          ),
        ),
        child: Column(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 28)),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: selected ? accent : NotelColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard({
    required String emoji,
    required String title,
    required String subtitle,
    required Color accent,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: accent.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Text(emoji, style: const TextStyle(fontSize: 24)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: accent.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }

  Widget _logCalendar(FocusTest test) {
    final startDate = DateTime.fromMillisecondsSinceEpoch(
      test.startTimestamp,
      isUtc: true,
    ).toLocal();
    final startDay =
        DateTime(startDate.year, startDate.month, startDate.day);
    final today = DateTime.now();
    final todayStr = _dateStr(today);
    final nowDay = DateTime(today.year, today.month, today.day);

    // Cap the grid so a corrupt duration can't build a huge list.
    final totalDays = test.durationDays.clamp(1, 91);
    final weeks = <List<int>>[];
    for (var i = 0; i < totalDays; i += 7) {
      weeks.add([
        for (var j = i; j < i + 7 && j < totalDays; j++) j,
      ]);
    }

    return Column(
      children: [
        for (final week in weeks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                for (final dayOffset in week) ...[
                  Expanded(
                    child: _dayCell(
                      test: test,
                      date: DateTime(startDay.year, startDay.month,
                          startDay.day + dayOffset),
                      dayNumber: dayOffset + 1,
                      todayStr: todayStr,
                      nowDay: nowDay,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                for (var k = week.length; k < 7; k++)
                  const Expanded(child: SizedBox()),
              ],
            ),
          ),
      ],
    );
  }

  Widget _dayCell({
    required FocusTest test,
    required DateTime date,
    required int dayNumber,
    required String todayStr,
    required DateTime nowDay,
  }) {
    final dateStr = _dateStr(date);
    final isToday = dateStr == todayStr;
    final isFuture = date.isAfter(nowDay);
    final logValue = test.logs[dateStr];
    final missed = logValue == false;
    final unlogged = logValue == null && !isToday && !isFuture;

    late final Color bg;
    late final Color border;
    late final Widget inner;
    if (logValue == true) {
      bg = NotelColors.success.withValues(alpha: 0.25);
      border = NotelColors.success.withValues(alpha: 0.4);
      inner = Text(
        '✓',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w900,
          color: NotelColors.success,
        ),
      );
    } else if (missed) {
      bg = NotelColors.error.withValues(alpha: 0.15);
      border = NotelColors.error.withValues(alpha: 0.3);
      inner = Text(
        '✗',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w900,
          color: NotelColors.error,
        ),
      );
    } else if (unlogged) {
      bg = NotelColors.legacyDarkHairlineFaint;
      border = NotelColors.legacyDarkHairline;
      inner = Text('–', style: TextStyle(fontSize: 14, color: NotelColors.textSecondary));
    } else if (isToday) {
      bg = NotelColors.primary.withValues(alpha: 0.1);
      border = NotelColors.primary.withValues(alpha: 0.4);
      inner = Text(
        '$dayNumber',
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: NotelColors.primary,
        ),
      );
    } else if (isFuture) {
      bg = NotelColors.legacyDarkHairlineFaint;
      border = NotelColors.legacyDarkHairlineFaint;
      inner = Text(
        '$dayNumber',
        style: TextStyle(
          fontSize: 10,
          color: NotelColors.textPrimary.withValues(alpha: 0.15),
        ),
      );
    } else {
      bg = NotelColors.legacyDarkHairlineFaint;
      border = NotelColors.legacyDarkHairlineFaint;
      inner = Text(
        '$dayNumber',
        style: TextStyle(
          fontSize: 10,
          color: NotelColors.textSecondary,
        ),
      );
    }

    return AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border),
        ),
        alignment: Alignment.center,
        child: inner,
      ),
    );
  }

  Widget _legend() {
    return Wrap(
      spacing: 12, runSpacing: 8,
      children: [
        _legendItem(NotelColors.success, 'Completed'),
        _legendItem(NotelColors.error, 'Missed'),
        _legendItem(NotelColors.textSecondary, 'Not logged'),
        _legendItem(NotelColors.legacyDarkHairline, 'Upcoming'),
      ],
    );
  }

  Widget _legendItem(Color dot, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: NotelColors.textSecondary,
          ),
        ),
      ],
    );
  }
}
