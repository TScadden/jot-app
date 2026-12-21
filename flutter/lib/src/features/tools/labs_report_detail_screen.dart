import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_ai_integration_api.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_integration_copy.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_about_sheet.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_trend_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Labs (DRAFT) — report detail (DESIGN-SUMMARY 3, detail.html).
///
/// Header (draw date, reported date, ordering clinician; results /
/// panels / flagged chips), a FLAGGED FIRST section, then panel groups
/// in printed order. Each row: value + units, reference range as
/// printed, the lab's flag chip, previous result + date when the
/// report carried one. Tapping a row opens its trend (by result id).
///
/// The mock's share icon is NOT drafted: labs are excluded from
/// sharing by default (A6) and no share surface for labs is specified.
/// The ⋮ menu carries the two explicit sharing toggles (default OFF)
/// and delete.
class LabsReportDetailScreen extends StatefulWidget {
  final String reportId;
  final LabsApi? api;
  const LabsReportDetailScreen({super.key, required this.reportId, this.api});

  @override
  State<LabsReportDetailScreen> createState() => _LabsReportDetailScreenState();
}

enum _Menu { reports, friends, delete }

class _LabsReportDetailScreenState extends State<LabsReportDetailScreen> {
  late final LabsApi _api = widget.api ?? LabsApi();
  LabReportDetail? _detail;
  bool _failed = false;
  bool _savedView = false;
  bool _refreshing = false;
  int _loadVersion = 0;
  bool _showAllPanels = false;

  /// "About this test" gate (SPEC §3d): the I-28 button renders
  /// on a result row ONLY when GET /api/labs/ai-features reports
  /// `about_test: true`. Fail-closed: an unreadable features
  /// response leaves every row without the button.
  bool _aboutTest = false;

  /// Panels shown before "Show all N panels" (mock collapses).
  static const int _collapsedPanels = 3;

  @override
  void initState() {
    super.initState();
    _load();
    _loadFeatures();
  }

  Future<void> _loadFeatures() async {
    final features = await _api.aiFeatures();
    if (!mounted) return;
    setState(() => _aboutTest = features.aboutTest);
  }

