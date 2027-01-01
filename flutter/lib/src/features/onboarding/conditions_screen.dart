import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/onboarding_store.dart';
import 'package:tabs_lab/src/data/onboarding_condition_catalog.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/onboarding/onboarding_header.dart';
import 'package:tabs_lab/src/features/onboarding/bandit_onboarding_style.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Round 32 — port of native `ConditionsScreen.kt` (route
/// `conditions`), the health-conditions step.
///
/// Native behavior:
/// - Header carries Back AND Skip (TopLogoHeader onSkip); both Skip
///   and "Next" advance to the notifications step — the step is
///   fully skippable with zero conditions selected.
/// - The catalog is `CommonConditionsList.list` (244 entries,
///   deduplicated + case-insensitively sorted) — ported verbatim in
///   `common_conditions.dart`.
/// - Tapping the search bar opens a full-screen search overlay
///   ("Search conditions" / "Search all conditions"); tapping a
///   result toggles it and closes the overlay. Exact and name-prefix
///   matches appear first, followed by alias and substring matches.
/// - Selection persists through native's ConditionRepository:
///   local `user_conditions` (JSON array string) immediately, and a
///   profile push debounced 1.5s carrying `conditions` as that same
///   JSON string (`SyncManager.pushProfileData`). Server conditions
///   merge in on pull (local order first, server extras appended,
///   case-insensitive dedupe) — mirrored here on entry.
class OnboardingConditionsScreen extends StatefulWidget {
  final VoidCallback onBack;
  final VoidCallback onNavigateNext;
  final VoidCallback onSkip;
  final OnboardingStore? onboardingStore;
  final TabsBackend? backend;

  /// Onboarding reorder (Nov 27, 2026) — pre-account phase: when
  /// true, this step is LOCAL ONLY (Juno ruling 3): no server
  /// merge fetch on mount, no debounced push, no final push.
  /// Default false = today's behavior.
  final bool deferServerSync;

  /// Use explicit draft-save semantics for the post-auth Lab route.
  final bool optionalProfileSetup;

  const OnboardingConditionsScreen({
    super.key,
    required this.onBack,
    required this.onNavigateNext,
    required this.onSkip,
    this.onboardingStore,
    this.backend,
    this.deferServerSync = false,
    this.optionalProfileSetup = false,
  });

  @override
  State<OnboardingConditionsScreen> createState() =>
      _OnboardingConditionsScreenState();
}

