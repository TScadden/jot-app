import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'appointment_prep.dart';
import 'appointment_prep_claim.dart';
import 'appointment_prep_notification.dart';
import 'health_connect_service.dart';
import 'health_history_store.dart';
import 'progress_report.dart';
import 'progress_report_pdf.dart';
import 'session_store.dart';
import 'settings_store.dart';
import 'tabs_backend.dart';
import 'weekly_production.dart';

import 'package:tabs_lab/src/features/settings/settings_profile.dart';

/// Appointment Prep Automation (Package B, Dec 2026) — the
/// generation machinery, mirroring the Weekly automation
/// (weekly_automation.dart / weekly_report_background.dart)
/// seam for seam:
///
/// - [AppointmentPrepCoordinator] owns one due-check: load
///   (migration + prune ride along) → due rule → session gate →
///   entitlement (fail-closed, PRE-GENERATION, from
///   [SettingsProfileData.fromPull]: isUnlimited || isAdmin) →
///   per-entry FILE CLAIM (fail closed — never generate or post
///   unclaimed) → generation from the entry's stored identity →
///   state transition → exactly-one notification.
/// - [AppointmentPrepExecutor] is the headless generation seam:
///   the standard unified pipeline built page-free (the weekly
///   production builders), the saved PDF theme read at
///   generation time, the PDF saved exactly like a manual
///   generation (documents + Downloads, latest-report state
///   persisted identically).
/// - [AppointmentPrepBackgroundRunner] piggybacks on the
///   EXISTING WorkManager dispatcher (daily_score_background
///   .dart — no new task registration): owner/session resolved
///   first, fail-closed.
///
/// Outcomes (contract rule 4 + acceptance B4/B5):
/// - success → state 'generated' + generatedAtMs, ready
///   notification posted ONCE;
/// - not entitled → fallback reminder posted ONCE (the legacy
///   strings, byte-identical), state 'reminded', no generation
///   attempts for that entry ever again;
/// - no resolvable session → FAIL CLOSED: nothing posted,
///   nothing generated, entries stay 'armed' (B5);
/// - transient failure (generation returns false / throws,
///   claim infrastructure failure) → the entry stays 'armed'
///   and due; the next wake retries. Nothing false is ever
///   posted.

// ── Outcome ────────────────────────────────────────────────────

enum AppointmentPrepRunKind {
  /// No armed entry was due.
  notDue,

  /// The entry generated; its ready notification was posted
  /// (or best-effort attempted under a verified claim).
  generated,

  /// The entry was blocked (not entitled): the fallback
  /// reminder was posted once and the entry is 'reminded'.
  reminded,

  /// No resolvable session/owner: fail closed — nothing
  /// posted, nothing generated, the entry stays 'armed'.
  blockedNoSession,

  /// Another run holds the entry's claim, or the claim
  /// infrastructure failed (fail closed): nothing ran.
  contended,

  /// Generation failed transiently: the entry stays 'armed'
  /// and due for the next wake.
  generationFailed
}

class AppointmentPrepEntryOutcome {
  final String entryId;
  final AppointmentPrepRunKind kind;
  const AppointmentPrepEntryOutcome(this.entryId, this.kind);
}

class AppointmentPrepRunOutcome {
  final List<AppointmentPrepEntryOutcome> entries;
  const AppointmentPrepRunOutcome(this.entries);

  bool get anyGenerated =>
      entries.any((e) => e.kind == AppointmentPrepRunKind.generated);
}

// ── Coordinator ────────────────────────────────────────────────

class AppointmentPrepCoordinator {
  AppointmentPrepCoordinator(
      {required this._loadEntries,
      required this._saveEntries,
      required this._checkEntitled,
      required this._generate,
      required this._notifier,
      AppointmentPrepClaim? claim})
      : _claim = claim ?? AppointmentPrepClaim.permissive();

  /// Loads the armed list for [now] (migration + prune ride
  /// along inside the production load).
  final Future<List<AppointmentPrepEntry>> Function(DateTime now) _loadEntries;

  final Future<void> Function(List<AppointmentPrepEntry> entries) _saveEntries;

  /// Fail-closed entitlement: true only on a verified
  /// isUnlimited || isAdmin from the profile pull.
  final Future<bool> Function() _checkEntitled;

  /// One generation run for [entry]; true when the report was
  /// generated and saved. False/throw = transient failure.
  final Future<bool> Function(AppointmentPrepEntry entry, DateTime now)
      _generate;

  final AppointmentPrepNotifier _notifier;
  final AppointmentPrepClaim _claim;

  bool _inFlight = false;

