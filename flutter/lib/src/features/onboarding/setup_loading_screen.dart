import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_header.dart';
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

  /// Reflect the user's own onboarding inputs, with the existing copy and
  /// omission rules. All text stays readable in a single scrolling surface;
  /// no line limits, ellipses, or separate nested scrolling region.
  Widget _reflectiveSummary(BuildContext context) {
    final lineStyle = TextStyle(
      fontSize: 15,
      color: NotelColors.textSecondary,
      height: 1.45,
    );
    return Container(
      key: const ValueKey('setup_reflective_summary'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: BanditOnboardingStyle.surface(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: BanditOnboardingStyle.border(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              "Here's what you told us",
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_summaryConditions.isNotEmpty) ...[
            Text(
              "You told us you're tracking: "
              '${_summaryConditions.join(', ')}',
              style: lineStyle,
            ),
            const SizedBox(height: 12),
          ],
          if (_summarySelectedGoals.isNotEmpty) ...[
            Text(
              'Your selected goals: ${_summarySelectedGoals.join(' ')}',
              style: lineStyle,
            ),
            const SizedBox(height: 12),
          ],
          if (_summaryGoalText.trim().isNotEmpty) ...[
            Text(
              'In your words: "$_summaryGoalText"',
              style: lineStyle,
            ),
            const SizedBox(height: 12),
          ],
          if (_summaryTrackers.isNotEmpty) ...[
            Text(
              'From what you wrote, Tabs built these trackers: '
              '${_summaryTrackers.join(', ')}',
              style: lineStyle,
            ),
            const SizedBox(height: 12),
          ],
          Text(
            'You can change any of this anytime in Settings.',
            style: lineStyle,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dots = '.' * _dotCount;
    return BanditOnboardingScaffold(
      backgroundColor: NotelColors.palette.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, kOnboardingBottomPadding),
              child: Column(
                key: const ValueKey('setup_completion_layout'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const OnboardingHeader(),
                  const SizedBox(height: 12),
                  const OnboardingProgressBar(currentSegment: 6),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) => SingleChildScrollView(
                        key: const ValueKey('setup_completion_scroll'),
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: (constraints.maxHeight - 40).clamp(0.0, double.infinity).toDouble(),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Center(
                                child: BanditOnboardingAccent(height: 152),
                              ),
                              const SizedBox(height: 12),
                              Semantics(
                                header: true,
                                child: Text(
                                  'Welcome to Tabs',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    color: NotelColors.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _finished
                                    ? 'Your profile is all set up!'
                                    : 'Getting your profile ready$dots',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  height: 1.4,
                                  color: NotelColors.textSecondary,
                                ),
                              ),
                              if (_finished && _hasSummary) ...[
                                const SizedBox(height: 24),
                                _reflectiveSummary(context),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_finished) ...[
                    const SizedBox(height: 8),
                    // Match the shared onboarding CTA, but use minimum height
                    // instead of a fixed height so enlarged text can wrap.
                    FilledButton(
                      key: const ValueKey('setup_completion_cta'),
                      onPressed: widget.onNavigateMain,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 54),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                        backgroundColor: NotelColors.primary,
                        foregroundColor: Colors.white,
                        shape: BanditOnboardingStyle.buttonShape(context, 24),
                      ),
                      child: const Text(
                        'Start keeping Tabs',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
