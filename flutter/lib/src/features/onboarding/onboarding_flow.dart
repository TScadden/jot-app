import 'dart:async';

import 'package:flutter/material.dart';
import '../settings/optional_analytics_link.dart';

import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/billing_service.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/features/onboarding/conditions_screen.dart';
import 'package:tabs_lab/src/features/onboarding/consent_screen.dart';
import 'package:tabs_lab/src/features/onboarding/gems_onboarding_screen.dart';
import 'package:tabs_lab/src/features/onboarding/membership_onboarding_screen.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_connections_screen.dart';
import 'package:tabs_lab/src/features/onboarding/profile_setup_screen.dart';
import 'package:tabs_lab/src/features/onboarding/setup_loading_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_header.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// The flow3 onboarding steps (founder, Nov 19, 2026):
/// consent → profileSetup → conditions → connections → gems →
/// membership → setupLoading → today (home).
///
/// Flow3 changes from the Round 32 sequence:
/// - The consultation-intro interstitial is CUT (its heading
///   folded into Profile).
/// - The notifications STEP is REMOVED — the permission ask is a
///   card over Home on the first post-onboarding landing.
/// - A NEW gems step sits between connections and membership.
/// - Enum order doubles as the persisted resume-marker index
///   (see [OnboardingStore.stepMarkerKey]): consent=0,
///   profileSetup=1, conditions=2, connections=3, gems=4,
///   membership=5, setupLoading=6. Do not reorder.
enum OnboardingStep {
  consent,
  profileSetup,
  conditions,
  connections,
  gems,
  membership,
  setupLoading,
  // Append only: indices 0–6 are persisted in existing installs.
  trackingProfile,
  healthConnections,
  notifications,
  trackingGoals,
  trackingConditions,
}

/// Flow3 onboarding shell. Owns the step sequence, the flag writes
/// each step performs, and the resume marker: every advance writes
/// the NEXT step's index to [OnboardingStore.setStepMarker], so a
/// user who leaves mid-flow and logs back in resumes at the step
/// they left (the login routing consumes the marker through the
/// one-shot [OnboardingResumeGate] — see onboarding_resume_gate).
///
/// Back walks the sequence in reverse; consent is the entry step
/// and its back is a no-op (the system gesture pops instead), as
/// before. The Android system back follows the same path via the
/// PopScope below.
class OnboardingFlow extends StatefulWidget {
  final OnboardingStep initialStep;
  final OnboardingStore? onboardingStore;
  final TabsBackend? backend;
  final OnboardingSyncOutbox? onboardingSyncOutbox;
  final HealthConnectService? healthConnectService;
  final ReminderNotificationService? notificationService;
  final SessionStore? sessionStore;

  /// The app-owned billing service (single instance), forwarded
  /// to the membership step — consumed there, never constructed
  /// or disposed by the flow or the step.
  final BillingService? billingService;

  /// The app-owned RevenueCat service (single instance, iOS),
  /// forwarded to the membership step beside [billingService] —
  /// consumed there, never constructed or disposed by the flow
  /// or the step.
  final RevenueCatService? revenueCatService;

  /// The account's email-verification state, forwarded to the
  /// membership step's billing gate.
  final bool emailVerified;

  /// Fired when the membership step's VerifyEmailGate is tapped.
  final VoidCallback? onVerifyEmail;

  /// Fired when setup loading's "Start keeping Tabs" is tapped.
  final VoidCallback onComplete;

  /// Fired when consent is declined via the decline dialog's
  /// "Log Out" (AppFlow clears the session and returns to welcome).
  final VoidCallback onDeclineConsent;

  /// Onboarding reorder (Nov 27, 2026) — pre-account mode: the
  /// flow runs consent → … → gems BEFORE an account exists.
  /// Registration is a gate between gems and membership, NOT a
  /// new enum step (indices byte-identical): gems' Continue fires
  /// [onPreAccountComplete] instead of advancing to membership,
  /// profile/conditions run local-only (defer flag), and the
  /// consent decline uses the pre-account dialog variant.
  /// Membership / setupLoading are unreachable in this mode.
  final bool preAccount;

  /// The gems-boundary handoff out of the pre-account phase
  /// (AppFlow shows the register gate). Required in pre-account
  /// mode; ignored otherwise.
  final VoidCallback? onPreAccountComplete;