  /// Runs the due check once for [now]. [sessionResolved] is
  /// the runner's owner/session verdict, resolved BEFORE this
  /// call (the weekly runner's H1-04 discipline): false fails
  /// the whole check closed — nothing is posted or generated
  /// and every due entry stays 'armed'.
  Future<AppointmentPrepRunOutcome> runDue(
      {required DateTime now, required bool sessionResolved}) async {
    if (_inFlight) return const AppointmentPrepRunOutcome([]);
    _inFlight = true;
    try {
      var entries = await _loadEntries(now);
      final due = entries.where((e) => appointmentEntryIsDue(e, now)).toList();
      if (due.isEmpty) return const AppointmentPrepRunOutcome([]);

      if (!sessionResolved) {
        return AppointmentPrepRunOutcome([
          for (final e in due)
            AppointmentPrepEntryOutcome(
                e.id, AppointmentPrepRunKind.blockedNoSession)
        ]);
      }

      // PRE-GENERATION entitlement, resolved once for the run.
      // Fail-closed: a throwing check is never entitled.
      bool entitled;
      try {
        entitled = await _checkEntitled();
      } catch (_) {
        entitled = false;
      }

      final outcomes = <AppointmentPrepEntryOutcome>[];
      for (final dueEntry in due) {
        outcomes.add(await _runEntry(dueEntry,
            now: now,
            entitled: entitled,
            entries: () => entries,
            setEntries: (next) => entries = next));
      }
      return AppointmentPrepRunOutcome(outcomes);
    } finally {
      _inFlight = false;
    }
  }

  Future<AppointmentPrepEntryOutcome> _runEntry(AppointmentPrepEntry dueEntry,
      {required DateTime now,
      required bool entitled,
      required List<AppointmentPrepEntry> Function() entries,
      required void Function(List<AppointmentPrepEntry> next)
          setEntries}) async {
    AppointmentPrepClaimHandle? handle;
    try {
      // Acquire the per-entry claim BEFORE any post or
      // generation. Claim-infrastructure failure ⇒ FAIL
      // CLOSED: never act unclaimed.
      try {
        handle = await _claim.tryAcquire(dueEntry.id, now);
      } catch (_) {
        return AppointmentPrepEntryOutcome(
            dueEntry.id, AppointmentPrepRunKind.contended);
      }
      if (handle == null) {
        return AppointmentPrepEntryOutcome(
            dueEntry.id, AppointmentPrepRunKind.contended);
      }

      // Re-read the list under the claim: the other engine may
      // have finished (or deleted) this entry while we waited.
      final fresh = await _loadEntries(now);
      setEntries(fresh);
      final idx = fresh.indexWhere((e) => e.id == dueEntry.id);
      if (idx < 0) {
        return AppointmentPrepEntryOutcome(
            dueEntry.id, AppointmentPrepRunKind.notDue);
      }
      final entry = fresh[idx];
      if (!appointmentEntryIsDue(entry, now)) {
        return AppointmentPrepEntryOutcome(
            entry.id, AppointmentPrepRunKind.notDue);
      }

      if (!entitled) {
        // Blocked: the fallback reminder ONCE (legacy strings),
        // then the terminal 'reminded' state — no generation
        // attempts for this entry ever again.
        //
        // Coordinator ruling (Dec 1, 2026; Juno §2b / Vera
        // condition C1): the fallback posts ONLY during the
        // day-before portion of the due window. If a blocked
        // entry's first in-window run lands on the appointment
        // day itself, post NOTHING — the 'Appointment tomorrow'
        // title would be false that day — and still transition
        // the entry to 'reminded' (on-day suppression). Strings
        // unchanged (contract-pinned byte-identical).
        final apptDay = entry.day;
        final onAppointmentDay = apptDay != null && !now.isBefore(apptDay);
        if (!onAppointmentDay) {
          try {
            await _notifier.showFallbackReminder(entry);
          } catch (_) {
            // A failed post never blocks the state transition:
            // the once-guard is the state, not the OS post.
          }
        }
        await _transition(
            entry.copyWith(state: AppointmentPrepEntry.stateReminded),
            entries: entries,
            setEntries: setEntries);
        return AppointmentPrepEntryOutcome(
            entry.id, AppointmentPrepRunKind.reminded);
      }

      bool ok;
      try {
        ok = await _generate(entry, now);
      } catch (_) {
        ok = false;
      }
      if (!ok) {
        // Transient failure: stays 'armed' and due.
        return AppointmentPrepEntryOutcome(
            entry.id, AppointmentPrepRunKind.generationFailed);
      }

      // The report exists: the state transition lands FIRST
      // (the durable truth), then the ready post — gated on the
      // claim still being ours (the weekly step-9 discipline: a
      // stolen claim suppresses the send, never the record).
      final generated = entry.copyWith(
          state: AppointmentPrepEntry.stateGenerated,
          generatedAtMs: now.millisecondsSinceEpoch);
      await _transition(generated, entries: entries, setEntries: setEntries);
      final stillMine = await handle.verifyStillMine();
      if (stillMine) {
        try {
          await _notifier.showReady(generated);
        } catch (_) {
          // Best-effort: the report is saved and the entry is
          // 'generated'; a failed post never un-generates it.
        }
      }
      return AppointmentPrepEntryOutcome(
          entry.id, AppointmentPrepRunKind.generated);
    } finally {
      final h = handle;
      if (h != null) {
        await h.release();
      }
    }
  }

