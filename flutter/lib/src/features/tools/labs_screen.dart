import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_ai_integration_api.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_import_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_mcp_people_section.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Labs (DRAFT) — the Labs list screen (DESIGN-SUMMARY 2, list.html)
/// and its empty state (ACCEPTANCE C4).
///
/// Summary header (reports on file, draw span, total results on
/// file), one card per report — draw date, title, contents line
/// (printed panel names), result count, flagged chip — newest
/// first; "Import a LabCorp PDF" in the app bar and at the bottom.
/// The header total is `labTotalResultCount` over the same list the
/// cards render (build-labs-total-count, ACCEPTANCE §4/§5; string
/// FINAL per its Juno pass). Flagged counts are the server's counts
/// of the lab's own printed flags on the stored rows (B6), never
/// mock values.
///
/// Not drafted on purpose: the Nov 2026 card's "15 OF 23 PROTECTIVE"
/// chip (DRAFT-STATUS L2 — interpretation unless printed by the lab).
class LabsScreen extends StatefulWidget {
  final LabsApi? api;
  const LabsScreen({super.key, this.api});

  @override
  State<LabsScreen> createState() => _LabsScreenState();
}

class _LabsScreenState extends State<LabsScreen> {
  late final LabsApi _api = widget.api ?? LabsApi();
  List<LabReportSummary>? _reports;
  bool _failed = false;
  bool _savedView = false;
  bool _refreshing = false;
  int _loadVersion = 0;

  /// MCP people section gate (SPEC §3c): the section renders
  /// ONLY when GET /api/labs/ai-features reports
  /// `mcp_delegates: true` — with the server flag off the
  /// delegate surface stays dark. Fail-closed: an unreadable
  /// features response leaves it hidden.
  bool _mcpDelegates = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadFeatures();
  }

  Future<void> _loadFeatures() async {
    final features = await _api.aiFeatures();
    if (!mounted) return;
    setState(() => _mcpDelegates = features.mcpDelegates);
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    setState(() {
      _failed = false;
      _refreshing = true;
      _savedView = _reports != null;
    });
    final saved = await _api.lastKnownReports();
    if (!mounted || version != _loadVersion) return;
    setState(() {
      _reports = saved;
      _savedView = saved != null;
    });
    try {
      final value = await _api.listReports();
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _reports = value;
        _savedView = false;
        _failed = false;
        _refreshing = false;
      });
    } catch (_) {
      // Re-read after failure: authorization loss, acknowledged deletion,
      // or account switch may have invalidated the saved copy during GET.
      final fallback = await _api.lastKnownReports();
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _reports = fallback;
        _savedView = fallback != null;
        _failed = fallback == null;
        _refreshing = false;
      });
    }
  }

  Future<void> _import() async {
    final exit = await LabsImportFlow.start(context, api: _api);
    if (!mounted) return;
    await _load();
    if (exit != null && exit.viewRequested && mounted) _open(exit.reportId);
  }

  Future<void> _open(String reportId) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LabsReportDetailScreen(reportId: reportId, api: _api),
    ));
    if (mounted) _load(); // a delete or toggle may have happened
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text(msg)));
  }

  Future<void> _setAllReports(bool v) async {
    try {
      final n = await _api.setAllIncludeInReports(v);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _snack(v ? LabsCopy.masterReportsOn(n) : LabsCopy.masterReportsOff(n));
    } catch (_) {
      if (!mounted) return;
      _snack(LabsCopy.toggleFailed);
    }
  }

  Future<void> _setAllFriends(bool v) async {
    try {
      final n = await _api.setAllIncludeInFriendSharing(v);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _snack(v ? LabsCopy.masterFriendsOn(n) : LabsCopy.masterFriendsOff(n));
    } catch (_) {
      if (!mounted) return;
      _snack(LabsCopy.toggleFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reports = _reports;
    return Scaffold(
      backgroundColor: NotelColors.background,
      appBar: AppBar(
        backgroundColor: NotelColors.background,
        elevation: 0,
        title: Text(LabsCopy.listTitle,
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary)),
        actions: [
          IconButton(
            key: const ValueKey('labs_import_action'),
            tooltip: LabsCopy.importIconLabel,
            icon: Icon(Icons.upload, color: NotelColors.primary),
            onPressed: _refreshing || _savedView ? null : _import,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(children: [
            if (_savedView)
              LabsSavedViewBanner(refreshing: _refreshing, onRetry: _load),
            Expanded(child: _failed
                ? _error()
                : reports == null
                    ? const _ListSkeleton()
                    : reports.isEmpty
                        ? _empty()
                        : _list(reports)),
          ]),
        ),
      ),
    );
  }

  Widget _error() => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(LabsCopy.loadFailed,
                textAlign: TextAlign.center,
                style: TextStyle(color: NotelColors.textSecondary)),
            const SizedBox(height: 12),
            TextButton(onPressed: _load, child: const Text(LabsCopy.retry)),
          ],
        ),
      );

  // C4: offers the import action and explains, display-only, what Labs
  // holds.
  Widget _empty() => Column(
        children: [
          Expanded(
            child: ListView(
              children: [
                const SizedBox(height: 48),
                Center(child: _Badge(size: 64, iconSize: 32)),
                const SizedBox(height: 18),
                Center(
                  child: Text(_savedView ? 'No reports at last sync' : LabsCopy.emptyTitle,
                      style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: NotelColors.textPrimary)),
                ),
                const SizedBox(height: 8),
                Text(_savedView ? 'Refresh to check for newer reports.' : LabsCopy.emptyBody,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: NotelColors.textSecondary)),
                const LabsDisclaimer(includeOwnResults: true),
                if (_mcpDelegates && !_savedView) LabsMcpPeopleSection(api: _api),
              ],
            ),
          ),
          if (!_savedView) _ImportButton(onTap: _import),
        ],
      );

  Widget _list(List<LabReportSummary> reports) {
    // Newest first → last element is the earliest draw.
    final draws = reports.map((r) => r.drawDate).whereType<String>().toList();
    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              children: [
                LabCard(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      _Badge(size: 46, iconSize: 25),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(LabsCopy.reportsOnFile(reports.length),
                                style: TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                    color: NotelColors.textPrimary)),
                            const SizedBox(height: 2),
                            if (draws.isNotEmpty) ...[
                              Text(LabsCopy.drawSpan(formatLabDate(draws.last), formatLabDate(draws.first)),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: NotelColors.textSecondary)),
                              const SizedBox(height: 2),
                            ],
                            Text(LabsCopy.totalResultsOnFile(labTotalResultCount(reports)),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: NotelColors.textSecondary)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_savedView) ...[
                const LabSectionLabel(LabsCopy.sharingAllSection),
                LabRowsCard(
                  rows: [
                    _masterSharingRow(
                      label: LabsCopy.sharingAllInReports,
                      switchKey: const ValueKey('labs_master_reports_switch'),
                      flags: reports.map((r) => r.includeInReports),
                      onChanged: _setAllReports,
                    ),
                    _masterSharingRow(
                      label: LabsCopy.sharingAllInFriendSharing,
                      switchKey: const ValueKey('labs_master_friends_switch'),
                      flags: reports.map((r) => r.includeInFriendSharing),
                      onChanged: _setAllFriends,
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                  child: Text(LabsCopy.sharingAllHelper,
                      style: TextStyle(
                          fontSize: 12, color: NotelColors.textSecondary)),
                ),
                ],
                if (_mcpDelegates && !_savedView) LabsMcpPeopleSection(api: _api),
                const LabSectionLabel(LabsCopy.reportsSection),
                for (final r in reports)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _ReportCard(report: r, onTap: () => _open(r.id)),
                  ),
                const LabsDisclaimer(),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (!_savedView) _ImportButton(onTap: _import),
      ],
    );
  }

  Widget _masterSharingRow({
    required String label,
    required Key switchKey,
    required Iterable<bool> flags,
    required ValueChanged<bool> onChanged,
  }) {
    final allOn = flags.every((enabled) => enabled);
    final allOff = flags.every((enabled) => !enabled);
    final mixed = !allOn && !allOff;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary)),
                if (mixed)
                  Text(LabsCopy.masterMixedNote,
                      style: TextStyle(
                          fontSize: 11.5, color: NotelColors.textSecondary)),
              ],
            ),
          ),
          Switch(
            key: switchKey,
            value: allOn,
            activeThumbColor: NotelColors.primary,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final double size;
  final double iconSize;
  const _Badge({required this.size, required this.iconSize});

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: NotelColors.primary.withValues(alpha: 0.18),
        ),
        child: Icon(Icons.science, size: iconSize, color: NotelColors.primary),
      );
}