  const OnboardingFlow({
    super.key,
    this.initialStep = OnboardingStep.consent,
    this.onboardingStore,
    this.backend,
    this.onboardingSyncOutbox,
    this.healthConnectService,
    this.notificationService,
    this.sessionStore,
    this.billingService,
    this.revenueCatService,
    this.emailVerified = true,
    this.onVerifyEmail,
    required this.onComplete,
    required this.onDeclineConsent,
    this.preAccount = false,
    this.onPreAccountComplete,
  });

  @override
  State<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends State<OnboardingFlow> {
  late final OnboardingStore _store;
  late OnboardingStep _step;
  bool _finishing = false;
  bool _finishError = false;
  Future<void> _markerWrites = Future.value();

  @override
  void initState() {
    super.initState();
    _store = widget.onboardingStore ?? OnboardingStore();
    var step = widget.initialStep;
    // Pre-account guard (Juno condition 6): membership and
    // setupLoading are unreachable before an account exists, on
    // any entry path — a stale marker/entry clamps to gems, the
    // last pre-account step.
    if (widget.preAccount &&
        step.index >= OnboardingStep.membership.index) {
      step = OnboardingStep.gems;
    }
    _step = step;
    // Analytics (Nov 28, 2026): the onboarding screen becomes
    // visible (fresh entry or resume alike).
    Analytics.capture(AnalyticsEvent.screenViewed, properties: {
      'screen': AnalyticsScreen.onboarding.wireName,
    });
    // Entering the flow (fresh or resumed) records where the user
    // currently is, so leaving now still resumes here.
    _queueMarker(_step);
  }

  void _queueMarker(OnboardingStep step) {
    _markerWrites = _markerWrites.then((_) => _writeMarker(step));
  }

  Future<void> _writeMarker(OnboardingStep step) async {
    try {
      await _store.setStepMarker(step.index);
      if (widget.preAccount) {
        // Stamp the live pre-account run + its abandonment clock
        // (30-day expiry, Juno ruling 3).
        await _store.setPreAccountInProgress(true);
        await _store.touchPreAccountActivity();
      }
    } catch (_) {}
  }

  /// The analytics step enum value for a flow step (the populated
  /// `step` enum in ANALYTICS_EVENTS.md §1.2).
  static AnalyticsOnboardingStep _analyticsStep(OnboardingStep step) =>
      switch (step) {
        OnboardingStep.consent => AnalyticsOnboardingStep.consent,
        OnboardingStep.profileSetup => AnalyticsOnboardingStep.profileSetup,
        OnboardingStep.conditions || OnboardingStep.trackingConditions =>
          AnalyticsOnboardingStep.conditions,
        OnboardingStep.connections => AnalyticsOnboardingStep.connections,
        OnboardingStep.gems => AnalyticsOnboardingStep.gems,
        OnboardingStep.membership => AnalyticsOnboardingStep.membership,
        OnboardingStep.setupLoading => AnalyticsOnboardingStep.setupLoading,
        OnboardingStep.trackingGoals || OnboardingStep.trackingProfile =>
          AnalyticsOnboardingStep.profileSetup,
        OnboardingStep.healthConnections => AnalyticsOnboardingStep.connections,
        OnboardingStep.notifications => AnalyticsOnboardingStep.setupLoading,
      };

  /// Gems boundary: post-account the flow advances to membership
  /// as always; pre-account the Continue hands off to the
  /// register gate (AppFlow) — membership is never entered here.
  void _onGemsContinue() {
    if (widget.preAccount) {
      // Analytics (Nov 28, 2026): the handoff IS the forward move
      // that completes the gems step in pre-account mode — the
      // post-account path fires it through _go, which this branch
      // never reaches, so it fires here at the handoff.
      if (widget.onPreAccountComplete != null) {
        Analytics.capture(AnalyticsEvent.onboardingStepCompleted,
            properties: {
              'step': AnalyticsOnboardingStep.gems.wireName,
            });
        widget.onPreAccountComplete!();
      }
      // Hard guard: pre-account mode NEVER advances to membership
      // — with no handoff callback it stays on gems rather than
      // falling through to the post-account step.
      return;
    }
    _go(OnboardingStep.membership);
  }

  void _go(OnboardingStep step) {
    // Analytics (Nov 28, 2026): a FORWARD move completes the step
    // being left; back navigation (which also routes through _go)
    // completes nothing.
    if (_stepOrder(step) > _stepOrder(_step)) {
      Analytics.capture(AnalyticsEvent.onboardingStepCompleted,
          properties: {'step': _analyticsStep(_step).wireName});
    }
    _queueMarker(step);
    if (mounted) setState(() => _step = step);
  }

  static int _stepOrder(OnboardingStep step) => switch (step) {
    OnboardingStep.trackingGoals => 7,
    OnboardingStep.trackingConditions => 8,
    OnboardingStep.trackingProfile => 9,
    OnboardingStep.healthConnections => 10,
    OnboardingStep.notifications => 11,
    _ => step.index,
  };

  void _backTo(OnboardingStep step) => _go(step);

  OnboardingStep? _backTargetFor(OnboardingStep step) => switch (step) {
        OnboardingStep.consent => null,
        OnboardingStep.profileSetup => OnboardingStep.consent,
        OnboardingStep.conditions => OnboardingStep.profileSetup,
        OnboardingStep.connections => OnboardingStep.conditions,
        OnboardingStep.gems => OnboardingStep.connections,
        OnboardingStep.membership => OnboardingStep.gems,
        OnboardingStep.setupLoading => OnboardingStep.membership,
        OnboardingStep.trackingGoals => null,
        OnboardingStep.trackingConditions => OnboardingStep.trackingGoals,
        OnboardingStep.trackingProfile => OnboardingStep.trackingConditions,
        OnboardingStep.healthConnections => OnboardingStep.trackingProfile,
        OnboardingStep.notifications => OnboardingStep.healthConnections,
      };

  void _stepBack() {
    final target = _backTargetFor(_step);
    if (target != null) _backTo(target);
  }

  Future<void> _onConsent() async {
    try {
      await _store.setHasConsented(true);
      // Legacy flag kept set so older readers (the startup gate's
      // pre-flow3 mapping) still see a coherent state; the intro
      // step itself no longer exists in the flow.
      await _store.setIntroConsultationSeen(true);
    } catch (_) {}
    _go(OnboardingStep.profileSetup);
  }

  /// Setup loading completed: stamp the flow3 completion flag
  /// (gates the one-time notification card on Home) and clear the
  /// resume marker before handing off to AppFlow's completion.
  Future<void> _onSetupComplete() async {
    // Analytics (Nov 28, 2026): the final funnel step completes.
    Analytics.capture(AnalyticsEvent.onboardingStepCompleted, properties: {
      'step': AnalyticsOnboardingStep.setupLoading.wireName,
    });
    try {
      await _store.setFlow3Completed(true);
      await _store.clearStepMarker();
      await _store.setPreAccountInProgress(false);
    } catch (_) {}
    widget.onComplete();
  }

  /// Complete without a second welcome screen or sending profile text
  /// through an AI model. Stage the profile before advancing so a network
  /// failure can be retried by the existing, account-bound outbox.
  Future<void> _finishNewOnboarding({required bool allowNotifications}) async {
    if (_finishing) return;
    setState(() {
      _finishing = true;
      _finishError = false;
    });
    if (allowNotifications) {
      try {
        await (widget.notificationService ?? LocalReminderNotificationService())
            .requestNotificationsPermission();
      } catch (_) {
        // OS denial or channel failure is non-blocking; Settings can retry.
      }
    }
    if (!mounted) return;
    final backend = widget.backend ?? TabsBackend();
    final outbox =
        widget.onboardingSyncOutbox ?? OnboardingSyncOutbox.instance;
    try {
      final context = (await _store.getUserContext()).trim();
      final goals = await _store.getTrackingGoals();
      final conditions = await _store.getOnboardingConditionsSelection();
      final initialContext = [
        if (goals.isNotEmpty) 'Tracking goals: ${goals.join(', ')}.',
        if (context.isNotEmpty) context,
      ].join('\n\n');
      await _markerWrites;
      if (!mounted) return;
      final staged = await outbox.stageProfile(backend, {
        if (initialContext.isNotEmpty) 'userContext': initialContext,
        'conditions': ?conditions,
        'onboardingComplete': true,
      });
      if (!staged) throw StateError('Onboarding sync could not be queued');
      if (!mounted) return;
      await _store.setFlow3NotifPromptShown(true);
      // The universal signup path has its own notification screen,
      // but still needs the one-time first-Home walkthrough. The old
      // setup-loading completion already stamps this same flag.
      await _store.setFlow3Completed(true);
      await _store.setOnboardingComplete(true);
      await _store.clearStepMarker();
      if (!mounted) return;
      unawaited(outbox.flush(backend));
      widget.onComplete();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _finishing = false;
        _finishError = true;
      });
    }
  }

  Widget _notificationStep() {
    return BanditOnboardingScaffold(
      backgroundColor: NotelColors.palette.background,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OnboardingHeader(
                onBack: () {
                  if (!_finishing) _stepBack();
                },
                trailingLabel: 'OPTIONAL',
              ),
              const SizedBox(height: 12),
              const OnboardingProgressBar(currentSegment: 6),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(top: 36, bottom: 12),
                  children: [
                    Text('Want reminders?',
                        style: TextStyle(
                            fontSize: 29,
                            fontWeight: FontWeight.w800,
                            color: NotelColors.textPrimary)),
                    const SizedBox(height: 10),
                    Text(
                      'Tabs can notify you about check-ins and habits you '
                      'choose to set up. You can change this in Settings.',
                      style: TextStyle(color: NotelColors.textSecondary),
                    ),
                    const SizedBox(height: 20),
                    const ListTile(
                      title: Text('Evening check-in'),
                      subtitle: Text('A reminder to log how your day went.'),
                    ),
                    const ListTile(
                      title: Text('Habit reminders'),
                      subtitle: Text('Only for reminders you turn on.'),
                    ),
                    if (_finishError)
                      const Text('Could not finish setup. Please try again.'),
                  ],
                ),
              ),
              FilledButton(
                onPressed: _finishing ? null : () => unawaited(
                    _finishNewOnboarding(allowNotifications: true)),
                child: const Text('Allow notifications'),
              ),
              TextButton(
                onPressed: _finishing ? null : () => unawaited(
                    _finishNewOnboarding(allowNotifications: false)),
                child: const Text('Skip for now'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool interceptBack = _backTargetFor(_step) != null;
    return PopScope(
      canPop: !interceptBack,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (!_finishing) _stepBack();
      },
      child: AnimatedSwitcher(
        // Wave D (D1, SCORECARD-11 §4 item 1): fade/slide step
        // transition in the app's own motion vocabulary (fade on
        // Curves.easeOut + a slight slide on Curves.easeOutCubic,
        // cf. StaggeredEntrance in theme/animations.dart). Motion
        // only — no copy, and the transition never gates a step's
        // usability or data. Reduced motion renders the incoming
        // step instantly (zero duration), per the animations.dart
        // gate every other Tabs animation honors.
        duration: animationsDisabled(context)
            ? Duration.zero
            : const Duration(milliseconds: 250),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0.03, 0),
              end: Offset.zero,
            ).animate(
              CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
            ),
            child: child,
          ),
        ),
        child: KeyedSubtree(
          key: ValueKey<OnboardingStep>(_step),
          child: switch (_step) {
        OnboardingStep.consent => OnboardingConsentScreen(
            onBack: _stepBack,
            onConsent: _onConsent,
            onDecline: widget.onDeclineConsent,
            preAccount: widget.preAccount,
          ),
        OnboardingStep.profileSetup => ProfileSetupScreen(
            onBack: _stepBack,
            onNavigateNext: () => _go(OnboardingStep.conditions),
            onboardingStore: _store,
            backend: widget.backend,
            deferServerSync: widget.preAccount,
          ),
        OnboardingStep.conditions => OnboardingConditionsScreen(
            onBack: _stepBack,
            onNavigateNext: () => _go(OnboardingStep.connections),
            onSkip: () => _go(OnboardingStep.connections),
            onboardingStore: _store,
            backend: widget.backend,
            deferServerSync: widget.preAccount,
          ),
        OnboardingStep.connections => OnboardingConnectionsScreen(
            onBack: _stepBack,
            onNavigateNext: () => _go(OnboardingStep.gems),
            healthConnectService: widget.healthConnectService,
            preAccount: widget.preAccount,
          ),
        OnboardingStep.gems => GemsOnboardingScreen(
            onBack: _stepBack,
            onContinue: _onGemsContinue,
          ),
        OnboardingStep.membership => MembershipOnboardingScreen(
            onBack: _stepBack,
            onSkip: () => _go(OnboardingStep.setupLoading),
            backend: widget.backend,
            billingService: widget.billingService,
            revenueCatService: widget.revenueCatService,
            emailVerified: widget.emailVerified,
            onVerifyEmail: widget.onVerifyEmail,
          ),
        OnboardingStep.trackingGoals => _TrackingGoalsStep(
            store: _store,
            onContinue: () => _go(OnboardingStep.trackingConditions),
          ),
        OnboardingStep.trackingConditions => OnboardingConditionsScreen(
            onBack: _stepBack,
            onNavigateNext: () => _go(OnboardingStep.trackingProfile),
            onSkip: () => _go(OnboardingStep.trackingProfile),
            onboardingStore: _store,
            deferServerSync: true,
            optionalProfileSetup: true,
          ),
        OnboardingStep.trackingProfile => ProfileSetupScreen(
            onBack: _stepBack,
            onNavigateNext: () => _go(OnboardingStep.healthConnections),
            onboardingStore: _store,
            backend: widget.backend,
            deferServerSync: true,
            flexibleTrackingProfile: true,
          ),
        OnboardingStep.healthConnections => OnboardingConnectionsScreen(
            onBack: _stepBack,
            onNavigateNext: () => _go(OnboardingStep.notifications),
            healthConnectService: widget.healthConnectService,
            universalPicker: true,
            sessionStore: widget.sessionStore,
          ),
        OnboardingStep.notifications => _notificationStep(),
        OnboardingStep.setupLoading => SetupLoadingScreen(
            onNavigateMain: () => unawaited(_onSetupComplete()),
            onboardingStore: _store,
            backend: widget.backend,
            onboardingSyncOutbox: widget.onboardingSyncOutbox,
          ),
          },
        ),
      ),
    );
  }
}