  Future<void> _transition(AppointmentPrepEntry updated,
      {required List<AppointmentPrepEntry> Function() entries,
      required void Function(List<AppointmentPrepEntry> next)
          setEntries}) async {
    final next = [
      for (final e in entries())
        if (e.id == updated.id) updated else e
    ];
    setEntries(next);
    await _saveEntries(next);
  }

  /// Production wiring shared by the background runner and the
  /// Progress Reports page catch-up: one coordinator, one set
  /// of seams, exactly like the weekly production split.
  factory AppointmentPrepCoordinator.production(
      {required TabsBackend backend,
      required SettingsStore store,
      HealthConnectService? healthConnectService,
      AppointmentPrepNotifier? notifier}) {
    final prepStore = AppointmentPrepStore(store);
    final linker = AppointmentEventLinker(backend: backend, settings: store);
    final prepNotifier = notifier ?? LocalAppointmentPrepNotifier();
    final executor = AppointmentPrepExecutor(
        backend: backend,
        store: store,
        healthConnectService: healthConnectService);
    return AppointmentPrepCoordinator(
        loadEntries: (now) => prepStore.load(
            now: now,
            linkEvent: linker.link,
            cancelNotification: prepNotifier.cancel),
        saveEntries: prepStore.save,
        checkEntitled: () async {
          try {
            final pull = await backend.fetchSyncPull();
            if (pull == null) return false;
            final data = SettingsProfileData.fromPull(pull);
            return data.isUnlimited || data.isAdmin;
          } catch (_) {
            return false;
          }
        },
        generate: executor.generate,
        notifier: prepNotifier,
        claim: AppointmentPrepClaim.lazyProduction());
  }
}

// ── Headless executor ──────────────────────────────────────────

/// One automatic generation for an entry: the standard unified
/// pipeline built headlessly from the entry's stored identity
/// (the weekly executor's seams — a dedicated silent service,
/// an in-memory journal, the weekly production pipeline
/// builder), with the saved PDF theme read at generation time
/// and the PDF saved exactly like a manual generation.
class AppointmentPrepExecutor {
  AppointmentPrepExecutor(
      {required this._backend,
      required this._store,
      HealthConnectService? healthConnectService})
      : _hc = healthConnectService;

  final TabsBackend _backend;
  final SettingsStore _store;
  final HealthConnectService? _hc;