class _OnboardingConditionsScreenState
    extends State<OnboardingConditionsScreen> {
  late final OnboardingStore _store;
  late final TabsBackend _backend;
  List<String> _selected = <String>[];
  bool _searching = false;
  String _query = '';
  final _searchInput = TextEditingController();
  final _searchResults = ScrollController(keepScrollOffset: false);
  Timer? _pushDebounce;
  bool _loaded = false;
  bool _saving = false;
  bool _saveError = false;

  List<String> get _filtered {
    if (widget.optionalProfileSetup) {
      return OnboardingConditionCatalog.search(_query);
    }
    return OnboardingConditionCatalog.searchCommon(_query);
  }

  void _updateQuery(String value) {
    if (_query == value) return;
    setState(() => _query = value);
  }

  bool _isSelected(String condition) =>
      _selected.any((s) => s.toLowerCase() == condition.toLowerCase());

  @override
  void initState() {
    super.initState();
    _store = widget.onboardingStore ?? OnboardingStore();
    _backend = widget.backend ?? TabsBackend();
    _load();
  }

  @override
  void dispose() {
    _pushDebounce?.cancel();
    _searchInput.dispose();
    _searchResults.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final local = await _store.getConditions();
      if (!mounted) return;
      setState(() => _selected = List.of(local));
    } catch (_) {}
    if (!mounted) return;
    setState(() => _loaded = true);
    // Pre-account: zero network — no server merge fetch (ruling 3).
    if (widget.deferServerSync || widget.optionalProfileSetup) return;
    // Native pull-merge: server conditions join the local selection
    // (local order preserved, no case-insensitive duplicates).
    try {
      final profile = await _backend.fetchProfile();
      if (!mounted) return;
      final raw = profile?['conditions'];
      if (raw == null) return;
      final serverNames = TabsBackend.decodeProfileList(raw)
          .map((m) => '${m['name'] ?? ''}')
          .where((n) => n.isNotEmpty)
          .toList();
      if (serverNames.isEmpty) return;
      final merged = List<String>.of(_selected);
      for (final name in serverNames) {
        if (!merged.any((s) => s.toLowerCase() == name.toLowerCase())) {
          merged.add(name);
        }
      }
      if (merged.length != _selected.length) {
        setState(() => _selected = merged);
        try {
          await _store.setConditions(merged);
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _toggle(String condition) async {
    if (widget.optionalProfileSetup && (!_loaded || _saving)) return;
    final next = List<String>.of(_selected);
    if (_isSelected(condition)) {
      next.removeWhere((s) => s.toLowerCase() == condition.toLowerCase());
    } else {
      next.add(condition);
    }
    setState(() => _selected = next);
    if (widget.optionalProfileSetup) return;
    try {
      await _store.setConditions(next);
    } catch (_) {}
    _schedulePush();
  }

  /// Native ConditionRepository debounce: 1.5s after the last edit,
  /// one profile push with the full conditions JSON string.
  void _schedulePush() {
    // Pre-account: toggles stay local — no debounced push (ruling 3).
    if (widget.deferServerSync) return;
    _pushDebounce?.cancel();
    _pushDebounce = Timer(const Duration(milliseconds: 1500), () {
      unawaited(_backend
          .postSyncProfile({'conditions': jsonEncode(_selected)}));
    });
  }

  Future<void> _onNext() async {
    if (widget.optionalProfileSetup) {
      if (!_loaded || _saving) return;
      setState(() {
        _saving = true;
        _saveError = false;
      });
      try {
        await _store.setConditions(_selected);
        await _store.setOnboardingConditionsSelection(_selected);
      } catch (_) {
        if (mounted) {
          setState(() {
            _saving = false;
            _saveError = true;
          });
        }
        return;
      }
      if (mounted) widget.onNavigateNext();
      return;
    }
    // Flush any pending debounced push so the server holds the final
    // selection before the flow moves on (native's later syncs push
    // the same field; this only tightens the timing).
    _pushDebounce?.cancel();
    // Pre-account: no final push either (ruling 3).
    if (!widget.deferServerSync) {
      try {
        await _backend
            .postSyncProfile({'conditions': jsonEncode(_selected)});
      } catch (_) {}
    }
    if (!mounted) return;
    widget.onNavigateNext();
  }

  @override
  Widget build(BuildContext context) {
    return BanditOnboardingScaffold(
      backgroundColor: NotelColors.palette.background,
      body: SafeArea(
        child: _searching ? _buildSearch() : _buildMain(),
      ),
    );
  }

  Widget _buildMain() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OnboardingHeader(
              onBack: () { if (!_saving) widget.onBack(); },
              onSkip: widget.optionalProfileSetup ? null : widget.onSkip,
              trailingLabel: widget.optionalProfileSetup ? 'OPTIONAL' : null,
            ),
          ),
          const SizedBox(height: 12),
          // Flow3: pinned progress bar, segment 3 of 6.
          const OnboardingProgressBar(currentSegment: 3),
          const SizedBox(height: 12),
          const Text(
            'Add conditions',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.bold,
              color: NotelColors.primary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            widget.optionalProfileSetup
              ? 'Add diagnosed or suspected conditions if you want. '
                'You can change these later in your Tabs profile.'
              : 'This helps us personalize your experience by suggesting '
            'the most relevant symptoms to track.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: NotelColors.textSecondary,
              height: 20 / 14,
            ),
          ),
          const SizedBox(height: 20),
          Material(
            color: BanditOnboardingStyle.surface(context),
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: widget.optionalProfileSetup && (!_loaded || _saving)
                  ? null
                  : () => setState(() {
                    _query = '';
                    _searchInput.clear();
                    _searching = true;
                  }),
              child: Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Icon(Icons.search, color: NotelColors.primary, size: 20),
                    SizedBox(width: 12),
                    Text(
                      'Search conditions...',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: SingleChildScrollView(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: BanditOnboardingStyle.surface(context),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: BanditOnboardingStyle.border(context)),
                ),
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color:
                                NotelColors.primary.withValues(alpha: 0.2),
                          ),
                          child: const Icon(
                            Icons.medical_services,
                            color: NotelColors.primary,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Your conditions',
                                style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                              Text(
                                'Diagnosed or suspected conditions.',
                                style: TextStyle(
                                  color: NotelColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (_selected.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 240),
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              for (final condition in _selected)
                                Padding(
                                  padding:
                                      const EdgeInsets.only(bottom: 8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: BanditOnboardingStyle.surfaceHigh(context)
                                          .withValues(alpha: 0.4),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            condition,
                                            style: TextStyle(
                                              color: NotelColors.textPrimary,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'Remove $condition',
                                          onPressed: () => _toggle(condition),
                                          iconSize: 18,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 24,
                                            minHeight: 24,
                                          ),
                                          icon: Icon(
                                            Icons.delete,
                                            color: NotelColors.error
                                                .withValues(alpha: 0.8),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (_saveError)
            const Text('Could not save your conditions. Please try again.'),
          if (widget.optionalProfileSetup) ...[
            if (BanditOnboardingStyle.enabled(context))
              OnboardingPrimaryButton(
                label: 'Continue',
                onPressed: _loaded && !_saving ? _onNext : null,
              )
            else
              FilledButton(
                onPressed: _loaded && !_saving ? _onNext : null,
                child: const Text('Continue'),
              ),
            TextButton(
              onPressed: _saving ? null : widget.onSkip,
              child: const Text('Skip for now'),
            ),
          ] else
            OnboardingPrimaryButton(label: 'Next', onPressed: _onNext),
        ],
      ),
    );
  }

  Widget _buildSearch() {
    final results = _filtered;
    final custom = _query.trim();
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              Material(
                color: BanditOnboardingStyle.surfaceHigh(context),
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setState(() => _searching = false),
                  child: SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(
                      Icons.close,
                      color: NotelColors.textPrimary,
                      size: 20,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                'Search conditions',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            autofocus: true,
            controller: _searchInput,
            maxLength: widget.optionalProfileSetup ? 100 : null,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
            ),
            cursorColor: NotelColors.primary,
            decoration: InputDecoration(
              counterText: '',
              hintText: 'Search all conditions',
              hintStyle: TextStyle(color: NotelColors.textSecondary),
              prefixIcon: Icon(
                Icons.search,
                color: NotelColors.textSecondary,
              ),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      onPressed: () {
                        _searchInput.clear();
                        _updateQuery('');
                      },
                      icon: Icon(
                        Icons.close,
                        color: NotelColors.textSecondary,
                      ),
                    ),
              enabledBorder: OutlineInputBorder(
                borderSide: BorderSide(color: NotelColors.textSecondary),
              ),
              focusedBorder: const OutlineInputBorder(
                borderSide: BorderSide(color: NotelColors.primary),
              ),
            ),
            onChanged: _updateQuery,
          ),
          const SizedBox(height: 16),
          if (widget.optionalProfileSetup &&
              custom.isNotEmpty &&
              !_isSelected(custom) &&
              !OnboardingConditionCatalog.isExact(custom))
            TextButton.icon(
              onPressed: () async {
                await _toggle(custom);
                if (mounted) setState(() => _searching = false);
              },
              icon: const Icon(Icons.add),
              label: Text('Add "$custom"'),
            ),
          Expanded(
            child: ListView.separated(
              // Recreate the scrollable when the result order changes. A
              // pre-layout jump alone can be overridden by sliver offset
              // correction on long lists.
              key: ValueKey(_query),
              controller: _searchResults,
              itemCount: results.length,
              separatorBuilder: (_, _) => Divider(
                color: BanditOnboardingStyle.surfaceHigh(context).withValues(alpha: 0.5),
                height: 1,
              ),
              itemBuilder: (context, index) {
                final condition = results[index];
                final selected = _isSelected(condition);
                return InkWell(
                  onTap: () async {
                    await _toggle(condition);
                    if (!mounted) return;
                    setState(() => _searching = false);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 8,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            condition,
                            style: TextStyle(
                              fontSize: 14,
                              color: NotelColors.textPrimary,
                            ),
                          ),
                        ),
                        if (selected)
                          const Icon(
                            Icons.check,
                            color: NotelColors.primary,
                            size: 20,
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (widget.optionalProfileSetup)
            Text('Condition names include information from MedlinePlus.gov.',
                style: TextStyle(
                  fontSize: 11,
                  color: NotelColors.textSecondary,
                )),
        ],
      ),
    );
  }
}
