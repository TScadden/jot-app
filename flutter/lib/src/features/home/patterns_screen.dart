import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/correlation_copy.dart';
import 'package:tabs_lab/src/data/correlation_engine.dart';
import 'package:tabs_lab/src/data/correlation_insight_store.dart';
import 'package:tabs_lab/src/data/correlation_refresh.dart';
import 'package:tabs_lab/src/data/pattern_surface.dart';
import 'package:tabs_lab/src/data/pattern_surface_copy.dart';
import 'package:tabs_lab/src/data/pattern_surface_store.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';

/// Phase 1 item 5 — the Patterns surface (spec §5/§6, Juno's final
/// rulings for item 5).
///
/// HONESTY / ARCHITECTURE RULES (binding, spec §6 + Juno R1/R2/R4):
/// - This screen renders ONLY from stored [InsightRecord]s. A missing
///   or stale cache requests the existing owner-fenced refresher without
///   waiting for analysis or computing on the rendering isolate.
/// - Fixed order: families F1→F5, splits in engine order, groups
///   A-then-B. Nothing is ever sorted by any value (Juno R1).
/// - Side-by-side averages only: no delta, no arrow, no percent,
///   no directional colour anywhere (Juno R2/R4). Both groups
///   always render together.
/// - Every user-visible string comes from correlation_copy.dart
///   (Juno's verbatim set) or from the record's own stored labels;
///   this file hardcodes no outcome copy of its own.
/// - Premium gate (founder Q2 crew assumption): numbers-state
///   cards render only for unlimited users. For everyone else the
///   numbers cards are OMITTED entirely (no averages anywhere in
///   the tree, no teaser/locked copy — no ruled copy exists for
///   that state), while progress and unavailable cards render
///   normally for everyone. The gate is tri-state (H1-05P): an
///   UNKNOWN membership holds the numbers decision in a pending
///   state instead of reading as non-member.
/// - Failure states (H1-08 + Juno's signed follow-up ruling): a
///   failed records read — or a failed membership resolution —
///   renders the Slot 1 error state INSTEAD of the card list;
///   a successful read of zero records is the new-user state
///   and never routes to the error string.
/// - F2 unavailable records collapse to ONE card on this surface
///   (the first in display order stands for the family) and F2
///   progress cards carry their ruled split header — Juno's
///   composition sign-off of Nov 8, 2026. Renderer only: the
///   engine's per-split records are never altered here.
///
/// PATTERNS SURFACE (patterns-surface package, Dec 2026): this screen
/// is the ONE Patterns destination. Outcome tabs — Feeling (default,
/// with the hard-days lead card), Sleep, Spikes, Symptoms — render
/// the cached [PatternSurfaceSnapshot] (cache read only, same
/// never-compute-on-open rule); the fifth tab, Daily Score, is the
/// F1–F5 card list above, unchanged. The Premium gate, the pending
/// state and the Slot 1 error state carry to the outcome tabs.
enum PatternsScreenTab { feeling, sleep, spikes, symptoms, dailyScore }

class PatternsScreen extends StatefulWidget {
  /// Records rendered directly (tests, previews). When null, the
  /// screen loads the cached records through [recordsLoader] or
  /// [insightStore] (default: the correlation insight store).
  final List<InsightRecord>? records;

  /// Injectable cache reader (tests / wiring). Must only READ the
  /// insight cache — never a compute entry point.
  final Future<List<InsightRecord>> Function()? recordsLoader;

  /// Injectable insight store. Duck-typed at the call site so the
  /// surface only depends on a cache read (`readAll`/`load`/
  /// `getAll`), never on any compute API the store may also carry.
  final Object? insightStore;

  /// Premium flag — tri-state (H1-05P). An explicit value wins.
  /// When null, recent verified membership from [QuickLogCache] can
  /// seed the gate only for the authenticated owner. When unknown,
  /// the screen holds the numbers decision in a pending state
  /// (skeleton + Juno's pending label, other cards normal) and
  /// resolves membership itself via [membershipLoader] (default:
  /// the backend's failure-distinguishing fetch). Unknown never
  /// reads as non-member, so a Premium user's numbers are never
  /// silently filtered by a cold cache.
  final bool? isUnlimited;

  /// Injectable membership resolver for the unknown-gate path:
  /// returns the resolved `isUnlimited`, or null when the
  /// resolution itself failed. A timeout counts as failure
  /// (Juno's signed follow-up ruling): failure lands in the
  /// Slot 1 error state, and Try again re-runs both the records
  /// load and this resolution.
  final Future<bool?> Function()? membershipLoader;

  /// Test seam for the real owner-bound membership resolver.
  final TabsBackend? membershipBackend;

  /// Test seam for requesting the existing cache fill and awaiting its receipt.
  final Future<void> Function()? analysisRefresh;

  /// Counting compute callback for the no-compute-on-open test
  /// (spec §8 A7). The screen NEVER invokes it; it exists so a
  /// test can inject a counter and assert zero calls.
  final VoidCallback? computeCallback;

  /// Outcome-tab snapshot rendered directly (tests, previews). When
  /// null, the screen reads it through [surfaceLoader] (default: the
  /// [PatternSurfaceStore] cache's failure-distinguishing read).
  final PatternSurfaceSnapshot? surfaceSnapshot;