class _ImportButton extends StatelessWidget {
  final VoidCallback onTap;
  const _ImportButton({required this.onTap});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton.icon(
          key: const ValueKey('labs_import_button'),
          onPressed: onTap,
          icon: const Icon(Icons.upload, size: 20),
          label: const Text(LabsCopy.importButton,
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
          style: FilledButton.styleFrom(
            backgroundColor: NotelColors.primary,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      );
}

class _ReportCard extends StatelessWidget {
  final LabReportSummary report;
  final VoidCallback onTap;
  const _ReportCard({required this.report, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: LabCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (report.drawDate != null)
                    Text(formatLabDate(report.drawDate!),
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 1),
                  Text(labReportTitle(report.panelNames),
                      style: TextStyle(
                          fontSize: 13, color: NotelColors.textPrimary)),
                  if (report.aiProvenance != null)
                    const Text(LabsAiCopy.provenance),
                  if (report.panelNames.length > 1) ...[
                    const SizedBox(height: 2),
                    Text(report.panelNames.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5,
                            color: NotelColors.textSecondary)),
                  ],
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(LabsCopy.resultCount(report.resultCount),
                    style: TextStyle(
                        fontSize: 12, color: NotelColors.textSecondary)),
                if (report.flaggedCount > 0) ...[
                  const SizedBox(height: 5),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: NotelColors.warning.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(LabsCopy.flaggedChip(report.flaggedCount),
                        style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                            color: NotelColors.warning)),
                  ),
                ],
              ],
            ),
            const SizedBox(width: 10),
            Icon(Icons.chevron_right,
                size: 20, color: NotelColors.textSecondary),
          ],
        ),
      ),
    );
  }
}

class _ListSkeleton extends StatelessWidget {
  const _ListSkeleton();

  @override
  Widget build(BuildContext context) {
    // Round 19c rule: loads use a skeleton shaped like the content.
    return SkeletonGroup(
      child: ListView(
        children: [
          for (var i = 0; i < 4; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SkeletonBox(height: i == 0 ? 78 : 70, radius: 18),
            ),
        ],
      ),
    );
  }
}
