import 'dart:async';

import 'package:flutter/foundation.dart';

import 'migraine_attack_store.dart';
import 'migraine_notification.dart';
import 'migraine_pressure.dart';
import 'migraine_trends.dart';
import 'quick_log_models.dart';
import 'tabs_backend.dart';
import 'uuid_v4.dart';
import 'today_summary.dart' show resolveSummaryCategoryId;

/// The Trends-write surface the controller needs. Abstract so tests
/// record entries without a backend; production is
/// [BackendMigraineTrendsGateway].
abstract class MigraineTrendsGateway {
  /// Posts (upserts) one entry via `POST /api/sync/entries`.
  Future<bool> postEntry(QuickLogEntry entry);

  /// Category id for the attack's entry (migraine log trio fix 3 —
  /// founder direction Oct 27, 2026; Juno receipt
  /// 2026-10-27-migraine-log-trio-juno.md §D): the founder's own
  /// "Migraine Symptoms & Triggers" category when it exists on his
  /// account, otherwise Symptoms resolved by name, final fallback
  /// id 1.
  Future<String> resolveMigraineCategoryId();

  /// Whether the Trends entry [entryId] still exists server-side
  /// (migraine log trio fix 1 — Juno §A condition 5: the Today
  /// Summary completion line must not outlive its entry). Null =
  /// unknown (the pull failed); only a definite false may clear a
  /// rendered line.
  Future<bool?> entryExists(String entryId);

  /// A fresh entry id for a NEW entry. GAP-18: a client-generated
  /// random v4 UUID (never maxId+1, never time-derived). Called
  /// ONCE per attack, at first end; the id is then persisted on
  /// the attack record and reused for the form-save update, so
  /// the entry lands exactly once.
  Future<String> generateEntryId();
}

/// Production gateway over [TabsBackend].
class BackendMigraineTrendsGateway implements MigraineTrendsGateway {
  final TabsBackend backend;
  BackendMigraineTrendsGateway(this.backend);