  /// Injectable snapshot cache reader. Null result = no snapshot yet
  /// (the legitimate new-user state); a throw = load failed.
  final Future<PatternSurfaceSnapshot?> Function()? surfaceLoader;

  /// The tab the screen opens on (default: Feeling).
  final PatternsScreenTab initialTab;

  const PatternsScreen({
    super.key,
    this.records,
    this.recordsLoader,
    this.insightStore,
    this.isUnlimited,
    this.membershipLoader,
    this.membershipBackend,
    this.analysisRefresh,
    this.computeCallback,
    this.surfaceSnapshot,
    this.surfaceLoader,
    this.initialTab = PatternsScreenTab.feeling,
  });

  @override
  State<PatternsScreen> createState() => _PatternsScreenState();
}

class _PatternsScreenState extends State<PatternsScreen> {
  List<InsightRecord> _records = const [];
  bool _loaded = false;

  /// Records-load failure (H1-08): a thrown/failed read is NOT an
  /// empty store. Kept separate from [_membershipResolveFailed]
  /// so a late records success can never clear a membership
  /// failure (or vice versa); either one puts the surface in the
  /// Slot 1 error state.
  bool _recordsLoadFailed = false;

  /// Membership-resolution failure (Juno's signed follow-up
  /// ruling): also lands in the Slot 1 error state — the same
  /// error string, the same retry, no membership-specific copy.
  bool _membershipResolveFailed = false;
  int _membershipRequest = 0;
  bool _analysisRequested = false;
  bool _analysisInFlight = false;
  final _deadlines = <Timer, VoidCallback>{};
  late final TabsBackend _membershipBackend =
      widget.membershipBackend ?? TabsBackend();

  bool get _loadFailed => _recordsLoadFailed || _membershipResolveFailed;

  /// Outcome-tab snapshot state — independent of the F1–F5 records,
  /// so a failed snapshot read never blanks the Daily Score tab.
  PatternSurfaceSnapshot? _surface;
  bool _surfaceLoaded = false;
  bool _surfaceLoadFailed = false;

  /// Tri-state gate (H1-05P): null means membership is genuinely
  /// unknown — the numbers decision is held, never guessed.
  bool? _isUnlimitedResolved;

  /// The pending state renders only while membership is unknown
  /// AND no failure has landed: the error state and the pending
  /// state never coexist (one state at a time).
  bool get _membershipPending =>
      _isUnlimitedResolved == null && !_loadFailed;

  /// Defined bound on the screen's own membership resolution
  /// (Juno follow-up condition 5): a resolution that has not
  /// answered inside this window counts as failed — no unbounded
  /// pending.
  static const Duration _membershipResolveTimeout = Duration(seconds: 8);
  static const Duration _cacheResolveTimeout = Duration(seconds: 8);
  static const Duration _analysisAgeFloor = Duration(minutes: 30);

  bool get _usesProductionStores => widget.records == null &&
      widget.recordsLoader == null && widget.insightStore == null &&
      widget.surfaceLoader == null && widget.surfaceSnapshot == null &&
      widget.membershipLoader == null && widget.membershipBackend == null &&
      widget.isUnlimited == null;

  void _maybeRefreshAnalysis() {
    if (!_loaded || !_surfaceLoaded || _analysisRequested ||
        _analysisInFlight || _isUnlimitedResolved == null ||
        _loadFailed || _surfaceLoadFailed) {
      return;
    }
    final refresh = widget.analysisRefresh ??
        (_usesProductionStores ? CorrelationRefresher.refreshOnDemand : null);
    if (refresh == null) return;
    final oldestAcceptableMs = DateTime.now().subtract(_analysisAgeFloor)
        .millisecondsSinceEpoch;
    final hasRecentRecords =
        _records.any((r) => r.computedAtMs >= oldestAcceptableMs);
    if (hasRecentRecords && (_surface?.computedAtMs ?? 0) >= oldestAcceptableMs) {
      return;
    }
    _analysisRequested = true;
    _analysisInFlight = true;
    unawaited(_reloadAfterAnalysis(refresh));
  }

  Future<void> _reloadAfterAnalysis(Future<void> Function() refresh) async {
    try {
      await refresh();
      if (!mounted) return;
      // Keep the prior paint on screen while the new owner-fenced records
      // commit. These readers never compute or cross account boundaries.
      await Future.wait([_loadCached(), _loadSurface()]);
    } catch (_) {
      // Preserve visible cached analysis. The user can retry an empty result.
    } finally {
      _analysisInFlight = false;
    }
  }

  Future<T> _within<T>(Future<T> future, Duration bound) {
    final result = Completer<T>();
    void expire() {
      if (!result.isCompleted) {
        result.completeError(TimeoutException('Patterns request timed out', bound));
      }
    }
    final timer = Timer(bound, expire);
    _deadlines[timer] = expire;
    unawaited(future.then<void>((value) {
      if (!result.isCompleted) result.complete(value);
    }, onError: (Object error, StackTrace stack) {
      if (!result.isCompleted) result.completeError(error, stack);
    }));
    return result.future.whenComplete(() {
      timer.cancel();
      _deadlines.remove(timer);
    });
  }