  /// One result row with its §3d action: the tile, plus the
  /// I-28 button under it when the surface is live for this
  /// account and the row is a stored (id-carrying) result.
  Widget _resultTile(LabResultRow row,
      {bool tinted = false, bool showTrendIcon = false}) {
    final tile = LabResultTile(
      row: row,
      tinted: tinted,
      showTrendIcon: showTrendIcon,
      onTap: row.id == null ? null : () => _openTrend(row),
    );
    if (!_aboutTest || _savedView || row.id == null) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tile,
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: TextButton(
            key: ValueKey('labs_about_button_${row.id}'),
            onPressed: () => showLabsAboutTestSheet(context,
                api: _api, resultId: row.id!),
            child: const Text(LabsIntegrationCopy.aboutButton),
          ),
        ),
      ],
    );
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    setState(() {
      _failed = false;
      _refreshing = true;
      _savedView = _detail != null;
    });
    final saved = await _api.lastKnownReport(widget.reportId);
    if (!mounted || version != _loadVersion) return;
    setState(() {
      _detail = saved;
      _savedView = saved != null;
    });
    try {
      final value = await _api.fetchReport(widget.reportId);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _detail = value;
        _savedView = false;
        _failed = false;
        _refreshing = false;
      });
    } catch (_) {
      // Re-read after failure: authorization loss, acknowledged deletion,
      // or account switch may have invalidated the saved copy during GET.
      final fallback = await _api.lastKnownReport(widget.reportId);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _detail = fallback;
        _savedView = fallback != null;
        _failed = fallback == null;
        _refreshing = false;
      });
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: kAppSnackBarDuration, content: Text(msg)));
  }

  Future<void> _onMenu(_Menu m) async {
    final d = _detail;
    if (d == null) return;
    switch (m) {
      case _Menu.reports:
        await _toggle(
          current: d.summary.includeInReports,
          title: LabsCopy.menuIncludeInReports,
          save: (v) => _api.setIncludeInReports(d.summary.id, v),
        );
      case _Menu.friends:
        await _toggle(
          current: d.summary.includeInFriendSharing,
          title: LabsCopy.menuIncludeInFriendSharing,
          save: (v) => _api.setIncludeInFriendSharing(d.summary.id, v),
        );
      case _Menu.delete:
        await _delete(d);
    }
  }

  /// A6: enabling is a separate, explicit action. Turning ON asks for
  /// confirmation; turning OFF is immediate.
  /// DRAFT FLAG L6: the confirmation copy is a placeholder — the WA/NV
  /// separate labs-sharing consent (LEGAL-CHECK §3.1, §7.2) and the
  /// report-time opt-in (§7.1) are Juno/attorney items.
  Future<void> _toggle({
    required bool current,
    required String title,
    required Future<void> Function(bool) save,
  }) async {
    final next = !current;
    if (next) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: NotelColors.surface,
          title: Text(title,
              style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontWeight: FontWeight.bold)),
          content: Text(LabsCopy.sharingOffNote,
              style: TextStyle(color: NotelColors.textSecondary)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(LabsCopy.cancel,
                  style: TextStyle(color: NotelColors.textSecondary)),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              // TODO(juno): consent-grade confirmation copy.
              child: const Text(LabsCopy.turnOn),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await save(next);
      await _load();
    } catch (_) {
      _snack(LabsCopy.toggleFailed);
    }
  }

  Future<void> _delete(LabReportDetail d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(LabsCopy.deleteTitle,
            style: TextStyle(
                color: NotelColors.textPrimary, fontWeight: FontWeight.bold)),
        content: Text(LabsCopy.deleteBody(d.summary.resultCount),
            style: TextStyle(color: NotelColors.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(LabsCopy.cancel,
                style: TextStyle(color: NotelColors.textSecondary)),
          ),
          TextButton(
            key: const ValueKey('labs_delete_confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(LabsCopy.deleteConfirm,
                style: TextStyle(color: NotelColors.error)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteReport(d.summary.id);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      _snack(LabsCopy.deleteFailed);
    }
  }

  void _openTrend(LabResultRow row) {
    final id = row.id;
    if (id == null) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => LabsTrendScreen(resultId: id, api: _api),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    return Scaffold(
      backgroundColor: NotelColors.background,
      appBar: AppBar(
        backgroundColor: NotelColors.background,
        elevation: 0,
        title: Text(switch (d?.summary.drawDate) {
            final String draw => formatLabDate(draw),
            _ => '',
          },
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary)),
        actions: [
          if (d != null && !_savedView)
            PopupMenuButton<_Menu>(
              icon: Icon(Icons.more_vert, color: NotelColors.textPrimary),
              color: NotelColors.surface,
              onSelected: _onMenu,
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  value: _Menu.reports,
                  checked: d.summary.includeInReports,
                  child: const Text(LabsCopy.menuIncludeInReports),
                ),
                CheckedPopupMenuItem(
                  value: _Menu.friends,
                  checked: d.summary.includeInFriendSharing,
                  child: const Text(LabsCopy.menuIncludeInFriendSharing),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: _Menu.delete,
                  child: Text(LabsCopy.menuDelete,
                      style: TextStyle(color: NotelColors.error)),
                ),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          if (_savedView)
            LabsSavedViewBanner(refreshing: _refreshing, onRetry: _load),
          Expanded(child: _failed
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(LabsCopy.detailLoadFailed,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: NotelColors.textSecondary)),
                    TextButton(
                        onPressed: _load, child: const Text(LabsCopy.retry)),
                  ],
                ),
              )
            : d == null
                ? SkeletonGroup(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: const [
                        SkeletonBox(height: 120, radius: 18),
                        SizedBox(height: 18),
                        SkeletonBox(height: 220, radius: 18),
                      ],
                    ),
                  )
                : _body(d)),
        ]),
      ),
    );
  }

  Widget _body(LabReportDetail d) {
    if (d.summary.aiProvenance != null) return _scannedBody(d);
    final s = d.summary;
    final flagged = d.flagged;
    final panels = d.panels;
    final visiblePanels = _showAllPanels || panels.length <= _collapsedPanels
        ? panels
        : panels.take(_collapsedPanels).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        LabCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(labReportTitle(s.panelNames),
                  style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.textPrimary)),
              const SizedBox(height: 4),
              Text(
                [
                  LabsCopy.collectedReported(
                      s.source,
                      formatLabDate(s.drawDate!),
                      s.reportedDate == null
                          ? null
                          : formatLabDate(s.reportedDate!)),
                  if (s.orderingClinician != null)
                    LabsCopy.orderedBy(s.orderingClinician!),
                ].join('\n'),
                style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: NotelColors.textSecondary),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                _Chip(LabsCopy.resultCount(s.resultCount)),
                _Chip(LabsCopy.panelsChip(s.panelCount)),
                if (s.flaggedCount > 0)
                  _Chip(LabsCopy.flaggedChipLower(s.flaggedCount), warn: true),
              ]),
            ],
          ),
        ),
        if (flagged.isNotEmpty) ...[
          LabSectionLabel(
            LabsCopy.flaggedFirst,
            leading: Icon(Icons.warning, size: 15, color: NotelColors.warning),
          ),
          LabRowsCard(rows: [
            for (final r in flagged)
              _resultTile(r, tinted: true, showTrendIcon: r.id != null),
          ]),
        ],
        for (final p in visiblePanels) ...[
          LabSectionLabel(LabsCopy.panelHeader(p.panel, p.rows.length)),
          LabRowsCard(rows: [
            for (final r in p.rows) _resultTile(r),
          ]),
        ],
        if (panels.length > _collapsedPanels) ...[
          const SizedBox(height: 12),
          InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => setState(() => _showAllPanels = !_showAllPanels),
            child: LabCard(
              padding: const EdgeInsets.all(13),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    _showAllPanels
                        ? LabsCopy.showFewerPanels
                        : LabsCopy.showAllPanels(panels.length),
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.primary),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                      _showAllPanels
                          ? Icons.arrow_drop_up
                          : Icons.arrow_drop_down,
                      size: 18,
                      color: NotelColors.primary),
                ],
              ),
            ),
          ),
        ],
        const LabsDisclaimer(),
      ],
    );
  }
  Widget _scannedBody(LabReportDetail details) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text(LabsAiCopy.provenance),
      const Text(LabsAiCopy.provenanceDetails),
      for (final row in details.results)
        LabCard(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(row.panelName),
              Text(row.analyteName),
              Text(row.resultLiteral),
              for (final value in [row.units, row.printedFlag,
                row.referenceInterval, row.printedReportDate])
                Text(value == null || value.isEmpty ? LabsAiCopy.missing : value),
              if (_aboutTest && !_savedView && row.id != null)
                TextButton(
                  key: ValueKey('labs_about_button_${row.id}'),
                  onPressed: () => showLabsAboutTestSheet(context,
                      api: _api, resultId: row.id!),
                  child: const Text(LabsIntegrationCopy.aboutButton),
                ),
            ],
          ),
        ),
      const Text(LabsAiCopy.displayOnly),
    ],
  );
}

class _Chip extends StatelessWidget {
  final String text;
  final bool warn;
  const _Chip(this.text, {this.warn = false});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: warn
              ? NotelColors.warning.withValues(alpha: 0.14)
              : NotelColors.surfaceHigh,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: warn ? NotelColors.warning : NotelColors.textPrimary)),
      );
}