class _TrackingGoalsStep extends StatefulWidget {
  const _TrackingGoalsStep({required this.store, required this.onContinue});

  final OnboardingStore store;
  final VoidCallback onContinue;

  @override
  State<_TrackingGoalsStep> createState() => _TrackingGoalsStepState();
}

class _TrackingGoalsStepState extends State<_TrackingGoalsStep> {
  static const _goals = <(String, IconData)>[
    ('Sleep', Icons.bedtime_outlined),
    ('Symptoms', Icons.healing_outlined),
    ('Heart rate', Icons.favorite_border),
    ('Habits', Icons.check_circle_outline),
    ('Something else', Icons.more_horiz),
  ];
  final _selected = <String>{};
  bool _loaded = false;
  bool _saving = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
  }

  Future<void> _restore() async {
    final saved = await widget.store.getTrackingGoals();
    if (!mounted) return;
    setState(() {
      _selected.addAll(saved.where((value) => _goals.any((g) => g.$1 == value)));
      _loaded = true;
    });
  }

  Future<void> _continue() async {
    if (!_loaded || _saving) return;
    setState(() {
      _saving = true;
      _error = false;
    });
    try {
      await widget.store.setTrackingGoals(_selected.toList());
      if (mounted) widget.onContinue();
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => BanditOnboardingScaffold(
    backgroundColor: NotelColors.palette.background,
    body: SafeArea(
      minimum: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('PERSONAL SETUP',
            textAlign: TextAlign.center,
            style: TextStyle(color: NotelColors.textSecondary,
              fontWeight: FontWeight.w700, letterSpacing: 1.4)),
          const SizedBox(height: 16),
          const OnboardingProgressBar(currentSegment: 2),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 24),
              children: [
                Text('What are you tracking?',
                  style: TextStyle(fontSize: 29, fontWeight: FontWeight.w800,
                    color: NotelColors.textPrimary)),
                const SizedBox(height: 8),
                Text('Choose any that fit. You can change what you track later.',
                  style: TextStyle(color: NotelColors.textSecondary)),
                const SizedBox(height: 20),
                for (final (label, icon) in _goals)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: BanditOnboardingStyle.surface(context),
                      borderRadius: BorderRadius.circular(14),
                      child: CheckboxListTile(
                        key: ValueKey('tracking_goal_$label'),
                        secondary: Icon(icon, color: NotelColors.primary),
                        title: Text(label, style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontWeight: FontWeight.w600)),
                        value: _selected.contains(label),
                        onChanged: !_loaded || _saving ? null : (value) =>
                          setState(() {
                            if (value == true) {
                              _selected.add(label);
                            } else {
                              _selected.remove(label);
                            }
                          }),
                      ),
                    ),
                  ),
                if (_error) const Text('Could not save your choices. Try again.'),
              ],
            ),
          ),
          const OptionalAnalyticsLink(preAccount: false),
          FilledButton(
            onPressed: !_loaded || _saving ? null : () => unawaited(_continue()),
            child: const Text('Continue'),
          ),
        ],
      ),
    ),
  );
}