  @override
  void dispose() {
    for (final entry in _deadlines.entries) {
      entry.key.cancel();
      entry.value();
    }
    _deadlines.clear();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Resolve the authenticated owner before ever using a cached tier.
    _isUnlimitedResolved = widget.isUnlimited;
    if (widget.records != null) {
      _records = widget.records!;
      _loaded = true;
    } else {
      unawaited(_loadCached());
    }
    if (widget.surfaceSnapshot != null) {
      _surface = widget.surfaceSnapshot;
      _surfaceLoaded = true;
    } else {
      unawaited(_loadSurface());
    }
    if (_isUnlimitedResolved == null) {
      unawaited(_resolveMembership());
    }
    _maybeRefreshAnalysis();
  }

  /// Snapshot cache read only — never a compute.
  Future<void> _loadSurface() async {
    try {
      final loaded = await _within(
        widget.surfaceLoader != null
            ? widget.surfaceLoader!()
            : PatternSurfaceStore.instance.readOrThrow(reload: true),
        _cacheResolveTimeout,
      );
      if (!mounted) return;
      setState(() {
        _surface = loaded;
        _surfaceLoaded = true;
        _surfaceLoadFailed = false;
      });
      _maybeRefreshAnalysis();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _surfaceLoaded = true;
        _surfaceLoadFailed = true;
      });
    }
  }

  /// Cache read only. Reading the insight store is not a compute:
  /// [PatternsScreen.computeCallback] is never touched here or
  /// anywhere else in this screen.
  ///
  /// A failed read lands in the Slot 1 error state (H1-08); a
  /// successful empty read does not imply zero matching days.
  Future<void> _loadCached() async {
    try {
      final loaded = await _within(
        widget.recordsLoader != null ? widget.recordsLoader!() : _readStoreRecords(),
        _cacheResolveTimeout,
      );
      if (!mounted) return;
      setState(() {
        _records = loaded;
        _loaded = true;
        _recordsLoadFailed = false;
      });
      _maybeRefreshAnalysis();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _recordsLoadFailed = true;
      });
    }
  }

  /// Reads the insight store, distinguishing a genuine failure
  /// from an empty result. The real store goes through its
  /// failure-distinguishing read; duck-typed test stores keep the
  /// readAll/load/getAll chain, but if EVERY read throws, the
  /// failure propagates instead of reading as empty.
  Future<List<InsightRecord>> _readStoreRecords() async {
    final dynamic store =
        widget.insightStore ?? CorrelationInsightStore.instance;
    if (store is CorrelationInsightStore) {
      final map = await store.readAllOrThrow(reload: true);
      return map.values.toList();
    }
    dynamic result;
    var ok = false;
    Object? failure;
    try {
      result = await store.readAll();
      ok = true;
    } catch (e) {
      failure = e;
      try {
        result = await store.load();
        ok = true;
      } catch (e) {
        failure = e;
        try {
          result = await store.getAll();
          ok = true;
        } catch (e) {
          failure = e;
        }
      }
    }
    if (!ok) {
      throw failure ?? StateError('insight store read failed');
    }
    if (result is List) {
      return result.whereType<InsightRecord>().toList();
    }
    if (result is Map) {
      return result.values.whereType<InsightRecord>().toList();
    }
    return const [];
  }

  /// The screen's own membership resolution for the unknown-gate
  /// path. Success resolves the gate in a single state update
  /// (the pending label disappears in that same update). Failure
  /// — a null result, a throw, or the resolve timeout — lands in
  /// the Slot 1 error state (Juno's signed follow-up ruling).
  Future<void> _resolveMembership() async {
    final request = ++_membershipRequest;
    bool? result;
    try {
      result = await _within(_loadMembershipOrNull(request), _membershipResolveTimeout);
    } on TimeoutException {
      result = null;
    }
    if (!mounted || request != _membershipRequest) return;
    setState(() {
      // Failed revalidation may not turn an authenticated known tier into
      // a guessed Free tier. An unresolved gate gets the existing Retry.
      if (result != null) _isUnlimitedResolved = result;
      _membershipResolveFailed = _isUnlimitedResolved == null;
    });
    _maybeRefreshAnalysis();
  }

  /// Loads membership through a future that can never complete
  /// with an error: any throw from the loader — synchronous, via
  /// a returned error future, or from an async loader body (the
  /// production shape: [_fetchMembershipFromBackend] is async) —
  /// becomes a null result here, inside this wrapper.
  ///
  /// This interposition matters: an async loader that throws
  /// before its first await returns an ALREADY error-completed
  /// future, and handing that future straight to
  /// [Future.timeout] let the error escape the try/catch in
  /// [_resolveMembership] as an uncaught async error (D-T02 pin
  /// (8b)) — the Slot 1 failure state was never reached. Awaiting
  /// the loader inside this async wrapper attaches its error
  /// handler at the moment the loader is invoked and converts
  /// the error to null before the timeout race ever sees a
  /// future, so the timeout only ever races a value/null
  /// completion (or the never-completing case it bounds).
  Future<bool?> _loadMembershipOrNull(int request) async {
    try {
      return await (widget.membershipLoader != null
          ? widget.membershipLoader!()
          : _fetchMembershipFromBackend(request));
    } catch (_) {
      return null;
    }
  }

  Future<bool?> _fetchMembershipFromBackend(int request) async {
    final backend = _membershipBackend;
    final session = await backend.captureCoachActionSession();
    if (session == null || !mounted || request != _membershipRequest) {
      return null;
    }
    // A recent completed membership check for this exact account can
    // paint while the slower, shared sync pull revalidates it.
    final cached = QuickLogCache.instance.verifiedMembershipFor(session.owner);
    if (cached != null && !_membershipResolveFailed) {
      setState(() => _isUnlimitedResolved = cached);
      _maybeRefreshAnalysis();
    }
    final membership = await TabsBackend.forSession(
      session.generation, backend.fetchMembershipOrNull,
    );
    final current = await backend.captureCoachActionSession();
    if (current != session) {
      if (mounted && request == _membershipRequest) {
        setState(() => _isUnlimitedResolved = null);
      }
      return null;
    }
    return membership?.isUnlimited;
  }

  /// Slot 1 retry: re-runs BOTH the records load and (while the
  /// gate is still unresolved) the membership resolution. The
  /// pending state may reappear for the fresh in-flight check;
  /// if either side fails again, the surface returns to the same
  /// Slot 1 error state.
  void _retry() {
    if (!_analysisInFlight) _analysisRequested = false;
    setState(() {
      _recordsLoadFailed = false;
      _membershipResolveFailed = false;
      if (widget.records == null) _loaded = false;
      _surfaceLoadFailed = false;
      if (widget.surfaceSnapshot == null) _surfaceLoaded = false;
    });
    if (widget.records == null) unawaited(_loadCached());
    if (widget.surfaceSnapshot == null) unawaited(_loadSurface());
    if (_isUnlimitedResolved == null) unawaited(_resolveMembership());
    _maybeRefreshAnalysis();
  }

  @override
  Widget build(BuildContext context) {
    // Missing analysis records are not observed zero-day counts. Only
    // real cached analysis rows can show the count of matching days.
    final display = orderedRecords(_loaded ? _records : const <InsightRecord>[]);
    // Numbers cards render only for a KNOWN unlimited gate:
    // known non-members omit them (as before), and while the
    // gate is unknown the decision is held (pending state) —
    // numbers are never presented as final on an unknown gate.
    final visible = collapseF2UnavailableRecords([
      for (final record in display)
        if (_isUnlimitedResolved == true ||
            record.state != InsightState.numbers)
          record,
    ]);
    return DefaultTabController(
      length: PatternsScreenTab.values.length,
      initialIndex: widget.initialTab.index,
      child: Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        title: Text(
          correlationTitle,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w900,
            color: NotelColors.textPrimary,
          ),
        ),
        bottom: TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorColor: NotelColors.primary,
          labelColor: NotelColors.textPrimary,
          unselectedLabelColor: NotelColors.textSecondary,
          dividerColor: NotelColors.legacyDarkDivider,
          labelStyle: const TextStyle(fontWeight: FontWeight.w700),
          tabs: [
            for (final o in PatternOutcome.values)
              Tab(text: patternTabLabel(o)),
            const Tab(text: patternTabDailyScore),
          ],
        ),
      ),
      // Ship marker `patterns_surface_v1`: keys the tab host built on
      // every open (ACCEPTANCE — anchored to executed code).
      body: TabBarView(
        key: const ValueKey(patternSurfaceSchema),
        children: [
          for (final o in PatternOutcome.values) _outcomeTab(o),
          ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            correlationIntro,
            style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
          ),
          const SizedBox(height: 12),
          if (_loadFailed) ...[
            // Slot 1 (Juno S1 + signed follow-up ruling): the
            // error state REPLACES the card list entirely — no
            // placeholder, progress, unavailable, or numbers
            // cards, no skeleton, and no pending label alongside
            // it. One state at a time.
            Text(
              correlationLoadError,
              style: TextStyle(
                fontSize: 14,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _retry,
                child: const Text(correlationLoadRetryLabel),
              ),
            ),
          ] else ...[
            if (_membershipPending) ...[
              // H1-05P pending state (Juno S4): skeleton + the
              // pending label exactly once, only while membership
              // is genuinely unknown. Progress and unavailable
              // cards render normally below; numbers are held.
              const SkeletonGroup(
                child: SkeletonBox(height: 96, radius: 18),
              ),
              const SizedBox(height: 12),
              Text(
                correlationMembershipPendingLabel,
                style: TextStyle(
                  fontSize: 12,
                  color: NotelColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (!_loaded && !_membershipPending)
              const SkeletonGroup(child: SkeletonBox(height: 96, radius: 18)),
            if (visible.any((r) => r.state == InsightState.progress)) ...[
              const _ComparisonRequirements(),
              const SizedBox(height: 12),
            ],
            for (var i = 0; i < visible.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              _InsightCard(record: visible[i]),
            ],
            if (_loaded && _records.isEmpty && !_membershipPending) ...[
              const _PatternNoteCard(text: correlationNoSavedAnalysis),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _retry,
                  child: const Text(correlationLoadRetryLabel),
                ),
              ),
              const SizedBox(height: 12),
              const Center(
                child: CoachMascotFigure(
                  key: ValueKey('patterns_empty_bandit'),
                  height: 96,
                ),
              ),
            ],
          ],
          const SizedBox(height: 10),
          Text(
            correlationSurfaceDisclaimer,
            style: TextStyle(fontSize: 11, color: NotelColors.textSecondary),
          ),
          const SizedBox(height: 94),
        ],
      ),
        ],
      ),
    ),
    );
  }

  // ── Outcome tabs (patterns-surface package) ─────────────────────

  Widget _outcomeTab(PatternOutcome outcome) {
    final surface = _surface;
    return ListView(
      key: ValueKey('patterns_tab_${outcome.name}'),
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          '$patternOutcomeIntro $correlationCaption',
          style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
        ),
        const SizedBox(height: 12),
        Text(
          correlationSurfaceDisclaimer,
          style: TextStyle(fontSize: 11, color: NotelColors.textSecondary),
        ),
        const SizedBox(height: 16),
        if (_surfaceLoadFailed || _membershipResolveFailed) ...[
          // Slot 1: one state at a time — the error replaces the tab.
          Text(
            correlationLoadError,
            style: TextStyle(fontSize: 14, color: NotelColors.textPrimary),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _retry,
              child: const Text(correlationLoadRetryLabel),
            ),
          ),
        ] else if (_isUnlimitedResolved == null) ...[
          // Unknown membership is ALWAYS pending here — never the lock
          // note — even when the F1–F5 records read failed (that
          // failure belongs to the Daily Score tab, not this one).
          const SkeletonGroup(child: SkeletonBox(height: 96, radius: 18)),
          const SizedBox(height: 12),
          Text(
            correlationMembershipPendingLabel,
            style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
          ),
        ] else if (_isUnlimitedResolved != true) ...[
          // Premium gate (the membership tile's posture): no numbers,
          // and never an empty state that would claim "no data".
          _PatternNoteCard(
            key: const ValueKey('patterns_premium_locked'),
            text: patternPremiumLocked,
          ),
        ] else if (!_surfaceLoaded) ...[
          const SkeletonGroup(child: SkeletonBox(height: 96, radius: 18)),
        ] else if (surface == null) ...[
          _PatternNoteCard(
            key: const ValueKey('patterns_no_snapshot'),
            text: patternNoSnapshotYet,
          ),
        ] else ...[
          if (outcome == PatternOutcome.feeling) ...[
            _HardDaysCard(card: surface.hardDays),
            const SizedBox(height: 16),
          ],
          if (surface.rowsFor(outcome).isEmpty)
            _PatternNoteCard(
              key: ValueKey('patterns_tab_empty_${outcome.name}'),
              text: patternTabEmpty,
            )
          else
            for (final row in surface.rowsFor(outcome)) ...[
              _PatternRowCard(outcome: outcome, row: row),
              const SizedBox(height: 12),
            ],
          const SizedBox(height: 4),
          Text(
            correlationWindowLine(surface.throughDate),
            style: TextStyle(fontSize: 11, color: NotelColors.textSecondary),
          ),
        ],
        const SizedBox(height: 94),
      ],
    );
  }
}

