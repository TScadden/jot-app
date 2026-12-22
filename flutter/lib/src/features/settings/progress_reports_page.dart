import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';

import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/appointment_prep.dart';
import 'package:tabs_lab/src/data/appointment_prep_background.dart';
import 'package:tabs_lab/src/data/appointment_prep_notification.dart';
import 'package:tabs_lab/src/data/clinician_report.dart';
import 'package:tabs_lab/src/data/clinician_report_pdf.dart';
import 'package:tabs_lab/src/data/downloads_saver.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_integration_copy.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/progress_report.dart';
import 'package:tabs_lab/src/data/progress_report_pdf.dart';
import 'package:tabs_lab/src/data/report_generation_journal.dart';
import 'package:tabs_lab/src/data/report_generation_service.dart';
import 'package:tabs_lab/src/data/report_ready_notification.dart';
import 'package:tabs_lab/src/data/weekly_automation.dart';
import 'package:tabs_lab/src/data/weekly_generation_claim.dart';
import 'package:tabs_lab/src/data/weekly_notification.dart';
import 'package:tabs_lab/src/data/weekly_production.dart';
import 'package:tabs_lab/src/data/weekly_report.dart';
import 'package:tabs_lab/src/data/weekly_report_v2.dart';
import 'package:tabs_lab/src/data/report_focus_client.dart';
import 'package:tabs_lab/src/features/settings/designed_report_view.dart';
import 'package:tabs_lab/src/features/settings/report_share_flow.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Progress Reports page (Settings → AI & Clinical Advocate →
/// Progress Reports). Renders inside the Settings scroll column;
/// the Settings top bar shows "Progress Reports".
///
/// Unified Report rebuild (Mock B v3): "Latest report" featured
/// card (the most recent completed report's own computedMetrics —
/// eyebrow, range chip, verdict headline, 4-stat grid, View
/// Report + Export PDF) → "Log activity by hour" card → "New
/// report" (range pills 7 days / 30 days / All Time / Custom,
/// All Time default; Custom opens the calendar bottom sheet) →
/// "All reports" list → "Prepare for an appointment" as ONE row
/// → the one-line disclaimer. ONE report exists at every range:
/// generation consumes the unified computedMetrics object, and
/// there is no raw/AI choice and no second export (Juno §3e —
/// the clinician one-pager retired as an artifact; its pipeline
/// params below remain only as inert seams for restored
/// journals). The per-category counts breakdown is NOT on this
/// screen: the founder's keep/drop call is still open (held
/// element — the build layout leaves a clean slot for it
/// between the hourly card and New report if he keeps it).
class ProgressReportsPage extends StatefulWidget {
  final SettingsProfileData profileData;

  /// RevenueCat can grant iOS Premium before the next profile pull.
  final bool revenueCatPremium;
  final VoidCallback? onViewPremiumPlans;
  final TabsBackend backend;
  final SettingsStore store;
  final HealthConnectService? healthConnectService;
  final ReminderNotificationService? notificationService;

  /// Round 65's extracted-text store (Settings passes its shared
  /// instance; defaults to the same singleton).
  final KnowledgeExtractionStore? knowledgeStore;

  /// Test seams: production uses Printing.sharePdf + a save into
  /// the app documents directory.
  final Future<void> Function(List<int> bytes, String fileName)? sharePdf;
  final Future<String> Function(List<int> bytes, String fileName)? savePdf;

  /// Test seam for the automatic Downloads copy (Juno Ruling 2):
  /// production uses [ReportDownloadsSaver] over the Health Connect
  /// bridge channel (MediaStore). Returns whether the copy landed;
  /// a throw is treated the same as a false return — a failed
  /// Downloads copy never blocks generation or sharing.
  final Future<bool> Function(List<int> bytes, String fileName)?
      saveToDownloads;
  final ReportGenerationPipeline? pipeline;

  /// Test seam for the Phase 1 item 3 one-page clinician report
  /// (defaults to a pipeline wired to the page's backend + the
  /// stored-score history).
  final ClinicianReportPipeline? clinicianPipeline;

  /// Phase 1 item 3, Q7 premium gate (applied at the VC 100109
  /// combine — the item-3 spec's crew assumption: the one-page
  /// clinician report is PREMIUM; the existing multi-page report
  /// is the free basic export and is untouched). Test seam for
  /// the entitlement check; production defaults to the server
  /// membership check ([TabsBackend.fetchMembership] — the same
  /// source the Health Coach / timeline gates use), fail-closed.
  final Future<bool> Function()? clinicianPremiumCheck;

  /// Test seam for the report-ready notification (founder
  /// request, Nov 9, 2026): posted when a generation completes
  /// while the user is not watching this page. Production builds
  /// a [LocalReportReadyNotifier] whose tap returns the user to
  /// the held share confirmation.
  final ReportReadyNotifier? reportReadyNotifier;

  /// The app-level generation owner (founder bug, Nov 9, 2026):
  /// Settings passes [ReportGenerationService.instance] so the
  /// run survives this page's disposal and completions can be
  /// presented on whatever screen is current. Null (tests that
  /// pump the page standalone) gives the page its own service —
  /// the pre-service isolation those tests were written against.
  final ReportGenerationService? generationService;

  // ── Weekly Report Package 1 seams ─────────────────────────────

  /// Test seam for the weekly entitlement check (production
  /// defaults to the Membership screen's own parse —
  /// [SettingsProfileData.fromPull] over the sync pull, the
  /// drawer gate's source of truth — fail-closed, with the
  /// lapsed state derived from a non-empty archive).
  final Future<WeeklyEntitlement> Function()? weeklyEntitlementCheck;

  /// Test seam for the weekly archive store.
  final WeeklyReportStore? weeklyStore;

  /// Test seam for the weekly generation service. Production
  /// builds a dedicated service whose ONLY notifier is a
  /// [WeeklySilentNotifier] — PR #55's report-ready notifier is
  /// never used on the weekly path (zero notifications).
  final ReportGenerationService? weeklyGenerationService;

  /// The silent notifier for the production weekly service
  /// (test seam so the recording sink can be asserted).
  final WeeklySilentNotifier? weeklyNotifier;

  /// Weekly Report Package 2: the AUTOMATIC weekly notification
  /// seam. Production builds a [LocalWeeklyNotifier] (the new
  /// `Weekly reports` channel — never the report-ready channel).
  /// This is separate from the weekly service's silent notifier:
  /// the service's hold-until-seen machinery never posts for a
  /// weekly run; the automation coordinator posts through THIS
  /// notifier, and only when the completeness bar passes.
  final WeeklyNotifier? weeklyAutoNotifier;

  /// Background Generation package: the cross-process claim seam
  /// for the automation coordinator. Production (Settings) passes
  /// the file-backed claim; null keeps the coordinator's
  /// permissive default (the shape every pre-existing page test
  /// was written against).
  final WeeklyGenerationClaim? weeklyClaim;

  /// Background Generation package (Juno BG-3): the
  /// background-access probe for the background-access ask.
  /// Returns true when the grant is verified present, false when
  /// verified absent, and null when unknown (probe failure —
  /// renders nothing). Production defaults to
  /// [HealthConnectService.hasBackgroundAccess] with a throw
  /// mapped to null.
  final Future<bool?> Function()? weeklyBackgroundAccessCheck;

  /// Clock seam for the weekly closed-week computation.
  final DateTime Function()? weeklyClock;

  const ProgressReportsPage({
    super.key,
    required this.profileData,
    required this.backend,
    required this.store,
    this.revenueCatPremium = false,
    this.onViewPremiumPlans,
    this.healthConnectService,
    this.notificationService,
    this.knowledgeStore,
    this.sharePdf,
    this.savePdf,
    this.saveToDownloads,
    this.pipeline,
    this.clinicianPipeline,
    this.clinicianPremiumCheck,
    this.reportReadyNotifier,
    this.generationService,
    this.weeklyEntitlementCheck,
    this.weeklyStore,
    this.weeklyGenerationService,
    this.weeklyNotifier,
    this.weeklyAutoNotifier,
    this.weeklyClaim,
    this.weeklyBackgroundAccessCheck,
    this.weeklyClock,
  });

  @override
  State<ProgressReportsPage> createState() => _ProgressReportsPageState();
}

/// Native appointment-reminder notification id (NotificationHelper
/// 770002). Note: 770002 sits INSIDE the event-counter hash range
/// (700000–799998) — the same accepted exposure as check-in 770001,
/// not its own disjoint block. Kept as native's id regardless.
const appointmentReminderId = 770002;

