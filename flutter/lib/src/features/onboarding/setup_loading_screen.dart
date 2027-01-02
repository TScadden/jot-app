import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_header.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Round 32 — port of native `SetupLoadingScreen.kt` (route
/// `setup_loading`), the final onboarding step.
///
/// Native `SetupLoadingViewModel.finalizeSetup`:
/// 1. Reads the stored user context. When it is non-blank, asks the
///    server to generate tracking categories from it
///    (`POST /api/ai/generate-categories` `{userContext}` →
///    `{result: [names]}` — JotApi.kt:616-617); on any failure or an
///    empty context, falls back to Sleep / Energy / Mood / Diet /
///    Activity.
/// 2. Replaces the account's CUSTOM categories with up to 5 generated
///    ones (GAP-18: random v4 UUID ids — native allocated ints from
///    8 upward; native's color/icon cycles kept) — the built-in
///    default categories are never touched.
/// 3. Waits 2s, sets `onboarding_complete` true, pushes categories
///    and the profile, then shows "Your profile is all set up!" with
///    the "Start keeping Tabs" button.
///
/// Flutter mapping: categories are server-owned, so the generated
/// set is merged into the pulled list — existing rows (defaults and
/// any prior customs) are preserved in the payload because
/// `POST /api/sync/categories` is a full-list replace (see
/// [TabsBackend.postLogCategories]); previously generated onboarding
/// customs (isDefault == false with ids >= 8) are dropped first,
/// mirroring native's clearCustomCategories. The completion write is
/// the same pair native makes: local flag + profile push carrying
/// `onboardingComplete: true` alongside the onboarding-owned fields
/// (userContext, conditions) in native's payload shape.
///
/// Push failures do not trap the user here: the local flag is the
/// routing source of truth (as in native). C-08 (sub-claim 2):
/// a failed push is no longer merely "reconciled by later syncs"
/// — its payload is staged in the durable
/// [OnboardingSyncOutbox] and retried, merge-safely, at the next
/// app start / session restore, because before the outbox the
/// discarded result meant the picked categories existed nowhere
/// and were lost outright. The step never fabricates a
/// finished state before the finalize work has actually run.
class SetupLoadingScreen extends StatefulWidget {
  final VoidCallback onNavigateMain;
  final OnboardingStore? onboardingStore;
  final TabsBackend? backend;

  /// C-08 — injectable for tests; defaults to the shared
  /// [OnboardingSyncOutbox.instance].
  final OnboardingSyncOutbox? onboardingSyncOutbox;

  const SetupLoadingScreen({
    super.key,
    required this.onNavigateMain,
    this.onboardingStore,
    this.backend,
    this.onboardingSyncOutbox,
  });

  @override
  State<SetupLoadingScreen> createState() => _SetupLoadingScreenState();
}

class _SetupLoadingScreenState extends State<SetupLoadingScreen> {
  /// Bandit's box on this screen: 84 tall, and the width the
  /// 438×512 master art (bandit_full.png / bandit_full_blink.png,
  /// same aspect) occupies at that height. The slot is reserved so
  /// the figure cannot pop in at zero width while its asset
  /// decodes — see the first-frame note in [build].
  static const double _banditHeight = 84;
  static const double _banditWidth = _banditHeight * 438 / 512;

  static const _fallbackCategories = <String>[
    'Sleep',
    'Energy',
    'Mood',
    'Diet',
    'Activity',
  ];
  static const _colors = <String>[
    '#FF6B6B',
    '#FFB347',
    '#6BCB77',
    '#4ECDC4',
    '#4D96FF',
    '#A566FF',
    '#FFD93D',
  ];
  static const _icons = <String>[
    'Favorite',
    'Restaurant',
    'MonitorWeight',
    'Medication',
    'EmojiEvents',
    'Bedtime',
    'Mood',
  ];

  late final OnboardingStore _store;
  late final TabsBackend _backend;
  late final OnboardingSyncOutbox _outbox;
  bool _finished = false;
  int _dotCount = 1;
  Timer? _dotTimer;

  /// Wave D (D4, JUNO-WAVE-D-COPY): the reflective summary's
  /// captured inputs, read during [_finalize] — the conditions
  /// the user selected (in their selection order), their profile
  /// free-text verbatim, and the tracking categories actually
  /// built from that text. Each renders only when non-empty; all
  /// three empty → no summary at all.
  List<String> _summaryConditions = const [];
  String _summaryGoalText = '';
  List<String> _summarySelectedGoals = const [];
  List<String> _summaryTrackers = const [];

  @override
  void initState() {
    super.initState();
    _store = widget.onboardingStore ?? OnboardingStore();
    _backend = widget.backend ?? TabsBackend();
    _outbox = widget.onboardingSyncOutbox ?? OnboardingSyncOutbox.instance;
    _dotTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && !_finished) {
        setState(() => _dotCount = (_dotCount % 3) + 1);
      }
    });
    unawaited(_finalize());
  }

  @override
  void dispose() {
    _dotTimer?.cancel();
    super.dispose();
  }

  Future<void> _finalize() async {
    final started = DateTime.now();
    // A failed-pull retry must belong to the exact session that produced
    // these onboarding inputs, not whatever account is current later.
    ({String owner, int generation})? categorySession;
    try {
      categorySession = await _backend.captureCoachActionSession();
    } catch (_) {}
    var userContext = '';
    String? typedStory;
    var selectedGoals = <String>[];
    try {
      userContext = await _store.getUserContext();
      final draft = await _store.getProfileContextDraft();
      if (draft != null &&
          OnboardingStore.composeProfileContext(draft.text, draft.goals) ==
              userContext) {
        typedStory = draft.text;
        selectedGoals = draft.goals;
      }
    } catch (_) {}
    // D4: the conditions the user chose, in selection order.
    var chosenConditions = <String>[];
    try {
      chosenConditions = await _store.getConditions();
    } catch (_) {}

    // 1. Category names: server-generated from the context when
    // possible, native's fallback list otherwise.
    var names = _fallbackCategories;
    // D4: the trackers line may only name categories built FROM
    // the user's text — the server-generated set. The fallback
    // list is not built from anything they wrote, so a fallback
    // run leaves the line empty (omitted, per Juno's rule).
    var generatedFromText = false;
    if (userContext.isNotEmpty) {
      try {
        final generated = await _backend.generateCategories(userContext);
        if (generated != null && generated.isNotEmpty) {
          names = generated;
          generatedFromText = true;
        }
      } catch (_) {}
    }
    var builtTrackers = <String>[];

    // 2. Merge into the server category list (full-list replace
    // endpoint — existing rows must ride along or they'd be deleted
    // server-side).
    try {
      List<QuickLogCategory>? existing;
      try {
        existing = await _backend.fetchLogCategoriesOrNull();
      } catch (_) {}
      // A failed pull must never be treated as an empty category list.
      // With no snapshot, build only proposed additions for the outbox;
      // do not send a full-list replacement or claim a tracker exists.
      final kept = (existing ?? const <QuickLogCategory>[])
          .where((c) =>
              c.isDefault ||
              (isNumericSyncId(c.id) && int.parse(c.id) < 8))
          .toList();
      final merged = List<QuickLogCategory>.of(kept);
      final takenNames = merged.map((c) => c.name.toLowerCase()).toSet();
      final addedCategories = <QuickLogCategory>[];
      for (final name in names) {
        if (addedCategories.length >= 5) break;
        if (takenNames.contains(name.toLowerCase())) continue;
        final category = QuickLogCategory(
          // GAP-18: new categories get random v4 UUIDs (never a
          // maxId+1 int — see quick_log_screen's add-category)
          // and a real updatedAt for the server's guard.
          id: generateUuidV4(),
          name: name,
          icon: _icons[addedCategories.length % _icons.length],
          colorHex: _colors[addedCategories.length % _colors.length],
          isDefault: false,
          sortOrder: addedCategories.length,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        merged.add(category);
        addedCategories.add(category);
        takenNames.add(name.toLowerCase());
      }
      if (existing == null) {
        final session = categorySession;
        if (session != null && mounted && addedCategories.isNotEmpty) {
          await _backend.persistOnboardingCategoryStageIfCurrent(
            session,
            () => _outbox.stageCategories(
              _backend, addedCategories, stillCurrent: () => mounted,
            ),
          );
        }
      } else {
        if (generatedFromText) {
          builtTrackers = [for (final c in addedCategories) c.name];
        }
        if (merged.length != existing.length || addedCategories.isNotEmpty) {
          var posted = false;
          try {
            posted = await _backend.postLogCategories(merged);
          } catch (_) {
            posted = false;
          }
          if (!posted) {
            // C-08 — the post FAILED (the backend returns false,
            // it does not throw, on transport failure / non-200):
            // stage ONLY the additions in the durable outbox. The
            // kept rows already exist server-side; the additions
            // exist nowhere else, and discarding this result —
            // the pre-C-08 behavior — lost them outright. A later
            // flush re-merges them against the server's CURRENT
            // list (additive union; see OnboardingSyncOutbox).
            await _outbox.stageCategories(_backend, addedCategories);
          }
        }
      }
    } catch (_) {}

    // 3. Native's 2s settle, then the completion writes.
    final elapsed = DateTime.now().difference(started);
    if (elapsed < const Duration(seconds: 2)) {
      await Future<void>.delayed(const Duration(seconds: 2) - elapsed);
    }
    try {
      await _store.setOnboardingComplete(true);
    } catch (_) {}
    try {
      var conditionsRaw = '[]';
      try {
        conditionsRaw = await _store.getUserConditionsRaw();
      } catch (_) {}
      final profileFields = <String, dynamic>{
        'userContext': userContext,
        'conditions': conditionsRaw,
        'onboardingComplete': true,
      };
      var posted = false;
      try {
        posted = await _backend.postSyncProfile(profileFields);
      } catch (_) {
        posted = false;
      }
      if (!posted) {
        // C-08 — same loss path as the categories post above:
        // stage the exact payload in the durable outbox; a
        // later flush delivers it under a recency guard so it
        // can never overwrite a profile edited after onboarding
        // (see OnboardingSyncOutbox).
        await _outbox.stageProfile(_backend, profileFields);
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _summaryConditions = chosenConditions;
      _summaryGoalText = typedStory ?? userContext;
      _summarySelectedGoals = selectedGoals;
      _summaryTrackers = builtTrackers;
      _finished = true;
    });
  }

  /// D4 — the summary renders only when at least one reflected
  /// element is non-empty (Juno's omission rule: no filler, and
  /// all three empty means no summary at all).
  bool get _hasSummary =>
      _summaryConditions.isNotEmpty ||
      _summaryGoalText.trim().isNotEmpty ||
      _summarySelectedGoals.isNotEmpty ||
      _summaryTrackers.isNotEmpty;

  /// Wave D (D4, JUNO-WAVE-D-COPY — Juno's signed heading,
  /// templates and closing line, byte-exact): "Here's what you
  /// told us" — a pure reflection of the user's own onboarding
  /// inputs, below the unchanged Welcome confirmation. No chart,
  /// no projection, no outcome language. Empty elements are
  /// omitted entirely. The goal line's display may truncate for
  /// layout (Juno: a build detail); the full text stays editable
  /// in the profile.
  Widget _reflectiveSummary() {
    final lineStyle = TextStyle(
      fontSize: 14,
      color: NotelColors.textSecondary,
      height: 20 / 14,
    );
    return Column(
      key: const ValueKey('setup_reflective_summary'),
      children: [
        Text(
          "Here's what you told us",
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        const SizedBox(height: 10),
        if (_summaryConditions.isNotEmpty) ...[
          Text(
            "You told us you're tracking: "
            '${_summaryConditions.join(', ')}',
            textAlign: TextAlign.center,
            style: lineStyle,
          ),
          const SizedBox(height: 6),
        ],
        if (_summarySelectedGoals.isNotEmpty) ...[
          Text(
            'Your selected goals: ${_summarySelectedGoals.join(' ')}',
            textAlign: TextAlign.center,
            style: lineStyle,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
        ],
        if (_summaryGoalText.trim().isNotEmpty) ...[
          Text(
            'In your words: "$_summaryGoalText"',
            textAlign: TextAlign.center,
            style: lineStyle,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
        ],
        if (_summaryTrackers.isNotEmpty) ...[
          Text(
            'From what you wrote, Tabs built these trackers: '
            '${_summaryTrackers.join(', ')}',
            textAlign: TextAlign.center,
            style: lineStyle,
          ),
          const SizedBox(height: 6),
        ],
        Text(
          'You can change any of this anytime in Settings.',
          textAlign: TextAlign.center,
          style: lineStyle,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final dots = '.' * _dotCount;
    return BanditOnboardingScaffold(
      backgroundColor: NotelColors.palette.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          // First-frame layout (founder finding, Oct 28, 2026):
          // Scaffold hands its body LOOSE constraints, so a bare
          // Column sizes its width to its widest child — here the
          // title/status texts during loading (the status text even
          // wobbles as its ellipsis dots cycle) and the full-width
          // button once finalize completes. The under-wide column
          // hugged the left padding, drifted with the dots, and
          // snapped to true center when the button arrived. Pinning
          // the width makes the first painted frame the settled,
          // centered layout.
          child: SizedBox(
            width: double.infinity,
            child: Column(
              children: [
                const Spacer(),
                Container(
                  width: 180,
                  height: 180,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const RadialGradient(
                      colors: [
                        Color(0xFFE8D5FF),
                        Color(0xB37C6EFF),
                        NotelColors.primary,
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: NotelColors.primary.withValues(alpha: 0.5),
                        blurRadius: 24,
                      ),
                    ],
                  ),
                  child: Center(
                    child: Image.asset(
                      'assets/images/ic_tabs_note.png',
                      width: 110,
                      height: 110,
                    ),
                  ),
                ),
                const SizedBox(height: 48),
                const Text(
                  'Welcome to Tabs',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.primary,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  _finished
                      ? 'Your profile is all set up!'
                      : 'Getting your profile ready$dots',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    color: NotelColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 24),
                // Bandit, the app mascot, keeps the user company while
                // setup finishes — visual only, no copy changes. The
                // slot reserves the figure's exact box (see
                // [_banditWidth]) so it paints at its settled size on
                // the first frame instead of popping in at zero width
                // once the PNG decodes.
                const SizedBox(
                  width: _banditWidth,
                  height: _banditHeight,
                  child: CoachMascotFigure(height: _banditHeight),
                ),
                if (_finished && _hasSummary) ...[
                  const SizedBox(height: 24),
                  // The summary lives in a flexible scrollable
                  // slot: the finished column's fixed content
                  // (logo, title, Bandit, button) must never be
                  // pushed into overflow by a long reflection on
                  // a short surface.
                  Flexible(
                    child: SingleChildScrollView(
                      child: _reflectiveSummary(),
                    ),
                  ),
                ],
                const Spacer(),
                if (_finished) ...[
                  OnboardingPrimaryButton(
                    label: 'Start keeping Tabs',
                    onPressed: widget.onNavigateMain,
                  ),
                  const SizedBox(height: 16),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