BoxDecoration _patternCardDecoration() => BoxDecoration(
  color: NotelColors.surface,
  borderRadius: BorderRadius.circular(18),
  border: Border.all(color: NotelColors.legacyDarkDivider),
);

class _PatternNoteCard extends StatelessWidget {
  final String text;

  const _PatternNoteCard({super.key, required this.text});

  @override
  Widget build(BuildContext context) => Container(
    decoration: _patternCardDecoration(),
    padding: const EdgeInsets.all(16),
    child: Text(
      text,
      style: TextStyle(fontSize: 14, color: NotelColors.textPrimary),
    ),
  );
}

/// One factor row: the comparison sentence plus its day counts —
/// both always render together (honesty furniture).
class _PatternRowCard extends StatelessWidget {
  final PatternOutcome outcome;
  final PatternRow row;

  const _PatternRowCard({required this.outcome, required this.row});

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('patterns_row_${outcome.name}_${row.factorId}'),
    decoration: _patternCardDecoration(),
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          patternRowSentence(outcome, row),
          style: TextStyle(fontSize: 14, color: NotelColors.textPrimary),
        ),
        const SizedBox(height: 8),
        Text(
          patternRowDaysLine(row),
          style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
        ),
      ],
    ),
  );
}

/// Lead card: "What showed up more often on your hard days".
class _HardDaysCard extends StatelessWidget {
  final HardDaysCard card;