  @override
  Future<bool> postEntry(QuickLogEntry entry) async {
    try {
      final ok = await backend.postLogEntries([entry]);
      if (ok) backend.invalidateSyncPull();
      return ok;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> resolveMigraineCategoryId() async {
    try {
      final categories = await backend.fetchLogCategories();
      // Fix 3 chain: founder category by name first, then Symptoms
      // by name, then id 1 (the 100102 §E default, preserved
      // exactly where the founder category is absent).
      return categoryIdByName(categories, 'Migraine Symptoms & Triggers') ??
          resolveSummaryCategoryId(categories,
              name: 'Symptoms', fallbackId: 1) ??
          '1';
    } catch (_) {
      return '1';
    }
  }

  @override
  Future<bool?> entryExists(String entryId) async {
    try {
      final pull = await backend.fetchSyncPull();
      if (pull == null) return null;
      final raw = pull['entries'];
      if (raw is! List) return null;
      for (final e in raw) {
        // GAP-18: pull ids arrive as ints (legacy) or strings
        // (UUID) — compare in the canonical string form.
        if (e is Map && idStringFromJson(e['id']) == entryId) return true;
      }
      return false;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> generateEntryId() async {
    // GAP-18: a random v4 UUID needs no pull and no shared
    // state, so the old failure modes are gone by construction:
    // maxId+1 allocated from a stale/failed pull could collide
    // with another device's entry, and the offline fallback was
    // a timestamp-derived id — exactly the time-derived shape
    // Juno's GAP-18 condition forbids.
    return generateUuidV4();
  }
}

/// Name-only category lookup with [resolveSummaryCategoryId]'s
/// matching semantics (trimmed, case-insensitive) but NO id
/// fallback — fix 3's chain applies its own ordered fallbacks, and
/// the founder-category step must not silently land on an id when
/// the name is absent.
String? categoryIdByName(List<QuickLogCategory> categories, String name) {
  final target = name.trim().toLowerCase();
  for (final c in categories) {
    if (c.name.trim().toLowerCase() == target) return c.id;
  }
  return null;
}

/// Identifies one frozen attack under one owner generation.
typedef GuidedMigraineDraftScope = ({int attackId, int ownerRevision});

/// Unsaved finish form inputs held in memory, not in the attack record.
typedef GuidedMigraineFinishDraft = ({
  int? reliefScore,
  Set<String> selectedMedications,
  bool none,
  bool includeOther,
  String otherText,
});

/// The one shared app-level controller for the migraine attack
/// timer (founder spec, Oct 26, 2026). Created with the app wiring
/// in `main.dart` and passed to Home / Today Summary, so the card,
/// the collapsed header, and the notification tap handler all share
/// this one state.
///
/// Owns: start, mid-attack updates, both end paths, notification
/// sync, and the one-shot pending-details-form signal.
///
/// Degradation rules (Juno §F): notification denial/failure never
/// blocks start/timer/end and never prompts from here; every Trends
/// write failure sets the attack's pending flag and retries on app
/// start and on form save; the end itself is persisted FIRST, so no
/// failure downstream can un-end an attack.
class MigraineController extends ChangeNotifier {
  factory MigraineController({
    required MigraineAttackStore store,
    required MigraineNotifier notifier,
    required MigraineTrendsGateway gateway,
    Future<({double lat, double lon})?> Function()? storedCoordinates,
    Future<double> Function(double lat, double lon)? pressureFetcher,
    DateTime Function()? clock,
  }) =>
      MigraineController._(
        store,
        notifier,
        gateway,
        storedCoordinates,
        pressureFetcher ??
            ((lat, lon) => fetchPressureHpa(lat: lat, lon: lon)),
        clock ?? DateTime.now,
      );

  MigraineController._(
    this._store,
    this._notifier,
    this._gateway,
    this._storedCoordinates,
    this._pressureFetcher,
    this._clock,
  );

  /// Production wiring. The notifier's tap handler late-binds to
  /// this controller, mirroring how `main.dart` arms the Daily
  /// Score notifier.
  ///
  /// Pressure (Juno §G(3)): [storedCoordinates] defaults to null —
  /// production currently persists NO coordinates from the weather
  /// feature (its location cache is in-memory only), so pressure is
  /// simply not captured (0.0) and no location is ever requested at
  /// attack start. When a stored-coordinates source exists, pass it
  /// and the pressure attach runs best-effort through
  /// [fetchPressureHpa].
  factory MigraineController.production({
    TabsBackend? backend,
    MigraineAttackStore? store,
    Future<({double lat, double lon})?> Function()? storedCoordinates,
  }) {
    late MigraineController controller;
    final notifier = LocalMigraineNotifier(
      onTap: () => controller.handleNotificationTap(),
    );
    controller = MigraineController(
      store: store ?? MigraineAttackStore(),
      notifier: notifier,
      gateway: BackendMigraineTrendsGateway(backend ?? TabsBackend()),
      storedCoordinates: storedCoordinates,
    );
    return controller;
  }

  final MigraineAttackStore _store;
  final MigraineNotifier _notifier;
  final MigraineTrendsGateway _gateway;
  final Future<({double lat, double lon})?> Function()? _storedCoordinates;
  final Future<double> Function(double lat, double lon) _pressureFetcher;
  final DateTime Function() _clock;

  MigraineAttack? _active;

  /// C-10: the newest whole-state attack snapshot whose store save
  /// has not landed yet (every attempt failed). Saves carry the
  /// FULL attack state, so a later save of the same attack
  /// supersedes an older pending snapshot, and retrying the pending
  /// snapshot converges disk to the controller's truth. Retried by
  /// [_persistAttack] itself (one immediate retry per save), at
  /// [initialize] / [onAppResumed], and at [retryPendingTrends] —
  /// so a save failure, including the end-of-attack save carrying
  /// `trendsEntryPending`, is never silently indistinguishable
  /// from success: it stays pending here and is driven to disk by
  /// the next retry point instead of being lost on restart.
  MigraineAttack? _pendingSave;

  /// Whether a whole-state save is still waiting to land on disk
  /// (C-10). Caller-visible signal only — no UI copy is attached.
  bool get hasPendingSave => _pendingSave != null;

  /// Saves [attack] through the store with C-10 failure semantics:
  /// one immediate retry, and on continued failure the snapshot is
  /// kept as [_pendingSave] for the next retry point rather than
  /// being swallowed. Returns whether the save landed.
  Future<bool> _persistAttack(MigraineAttack attack) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _store.save(attack);
        final pending = _pendingSave;
        if (pending != null &&
            pending.id == attack.id &&
            pending.updatedAt <= attack.updatedAt) {
          _pendingSave = null;
        }
        return true;
      } catch (_) {
        // Fall through to the retry / pending record below.
      }
    }
    final pending = _pendingSave;
    if (pending == null ||
        pending.id != attack.id ||
        pending.updatedAt <= attack.updatedAt) {
      _pendingSave = attack;
    }
    return false;
  }

  /// Retries the pending whole-state save, if any (C-10).
  Future<void> _retryPendingSave() async {
    final pending = _pendingSave;
    if (pending != null) await _persistAttack(pending);
  }

  final _elapsedTick = ValueNotifier<int>(0);
  Listenable get elapsedTick => _elapsedTick;

  bool _notificationPosted = false;
  String? _startError;
  MigraineAttack? _pendingDetails;
  MigraineAttack? _lastLoggedAttack;
  bool _initialized = false;

  /// Single-flight guard for the end funnel: two racing end calls
  /// (e.g. a double notification tap) must end the attack at most
  /// once. Checked-and-set synchronously before the funnel's first
  /// await, which is atomic in Dart's single-threaded isolate.
  bool _ending = false;
  static const guidedAutoEndDelay = Duration(minutes: 90);
  Timer? _guidedDeadlineTimer;
  bool _disposed = false;
  bool _guidedBusy = false;
  int _guidedOperation = 0;
  int? _guidedOwnerRevision;
  final _guidedSyncing = <String>{};
  ({GuidedMigraineDraftScope scope, GuidedMigraineFinishDraft value})?
      _guidedFinishDraft;

  GuidedMigraineDraftScope? get guidedFinishDraftScope {
    final active = _active;
    final revision = _guidedOwnerRevision;
    if (_disposed || active == null || !active.isGuided ||
        active.guidedEndTimestamp == null || revision == null ||
        revision != _store.ownerRevision) {
      _guidedFinishDraft = null;
      return null;
    }
    final scope = (attackId: active.id, ownerRevision: revision);
    if (_guidedFinishDraft?.scope != scope) _guidedFinishDraft = null;
    return scope;
  }

  GuidedMigraineFinishDraft? get guidedFinishDraft =>
      guidedFinishDraftScope == null ? null : _guidedFinishDraft?.value;

  void updateGuidedFinishDraft(
    GuidedMigraineDraftScope scope,
    GuidedMigraineFinishDraft? value,
  ) {
    if (scope != guidedFinishDraftScope) return;
    _guidedFinishDraft = value == null ? null : (
      scope: scope,
      value: (
        reliefScore: value.reliefScore,
        selectedMedications: Set<String>.unmodifiable(value.selectedMedications),
        none: value.none,
        includeOther: value.includeOther,
        otherText: value.otherText,
      ),
    );
  }

  Future<void> _reloadActive() async {
    if (_guidedBusy) return;
    final owner = _store.ownerRevision;
    final operation = _guidedOperation;
    final active = await _store.loadActive();
    if (_guidedBusy || owner != _store.ownerRevision ||
        operation != _guidedOperation) {
      return;
    }
    _active = active;
    _guidedOwnerRevision = active?.isGuided == true ? owner : null;
    final draft = _guidedFinishDraft;
    if (draft != null && (draft.scope.ownerRevision != owner ||
        draft.scope.attackId != active?.id || active?.guidedEndTimestamp == null)) {
      _guidedFinishDraft = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _elapsedTick.dispose();
    _guidedFinishDraft = null;
    _guidedDeadlineTimer?.cancel();
    super.dispose();
  }

  void _scheduleGuidedDeadline({bool retry = false}) {
    _guidedDeadlineTimer?.cancel();
    _guidedDeadlineTimer = null;
    final active = _active;
    final deadline = active?.guidedAutoEndAtMs;
    if (_disposed || active == null || deadline == null ||
        active.guidedEndTimestamp != null ||
        _guidedOwnerRevision != _store.ownerRevision) {
      return;
    }
    final remaining = deadline - nowMs();
    _guidedDeadlineTimer = Timer(
      remaining > 0
          ? Duration(milliseconds: remaining)
          : retry
              ? const Duration(seconds: 5)
              : Duration.zero,
      () => unawaited(_reconcileGuidedDeadline()),
    );
  }

  // The stored deadline wins over the callback time. When the OS suspends
  // or kills the app, initialization/resume still closes at exactly 90 min.
  Future<void> _reconcileGuidedDeadline() async {
    final active = _active;
    final deadline = active?.guidedAutoEndAtMs;
    if (_disposed || active == null || deadline == null ||
        active.guidedEndTimestamp != null ||
        _guidedOwnerRevision != _store.ownerRevision) {
      _scheduleGuidedDeadline();
      return;
    }
    if (nowMs() < deadline) {
      _scheduleGuidedDeadline();
      return;
    }
    if (!await finishGuidedTimer()) {
      _scheduleGuidedDeadline(retry: true);
    }
  }

  MigraineAttack? get activeAttack => _active;
  bool get isActive => _active != null;

  /// Whether a notification is actually posted for the active
  /// attack. Drives Juno §F's in-block note line (shown in that
  /// state only).
  bool get notificationPosted => _notificationPosted;

  /// Juno §F start-failure line, when the last start failed.
  String? get startError => _startError;

  /// The ended attack awaiting its one-shot details form, if any.
  /// Peek only — consume via [consumePendingDetails].
  MigraineAttack? get pendingDetails => _pendingDetails;
  bool get hasPendingDetails => _pendingDetails != null;

  /// Migraine log trio fix 1 (Juno ruling 2026-10-27 §A): the most
  /// recent attack whose §E Trends entry is CONFIRMED saved —
  /// its write (or §C-form update) returned success — ended today,
  /// and whose entry still existed at last verification. Drives
  /// the Today Summary completion line. Null in every other state:
  /// a pending/unsaved end NEVER appears here (§A condition 1–2).
  MigraineAttack? get lastLoggedAttack => _lastLoggedAttack;

  int nowMs() => _clock().millisecondsSinceEpoch;

  /// Elapsed whole minutes of the active attack at [at] (default:
  /// now), always computed as now − startTimestamp.
  int elapsedMinutes({DateTime? at}) {
    final attack = _active;
    if (attack == null) return 0;
    return attack.elapsedMinutes((at ?? _clock()).millisecondsSinceEpoch);
  }

  /// App-start sync (also the card's first load): reload the store,
  /// reconcile the notification with reality (active attack →
  /// (re)post when permission allows; no active attack → no stale
  /// 7303 remains), and retry any pending Trends entry. Idempotent;
  /// never throws.
  Future<void> initialize() async {
    await _retryPendingSave();
    try {
      await _reloadActive();
    } catch (_) {
      _active = null;
    }
    _initialized = true;
    await _reconcileGuidedDeadline();
    if (_active != null) {
      await _syncNotification();
    } else {
      _notificationPosted = false;
      await _notifier.cancel();
    }
    await retryPendingTrends();
    // After the retry: a save it confirmed may now surface the
    // completion line (Juno §A condition 2), and an entry deleted
    // since must drop it (condition 5).
    await _refreshLastLogged();
    notifyListeners();
  }

  /// Lifecycle-resume sync: refresh the notification's elapsed text
  /// and retry pending Trends writes.
  Future<void> onAppResumed() async {
    if (!_initialized) {
      await initialize();
      return;
    }
    await _retryPendingSave();
    try {
      await _reloadActive();
    } catch (_) {}
    await _reconcileGuidedDeadline();
    if (_active != null) {
      await _syncNotification();
    }
    await retryPendingTrends();
    await _refreshLastLogged();
    notifyListeners();
  }

  /// Starts an attack. Pressure attach is best-effort and
  /// time-bounded — any failure yields 0.0 (not captured) and the
  /// attack starts anyway. NEVER fires a notification permission
  /// prompt and never fails because notification posting failed.
  /// Returns false and sets [startError] (Juno §F line) when the
  /// local save itself fails.
  Future<bool> startAttack() async {
    if (_guidedBusy) return false;
    if (_active != null) return true;
    _startError = null;
    var pressure = 0.0;
    try {
      final coords = await _storedCoordinates?.call();
      if (coords != null && coords.lat != 0.0 && coords.lon != 0.0) {
        pressure = await _pressureFetcher(coords.lat, coords.lon)
            .timeout(const Duration(seconds: 3), onTimeout: () => 0.0);
        if (pressure < 0) pressure = 0.0;
      }
    } catch (_) {
      pressure = 0.0;
    }
    final now = nowMs();
    final attack = MigraineAttack(
      id: now,
      startTimestamp: now,
      pressureAtStartHpa: pressure,
      updatedAt: now,
    );
    try {
      await _store.save(attack);
      // Readback (wiring audit): the active attack must be the one
      // just saved before the UI may show it running.
      _active = await _store.loadActive() ?? attack;
    } catch (_) {
      _startError = 'Could not start the attack log. Please try again.';
      notifyListeners();
      return false;
    }
    notifyListeners();
    // Post the ongoing notification if permission allows. Awaited
    // only so [notificationPosted] is truthful for the note line;
    // the notifier never prompts and never throws.
    await _syncNotification();
    notifyListeners();
    return true;
  }

  Future<bool> startGuidedAttack({
    required int pain, required bool autoTimer,
  }) async {
    if (_active != null || _guidedBusy || _ending || pain < 0 || pain > 10) {
      return false;
    }
    final now = nowMs();
    if (now <= 0) return false;
    final revision = _store.ownerRevision;
    _guidedBusy = true;
    _guidedOperation++;
    try {
      final attack = MigraineAttack(
        id: now,
        startTimestamp: now,
        updatedAt: now,
        guidedInitialPain: pain,
        guidedAutoTimer: autoTimer,
        guidedAutoEndAtMs: autoTimer ? now + guidedAutoEndDelay.inMilliseconds : null,
      );
      await _store.save(attack, ownerRevision: revision);
      if (revision != _store.ownerRevision) return false;
      _active = attack;
      _guidedFinishDraft = null;
      _guidedOwnerRevision = revision;
      _scheduleGuidedDeadline();
      _startError = null;
      notifyListeners();
      await _syncNotification();
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    } finally {
      _guidedBusy = false;
    }
  }

  /// Freeze time before collecting relief or medication so the form
  /// does not count toward duration. A frozen draft survives restart.
  Future<bool> finishGuidedTimer({DateTime? endedAt}) async {
    final active = _active;
    final revision = _guidedOwnerRevision;
    if (active == null || !active.isGuided || revision == null ||
        revision != _store.ownerRevision || _guidedBusy) {
      return false;
    }
    if (active.guidedEndTimestamp != null) return true;
    final now = nowMs();
    final requestedEnd = endedAt?.millisecondsSinceEpoch ?? now;
    final deadline = active.guidedAutoEndAtMs;
    final end = deadline != null && deadline < requestedEnd ? deadline : requestedEnd;
    if (requestedEnd > now || end < active.startTimestamp) return false;
    _guidedBusy = true;
    _guidedOperation++;
    try {
      final frozen = active.copyWith(guidedEndTimestamp: end, updatedAt: now);
      await _store.save(frozen, ownerRevision: revision);
      if (revision != _store.ownerRevision) return false;
      _active = frozen;
      _guidedDeadlineTimer?.cancel();
      _guidedDeadlineTimer = null;
      _notificationPosted = false;
      await _notifier.cancel();
      if (!_disposed) notifyListeners();
      return true;
    } catch (_) {
      return false;
    } finally {
      _guidedBusy = false;
    }
  }

  /// True means saved locally. Reconnect retries only the persisted entry id.
  Future<bool> completeGuidedAttack({
    required int? reliefScore, required List<String>? medsTaken,
  }) async {
    final active = _active;
    final revision = _guidedOwnerRevision;
    if (active == null || !active.isGuided ||
        active.guidedEndTimestamp == null || revision == null ||
        revision != _store.ownerRevision || _guidedBusy ||
        (reliefScore != null && (reliefScore < 0 || reliefScore > 10))) {
      return false;
    }
    _guidedBusy = true;
    _guidedOperation++;
    try {
      final entryId = active.trendsEntryId ?? await _gateway.generateEntryId();
      if (revision != _store.ownerRevision) return false;
      final medications = (medsTaken ?? const <String>[]).map((m) => m.trim()).where((m) => m.isNotEmpty)
          .map((m) => m.length > 80 ? m.substring(0, 80) : m)
          .toSet().take(12).join(', ');
      final ended = active.copyWith(
        endTimestamp: active.guidedEndTimestamp, guidedReliefScore: reliefScore,
        medsTaken: medications, guidedMedsReported: medsTaken != null,
        updatedAt: nowMs(), trendsEntryId: entryId,
        trendsEntryPending: true,
      );
      await _store.save(ended, ownerRevision: revision);
      if (revision != _store.ownerRevision) return false;
      _active = null;
      _guidedFinishDraft = null;
      _guidedOwnerRevision = null;
      _pendingDetails = null;
      _notificationPosted = false;
      notifyListeners();
      unawaited(_syncGuidedEnded(ended, revision));
      return true;
    } catch (_) {
      return false;
    } finally {
      _guidedBusy = false;
    }
  }

  Future<void> _syncGuidedEnded(MigraineAttack attack, int revision) async {
    final id = attack.trendsEntryId;
    if (id == null || _store.ownerRevision != revision ||
        !_guidedSyncing.add(id)) {
      return;
    }
    try {
      final category = await _gateway.resolveMigraineCategoryId();
      if (_store.ownerRevision != revision) return;
      final ok = await _gateway.postEntry(buildMigraineTrendsEntry(
          attack, entryId: id, categoryId: category));
      if (!ok || _store.ownerRevision != revision) return;
      await _store.save(attack.copyWith(trendsEntryPending: false),
          ownerRevision: revision);
      if (_store.ownerRevision != revision) return;
      await _refreshLastLogged();
      if (_store.ownerRevision == revision) notifyListeners();
    } catch (_) {
      // Preserve the pending row for the next retry.
    } finally {
      _guidedSyncing.remove(id);
    }
  }

  /// Mid-attack edits persist immediately (Lab `updateActiveAttack`
  /// semantics). Best-effort in-session: the timer keeps its local
  /// state on a storage failure — but C-10: the failure is no
  /// longer swallowed. The save goes through [_persistAttack]
  /// (immediate retry, then a pending record retried at the next
  /// retry point), and because every save carries the full current
  /// state, the next keystroke's save also re-carries this edit.
  Future<void> updateActive({
    String? auraPhase,
    String? medsTaken,
    int? painPeak,
  }) async {
    final active = _active;
    if (active == null || active.isGuided) return;
    final updated = active.copyWith(
      auraPhase: auraPhase,
      medsTaken: medsTaken,
      painPeak: painPeak,
      updatedAt: nowMs(),
    );
    _active = updated;
    await _persistAttack(updated);
    notifyListeners();
  }

  /// In-app end path (§A relief dialog Save): ends with the dialog's
  /// relief rating, writes the Trends entry, cancels the
  /// notification, returns the block to idle. NO details form on
  /// this path (one completion surface per path).
  Future<bool> endWithReliefDialog({
    required int reliefRating,
    int? finalPainPeak,
  }) async {
    final active = _active;
    if (active == null || active.isGuided) return false;
    final ended = await _endAttack(
      active,
      endMs: nowMs(),
      reliefRating: reliefRating.clamp(0, 5),
      finalPainPeak: finalPainPeak,
    );
    return ended != null;
  }

  /// Notification-tap end path: END FIRST, FORM SECOND (Juno §B).
  /// Ends the active attack with endTimestamp = tap time
  /// (idempotent — ends at most once, only if active), cancels the
  /// notification, writes the Trends entry with the values known at
  /// end (relief unset), then raises the one-shot form signal.
  /// A stale tap with no active attack is a plain app open: no
  /// form, no error, returns null.
  Future<MigraineAttack?> endFromNotificationTap({int? tapMs}) async {
    final active = _active ?? await _store.loadActive();
    if (active == null) return null;
    if (active.isGuided) {
      if (!active.guidedAutoTimer || active.guidedEndTimestamp != null ||
          _active?.id != active.id) {
        return null;
      }
      final frozen = await finishGuidedTimer(
          endedAt: DateTime.fromMillisecondsSinceEpoch(tapMs ?? nowMs()));
      if (!frozen || _active?.id != active.id) return null;
      _pendingDetails = _active;
      notifyListeners();
      return _active;
    }
    _active = active;
    final ended = await _endAttack(active, endMs: tapMs ?? nowMs());
    if (ended == null) return null; // A racing end already won.
    _pendingDetails = ended;
    notifyListeners();
    return ended;
  }

  /// Plugin tap entry point (foreground/background dispatch). The
  /// cold-start launch payload goes through [consumeLaunchTap].
  void handleNotificationTap() {
    unawaited(endFromNotificationTap());
  }

  /// Cold start: if the app was launched by the migraine
  /// notification, run the same tap-end path. Returns whether a
  /// launch tap was consumed.
  Future<bool> consumeLaunchTap() async {
    bool launched;
    try {
      launched = await _notifier.launchMigrainePayload();
    } catch (_) {
      launched = false;
    }
    if (!launched) return false;
    if (!_initialized) await initialize();
    await endFromNotificationTap();
    return true;
  }

  /// Consumes the one-shot details-form signal exactly once. Later
  /// calls (and later app opens) return null — the form is never
  /// re-presented (Juno §F).
  MigraineAttack? consumePendingDetails() {
    final pending = _pendingDetails;
    _pendingDetails = null;
    return pending;
  }

  /// Details-form Save (§C): commits form edits to the attack record
  /// and updates the SAME Trends entry (same persisted id — never a
  /// second entry). Relief commits only when [reliefRating] is
  /// non-null (a selection was made); pain commits only when
  /// [commitPain] is true (prefilled mid-attack or slider touched).
  /// Returns false when the Trends update fails — the caller keeps
  /// the form open with Juno's §F line and a retry re-saves the
  /// details only (the attack stays ENDED regardless).
  Future<bool> saveDetails({
    required int attackId,
    int? reliefRating,
    int? painPeak,
    bool commitPain = false,
    String? auraPhase,
    String? medsTaken,
  }) async {
    MigraineAttack? attack;
    try {
      attack = await _store.loadById(attackId);
    } catch (_) {
      attack = null;
    }
    if (attack == null || attack.isActive) return false;
    var updated = attack.copyWith(
      reliefRating: reliefRating?.clamp(0, 5),
      painPeak: commitPain && painPeak != null
          ? painPeak.clamp(0, 10)
          : null,
      auraPhase: auraPhase,
      medsTaken: medsTaken,
      updatedAt: nowMs(),
    );
    if (!await _persistAttack(updated)) {
      // Caller-visible failure, as before: the caller keeps the
      // form open with Juno's §F line (C-10: the snapshot is also
      // held as the pending save, so it is not lost either).
      return false;
    }
    final result = await _writeTrendsEntry(updated);
    // On failure the details stay on the record with the entry
    // marked pending, so the app-start retry converges the entry
    // (a form retry re-saves the same details — never the end).
    await _persistAttack(
        result.attack.copyWith(trendsEntryPending: !result.ok));
    if (result.ok) {
      // The §C-form update CONFIRMED the entry (Juno §A condition
      // 1 names the form update explicitly): surface/refresh the
      // completion line for this attack.
      await _refreshLastLogged();
      notifyListeners();
    }
    return result.ok;
  }

  /// Retries every ended attack whose Trends entry has not landed.
  /// The entry id was persisted at end, so a retry upserts the same
  /// entry — it lands exactly once.
  Future<void> retryPendingTrends() async {
    // C-10 first: land any whole-state save that never reached
    // disk (e.g. the end-of-attack save), so the disk scan below
    // sees the controller's true state, not the stale blob.
    await _retryPendingSave();
    try {
      final revision = _store.ownerRevision;
      final all = await _store.loadAll();
      for (final attack in all) {
        if (revision != _store.ownerRevision) return;
        if (!attack.isActive && attack.trendsEntryPending) {
          if (attack.isGuided) {
            await _syncGuidedEnded(attack, revision);
            continue;
          }
          final result = await _writeTrendsEntry(attack);
          if (result.ok) {
            await _persistAttack(
                result.attack.copyWith(trendsEntryPending: false));
          }
        }
      }
    } catch (_) {}
  }

  bool _endedToday(MigraineAttack attack) {
    final end = attack.endTimestamp;
    if (end == null) return false;
    final endDay = DateTime.fromMillisecondsSinceEpoch(end);
    final now = _clock();
    return endDay.year == now.year &&
        endDay.month == now.month &&
        endDay.day == now.day;
  }

  /// Recomputes [lastLoggedAttack] from the store (Juno §A
  /// conditions 1 + 5): the most recent attack that ended today
  /// with a CONFIRMED entry (entry id persisted, pending flag
  /// clear) — and whose entry still exists server-side. A failed
  /// existence check (unknown) keeps the candidate: only positive
  /// evidence of deletion clears the line. Never invents state on
  /// a store failure — the previous value stands.
  Future<void> _refreshLastLogged() async {
    try {
      final all = await _store.loadAll();
      MigraineAttack? best;
      for (final a in all) {
        if (a.isActive || a.trendsEntryPending) continue;
        if (a.trendsEntryId == null) continue;
        if (!_endedToday(a)) continue;
        if (best == null ||
            (a.endTimestamp ?? 0) > (best.endTimestamp ?? 0)) {
          best = a;
        }
      }
      final candidate = best;
      if (candidate == null) {
        _lastLoggedAttack = null;
        return;
      }
      bool? exists;
      try {
        exists = await _gateway.entryExists(candidate.trendsEntryId!);
      } catch (_) {
        exists = null;
      }
      _lastLoggedAttack = exists == false ? null : candidate;
    } catch (_) {
      // Store read failure: keep prior state, never invent one.
    }
  }

  /// Re-posts the ongoing notification with the current elapsed
  /// text (in-app tick + lifecycle resume) and keeps
  /// [notificationPosted] truthful for the note line.
  Future<void> refreshNotification() async {
    if (_disposed || _active == null) return;
    // Refresh elapsed labels immediately, even if posting takes a while.
    _elapsedTick.value++;
    final wasPosted = _notificationPosted;
    await _reconcileGuidedDeadline();
    await _syncNotification();
    if (!_disposed && wasPosted != _notificationPosted) notifyListeners();
  }

  Future<void> _syncNotification() async {
    final active = _active;
    if (active == null) {
      _notificationPosted = false;
      return;
    }
    if (active.isGuided &&
        (!active.guidedAutoTimer || active.guidedEndTimestamp != null)) {
      _notificationPosted = false;
      await _notifier.cancel();
      return;
    }
    final now = nowMs();
    final elapsed = active.elapsedMinutes(now);
    final expiry = active.guidedAutoEndAtMs;
    if (expiry != null && expiry <= now) {
      _notificationPosted = false;
      await _notifier.cancel();
      return;
    }
    final notifier = _notifier;
    final posted = expiry != null && notifier is LocalMigraineNotifier
        ? await notifier.showAttackWithTimeout(elapsed, expiry - now)
        : await notifier.showAttack(elapsed);
    final current = _active;
    if (identical(current, active)) {
      _notificationPosted = posted;
    } else if (current == null || (current.isGuided &&
        (!current.guidedAutoTimer || current.guidedEndTimestamp != null))) {
      _notificationPosted = false;
      await _notifier.cancel();
    }
  }

  /// The single end funnel for both end paths. The END is persisted
  /// first (it must survive the form being dismissed, the app being
  /// killed, or the form never rendering), then the notification is
  /// cancelled, then the Trends entry is written. Returns null when
  /// a racing end is already in flight (this call is the stale one).
  Future<MigraineAttack?> _endAttack(
    MigraineAttack active, {
    required int endMs,
    int? reliefRating,
    int? finalPainPeak,
  }) async {
    if (_ending) return null;
    _ending = true;
    try {
      var ended = active.copyWith(
        endTimestamp: endMs,
        reliefRating: reliefRating,
        painPeak: finalPainPeak,
        updatedAt: endMs,
      );
      // The end must not be lost to a storage blip in-session:
      // keep the ended record as the controller's truth and clear
      // the active pointer in memory; the Trends write below still
      // runs. C-10: a failed save is no longer swallowed here —
      // _persistAttack retries once immediately and otherwise
      // holds the ended snapshot as the pending save, which
      // retryPendingTrends / initialize / onAppResumed drive to
      // disk (the final save below carries the same whole state,
      // including the trendsEntryPending flag).
      await _persistAttack(ended);
      _active = null;
      _notificationPosted = false;
      notifyListeners();
      await _notifier.cancel();
      final result = await _writeTrendsEntry(ended);
      ended = result.attack.copyWith(trendsEntryPending: !result.ok);
      await _persistAttack(ended);
      // Confirmed save only: a successful write surfaces the
      // completion line; a failed one leaves the most recent
      // CONFIRMED completion (or nothing) standing — no pending
      // variant is ever presented as logged (Juno §A 1–2, 5).
      await _refreshLastLogged();
      notifyListeners();
      return ended;
    } finally {
      _ending = false;
    }
  }

  /// Writes (or updates) the attack's ONE Trends entry. Generates
  /// and persists the entry id on first write; later writes reuse
  /// it, so end + form-save + pending-retries all upsert the same
  /// entry. Returns the attack as augmented (with its entry id) so
  /// callers never overwrite the persisted id with a stale copy.
  Future<({bool ok, MigraineAttack attack})> _writeTrendsEntry(
      MigraineAttack attack) async {
    try {
      var entryId = attack.trendsEntryId;
      if (entryId == null) {
        entryId = await _gateway.generateEntryId();
        attack = attack.copyWith(
          trendsEntryId: entryId,
          trendsEntryPending: true,
        );
        await _persistAttack(attack);
      }
      final categoryId = await _gateway.resolveMigraineCategoryId();
      final entry = buildMigraineTrendsEntry(
        attack,
        entryId: entryId,
        categoryId: categoryId,
      );
      final ok = await _gateway.postEntry(entry);
      if (ok && attack.trendsEntryPending) {
        attack = attack.copyWith(trendsEntryPending: false);
        await _persistAttack(attack);
      }
      return (ok: ok, attack: attack);
    } catch (_) {
      return (ok: false, attack: attack);
    }
  }
}