class _ProgressReportsPageState extends State<ProgressReportsPage>
    with WidgetsBindingObserver {
  // Display only; the API independently enforces the current entitlement.
  bool get _canGenerateReports => widget.profileData.isUnlimited ||
      widget.profileData.isAdmin || widget.revenueCatPremium;

  /// Unified range choice for "New report" (founder order):
  /// 7 days / 30 days / All Time / Custom. All Time is the
  /// DEFAULT selection.
  _RangeChoice _rangeChoice = _RangeChoice.allTime;

  /// Designed Report package: the saved generation-time PDF
  /// theme choice (Light default / Dark), loaded from the store
  /// at open and used by every generation from this page —
  /// including the weekly auto-generation this page triggers.
  ReportPdfThemeChoice _pdfTheme = ReportPdfThemeChoice.light;
  DateTime? _customStart;
  DateTime? _customEnd;

  /// The featured card's report: the most recent completed
  /// report's computedMetrics (persisted across opens).
  ComputedMetrics? _latestMetrics;
  String? _latestPdfPath;
  String? _latestPdfName;
  String? _persistedSharePath;

  List<QuickLogCategory> _categories = const [];
  List<QuickLogEntry> _entries = const [];
  bool _loaded = false;

  /// Labs AI Integration (SPEC §3b): the per-generation labs
  /// include toggle (Juno I-05/I-06). Defaults OFF on every
  /// screen open — the field initializer is the default, and
  /// [_generate] resets it to OFF when a generation completes,
  /// so a choice never carries to the next report. Rendered
  /// ONLY for Labs-access accounts (the profile's dev_access,
  /// through [LabsGate] — the existing Labs UI pattern).
  bool _includeLabs = false;

  /// The labs outcome of the most recent completed generation,
  /// read from its computedMetrics.labs status: 'included'
  /// (I-07 note), 'empty' (I-08), or 'failed' (I-11 + the two
  /// I-12 actions). Null when the generation did not request
  /// labs (the server omits the labs object entirely).
  String? _labsOutcomeStatus;

  int? _selectedHour;
  bool _showAttemptDetails = false;

  /// The generation's owner (see [ReportGenerationService]):
  /// stage, cancellation, and the held outcome are SERVICE state
  /// now — this page is a view of it, so leaving and returning
  /// shows the live run instead of a blank page. The two getters
  /// below keep the build code reading the same names.
  late final ReportGenerationService _service;
  late final ReportCompletionPresenter _pagePresenter;

  ReportStage? get _stage => _service.stage;
  String? get _failureMessage => _service.pendingFailure?.message;

  int _lastExportMs = 0;

  /// Appointment Prep Automation (Package B): the armed
  /// appointment-prep entries, loaded (migration + prune ride
  /// along) on page load and refreshed after every arm/delete
  /// and every catch-up run.
  List<AppointmentPrepEntry> _appointments = const [];

  /// The unified screen's single disclaimer line (Juno §6,
  /// byte-exact).
  static const unifiedDisclaimerLine =
      'Tabs is not a medical device. AI insights are informational only.';

  TabsBackend get _backend => widget.backend;

  // ── Weekly Report Package 1 state ─────────────────────────────

  /// The weekly generation's dedicated service: same run-closure
  /// / hold-until-seen / share pop-up behavior as the standard
  /// flow, but a SEPARATE instance with a silent notifier and an
  /// in-memory journal (the durable weekly record is the archive
  /// store; the standard service's journal key stays singleton-
  /// owned and is never written by weekly runs).
  late final ReportGenerationService _weeklyService;
  late final ReportCompletionPresenter _weeklyPresenter;
  late final WeeklyReportStore _weeklyStore;

  /// Weekly Report Package 2: the first-open automation
  /// coordinator (trigger / idempotency / fail-closed entitlement
  /// / evaluate / archive / conditional notify). Built in
  /// initState after the weekly service; nullable only so the
  /// service listener can read it before construction settles.
  WeeklyAutomationCoordinator? _weeklyAutomation;

  /// Null while the entitlement check is running (fail-closed:
  /// no weekly surface offers generation until it resolves).
  WeeklyEntitlement? _weeklyEntitlement;
  List<WeeklyArchiveRecord> _weeklyRecords = const [];

  /// The saved path of the weekly ready outcome already archived
  /// (the service listener fires repeatedly; archiving is once
  /// per outcome).
  String? _weeklyArchivedPath;

  /// Juno §a permission-needed state: the blocked generation's
  /// evaluation + record, shown in-app until dismissed with
  /// "Not now" (the archive entry stays, labeled Blocked).
  WeeklyEvaluation? _permissionEval;
  bool _permissionDismissed = false;

  /// Background Generation package: the extracted generation
  /// executor (weekly_production.dart) — the page's manual and
  /// automatic weekly runs both drive the weekly service through
  /// it, and the background runner drives the same executor
  /// page-free.
  late final WeeklyGenerationExecutor _weeklyExecutor;

  /// Juno background-access ask state (DISTINCT from the §a
  /// state above; Flag BG-1): null = unknown / not yet probed
  /// (renders nothing, BG-3); true = grant verified present
  /// (silent, BG-5); false = verified absent (the ask may render
  /// for a Premium user outside the dismissal window).
  bool? _bgAccess;
  int? _bgDismissedAtMs;

  @override
  void initState() {
    super.initState();
    // Analytics (Nov 28, 2026): the Reports screen becomes visible.
    Analytics.capture(AnalyticsEvent.screenViewed, properties: {
      'screen': AnalyticsScreen.reports.wireName,
    });
    _service = widget.generationService ??
        ReportGenerationService(notifier: widget.reportReadyNotifier);
    if (widget.generationService != null &&
        widget.reportReadyNotifier != null) {
      _service.useNotifier(widget.reportReadyNotifier!);
    }
    // VC 100131: bind the page's backend for the service's
    // cancel-invalidation DELETE (fire-and-forget).
    _service.useBackend(widget.backend);
    _pagePresenter = () {
      // Synchronous presentation from the completion, as the
      // page always did (a post-frame deferral can starve when
      // no frame is scheduled). The service only invokes this
      // while the page is registered — i.e. mounted — so the
      // context is live; the mounted check is belt-and-braces.
      if (!mounted) {
        _service.presentPendingShare();
        return;
      }
      presentReportShareConfirmation(
        context: context,
        service: _service,
        store: widget.store,
        sharePdf: widget.sharePdf,
      );
    };
    _service.addListener(_onServiceChanged);
    _service.registerPagePresenter(_pagePresenter);
    // Weekly Report Package 1: the dedicated weekly service.
    _weeklyStore = widget.weeklyStore ?? WeeklyReportStore();
    _weeklyService = widget.weeklyGenerationService ??
        ReportGenerationService(
          notifier: widget.weeklyNotifier ?? WeeklySilentNotifier(),
          journal: ReportGenerationJournal.inMemory({}),
        );
    _weeklyPresenter = () {
      if (!mounted) {
        _weeklyService.presentPendingShare();
        return;
      }
      presentReportShareConfirmation(
        context: context,
        service: _weeklyService,
        store: widget.store,
        sharePdf: widget.sharePdf,
      );
    };
    _weeklyService.addListener(_onWeeklyServiceChanged);
    _weeklyService.registerPagePresenter(_weeklyPresenter);
    // Background Generation package: the extracted executor —
    // its pipeline builder is THIS page's standard pipeline
    // (providers wired to the page's standard service, exactly
    // as the pre-extraction _startWeeklyGeneration used it).
    _weeklyExecutor = WeeklyGenerationExecutor(
      weeklyService: _weeklyService,
      pipelineBuilder: _standardPipeline,
      categoriesLoader: () async => _categories,
      profileLoader: () async => _profileInput,
      recordsLoader: () async => _weeklyRecords,
      savePdf: widget.savePdf ?? _defaultSave,
      saveToDownloads: widget.saveToDownloads ?? _platformSaveToDownloads,
      otherServiceGenerating: () => _service.isGenerating,
      fallbackCategories: (_) => _selected,
      pdfThemeLoader: () async => _pdfTheme,
    );
    // Weekly Report Package 2: the automation coordinator. Its
    // generation seam drives THIS page's weekly service (through
    // the executor), and it — not the service listener — archives
    // automatic runs and owns the bar-gated weekly notification.
    _weeklyAutomation = WeeklyAutomationCoordinator(
      checkEntitlement: _resolveWeeklyEntitlement,
      store: _weeklyStore,
      generate: _runAutoGeneration,
      notifier: widget.weeklyAutoNotifier ?? LocalWeeklyNotifier(),
      claim: widget.weeklyClaim,
    );
    WidgetsBinding.instance.addObserver(this);
    _load();
    _loadWeekly();
    _loadPdfTheme();
  }

  @override
  void dispose() {
    _service.unregisterPagePresenter(_pagePresenter);
    _service.removeListener(_onServiceChanged);
    _weeklyService.unregisterPagePresenter(_weeklyPresenter);
    _weeklyService.removeListener(_onWeeklyServiceChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// The page is a view of the service: any service change
  /// (stage, held outcome, a share stamped elsewhere) rebuilds
  /// it, and a share completed through the root presenter still
  /// lands its "Last exported" stamp here.
  void _onServiceChanged() {
    if (!mounted) return;
    final ready = _service.pendingShare;
    if (ready != null && _persistedSharePath != ready.savedPath) {
      _persistedSharePath = ready.savedPath;
      // Labs §3b: the completed generation's labs outcome drives
      // the I-07/I-08/I-11 notes in the New report card. A
      // generation that did not request labs carries no labs
      // object and clears the note.
      _labsOutcomeStatus =
          (ready.computedMetrics ?? ready.snapshot.computedMetrics)
              ?.labs
              ?.status;
      unawaited(_persistLatest(ready));
    }
    setState(() {
      if (_service.lastExportMs > _lastExportMs) {
        _lastExportMs = _service.lastExportMs;
      }
    });
  }

  /// Persists a completed report as the featured "Latest
  /// report" (its computedMetrics + saved PDF) when it is at
  /// least as new as the one already held.
  Future<void> _persistLatest(ReportReady ready) async {
    final metrics =
        ready.computedMetrics ?? ready.snapshot.computedMetrics;
    if (metrics == null) return;
    final stamp = ready.snapshot.generationTimestampMs;
    final heldMs = await widget.store.getReportLastMetricsMs();
    if (stamp < heldMs) return;
    await widget.store.setReportLastMetricsMs(stamp);
    await widget.store
        .setReportLastMetricsJson(jsonEncode(metrics.raw));
    await widget.store.setReportLastPdfPath(ready.savedPath);
    await widget.store.setReportLastPdfName(ready.fileName);
    if (!mounted) return;
    setState(() {
      _latestMetrics = metrics;
      _latestPdfPath = ready.savedPath;
      _latestPdfName = ready.fileName;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _service.handleResumed();
      // Weekly Report Package 1: the weekly service holds its
      // own completions the same way — an away completion's
      // share confirmation presents on return, exactly as the
      // standard flow's does.
      _weeklyService.handleResumed();
      // Weekly Report Package 2: returning to the app with this
      // surface mounted is an app open — re-run the automation
      // check (a pure read unless a week is due and ungenerated).
      unawaited(_maybeAutoWeekly());
      // Background Generation package: a return is also the
      // re-verify point for the background-access ask (BG-4 —
      // returning from Health Connect settings with the grant
      // now present removes the ask in the same render).
      unawaited(_refreshBgAskState());
    }
  }

  Future<void> _load() async {
    final results = await Future.wait<dynamic>([
      _backend.fetchLogCategories(),
      _backend.fetchLogEntryDtos(),
      widget.store.getReportLastExportMs(),
      _loadAppointments(),
      widget.store.getReportLastMetricsJson(),
      widget.store.getReportLastPdfPath(),
      widget.store.getReportLastPdfName(),
    ]);
    if (!mounted) return;
    ComputedMetrics? latest;
    final metricsJson = results[4] as String?;
    if (metricsJson != null) {
      try {
        final decoded = jsonDecode(metricsJson);
        if (decoded is Map<String, dynamic>) {
          latest = ComputedMetrics.tryParse(decoded);
        }
      } catch (_) {
        latest = null;
      }
    }
    setState(() {
      _categories = results[0] as List<QuickLogCategory>;
      _entries = results[1] as List<QuickLogEntry>;
      _lastExportMs = results[2] as int;
      _appointments = results[3] as List<AppointmentPrepEntry>;
      _latestMetrics = latest;
      _latestPdfPath = results[5] as String?;
      _latestPdfName = results[6] as String?;
      _loaded = true;
    });
    // VC 100129 (R5-9): a generation interrupted by process
    // death auto-starts ONCE from its persisted request
    // identity, framed "Starting your report again". If the
    // auto-start cannot proceed, the interrupted surface below
    // (R5-1–R5-3) is what renders instead.
    final interrupted = _service.interruptedEntry;
    if (_canGenerateReports && interrupted != null &&
        !_service.autoRestoreAttempted) {
      unawaited(
          _service.autoRestoreInterrupted(_buildRun(interrupted.request)));
    }
    // Weekly Report Package 2: the automation check needs the
    // loaded categories (its generation run is built from them);
    // _loadWeekly fires the same check, and whichever lands
    // second finds the coordinator's guards already settled.
    unawaited(_maybeAutoWeekly());
    // Appointment Prep Automation (Package B): the page-open
    // catch-up checkpoint, beside the weekly one — a due armed
    // entry whose background wake never landed (or landed
    // without generating) generates here instead.
    unawaited(_maybeAutoAppointmentPrep());
  }

  /// Builds the service run for a persisted request identity
  /// (restore / retry paths): selections resolve from the
  /// identity against the page's loaded categories.
  ReportGenerationRun _buildRun(ReportRequestIdentity identity) {
    final focus = ReportFocus.fromKey(identity.focusKey);
    final selected = resolveReportCategories(
        _categories, focus, identity.categoryIds.toSet());
    if (identity.kind == 'clinician') {
      final pipeline = _clinicianPipeline();
      return ({required onStage, required isCancelled}) => pipeline.generate(
            selectedCategories: selected,
            last30Days: identity.last30Days,
            profile: _profileInput,
            onStage: onStage,
            isCancelled: isCancelled,
            renderPdf: (data) async => buildClinicianPdfBytes(data,
                fonts: await loadClinicianPdfFonts()),
            savePdf: widget.savePdf ?? _defaultSave,
            saveToDownloads:
                widget.saveToDownloads ?? _platformSaveToDownloads,
          );
    }
    final pipeline = _standardPipeline();
    final rangeStart = identity.rangeStart == null
        ? null
        : DateTime.tryParse(identity.rangeStart!);
    final rangeEnd = identity.rangeEnd == null
        ? null
        : DateTime.tryParse(identity.rangeEnd!);
    return ({required onStage, required isCancelled}) => pipeline.generate(
          selectedCategories: selected,
          last30Days: identity.last30Days,
          profile: _profileInput,
          weekStart: rangeStart,
          weekEnd: rangeEnd,
          explicitRange: rangeStart != null,
          rangeAllTime: identity.rangeAllTime,
          onStage: onStage,
          isCancelled: isCancelled,
          renderPdf: (snapshot, aiSummary,
                  {required bool isRawFallback}) =>
              buildReportPdfBytes(snapshot,
                  aiSummary: aiSummary,
                  isRawFallback: isRawFallback,
                  pdfTheme: _pdfTheme),
          savePdf: widget.savePdf ?? _defaultSave,
          saveToDownloads: widget.saveToDownloads ?? _platformSaveToDownloads,
        );
  }

  ReportRequestIdentity _identityFor({
    required String kind,
    DateTime? rangeStart,
    DateTime? rangeEnd,
    bool rangeAllTime = false,
  }) =>
      ReportRequestIdentity(
        kind: kind,
        focusKey: ReportFocus.health.key,
        last30Days: _rangeChoice == _RangeChoice.thirtyDays,
        categoryIds: _selected.map((c) => c.id).toList(),
        rangeStart: rangeStart == null ? null : _isoDay(rangeStart),
        rangeEnd: rangeEnd == null ? null : _isoDay(rangeEnd),
        rangeAllTime: rangeAllTime,
      );

  static String _isoDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  ReportGenerationPipeline _standardPipeline({bool includeLabs = false}) =>
      widget.pipeline ??
      ReportGenerationPipeline(
        // Labs §3b: the per-generation labs authorization for
        // pipelines built by a manual generation. Every other
        // builder call site (weekly executor, restore/retry,
        // appointment prep) takes the default OFF.
        includeLabs: includeLabs,
        collector: ReportDataCollector(
          backend: _backend,
          hc: widget.healthConnectService ?? HealthConnectService(),
          documentsLoader: () async {
            final pull = await _backend.fetchSyncPull();
            final docs = KnowledgeDocumentMeta.listFromPull(pull);
            if (docs.isEmpty) return const [];
            final store =
                widget.knowledgeStore ?? KnowledgeExtractionStore.instance;
            await store.load(await _backend.readEmail());
            return [
              for (final d in docs)
                // Labs (DRAFT) D3: aiTextFor withholds lab text from AI.
                if (store.aiTextFor(d.id) case final t?
                    when t.trim().isNotEmpty)
                  t,
            ];
          },
        ),
        backend: _backend,
        // T1-2 save hook: the journal records the exact artifact
        // path the moment the save lands inside the pipeline.
        onArtifactSaved: _service.noteArtifactSaved,
        // VC 100131: the pipeline reads the generation's wire
        // identity + pickup controls from the service, which
        // owns the mint/reuse rule and rotates them per start()
        // (the clinician pipeline makes no /report call — its
        // generations carry the identity through the journal
        // record the shared service writes for both kinds).
        reportGenerationIdProvider: () =>
            _service.currentReportGenerationId,
        checkPickupFirstProvider: () => _service.currentCheckPickupFirst,
        pickupCheckIdProvider: () => _service.currentPickupCheckId,
        generationInvalidatedProvider: () =>
            _service.currentGenerationInvalidated,
        // Pickup reconciliation: a narrative the service's
        // one-shot probe already collected for a held/restored
        // decision (consuming the server's held row) is handed
        // to the leg through this seam instead of re-fetched.
        prefetchedNarrativeProvider: _service.takePrefetchedNarrative,
      );

  ClinicianReportPipeline _clinicianPipeline() =>
      widget.clinicianPipeline ??
      ClinicianReportPipeline(
        collector: ReportDataCollector(
          backend: _backend,
          hc: widget.healthConnectService ?? HealthConnectService(),
        ),
        clinicianCollector: ClinicianReportCollector(
          scoreLoader: () async {
            final days = await HealthHistoryStore.instance.readAll();
            return {
              for (final e in days.entries)
                if (e.value.hasMinimumScore) e.key: e.value.dailyScore!,
            };
          },
          eventsLoader: () => _backend.fetchMedicationChangeEvents(),
          categoriesLoader: () => _backend.fetchLogCategories(),
        ),
        onArtifactSaved: _service.noteArtifactSaved,
      );

  /// The unified report's category selection: the health set,
  /// as the pre-unification default always was (the report-type
  /// pills are retired — ONE report).
  List<QuickLogCategory> get _selected =>
      resolveReportCategories(
          _categories, ReportFocus.health, const <String>{});

  ReportProfileInput get _profileInput =>
      reportProfileInputFromSettings(widget.profileData);

  Future<String> _defaultSave(List<int> bytes, String fileName) async {
    // The saved copy lands in the app documents directory; the
    // share sheet shares the same bytes. The automatic Downloads
    // copy is a SEPARATE step over the same bytes (Juno Ruling 2 —
    // see [_defaultSaveToDownloads]); this app-private save is
    // unchanged.
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// The automatic Downloads copy (Juno Ruling 2): the bridge
  /// plugin's MediaStore writer (the CSV bridge's channel, extended
  /// with a byte hand-off — see downloads_saver.dart). Never throws:
  /// the saver reports failure as false.
  Future<bool> _defaultSaveToDownloads(
          List<int> bytes, String fileName) =>
      ReportDownloadsSaver.instance.savePdf(bytes: bytes, fileName: fileName);

  /// [_defaultSaveToDownloads] on Android; null (no Downloads step)
  /// where the Downloads copy does not exist (iOS).
  Future<bool> Function(List<int> bytes, String fileName)?
      get _platformSaveToDownloads =>
          reportDownloadsCopySupported ? _defaultSaveToDownloads : null;

  /// Unified generation over the selected range (Juno §3e:
  /// every entry point — New report, the appointment row, the
  /// drawer entry — lands in this same flow).
  ///
  /// Labs §3b: [labsOverride] is the I-11 retry pair's explicit
  /// choice ("Try again" regenerates with labs ON; "Make it
  /// without lab results" with labs OFF); a plain Generate tap
  /// takes the toggle's current state. Either way the toggle
  /// returns to OFF when the generation completes — the
  /// authorization is per-generation and never sticky.
  Future<void> _generate({bool? labsOverride}) async {
    if (!_canGenerateReports || _service.isGenerating) return;
    final includeLabs = labsOverride ?? _includeLabs;
    setState(() => _labsOutcomeStatus = null);
    DateTime? rangeStart;
    DateTime? rangeEnd;
    var rangeAllTime = false;
    var last30 = false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (_rangeChoice) {
      case _RangeChoice.sevenDays:
        rangeEnd = today;
        rangeStart = DateTime(today.year, today.month, today.day - 6);
      case _RangeChoice.thirtyDays:
        last30 = true;
      case _RangeChoice.allTime:
        rangeAllTime = true;
      case _RangeChoice.custom:
        if (_customStart == null || _customEnd == null) return;
        rangeStart = _customStart;
        rangeEnd = _customEnd;
    }
    final identity = _identityFor(
      kind: 'standard',
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      rangeAllTime: rangeAllTime,
    );
    final pipeline = _standardPipeline(includeLabs: includeLabs);
    // The service owns the run from here: it survives this
    // page's disposal, holds the outcome, and routes its
    // presentation (see ReportGenerationService).
    await _service.start(
      ({required onStage, required isCancelled}) => pipeline.generate(
        selectedCategories: _selected,
        last30Days: last30,
        profile: _profileInput,
        weekStart: rangeStart,
        weekEnd: rangeEnd,
        explicitRange: rangeStart != null,
        rangeAllTime: rangeAllTime,
        onStage: onStage,
        isCancelled: isCancelled,
        renderPdf: (snapshot, aiSummary,
                {required bool isRawFallback}) =>
            buildReportPdfBytes(snapshot,
                aiSummary: aiSummary,
                isRawFallback: isRawFallback,
                pdfTheme: _pdfTheme),
        savePdf: widget.savePdf ?? _defaultSave,
        saveToDownloads: widget.saveToDownloads ?? _platformSaveToDownloads,
      ),
      request: identity,
    );
    // I-06: the labs authorization applied to this report only —
    // the toggle returns to OFF now that the generation is done.
    if (mounted) setState(() => _includeLabs = false);
  }

  // ── Weekly Report Package 1 ───────────────────────────────────

  Future<void> _loadWeekly() async {
    final records = await _weeklyStore.readAll();
    if (!mounted) return;
    setState(() => _weeklyRecords = records);
    final entitlement = await _resolveWeeklyEntitlement();
    if (!mounted) return;
    setState(() => _weeklyEntitlement = entitlement);
    // Background Generation package: probe the background grant
    // for the Juno ask (Premium surfaces only need the answer,
    // but the probe is read-only and fail-closed either way).
    unawaited(_refreshBgAskState());
    // Weekly Report Package 2: opening this surface is the
    // first-open automation check point.
    unawaited(_maybeAutoWeekly());
  }

  /// The weekly entitlement resolution — the extracted resolver
  /// in weekly_production.dart (the background runner resolves
  /// through the same function). Fail-closed; lapsed derives
  /// from this page's loaded archive records.
  Future<WeeklyEntitlement> _resolveWeeklyEntitlement() =>
      resolveWeeklyEntitlement(
        overrideCheck: widget.weeklyEntitlementCheck,
        // F-A (Vera ruling, Nov 30, 2026): the SAME source of
        // truth as the drawer gate and the Membership screen —
        // [SettingsProfileData.fromPull] over the sync pull
        // (`isUnlimited || isAdmin`). The old one-signal
        // fetchMembership check re-gated admin-only accounts
        // here, one level past the fixed drawer. A null pull
        // parses to the honest defaults (isUnlimited false) —
        // fail-closed, as before.
        isUnlimitedCheck: () async => SettingsProfileData.fromPull(
              await _backend.fetchSyncPull(),
            ).isUnlimited,
        hasArchiveRecords: () async => _weeklyRecords.isNotEmpty,
      );

  /// Background Generation package — the background-access ask's
  /// probe (Juno BG-3): only a VERIFIED absent result may render
  /// the ask; a probe failure / unknown renders nothing. Also
  /// loads the persisted dismissal stamp (BG-4).
  Future<void> _refreshBgAskState() async {
    final dismissedAt = await widget.store.getWeeklyBgAskDismissedAtMs();
    bool? access;
    try {
      final check = widget.weeklyBackgroundAccessCheck;
      if (check != null) {
        access = await check();
      } else {
        access = await (widget.healthConnectService ??
                HealthConnectService())
            .hasBackgroundAccess();
      }
    } catch (_) {
      access = null; // unknown — never claimed absent (BG-3)
    }
    if (!mounted) return;
    setState(() {
      _bgDismissedAtMs = dismissedAt;
      _bgAccess = access;
    });
  }

  /// Whether the background-access ask renders right now (Juno
  /// §a notes 2–5): Premium only, verified-absent grant, outside
  /// the 28-day dismissal window. Granted is silent (BG-5).
  bool get _bgAskVisible {
    if (_weeklyEntitlement != WeeklyEntitlement.premium) return false;
    if (_bgAccess != false) return false;
    final dismissedAt = _bgDismissedAtMs;
    if (dismissedAt != null) {
      final now = widget.weeklyClock?.call() ?? DateTime.now();
      final dismissed =
          DateTime.fromMillisecondsSinceEpoch(dismissedAt);
      if (now.difference(dismissed) < weeklyBgDismissalWindow) {
        return false;
      }
    }
    return true;
  }

  Future<void> _dismissBgAsk() async {
    final now = widget.weeklyClock?.call() ?? DateTime.now();
    await widget.store
        .setWeeklyBgAskDismissedAtMs(now.millisecondsSinceEpoch);
    if (!mounted) return;
    setState(() => _bgDismissedAtMs = now.millisecondsSinceEpoch);
  }

  /// The ask's primary action: the existing Health Connect
  /// settings route, foreground only (BG-6); on return the grant
  /// is re-checked and a granted ask is removed in the same
  /// render (BG-4). Returning without granting is NOT a
  /// dismissal and starts no window.
  Future<void> _openBgHealthConnectSettings() async {
    await _openHealthConnectSettings();
    await _refreshBgAskState();
  }

  void _onWeeklyServiceChanged() {
    if (!mounted) return;
    // Weekly Report Package 2: while an AUTOMATIC run is in
    // flight, the coordinator is the archiver for its completion
    // (it evaluates with the automation's Flag 1 bound and owns
    // the notification gate) — this listener must not archive
    // the same outcome a second time under the manual rules.
    if (_weeklyAutomation?.inFlight ?? false) {
      setState(() {});
      return;
    }
    final ready = _weeklyService.pendingShare;
    if (ready != null && _weeklyArchivedPath != ready.savedPath) {
      _weeklyArchivedPath = ready.savedPath;
      unawaited(_archiveWeekly(ready));
    }
    setState(() {});
  }

  /// Archives a finished weekly generation: evaluates the
  /// completeness bar over its snapshot and persists the PDF's
  /// record (the PDF itself was saved by the pipeline's save
  /// step). A blocked outcome raises the Juno §a
  /// permission-needed state.
  Future<void> _archiveWeekly(ReportReady ready) async {
    final snapshot = ready.snapshot;
    if (snapshot.weekStart == null || snapshot.weekEnd == null) return;
    final window = WeeklyWeekWindow(snapshot.weekStart!, snapshot.weekEnd!);
    final previous = WeeklyReportStore.previousOf(_weeklyRecords, window);
    final evaluation = evaluateWeeklyCompleteness(
      snapshot: snapshot,
      week: window,
      generationCompleted: true,
      previousWeek: previous,
    );
    final record = WeeklyArchiveRecord(
      weekStartKey: window.startKey,
      weekEndKey: window.endKey,
      generatedAtMs: snapshot.generationTimestampMs,
      fileName: ready.fileName,
      savedPath: ready.savedPath,
      label: evaluation.label,
      blockedSections: evaluation.blockedSections,
      dailyScoreDays: evaluation.dailyScoreDays,
      sleepNights: evaluation.sleepNights,
      loggedDays: evaluation.loggedDays,
      completeDays: evaluation.completeDays,
      avgScoreCompleteDays: evaluation.avgScoreCompleteDays,
    );
    final records = await _weeklyStore.upsert(record);
    unawaited(_persistLatest(ready));
    if (!mounted) return;
    setState(() {
      _weeklyRecords = records;
      // Juno §d Flag 3: the permission-needed state fires ONLY
      // on a verified permissionDenied outcome — never on an
      // availability contradiction, whose denial claim the
      // week's own data refutes (its archive entry still
      // labels Blocked; the state and its "permission wasn't
      // granted" body stay unfired).
      if (evaluation.blockedSections.isNotEmpty &&
          !evaluation.contradiction) {
        _permissionEval = evaluation;
        _permissionDismissed = false;
      }
    });
  }

  /// Weekly Report Package 2 — the automation check, fired when
  /// this surface opens and again on lifecycle resume. The
  /// coordinator owns the decision (due week, archive
  /// idempotency, fail-closed entitlement, evaluation, archive,
  /// bar-gated notification); this method only reflects a
  /// generated outcome into the page: the refreshed archive and,
  /// for a verified-denial block, the Juno §a permission-needed
  /// state (Flag 3 — never on a contradiction).
  Future<void> _maybeAutoWeekly() async {
    final automation = _weeklyAutomation;
    if (automation == null || !_loaded) return;
    final now = widget.weeklyClock?.call() ?? DateTime.now();
    final outcome = await automation.maybeGenerate(now: now);
    if (!mounted || outcome.record == null) return;
    // The coordinator archived this outcome; keep the service
    // listener's once-guard in step so a later service change
    // cannot archive the same completion a second time.
    _weeklyArchivedPath = outcome.record!.savedPath;
    final records = await _weeklyStore.readAll();
    if (!mounted) return;
    setState(() {
      _weeklyRecords = records;
      final evaluation = outcome.evaluation;
      if (evaluation != null &&
          evaluation.blockedSections.isNotEmpty &&
          !evaluation.contradiction) {
        _permissionEval = evaluation;
        _permissionDismissed = false;
      }
    });
  }

  /// The coordinator's generation seam — the extracted
  /// executor's seam (weekly_production.dart), which the
  /// background runner also drives page-free.
  Future<WeeklyGenerationResult?> _runAutoGeneration(
          WeeklyWeekWindow week, DateTime now) =>
      _weeklyExecutor.runAutoGeneration(week, now);

  /// Tapping an archive entry opens/shares the stored PDF (the
  /// existing share flow's share function; production defaults
  /// to Printing.sharePdf, exactly as the share confirmation).
  Future<void> _openWeeklyRecord(WeeklyArchiveRecord record) async {
    try {
      final bytes = await File(record.savedPath).readAsBytes();
      final shareFn = widget.sharePdf ??
          (b, name) =>
              Printing.sharePdf(bytes: Uint8List.fromList(b), filename: name);
      await shareFn(bytes, record.fileName);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text('Could not open this weekly report.')));
      }
    }
  }

  Future<void> _openHealthConnectSettings() async {
    try {
      await (widget.healthConnectService ?? HealthConnectService())
          .openHealthConnectSettings();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text('Could not open Health Connect settings')));
      }
    }
  }

  // Completion handling lives in ReportGenerationService (the
  // run's owner) and report_share_flow.dart (the share
  // confirmation, presented by whichever presenter the service
  // routes to — this page, or the app-root presenter when the
  // user is elsewhere in the app). PR #55's semantics carry over
  // unchanged: watched completion presents directly; a
  // backgrounded completion posts the report-ready notification
  // and holds the confirmation for resume / notification tap;
  // cancelled and failed outcomes notify nothing, and a failure
  // renders inline below from the service's held outcome.

  // ── Appointment prep (Package B) ──────────────────────────────

  /// The prep store over the page's settings store.
  AppointmentPrepStore get _prepStore => AppointmentPrepStore(widget.store);

  /// The Events linker over the page's backend + store (the
  /// fresh-transform push discipline — see appointment_prep.dart).
  AppointmentEventLinker get _prepLinker =>
      AppointmentEventLinker(backend: _backend, settings: widget.store);

  /// Notification cancellation for prep: the page's reminder
  /// service when one is wired (tests), else the prep notifier
  /// itself. Cancels are best-effort in both worlds.
  Future<void> _cancelPrepNotification(int id) async {
    final notifs = widget.notificationService;
    if (notifs != null) {
      try {
        await notifs.cancel(id);
      } catch (_) {}
      return;
    }
    await LocalAppointmentPrepNotifier().cancel(id);
  }

  /// Loads the armed list (migration + prune ride along inside
  /// the store load; the migration's Events link and the legacy
  /// 770002 cancel are wired here).
  Future<List<AppointmentPrepEntry>> _loadAppointments() =>
      _prepStore.load(
        now: DateTime.now(),
        linkEvent: _prepLinker.link,
        cancelNotification: _cancelPrepNotification,
      );

  /// The identity snapshotted at pick time: the page's current
  /// New Report state (range choice + health selection), exactly
  /// the identity a manual generation would run with right now.
  ReportRequestIdentity _identityForCurrentPageState() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? rangeStart;
    DateTime? rangeEnd;
    var rangeAllTime = false;
    switch (_rangeChoice) {
      case _RangeChoice.sevenDays:
        rangeEnd = today;
        rangeStart = DateTime(today.year, today.month, today.day - 6);
      case _RangeChoice.thirtyDays:
        break;
      case _RangeChoice.allTime:
        rangeAllTime = true;
      case _RangeChoice.custom:
        rangeStart = _customStart;
        rangeEnd = _customEnd;
    }
    return _identityFor(
      kind: 'standard',
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      rangeAllTime: rangeAllTime,
    );
  }

  /// Picking a date ARMS it immediately (no confirm step): the
  /// entry persists with the current page state's identity
  /// snapshot, and the Events link runs. Re-picking an armed
  /// day updates that entry in place.
  Future<void> _armAppointment(DateTime picked) async {
    try {
      final entries = await _prepStore.arm(
        day: DateTime(picked.year, picked.month, picked.day),
        identity: _identityForCurrentPageState(),
        now: DateTime.now(),
        linkEvent: _prepLinker.link,
        cancelNotification: _cancelPrepNotification,
      );
      if (mounted) setState(() => _appointments = entries);
    } catch (_) {
      // A store save failure must surface (Juno §5 flag 5): link
      // failures are swallowed inside arm() by design, so a throw
      // reaching here is the save itself. Juno-approved text.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: kAppSnackBarDuration,
            content:
                Text('Could not save that appointment date. Try again.')));
      }
    }
  }

  /// Per-day delete: removes the entry and cancels its
  /// notification. The linked Event Counter is NEVER touched.
  Future<void> _deleteAppointment(AppointmentPrepEntry entry) async {
    final entries = await _prepStore.remove(
      entry.id,
      now: DateTime.now(),
      cancelNotification: _cancelPrepNotification,
    );
    if (mounted) setState(() => _appointments = entries);
  }

  /// The page-open catch-up: runs the production coordinator
  /// (the same seams as the background runner) over the armed
  /// list. The session verdict comes from the backend's stored
  /// session email — unresolvable ⇒ fail closed, nothing posts.
  Future<void> _maybeAutoAppointmentPrep() async {
    if (!_loaded) return;
    try {
      final email = await _backend.readEmail();
      final coordinator = AppointmentPrepCoordinator.production(
        backend: _backend,
        store: widget.store,
        healthConnectService: widget.healthConnectService,
      );
      final outcome = await coordinator.runDue(
        now: DateTime.now(),
        sessionResolved: email != null && email.trim().isNotEmpty,
      );
      if (!mounted) return;
      if (outcome.entries.isNotEmpty) {
        final entries = await _loadAppointments();
        if (mounted) setState(() => _appointments = entries);
      }
    } catch (_) {
      // The catch-up is best-effort: the background runner and
      // the next open are the retry surfaces.
    }
  }

  /// The human date label for an armed day (Juno §5 flag 2):
  /// `{Mon D}` — e.g. `Dec 10` — with the year appended when it
  /// differs from the current year. Falls back to the raw ISO
  /// day when it does not parse.
  String _appointmentDateLabel(String dateIso) {
    final day = parseAppointmentDay(dateIso);
    if (day == null) return dateIso;
    final base = shortDateLabel(dateIso);
    return day.year != DateTime.now().year ? '$base, ${day.year}' : base;
  }

  /// The armed row's focus/range summary, from the entry's
  /// snapshotted identity.
  String _appointmentSummary(AppointmentPrepEntry entry) {
    final identity = entry.identity;
    final focus = ReportFocus.fromKey(identity.focusKey).label;
    final String range;
    if (identity.rangeAllTime) {
      range = 'All time';
    } else if (identity.rangeStart != null && identity.rangeEnd != null) {
      range = rangeShortLabel(identity.rangeStart!, identity.rangeEnd!);
    } else if (identity.last30Days) {
      range = 'Last 30 days';
    } else {
      range = 'Custom range';
    }
    return '$focus · $range';
  }

  // ── Build ───────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final generating = _stage != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_latestMetrics != null) ...[
          // Juno §6.3: the featured card carries the "Latest
          // report" section label above it (Mock B v3).
          _sectionLabel('Latest report'),
          const SizedBox(height: 12),
          _featuredCard(_latestMetrics!),
          const SizedBox(height: 16),
        ],
        _hourlyCard(),
        const SizedBox(height: 16),
        _newReportCard(generating),
        if (_bgAskVisible) ...[
          const SizedBox(height: 16),
          _bgAskCard(),
        ],
        if (_permissionEval != null && !_permissionDismissed) ...[
          const SizedBox(height: 16),
          _permissionCard(_permissionEval!),
        ],
        const SizedBox(height: 16),
        _allReportsCard(),
        const SizedBox(height: 16),
        _appointmentRow(),
        const SizedBox(height: 12),
        Text(unifiedDisclaimerLine,
            style: TextStyle(
                color:
                    NotelColors.textSecondary.withValues(alpha: 0.75),
                fontSize: 11)),
      ],
    );
  }

  Widget _card(List<Widget> children, {BoxBorder? border}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: border,
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }

  Widget _sectionLabel(String text) => Text(text,
      style: const TextStyle(
          color: NotelColors.primary,
          fontSize: 12,
          fontWeight: FontWeight.w600));

  // ── Latest report (featured card, Mock B v3) ──────────────────

  Widget _featuredCard(ComputedMetrics m) {
    final tiles = featuredStatTiles(m);
    return Container(
      key: const Key('progress_featured_card'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: NotelColors.primary.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Mock B v3 hierarchy: date line + range chip, then
          // the verdict, then the eyebrow directly above the
          // stat grid.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(m.rangeShort,
                    style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: NotelColors.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(rangeChipText(m),
                    style: const TextStyle(
                        color: NotelColors.primary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.3)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // The verdict is the report's OWN headline from its
          // computedMetrics — never invented copy. It is the
          // card's prominent line: 20px, bold, upright.
          Text(m.headline,
              style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  height: 1.25)),
          const SizedBox(height: 14),
          // The eyebrow sits directly above the stat grid
          // (Mock B v3: 11.5px, 800, uppercase, letterspaced —
          // the uppercase is a render transform, like the
          // mock's CSS text-transform; the copy itself is
          // lastReportEyebrow's ruled form).
          Text(lastReportEyebrow(m).toUpperCase(),
              style: const TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.4)),
          const SizedBox(height: 9),
          for (var r = 0; r < 2; r++) ...[
            if (r > 0) const SizedBox(height: 10),
            Row(children: [
              for (var c = 0; c < 2; c++) ...[
                if (c > 0) const SizedBox(width: 10),
                Expanded(child: _statTile(tiles[r * 2 + c])),
              ],
            ]),
          ],
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
              child: SizedBox(
                height: 44,
                child: ElevatedButton(
                  key: const Key('progress_featured_view'),
                  onPressed: () => _viewReport(m),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: NotelColors.primary,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text('View Report',
                      style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.bold)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 44,
                child: OutlinedButton(
                  key: const Key('progress_featured_export'),
                  onPressed:
                      _latestPdfPath == null ? null : _exportLatestPdf,
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: NotelColors.primary),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Export PDF',
                      style: TextStyle(
                          color: NotelColors.primary,
                          fontSize: 13,
                          fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _statTile((String, String) tile) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: NotelColors.surfaceHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tile.$1,
              style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 11)),
          const SizedBox(height: 2),
          Text(tile.$2,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Future<void> _loadPdfTheme() async {
    final saved = await widget.store.getReportPdfTheme();
    if (!mounted) return;
    setState(() => _pdfTheme = ReportPdfThemeChoice.fromSaved(saved));
    // Mason's preferences endpoint: the SERVER-saved theme is
    // the governing preference (it also governs server-side
    // generation), so it wins over the on-device copy when the
    // fetch succeeds; the local copy is refreshed from it.
    try {
      final prefs = await fetchReportPreferences(_backend);
      if (prefs == null || !mounted) return;
      final serverTheme = ReportPdfThemeChoice.fromSaved(prefs.theme);
      await widget.store.setReportPdfTheme(serverTheme.savedValue);
      if (!mounted) return;
      setState(() => _pdfTheme = serverTheme);
    } catch (_) {
      // The on-device copy already applied above stands.
    }
  }

  Future<void> _pickPdfTheme(ReportPdfThemeChoice choice) async {
    setState(() => _pdfTheme = choice);
    await widget.store.setReportPdfTheme(choice.savedValue);
    // The server preference is the governing copy (Mason's GET
    // resolves it for every generation); the local write above
    // is the offline copy. A failed PUT leaves the local choice
    // in effect on this device.
    await saveReportThemePreference(_backend, choice.savedValue);
  }

  /// Focus correction (ACCEPTANCE §5): the correction is saved
  /// on-device immediately and sent to the server preference
  /// endpoint through the client wrapper (see
  /// report_focus_client.dart — the route slots in there when
  /// Mason's server lane reports it). Copy Juno-ruled Dec 1, 2026
  /// (approved as drafted).
  Future<void> _saveFocusCorrection(List<String> labels) async {
    await widget.store.setReportFocusLabels(labels);
    final serverSaved = await saveReportFocusCorrection(_backend, labels);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: kAppSnackBarDuration,
      content: Text(serverSaved
          ? 'Focus saved. Later reports will use it.'
          : 'Focus saved on this device. Later reports will use it.'),
    ));
  }

  void _viewReport(ComputedMetrics m) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => DesignedReportPage(
        metrics: m,
        onFocusCorrection: _saveFocusCorrection,
      ),
    ));
  }

  Future<void> _exportLatestPdf() async {
    final path = _latestPdfPath;
    if (path == null) return;
    try {
      final bytes = await File(path).readAsBytes();
      final shareFn = widget.sharePdf ??
          (b, name) =>
              Printing.sharePdf(bytes: Uint8List.fromList(b), filename: name);
      await shareFn(bytes, _latestPdfName ?? 'Tabs_Report.pdf');
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text('Could not open this report.')));
      }
    }
  }

  // ── Log activity by hour (founder keeper) ─────────────────────

  Widget _hourlyCard() {
    final selectedIds = _selected.map((c) => c.id).toSet();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final inRange = _loaded
        ? logsInRange(_entries, selectedIds, last30Days: false, nowMs: nowMs)
        : const <QuickLogEntry>[];
    return _card([
      _sectionLabel('Log activity by hour'),
      if (inRange.isNotEmpty) ...[
        SizedBox(height: 210, child: _hourlyChart(inRange)),
        if (_selectedHour != null)
          Text(
            '${formatHourLabel(_selectedHour!)}: ${hourlyCounts(inRange)[_selectedHour!] ?? 0} entries',
            style: TextStyle(
                color: NotelColors.textSecondary, fontSize: 12),
          ),
      ] else ...[
        const SizedBox(height: 12),
        Center(
          child: Column(children: [
            Icon(Icons.bar_chart,
                size: 40,
                color: NotelColors.textSecondary.withValues(alpha: 0.5)),
            const SizedBox(height: 8),
            Text('Nothing to show yet',
                style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500)),
            const SizedBox(height: 4),
            Text(
              'Log symptoms, meds, or sleep and your activity will show up here.',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: NotelColors.textSecondary.withValues(alpha: 0.7),
                  fontSize: 12),
            ),
          ]),
        ),
      ],
    ]);
  }

  Widget _hourlyChart(List<QuickLogEntry> inRange) {
    final data = hourlyCounts(inRange);
    final maxVal = data.values.fold<int>(1, (a, b) => a > b ? a : b);
    return ListView.builder(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: 24,
      itemBuilder: (_, hour) {
        final count = data[hour] ?? 0;
        final isSel = _selectedHour == hour;
        return GestureDetector(
          onTap: () => setState(
              () => _selectedHour = isSel ? null : hour),
          child: Container(
            width: 40,
            padding: const EdgeInsets.only(top: 16, bottom: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (count > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('$count',
                        style: TextStyle(
                            color: isSel
                                ? NotelColors.primary
                                : NotelColors.textSecondary,
                            fontSize: 10,
                            fontWeight: FontWeight.bold)),
                  ),
                Container(
                  width: 12,
                  height: count == 0 ? 0 : (count / maxVal) * 120,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: isSel
                          ? [NotelColors.primary, NotelColors.primary]
                          : [
                              NotelColors.primary.withValues(alpha: 0.6),
                              NotelColors.primary.withValues(alpha: 0.2),
                            ],
                    ),
                    borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(4),
                        topRight: Radius.circular(4)),
                  ),
                ),
                const SizedBox(height: 8),
                Text(hourBarLabel(hour),
                    maxLines: 1,
                    style: TextStyle(
                        color: isSel
                            ? NotelColors.primary
                            : NotelColors.textSecondary,
                        fontSize: 9,
                        fontWeight:
                            isSel ? FontWeight.bold : FontWeight.w500)),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── New report ────────────────────────────────────────────────

  Widget _rangePill({
    required Key key,
    required String label,
    required _RangeChoice choice,
  }) {
    final selected = _rangeChoice == choice;
    return Expanded(
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: () => _pickRangeChoice(choice),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          decoration: BoxDecoration(
            color: selected
                ? NotelColors.primary.withValues(alpha: 0.18)
                : NotelColors.surfaceHigh,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(label,
              maxLines: 1,
              style: TextStyle(
                  color: selected
                      ? NotelColors.primary
                      : NotelColors.textSecondary,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.bold : FontWeight.w500)),
        ),
      ),
    );
  }

  Future<void> _pickRangeChoice(_RangeChoice choice) async {
    if (choice == _RangeChoice.custom) {
      await _openCustomRangeSheet();
      return;
    }
    setState(() => _rangeChoice = choice);
  }

  Widget _newReportCard(bool generating) {
    if (!_canGenerateReports && !generating) {
      return _card([
        _sectionLabel('New report'),
        const SizedBox(height: 8),
        Text('Progress reports require Tabs Premium',
            key: const Key('progress_premium_gate'),
            style: TextStyle(color: NotelColors.textPrimary,
                fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text('Generate AI insights from your health data with Premium. '
            'Your saved reports are still available.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13)),
        if (widget.onViewPremiumPlans != null) ...[
          const SizedBox(height: 12),
          SizedBox(width: double.infinity, height: 48,
            child: FilledButton(
              key: const Key('progress_premium_plans'),
              onPressed: widget.onViewPremiumPlans,
              child: const Text('View Premium plans'),
            ),
          ),
        ],
      ]);
    }
    final hasAnyLogs = _entries.isNotEmpty;
    final customReady =
        _rangeChoice != _RangeChoice.custom || _customStart != null;
    return _card([
      _sectionLabel('New report'),
      const SizedBox(height: 8),
      Row(children: [
        _rangePill(
            key: const Key('progress_range_7d'),
            label: '7 days',
            choice: _RangeChoice.sevenDays),
        const SizedBox(width: 8),
        _rangePill(
            key: const Key('progress_range_30d'),
            label: '30 days',
            choice: _RangeChoice.thirtyDays),
        const SizedBox(width: 8),
        _rangePill(
            key: const Key('progress_range_alltime'),
            label: 'All Time',
            choice: _RangeChoice.allTime),
        const SizedBox(width: 8),
        _rangePill(
            key: const Key('progress_range_custom'),
            label: 'Custom',
            choice: _RangeChoice.custom),
      ]),
      const SizedBox(height: 10),
      // Designed Report package: the generation-time PDF theme
      // choice (Light default / Dark). Labels Juno-ruled Dec 1,
      // 2026 (approved as drafted).
      Row(children: [
        Text('PDF theme',
            style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
        const SizedBox(width: 10),
        Expanded(
          child: Row(children: [
            Expanded(
              child: GestureDetector(
                key: const Key('progress_pdf_theme_light'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickPdfTheme(ReportPdfThemeChoice.light),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 40),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _pdfTheme == ReportPdfThemeChoice.light
                        ? NotelColors.primary.withValues(alpha: 0.18)
                        : NotelColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('Light',
                      style: TextStyle(
                          color: _pdfTheme == ReportPdfThemeChoice.light
                              ? NotelColors.primary
                              : NotelColors.textSecondary,
                          fontSize: 13,
                          fontWeight:
                              _pdfTheme == ReportPdfThemeChoice.light
                                  ? FontWeight.bold
                                  : FontWeight.w500)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                key: const Key('progress_pdf_theme_dark'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickPdfTheme(ReportPdfThemeChoice.dark),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 40),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _pdfTheme == ReportPdfThemeChoice.dark
                        ? NotelColors.primary.withValues(alpha: 0.18)
                        : NotelColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('Dark',
                      style: TextStyle(
                          color: _pdfTheme == ReportPdfThemeChoice.dark
                              ? NotelColors.primary
                              : NotelColors.textSecondary,
                          fontSize: 13,
                          fontWeight: _pdfTheme == ReportPdfThemeChoice.dark
                              ? FontWeight.bold
                              : FontWeight.w500)),
                ),
              ),
            ),
          ]),
        ),
      ]),
      if (_rangeChoice == _RangeChoice.custom && _customStart != null) ...[
        const SizedBox(height: 8),
        Text(
          '${rangeShortLabel(_isoDay(_customStart!), _isoDay(_customEnd!))}'
          ' · ${calendarDaysInclusive(_customStart!, _customEnd!)} days',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
        ),
      ],
      // Labs §3b: the per-generation labs include toggle (Juno
      // I-05 label, I-06 subline directly under it), shown ONLY
      // for Labs-available accounts — since Dec 7, 2026 that is
      // every account: the profile's labs_access through LabsGate,
      // with the dev_access fallback for older servers.
      if (LabsGate.enabledForProfile(
          labsAccess: widget.profileData.labsAccess,
          devAccess: widget.profileData.devAccess)) ...[
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(LabsIntegrationCopy.includeToggleLabel,
                      style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(LabsIntegrationCopy.includeToggleSubline,
                      style: TextStyle(
                          color: NotelColors.textSecondary, fontSize: 12)),
                ],
              ),
            ),
            Switch(
              key: const Key('progress_include_labs_switch'),
              value: _includeLabs,
              onChanged: generating
                  ? null
                  : (v) => setState(() => _includeLabs = v),
            ),
          ],
        ),
      ],
      const SizedBox(height: 12),
      ..._generationStatus(generating),
      ..._labsOutcomeNote(generating),
      SizedBox(
        width: double.infinity,
        height: 48,
        child: ElevatedButton(
          key: const Key('progress_generate_button'),
          onPressed: (!generating && hasAnyLogs && customReady)
              ? () => _generate()
              : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: NotelColors.primary,
            disabledBackgroundColor:
                NotelColors.primary.withValues(alpha: 0.4),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: generating
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.picture_as_pdf,
                        size: 18, color: NotelColors.textPrimary),
                    const SizedBox(width: 8),
                    Text('Generate Report',
                        style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.bold)),
                  ],
                ),
        ),
      ),
      if (!hasAnyLogs) ...[
        const SizedBox(height: 6),
        Text('Add some notes first to generate a report.',
            style: TextStyle(
                color: NotelColors.textSecondary.withValues(alpha: 0.5),
                fontSize: 11)),
      ],
      if (_lastExportMs > 0) ...[
        const SizedBox(height: 8),
        Center(
          child: Text('Last exported ${formatExportTimestamp(_lastExportMs)}',
              style: TextStyle(
                  color: NotelColors.textSecondary.withValues(alpha: 0.6),
                  fontSize: 11)),
        ),
      ],
    ]);
  }

  /// The generation state area of the New report card. Unified
  /// Report: a failure is an honest not-generated — a message
  /// and a retry, never a lesser document and never a raw/AI
  /// choice (A1/A2). The expired and interrupted terminal
  /// states keep their ruled copy and single actions.
  /// Labs §3b post-generation notes, from the completed
  /// generation's labs outcome (set in [_onServiceChanged]):
  /// 'included' → I-07; 'empty' → I-08; 'failed' → I-11 with
  /// the two I-12 actions (regenerate with labs on / regenerate
  /// with labs off). Nothing renders while a generation runs or
  /// when the last generation did not request labs.
  List<Widget> _labsOutcomeNote(bool generating) {
    if (generating) return const [];
    final status = _labsOutcomeStatus;
    final noteStyle =
        TextStyle(color: NotelColors.textSecondary, fontSize: 13);
    if (status == 'included') {
      return [
        Text(LabsIntegrationCopy.exportNote, style: noteStyle),
        const SizedBox(height: 12),
      ];
    }
    if (status == 'empty') {
      return [
        Text(LabsIntegrationCopy.emptyNote, style: noteStyle),
        const SizedBox(height: 12),
      ];
    }
    if (status == 'failed') {
      return [
        Text(LabsIntegrationCopy.loadFailure, style: noteStyle),
        const SizedBox(height: 4),
        Row(children: [
          TextButton(
            key: const Key('progress_labs_failed_retry'),
            onPressed: () => _generate(labsOverride: true),
            child: const Text(LabsIntegrationCopy.loadFailureRetry),
          ),
          TextButton(
            key: const Key('progress_labs_failed_without'),
            onPressed: () => _generate(labsOverride: false),
            child:
                const Text(LabsIntegrationCopy.loadFailureWithoutLabs),
          ),
        ]),
        const SizedBox(height: 8),
      ];
    }
    return const [];
  }

  List<Widget> _generationStatus(bool generating) {
    if (generating) {
      return [
        if (_service.autoRunInFlight) ...[
          Center(
            child: Text(autoRerunFraming,
                style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 6),
        ],
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
                strokeWidth: 2, color: NotelColors.primary),
          ),
          const SizedBox(width: 10),
          Text(reportStageLabels[_stage] ?? 'Generating report...',
              style: const TextStyle(
                  color: NotelColors.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500)),
        ]),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: () => _service.requestCancel(),
            child: Text('Cancel Report Generation',
                style: TextStyle(color: NotelColors.error, fontSize: 11)),
          ),
        ),
      ];
    }
    if (_service.expiredEntry != null) {
      return [
        Text(expiredHoldTitle,
            style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(expiredHoldBody,
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 4),
        TextButton(
          onPressed: () {
            final entry = _service.expiredEntry!;
            _service.clearExpired();
            unawaited(_service.start(_buildRun(entry.request),
                request: entry.request));
          },
          child: const Text(expiredHoldActionLabel,
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 8),
      ];
    }
    if (_service.restoredDecisionEntry != null) {
      return [
        if (_service.restoredDecisionFraming != null) ...[
          Text(_service.restoredDecisionFraming!,
              style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 11)),
          const SizedBox(height: 4),
        ],
        Text('Your report was not generated.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 4),
        TextButton(
          onPressed: () {
            final entry = _service.restoredDecisionEntry!;
            _service.clearRestoredDecision();
            unawaited(_service.start(_buildRun(entry.request),
                request: entry.request,
                pickupCheckGenerationId: entry.reportGenerationId));
          },
          child: const Text(restoredDecisionAction,
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold)),
        ),
        _attemptDetails(),
        const SizedBox(height: 8),
      ];
    }
    if (_service.interruptedEntry != null) {
      return [
        Text(interruptedTitle,
            style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(interruptedBody,
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 4),
        TextButton(
          onPressed: () {
            final entry = _service.interruptedEntry!;
            unawaited(_service.retryInterrupted(_buildRun(entry.request)));
          },
          child: const Text(interruptedRetryLabel,
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 8),
      ];
    }
    if (_service.pendingFailure is ReportAiDecision) {
      return [
        if (_service.heldFramingLine != null) ...[
          Text(_service.heldFramingLine!,
              style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 11)),
          const SizedBox(height: 4),
        ],
        Text('Your report was not generated.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 4),
        TextButton(
          onPressed: () => _service.resumeAiDecision(retryAi: true),
          child: const Text('Try again',
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold)),
        ),
        _attemptDetails(),
        const SizedBox(height: 8),
      ];
    }
    if (_failureMessage != null) {
      return [
        if (_service.heldFramingLine != null) ...[
          Text(_service.heldFramingLine!,
              style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 11)),
          const SizedBox(height: 4),
        ],
        Text(_failureMessage!,
            style: TextStyle(color: NotelColors.error, fontSize: 12)),
        TextButton(
          onPressed: () => _generate(),
          child: const Text('Try again',
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 11,
                  fontWeight: FontWeight.bold)),
        ),
        _attemptDetails(),
        const SizedBox(height: 8),
      ];
    }
    return const [];
  }

  /// The recorded attempt history behind a "Details" expansion,
  /// read from the generation journal. Only Juno's mapped plain
  /// labels and actually-received HTTP statuses render.
  Widget _attemptDetails() {
    final lines = [
      ..._service.displayAttemptLines,
      ..._service.displayFailureLines,
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () =>
              setState(() => _showAttemptDetails = !_showAttemptDetails),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(attemptDetailsLabel,
                    style: TextStyle(
                        color: NotelColors.textSecondary, fontSize: 12)),
                Icon(
                    _showAttemptDetails
                        ? Icons.expand_less
                        : Icons.expand_more,
                    size: 18,
                    color: NotelColors.textSecondary),
              ],
            ),
          ),
        ),
        if (_showAttemptDetails)
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(line,
                  style: TextStyle(
                      color: NotelColors.textSecondary, fontSize: 11)),
            ),
      ],
    );
  }

  // ── Custom range bottom sheet (Mock B v3 custom) ──────────────

  Future<void> _openCustomRangeSheet() async {
    final now = widget.weeklyClock?.call() ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var start = _customStart ?? DateTime(today.year, today.month, today.day - 29);
    var end = _customEnd ?? today;
    final picked = await showModalBottomSheet<(DateTime, DateTime)>(
      context: context,
      backgroundColor: NotelColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final days = calendarDaysInclusive(start, end);
            final tooShort = days < 7;
            final tooLong = days > 366;
            Future<void> pick(bool isStart) async {
              final initial = isStart ? start : end;
              final result = await showDatePicker(
                context: context,
                initialDate: initial,
                firstDate: DateTime(today.year - 3),
                lastDate: DateTime(today.year + 1, 12, 31),
              );
              if (result == null) return;
              setSheetState(() {
                if (isStart) {
                  start = DateTime(result.year, result.month, result.day);
                } else {
                  end = DateTime(result.year, result.month, result.day);
                }
              });
            }

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Custom range',
                        style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontSize: 17,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text(
                      '${rangeShortLabel(_isoDay(start), _isoDay(end))} · $days days',
                      style: TextStyle(
                          color: NotelColors.textSecondary, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    Row(children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('progress_custom_start'),
                          onPressed: () => pick(true),
                          child: Text('Start · ${_isoDay(start)}',
                              style: const TextStyle(fontSize: 12)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('progress_custom_end'),
                          onPressed: () => pick(false),
                          child: Text('End · ${_isoDay(end)}',
                              style: const TextStyle(fontSize: 12)),
                        ),
                      ),
                    ]),
                    if (tooShort) ...[
                      const SizedBox(height: 10),
                      // Juno §3b picker copy, byte-exact.
                      Text('Pick at least 7 days.',
                          key: const Key('progress_custom_min_span'),
                          style: TextStyle(
                              color: NotelColors.error, fontSize: 12)),
                    ],
                    if (tooLong) ...[
                      const SizedBox(height: 10),
                      Text('Pick a range of 366 days or fewer.',
                          style: TextStyle(
                              color: NotelColors.error, fontSize: 12)),
                    ],
                    const SizedBox(height: 16),
                    Row(children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('Cancel'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton(
                          key: const Key('progress_custom_use'),
                          onPressed: (tooShort || tooLong)
                              ? null
                              : () => Navigator.of(sheetContext)
                                  .pop((start, end)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: NotelColors.primary,
                          ),
                          child: Text('Use this range',
                              style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (picked == null || !mounted) return;
    setState(() {
      _customStart = picked.$1;
      _customEnd = picked.$2;
      _rangeChoice = _RangeChoice.custom;
    });
  }

  // ── All reports ───────────────────────────────────────────────

  Widget _allReportsCard() {
    final latest = _latestMetrics;
    // Dedupe (Vera C-A): every weekly generation lands in BOTH
    // stores — _archiveWeekly upserts the archive record and
    // _persistLatest keeps the same report as the featured
    // latest. A weekly archive record whose window equals the
    // featured latest report's range is that same report, so
    // the list renders the week once, via the featured row
    // (which opens the report).
    final latestStart =
        latest == null ? null : DateTime.tryParse(latest.rangeStart);
    final latestEnd =
        latest == null ? null : DateTime.tryParse(latest.rangeEnd);
    bool sameDay(DateTime a, DateTime b) =>
        a.year == b.year && a.month == b.month && a.day == b.day;
    final records = _weeklyRecords.where((record) {
      if (latestStart == null || latestEnd == null) return true;
      return !(sameDay(record.window.start, latestStart) &&
          sameDay(record.window.end, latestEnd));
    }).toList();
    final hasRows = latest != null || records.isNotEmpty;
    return _card([
      _sectionLabel('All reports'),
      const SizedBox(height: 8),
      if (!hasRows)
        Text('No reports yet',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13)),
      if (latest != null)
        _reportRow(
          key: const Key('progress_all_reports_latest'),
          title: latest.rangeShort,
          sublabel: '${reportKindSublabel(latest)} · Complete',
          onTap: () => _viewReport(latest),
        ),
      for (final record in records)
        _reportRow(
          title: weeklyWeekLabel(record.window),
          sublabel: 'Weekly report · ${record.label.label}',
          onTap: () => _openWeeklyRecord(record),
        ),
    ]);
  }

  Widget _reportRow({
    Key? key,
    required String title,
    required String sublabel,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Icon(Icons.description_outlined,
              size: 20, color: NotelColors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w500)),
                Text(sublabel,
                    style: TextStyle(
                        color: NotelColors.textSecondary, fontSize: 12)),
              ],
            ),
          ),
          Icon(Icons.chevron_right,
              size: 18, color: NotelColors.textSecondary),
        ]),
      ),
    );
  }

  // ── Weekly states (background ask + permission needed) ────────

  Widget _bgAskCard() {
    return _card([
      Text(weeklyBgTitle,
          style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Text(weeklyBgBody,
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
      const SizedBox(height: 6),
      Text(weeklyBgGuidance,
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
      const SizedBox(height: 8),
      Row(children: [
        TextButton(
          onPressed: _openBgHealthConnectSettings,
          child: const Text(weeklyBgPrimaryAction,
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.bold)),
        ),
        TextButton(
          onPressed: _dismissBgAsk,
          child: Text(weeklyBgSecondaryAction,
              style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 12)),
        ),
      ]),
    ]);
  }

  Widget _permissionCard(WeeklyEvaluation evaluation) {
    return _card([
      Text(weeklyPermissionTitle,
          style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Text(weeklyPermissionBody,
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
      const SizedBox(height: 6),
      Text(weeklyPermissionSectionsLabel,
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
      for (final section in evaluation.blockedSections)
        Text('• $section',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
      const SizedBox(height: 6),
      Text(weeklyPermissionGuidance,
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12)),
      const SizedBox(height: 8),
      Row(children: [
        TextButton(
          onPressed: _openHealthConnectSettings,
          child: const Text(weeklyPermissionPrimaryAction,
              style: TextStyle(
                  color: NotelColors.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.bold)),
        ),
        TextButton(
          onPressed: () => setState(() => _permissionDismissed = true),
          child: Text(weeklyPermissionSecondaryAction,
              style: TextStyle(
                  color: NotelColors.textSecondary, fontSize: 12)),
        ),
      ]),
    ]);
  }

  // ── Prepare for an appointment (ONE row, Juno §3e) ────────────

  /// The page row's subtitle: summarizes the armed state.
  String get _appointmentRowSubtitle {
    if (_appointments.isEmpty) return 'Set a date to prepare your report';
    if (_appointments.length == 1) {
      return 'Appointment on ${_appointmentDateLabel(_appointments.first.dateIso)}';
    }
    return '${_appointments.length} appointments set';
  }

  Widget _appointmentRow() {
    return Material(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        key: const Key('progress_appointment_row'),
        borderRadius: BorderRadius.circular(16),
        onTap: _openAppointmentSheet,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(Icons.event_note_outlined,
                size: 22, color: NotelColors.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Prepare for an appointment',
                      style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w500)),
                  Text(
                    _appointmentRowSubtitle,
                    style: TextStyle(
                        color: NotelColors.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right,
                size: 18, color: NotelColors.textSecondary),
          ]),
        ),
      ),
    );
  }

  Future<void> _openAppointmentSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: NotelColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Prepare for an appointment',
                    style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text('On Premium, your report is prepared automatically before your visit. Otherwise you get a reminder to export it.',
                    style: TextStyle(
                        color: NotelColors.textSecondary, fontSize: 13)),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton(
                    onPressed: () async {
                      final now = DateTime.now();
                      final initial = _appointments.isEmpty
                          ? DateTime(now.year, now.month, now.day + 7)
                          : DateTime.tryParse(_appointments.first.dateIso) ??
                              DateTime(now.year, now.month, now.day + 7);
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: initial,
                        firstDate: DateTime(now.year, now.month, now.day),
                        lastDate: DateTime(now.year + 2, 12, 31),
                      );
                      if (picked == null) return;
                      // Picking a date arms it immediately — no
                      // confirm step (Package B).
                      await _armAppointment(picked);
                      setSheetState(() {});
                    },
                    child: Text(
                      'Pick the appointment date',
                      style: const TextStyle(color: NotelColors.primary),
                    ),
                  ),
                ),
                // The armed days, each deletable. Deleting here
                // removes the prep entry only — the linked
                // Event in Events stays (Package B rule 5).
                for (final entry in _appointments) ...[
                  const SizedBox(height: 8),
                  Row(
                    key: Key('appointment_armed_${entry.id}'),
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Appointment on ${_appointmentDateLabel(entry.dateIso)}',
                              style: TextStyle(
                                  color: NotelColors.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500),
                            ),
                            Text(
                              _appointmentSummary(entry),
                              style: TextStyle(
                                  color: NotelColors.textSecondary,
                                  fontSize: 12),
                            ),
                            if (entry.state ==
                                AppointmentPrepEntry.stateGenerated)
                              Text(
                                'Report ready',
                                style: TextStyle(
                                    color: NotelColors.primary,
                                    fontSize: 12),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: Key('appointment_delete_${entry.id}'),
                        tooltip: 'Remove',
                        icon: Icon(Icons.delete_outline,
                            size: 20, color: NotelColors.error),
                        onPressed: () async {
                          await _deleteAppointment(entry);
                          setSheetState(() {});
                        },
                      ),
                    ],
                  ),
                ],
                // Package B: the sheet's Generate Report button
                // is REMOVED (founder spec) — arming a date is
                // what prepares the report now. The main
                // New Report → Generate flow above is untouched.
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (mounted) setState(() {});
  }
}

/// The unified range choices of the "New report" section
/// (founder order; All Time is the default).
enum _RangeChoice { sevenDays, thirtyDays, allTime, custom }

/// Inclusive calendar-day count of [start]..[end] by their local
/// calendar dates. Counted on UTC-built dates (A1 M3): a local
/// midnight difference across a spring-forward is 24n−1 h, so
/// `.inDays` comes out one short (a valid 7-day range spanning
/// Mar 8 would read as 6 and be rejected as too short).
@visibleForTesting
int calendarDaysInclusive(DateTime start, DateTime end) =>
    DateTime.utc(end.year, end.month, end.day)
        .difference(DateTime.utc(start.year, start.month, start.day))
        .inDays +
    1;