  const _HardDaysCard({required this.card});

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('patterns_hard_days_card'),
    decoration: _patternCardDecoration(),
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          patternHardDaysTitle,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        if (!card.meetsFloor)
          Text(
            patternHardDaysBelowFloor(card.hardDays, card.otherDays),
            style: TextStyle(fontSize: 14, color: NotelColors.textPrimary),
          )
        else ...[
          Text(
            patternHardDaysSubtitle(
              card.hardDays,
              card.hardDays + card.otherDays,
            ),
            style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
          ),
          const SizedBox(height: 12),
          if (card.factors.isEmpty)
            Text(
              patternHardDaysNoneShared,
              style: TextStyle(fontSize: 14, color: NotelColors.textPrimary),
            )
          else ...[
            // Juno S1/C12: the ranking basis, cap and per-line day
            // basis, once, above the listed factors.
            Text(
              patternHardDaysListNote,
              style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
            ),
            const SizedBox(height: 12),
            for (final f in card.factors) ...[
              Text(
                patternHardDayFactorLine(f),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                patternHardDayOtherLine(f),
                style: TextStyle(
                  fontSize: 12,
                  color: NotelColors.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
        ],
      ],
    ),
  );
}

/// Compact sleep-duration format (founder's standing house rule:
/// sleep durations render compactly everywhere): always both
/// parts, e.g. 352 minutes -> `5h52m`, 300 -> `5h0m`.
String _compactSleepMinutes(double minutes) {
  final total = minutes.round();
  return '${total ~/ 60}h${total % 60}m';
}

/// Fixed display order (Juno R1): F1→F5, splits in engine order,
/// F5 anchors in their stored order. The sort is stable (original
/// index is the final tiebreaker) and never value-dependent.
List<InsightRecord> orderedRecords(List<InsightRecord> records) {
  const familyOrder = {'F1': 0, 'F2': 1, 'F3': 2, 'F4': 3, 'F5': 4};
  const f2SplitOrder = {
    'fluid-score': 0,
    'sodium-score': 1,
    'fluid-flare': 2,
    'sodium-flare': 3,
    'fluid-migraine': 4,
    'sodium-migraine': 5,
  };
  int splitRank(InsightRecord r) {
    if (r.familyId == 'F1') {
      // F1a (short nights) before F1b (below Sleep Need).
      return (r.splitId == 'F1b' || r.splitId.contains('need')) ? 1 : 0;
    }
    if (r.familyId == 'F2') return f2SplitOrder[r.splitId] ?? 99;
    return 0;
  }

  final indexed = records.asMap().entries.toList();
  indexed.sort((a, b) {
    final fa = familyOrder[a.value.familyId] ?? 99;
    final fb = familyOrder[b.value.familyId] ?? 99;
    if (fa != fb) return fa.compareTo(fb);
    final sa = splitRank(a.value);
    final sb = splitRank(b.value);
    if (sa != sb) return sa.compareTo(sb);
    return a.key.compareTo(b.key);
  });
  return [for (final e in indexed) e.value];
}

/// F2 unavailable collapse (Juno, Nov 8, 2026 — composition
/// sign-off (b) points 1–3): the engine emits one unavailable
/// record per F2 split (six), all carrying the single family-level
/// fact that no intake is logged yet. The surface renders that
/// fact ONCE: the first F2 unavailable record in display order
/// stands for the whole family at the family's fixed position,
/// and the rest are not rendered. Renderer only — the engine,
/// the store, and the per-split records are untouched, and only
/// the unavailable state collapses: progress and numbers F2 cards
/// stay per-split.
List<InsightRecord> collapseF2UnavailableRecords(
  List<InsightRecord> records,
) {
  var f2UnavailableSeen = false;
  final out = <InsightRecord>[];
  for (final record in records) {
    if (record.familyId == 'F2' &&
        record.state == InsightState.unavailable) {
      if (f2UnavailableSeen) continue;
      f2UnavailableSeen = true;
    }
    out.add(record);
  }
  return out;
}

Color _progressAccent() =>
    Color.lerp(NotelColors.textPrimary, NotelColors.primary, 0.47)!;

class _ComparisonRequirements extends StatelessWidget {
  const _ComparisonRequirements();

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('pattern_comparison_requirements'),
    decoration: BoxDecoration(
      color: Color.alphaBlend(
          NotelColors.primary.withValues(alpha: 0.10), NotelColors.surface),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
          color: NotelColors.primary.withValues(alpha: 0.35)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(correlationProgressRequirements,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary)),
        const SizedBox(height: 3),
        Text(correlationRequirementsDetail(
            correlationMinPerGroup, correlationMinTotal),
            style: TextStyle(fontSize: 13, color: _progressAccent())),
      ],
    ),
  );
}