  /// True when the report generated and saved (the service's
  /// held ready outcome exists). Any failure — collection, AI,
  /// save — returns false: a transient failure, retried by the
  /// next wake while the entry stays due.
  Future<bool> generate(AppointmentPrepEntry entry, DateTime now) async {
    final service = buildWeeklyGenerationService();
    try {
      if (service.isGenerating) return false;
      final identity = entry.identity;
      final categories = await _backend.fetchLogCategories();
      final focus = ReportFocus.fromKey(identity.focusKey);
      var selected = resolveReportCategories(
          categories, focus, identity.categoryIds.toSet());
      if (selected.isEmpty) selected = categories;
      final profile = await loadWeeklyProfileFromPull(_backend);
      // The saved theme choice, read at generation time (the
      // PDF package's rule) — never snapshotted at arm time.
      final pdfTheme = await loadSavedReportPdfTheme(null, _backend);
      final pipeline = buildWeeklyPipeline(
          backend: _backend,
          weeklyService: service,
          hc: _hc ?? HealthConnectService());
      final rangeStart = identity.rangeStart == null
          ? null
          : DateTime.tryParse(identity.rangeStart!);
      final rangeEnd = identity.rangeEnd == null
          ? null
          : DateTime.tryParse(identity.rangeEnd!);
      await service.start(
          ({required onStage, required isCancelled}) => pipeline.generate(
              selectedCategories: selected,
              last30Days: identity.last30Days,
              profile: profile,
              weekStart: rangeStart,
              weekEnd: rangeEnd,
              explicitRange: rangeStart != null,
              rangeAllTime: identity.rangeAllTime,
              onStage: onStage,
              isCancelled: isCancelled,
              now: now,
              renderPdf: (snapshot, aiSummary, {required bool isRawFallback}) =>
                  buildReportPdfBytes(snapshot,
                      aiSummary: aiSummary,
                      isRawFallback: isRawFallback,
                      pdfTheme: pdfTheme),
              savePdf: defaultWeeklySavePdf,
              saveToDownloads: platformWeeklySaveToDownloads),
          request: identity);
      final ready = service.pendingShare;
      if (ready == null) return false;
      await _persistLatest(ready);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The page's latest-report persistence, mirrored exactly
  /// (the featured "Latest report" state a manual generation
  /// lands): same stamp guard, same store keys.
  Future<void> _persistLatest(ReportReady ready) async {
    final metrics = ready.computedMetrics ?? ready.snapshot.computedMetrics;
    if (metrics == null) return;
    final stamp = ready.snapshot.generationTimestampMs;
    final heldMs = await _store.getReportLastMetricsMs();
    if (stamp < heldMs) return;
    await _store.setReportLastMetricsMs(stamp);
    await _store.setReportLastMetricsJson(jsonEncode(metrics.raw));
    await _store.setReportLastPdfPath(ready.savedPath);
    await _store.setReportLastPdfName(ready.fileName);
  }
}

// ── Background runner ──────────────────────────────────────────

class AppointmentPrepBackgroundOutcome {
  /// Why the run stopped before the coordinator, when it did:
  /// 'owner-unverified' or 'error'. Null when the coordinator
  /// ran.
  final String? skippedReason;

  /// The coordinator's outcome, when it ran.
  final AppointmentPrepRunOutcome? coordinatorOutcome;

  const AppointmentPrepBackgroundOutcome(
      {this.skippedReason, this.coordinatorOutcome});
}

/// The page-free runner the existing WorkManager dispatcher
/// piggybacks (see daily_score_background.dart; the weekly
/// runner precedent). NO new task registration: each wake
/// re-projects the due entries.
///
/// Run order: resolve the stored session email FIRST; owner
/// unverified ⇒ abort, write nothing (the H1-04 discipline).
/// The coordinator then runs with sessionResolved = true; a
/// session that disappears between resolution and the pull
/// surfaces as a null pull inside the seams, which fail closed
/// (entitlement false / generation false) without posting
/// anything false.
class AppointmentPrepBackgroundRunner {
  AppointmentPrepBackgroundRunner(
      {required this._readSessionEmail,
      required this._warmHistoryStore,
      required this._buildCoordinator,
      DateTime Function()? now,
      void Function(String message)? log})
      : _now = now ?? DateTime.now,
        _log = log ?? debugPrint;

  final Future<String?> Function() _readSessionEmail;
  final Future<void> Function(String? email) _warmHistoryStore;
  final Future<AppointmentPrepCoordinator> Function() _buildCoordinator;
  final DateTime Function() _now;
  final void Function(String message) _log;

  factory AppointmentPrepBackgroundRunner.production() {
    final backend = TabsBackend();
    final store = SettingsStore();
    return AppointmentPrepBackgroundRunner(
        readSessionEmail: () => SessionStore().readEmail(),
        warmHistoryStore: (email) =>
            HealthHistoryStore.instance.warmFromDisk(currentEmail: email),
        buildCoordinator: () async => AppointmentPrepCoordinator.production(
            backend: backend, store: store));
  }

  /// Runs the appointment-prep check once. Never throws:
  /// background work fails silently by design (the page-open
  /// catch-up is the retry surface for every degraded outcome).
  Future<AppointmentPrepBackgroundOutcome> run() async {
    try {
      String? sessionEmail;
      try {
        sessionEmail = await _readSessionEmail();
      } catch (_) {
        sessionEmail = null;
      }
      if (sessionEmail == null || sessionEmail.trim().isEmpty) {
        return const AppointmentPrepBackgroundOutcome(
            skippedReason: 'owner-unverified');
      }
      await _warmHistoryStore(sessionEmail);
      final coordinator = await _buildCoordinator();
      final outcome =
          await coordinator.runDue(now: _now(), sessionResolved: true);
      _log('[AppointmentPrepBackground] run complete: '
          '${outcome.entries.length} due outcome(s)');
      return AppointmentPrepBackgroundOutcome(coordinatorOutcome: outcome);
    } catch (_) {
      return const AppointmentPrepBackgroundOutcome(skippedReason: 'error');
    }
  }
}