class _ProgressPill extends StatelessWidget {
  const _ProgressPill({required this.label, this.neutral = false});
  final String label;
  final bool neutral;

  @override
  Widget build(BuildContext context) {
    final ink = neutral ? NotelColors.textSecondary : _progressAccent();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: (neutral ? NotelColors.textSecondary : NotelColors.primary)
            .withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        child: Text(label, style: TextStyle(
            fontSize: 11, fontWeight: FontWeight.w700, color: ink)),
      ),
    );
  }
}

class _GroupCount extends StatelessWidget {
  const _GroupCount({required this.group});
  final InsightGroup group;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '${group.n} ${group.label}',
    excludeSemantics: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${group.n}', style: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 23, height: 1.12, fontWeight: FontWeight.w800,
            color: NotelColors.textPrimary)),
        const SizedBox(height: 3),
        Text(correlationCompactGroupLabel(group.label), style: TextStyle(
            fontSize: 12, color: NotelColors.textSecondary)),
      ],
    ),
  );
}

class _InsightCard extends StatefulWidget {
  final InsightRecord record;
  const _InsightCard({required this.record});

  @override
  State<_InsightCard> createState() => _InsightCardState();
}

class _InsightCardState extends State<_InsightCard> {
  bool _expanded = false;

  InsightRecord get _record => widget.record;

  bool get _isF5 => _record.familyId == 'F5';
  bool get _isF2 => _record.familyId == 'F2';
  bool get _isIncidence =>
      _record.incidence != null &&
      (_record.splitId.contains('flare') ||
          _record.splitId.contains('migraine'));

  String? get _splitHeader {
    if (!_isF2) return null;
    if (_record.splitId.startsWith('fluid')) return correlationFluidHeader;
    if (_record.splitId.startsWith('sodium')) return correlationSodiumHeader;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NotelColors.legacyDarkDivider),
      ),
      padding: EdgeInsets.all(_record.state == InsightState.numbers ? 16 : 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _children(),
      ),
    );
  }

  List<Widget> _children() {
    switch (_record.state) {
      case InsightState.numbers:
        return _numbersChildren();
      case InsightState.progress:
        return _progressChildren();
      case InsightState.unavailable:
        return _unavailableChildren();
    }
  }

  Widget _headerText(String text) => Text(
    text,
    style: TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.bold,
      color: NotelColors.textPrimary,
    ),
  );

  Widget _bodyText(String text) => Text(
    text,
    style: TextStyle(fontSize: 14, color: NotelColors.textPrimary),
  );

  Widget _captionText(String text) => Text(
    text,
    style: TextStyle(fontSize: 12, color: NotelColors.textSecondary),
  );

  /// S8 — F1–F4 cards only, and only when the record carries a
  /// through date (a stale record keeps its ORIGINAL date — the
  /// surface never substitutes today).
  Widget? _s8Line() {
    if (_isF5 || _record.throughDate.isEmpty) return null;
    return _captionText(correlationWindowLine(_record.throughDate));
  }

  List<Widget> _numbersChildren() {
    if (_isF5) return _f5NumbersChildren();
    final out = <Widget>[];
    final splitHeader = _splitHeader;
    if (splitHeader != null) {
      out.add(_headerText(splitHeader));
      out.add(const SizedBox(height: 8));
    } else if (_record.headerLabel != null) {
      out.add(_headerText(_record.headerLabel!));
      out.add(const SizedBox(height: 8));
    }
    // Lag line for the lagged score families (F1, F2 score splits).
    if (_record.familyId == 'F1' || (_isF2 && !_isIncidence)) {
      out.add(_captionText(correlationLagHeader));
      out.add(const SizedBox(height: 8));
    }
    if (_isIncidence) {
      final inc = _record.incidence!;
      out.add(
        _bodyText(
          _record.splitId.contains('migraine')
              ? correlationMigraineIncidenceSentence(
                  x: inc.x,
                  n: inc.n,
                  y: inc.y,
                  m: inc.m,
                )
              : correlationFlareIncidenceSentence(
                  x: inc.x,
                  n: inc.n,
                  y: inc.y,
                  m: inc.m,
                ),
        ),
      );
    } else {
      final a = _record.groups[0];
      final b = _record.groups[1];
      out.add(
        _bodyText(
          correlationComparisonSentence(
            groupALabel: a.label,
            groupAN: a.n,
            groupAMean: a.mean!,
            groupAMedian: a.median,
            groupBLabel: b.label,
            groupBN: b.n,
            groupBMean: b.mean!,
            groupBMedian: b.median,
          ),
        ),
      );
      // F3 co-occurrence (S5): only when the record carries a
      // co-occurrence computed from the same days. The copy
      // formatter takes pre-formatted strings, so the record's
      // sleep-minute values are formatted compactly here.
      final co = _record.coOccurrence;
      if (_record.familyId == 'F3' && co != null) {
        out.add(const SizedBox(height: 8));
        out.add(
          _bodyText(
            correlationCoOccurrenceSentence(
              groupADays: co.groupADays,
              confounderLabel: co.confounderLabel,
              valueA: _compactSleepMinutes(co.valueA),
              groupBDays: co.groupBDays,
              valueB: _compactSleepMinutes(co.valueB),
            ),
          ),
        );
      }
    }
    final s8 = _s8Line();
    if (s8 != null) {
      out.add(const SizedBox(height: 8));
      out.add(s8);
    }
    // No per-card S3 caption (Juno, Nov 29, 2026): the caution
    // prints once per screen, in the intro.
    if (!_isIncidence) {
      out.add(const SizedBox(height: 8));
      out.add(_detailExpansion());
    }
    return out;
  }

  List<Widget> _f5NumbersChildren() {
    final header = _record.headerLabel ?? _record.subjectName;
    final before = _record.groups[0];
    final after = _record.groups[1];
    return [
      if (header != null) ...[_headerText(header), const SizedBox(height: 8)],
      _bodyText(medWindowBeforeLabel),
      _bodyText(medWindowValue(before.mean!, before.n)),
      // Juno S9 (micro-ruling): a neighboring same-med change
      // shortened this window — the note is mandatory wherever
      // its average renders, once per truncated window.
      if (_record.beforeTruncatedSpan != null) ...[
        const SizedBox(height: 8),
        _captionText(
          f5TruncationNote(
            window: 'before',
            spanDays: _record.beforeTruncatedSpan!,
            name: _record.subjectName ?? '',
          ),
        ),
      ],
      const SizedBox(height: 8),
      _bodyText(medWindowAfterLabel),
      _bodyText(medWindowValue(after.mean!, after.n)),
      if (_record.afterTruncatedSpan != null) ...[
        const SizedBox(height: 8),
        _captionText(
          f5TruncationNote(
            window: 'after',
            spanDays: _record.afterTruncatedSpan!,
            name: _record.subjectName ?? '',
          ),
        ),
      ],
      const SizedBox(height: 8),
      _captionText(medWindowRuleNote),
      // No per-card S3 caption (Juno, Nov 29, 2026) and no S8 on
      // F5: the family is event-anchored, not windowed.
    ];
  }

  /// Detail expansion: median lines per group (S2 discipline).
  /// The toggle is icon-only so every TEXT string on this surface
  /// stays inside Juno's ruled set or the record's own stored
  /// labels.
  Widget _detailExpansion() {
    // Component outcomes (scoreSleep/scoreHrv/scoreRestingHr) are
    // NOT rendered on this surface: Juno's ruled set has no
    // component label, so rendering them through the S2 sentence
    // would mislabel component averages as Daily Score averages.
    // Rendering is held pending a Juno-ruled component label; the
    // engine records keep carrying componentOutcomes untouched.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: IconButton(
            icon: Icon(
              _expanded ? Icons.expand_less : Icons.expand_more,
              color: NotelColors.textSecondary,
            ),
            onPressed: () => setState(() => _expanded = !_expanded),
          ),
        ),
        if (_expanded) ...[
          for (final group in _record.groups)
            if (group.median != null)
              _bodyText(correlationMedianLine(group.median!)),
        ],
      ],
    );
  }

  // At large font sizes or on narrow screens the label stacks instead
  // of reducing type size, truncating the title or overflowing the card.
  Widget _cardHeading(String title, String status, {bool neutral = false}) =>
      LayoutBuilder(builder: (context, constraints) {
        final pill = _ProgressPill(label: status, neutral: neutral);
        if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(238)) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [_headerText(title), const SizedBox(height: 6), pill]);
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Expanded(child: _headerText(title)),
            const SizedBox(width: 8), pill],
        );
      });

  Widget _groupCounts(List<InsightGroup> groups) =>
      LayoutBuilder(builder: (context, constraints) {
        if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(215)) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _GroupCount(group: groups[0]),
              const SizedBox(height: 9),
              _GroupCount(group: groups[1]),
            ]);
        }
        return IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: _GroupCount(group: groups[0])),
            VerticalDivider(width: 20, thickness: 1, color: NotelColors.legacyDarkDivider),
            Expanded(child: _GroupCount(group: groups[1])),
          ]),
        );
      });

  List<Widget> _progressChildren() {
    final groups = _record.groups;
    final title = _splitHeader ?? _record.headerLabel ??
        correlationProgressTitle(_record.familyId, _record.splitId);
    // Only engine-supplied count pairs render. Malformed/missing groups
    // are unavailable, not a fabricated zero.
    if (groups.length != 2 || groups.any((g) => g.n < 0)) {
      return [
        _cardHeading(title, correlationNoDataBadge, neutral: true),
        const SizedBox(height: 5),
        _captionText(correlationNoSavedAnalysis),
      ];
    }
    final total = groups[0].n + groups[1].n;
    final progress = (total / correlationMinTotal).clamp(0.0, 1.0).toDouble();
    final count = correlationDayCount(total, correlationMinTotal);
    return [
      _cardHeading(title, correlationCollectingData),
      const SizedBox(height: 8),
      _groupCounts(_isF5 ? [
        InsightGroup(label: f5GroupALabel, n: groups[0].n),
        InsightGroup(label: f5GroupBLabel, n: groups[1].n),
      ] : groups),
      Divider(height: 15, color: NotelColors.legacyDarkDivider),
      SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8, runSpacing: 4,
          children: [
            Text(count, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                color: _progressAccent())),
            if (groups.any((group) => group.n < correlationMinPerGroup))
              _captionText(correlationGroupMinimumNotMet),
          ],
        ),
      ),
      const SizedBox(height: 6),
      // The text above already announces the exact day count; the bar
      // is a visual aid, not a second or percentage-based progress claim.
      ExcludeSemantics(child: LinearProgressIndicator(
        key: ValueKey('patterns_progress_${_record.familyId}_${_record.splitId}'),
        value: progress, minHeight: 5,
        borderRadius: BorderRadius.circular(6),
        color: NotelColors.primary,
        backgroundColor: NotelColors.primary.withValues(alpha: 0.17),
      )),
      if (_s8Line() case final line?) ...[
        const SizedBox(height: 5),
        line,
      ],
    ];
  }

  List<Widget> _unavailableChildren() {
    final title = _record.headerLabel ??
        correlationProgressTitle(_record.familyId, _record.splitId);
    return [
      _cardHeading(title, correlationNoDataBadge, neutral: true),
      const SizedBox(height: 5),
      _captionText(_isF5 ? correlationUnavailableF5Compact : correlationUnavailableF2Compact),
    ];
  }
}
