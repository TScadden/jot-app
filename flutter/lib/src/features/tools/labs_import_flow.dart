import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:tabs_lab/src/data/labs_ai_preflight.dart';
import 'package:tabs_lab/src/data/labs_ai_scan.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_strings.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_batch_import.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Labs (DRAFT) — the import flow (DESIGN-SUMMARY 4–6,
/// ACCEPTANCE C2/C3).
///
/// ONE flow, two entry points (C2): the Labs screen and the Settings
/// mirror both call [LabsImportFlow.start], which runs the
/// multi-pick sheet → batch review → per-file outcomes
/// (labs_batch_import.dart). The smart-routing path
/// (labs_document_router.dart) enters at the single-file preview
/// step with bytes it already holds, via
/// [LabsImportFlow.startWithPicked] — that path is unchanged.
///
/// Gates honored here:
/// - C3: NOTHING is stored before the user taps Import on the preview.
///   The preview is built from an on-device parse.
/// - A5: the PDF bytes live only in memory, only until the parse
///   returns; they are never written to disk and never sent anywhere.
///   [LabReportDraft.toImportJson] is the only thing that leaves the
///   device, and it carries neither the bytes nor the file name.
/// - B2: unreadable rows are named in the preview and excluded.
/// - B3: an image-only PDF ends at "Not readable yet" — nothing saved.
/// - A4: no logging anywhere in this file; failures show copy, never a
///   payload.

/// A picked PDF, in memory only.
class LabsPickedPdf {
  final String name;
  final int sizeBytes;
  Uint8List? _bytes;
  Future<(LabParseOutcome, bool)>? _inspection;

  Future<(LabParseOutcome, bool)>? inspectForPicker(PdfTextLayerReader? reader) {
    final bytes = _bytes;
    if (bytes == null) return null;
    return _inspection ??= inspectLabsAiPdf(bytes, reader: reader);
  }

  Future<(LabParseOutcome, bool)>? takeInspection() {
    final inspection = _inspection;
    _inspection = null;
    return inspection;
  }

  LabsPickedPdf({required this.name, required Uint8List bytes})
      : sizeBytes = bytes.length,
        _bytes = bytes;

  /// Hands the bytes to the parser exactly once and drops this
  /// object's reference to them (A5: nothing lingers after the parse).
  Uint8List? takeBytes() {
    final b = _bytes;
    _bytes = null;
    return b;
  }

  String get sizeLabel {
    if (sizeBytes >= 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / 1024).ceil()} KB';
  }

  @override
  String toString() => 'LabsPickedPdf($sizeBytes bytes)';
}

/// How the flow ended when a report was stored. Null exit = nothing
/// was stored (cancelled, refused, or failed).
class LabsImportExit {
  final String reportId;

  /// True when the user tapped "View report" (caller opens the detail).
  final bool viewRequested;
  const LabsImportExit(this.reportId, {required this.viewRequested});

  @override
  String toString() => 'LabsImportExit($reportId, view: $viewRequested)';
}

abstract final class LabsImportFlow {
  /// Runs the multi-pick sheet → batch review → per-file outcomes
  /// (labs_batch_import.dart). The batch screen opens imported
  /// reports' details itself, so this returns null when it returns:
  /// the single-exit shape belongs to the smart-routing path
  /// ([startWithPicked]) only. Callers reload their lists either way.
  static Future<LabsImportExit?> start(
    BuildContext context, {
    LabsApi? api,
    KnowledgeDocumentPicker? picker,
    PdfTextLayerReader? reader,
  }) async {
    final picked = await showModalBottomSheet<List<LabsBatchEntry>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => LabsPickSheet(picker: picker, reader: reader),
    );
    if (picked == null || picked.isEmpty || !context.mounted) return null;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LabsBatchImportScreen(
          entries: picked,
          api: api ?? LabsApi(),
          reader: reader,
        ),
      ),
    );
    return null;
  }

  /// Enters at the preview step with an already-picked PDF (the
  /// smart-routing path).
  static Future<LabsImportExit?> startWithPicked(
    BuildContext context,
    LabsPickedPdf picked, {
    LabsApi? api,
    PdfTextLayerReader? reader,
    String? routedNotice,
    LabsAiEntry aiEntry = LabsAiEntry.labsImport,
    ValueChanged<LabsAiExit>? onAiFinished,
  }) {
    return Navigator.of(context).push<LabsImportExit>(
      MaterialPageRoute(
        builder: (_) => LabsImportScreen(
          picked: picked,
          api: api ?? LabsApi(),
          reader: reader,
          routedNotice: routedNotice,
          aiEntry: aiEntry,
          onAiFinished: onAiFinished,
        ),
      ),
    );
  }
}

// ── Step 1 — pick sheet ────────────────────────────────────────────

class LabsPickSheet extends StatefulWidget {
  final KnowledgeDocumentPicker? picker;
  final PdfTextLayerReader? reader;
  const LabsPickSheet({super.key, this.picker, this.reader});

  @override
  State<LabsPickSheet> createState() => _LabsPickSheetState();
}

class _LabsPickSheetState extends State<LabsPickSheet> {
  List<LabsBatchEntry> _selected = const [];
  Future<Set<LabsPickedPdf>>? _scanNotes;

  Future<Set<LabsPickedPdf>> _inspectSelection(List<LabsBatchEntry> selection) async {
    final scans = <LabsPickedPdf>{};
    for (final entry in selection) {
      if (!mounted || !identical(_selected, selection)) break;
      final picked = entry.picked;
      if (picked == null) continue;
      final result = await picked.inspectForPicker(widget.reader);
      if (result?.$2 == true) scans.add(picked);
    }
    return scans;
  }
  String? _error;
  bool _busy = false;

  Future<void> _choose() async {
    setState(() {
      _error = null;
      _busy = true;
    });
    List<PickedDocumentEntry>? entries;
    try {
      // The native multi-document picker (OpenMultipleDocuments on
      // the file_picker channel): one entry per picked file,
      // failures included, bytes in memory only.
      entries =
          await (widget.picker ?? KnowledgeDocumentPicker()).pickDocuments();
    } on KnowledgePickException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message ?? LabsCopy.pickFailed;
      });
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = LabsCopy.pickFailed;
      });
      return;
    }
    if (!mounted) return;
    if (entries == null || entries.isEmpty) {
      setState(() => _busy = false);
      return;
    }
    // Per-file conversion: a non-PDF or an unreadable file is NOT a
    // sheet error in the batch flow — it becomes an explained row
    // on the batch review (ACCEPTANCE B-1).
    setState(() {
      _busy = false;
      _selected = [for (final e in entries!) LabsBatchEntry.fromPick(e)];
      _scanNotes = _inspectSelection(_selected);
    });
  }

  String _rowMeta(LabsBatchEntry entry) {
    final picked = entry.picked;
    if (picked != null) return LabsCopy.fileMeta(picked.sizeLabel);
    if (entry.errorCode == 'BATCH_LIMIT') return LabsCopy.outcomeBatchLimit;
    if (!entry.isPdf) return LabsCopy.fileNotPdf;
    return LabsCopy.unrecognizedFile;
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
            top: BorderSide(color: NotelColors.primary.withValues(alpha: 0.25))),
      ),
      padding: EdgeInsets.fromLTRB(
          20, 10, 20, 22 + MediaQuery.of(context).viewPadding.bottom),
      // Scrollable: a full batch selection (20 files) plus the notes
      // and actions can exceed a short screen's height.
      child: SingleChildScrollView(
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Text(LabsCopy.pickTitle,
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: NotelColors.textPrimary)),
          const SizedBox(height: 4),
          Text(LabsCopy.pickSubtitleBatch,
              style: TextStyle(
                  fontSize: 13, height: 1.38, color: NotelColors.textSecondary)),
          const SizedBox(height: 10),
          if (selected.isNotEmpty) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final entry in selected) ...[
                    _FileRow(
                      name: entry.name,
                      meta: _rowMeta(entry),
                      selected: true,
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
            FutureBuilder<Set<LabsPickedPdf>>(
              future: _scanNotes,
              builder: (_, snapshot) => snapshot.connectionState == ConnectionState.done &&
                      (snapshot.data?.isNotEmpty ?? false)
                  ? const _InfoNote(LabsAiCopy.pickScan)
                  : const SizedBox.shrink(),
            ),
            Text(LabsCopy.selectedCount(selected.length),
                style: TextStyle(
                    fontSize: 12.5, color: NotelColors.textSecondary)),
            const SizedBox(height: 10),
          ],
          OutlinedButton.icon(
            key: const ValueKey('labs_choose_pdf'),
            onPressed: _busy ? null : _choose,
            icon: const Icon(Icons.picture_as_pdf),
            label: Text(selected.isEmpty
                ? LabsCopy.chooseFiles
                : LabsCopy.chooseDifferentFiles),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!,
                style: TextStyle(fontSize: 12.5, color: NotelColors.error)),
          ],
          const SizedBox(height: 16),
          _InfoNote(LabsCopy.csvNote),
          const SizedBox(height: 8),
          _InfoNote(LabsCopy.disclaimerOwnResults),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton(
              key: const ValueKey('labs_pick_continue'),
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.of(context).pop(selected),
              style: FilledButton.styleFrom(
                backgroundColor: NotelColors.primary,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              child: const Text(LabsCopy.continueButton,
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
        ),
      ),
    );
  }
}

class _InfoNote extends StatelessWidget {
  final String text;
  const _InfoNote(this.text);

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info, size: 17, color: NotelColors.textSecondary),
        const SizedBox(width: 9),
        Expanded(
          child: Text(text,
              style: TextStyle(
                  fontSize: 12, height: 1.37, color: NotelColors.textSecondary)),
        ),
      ],
    );
  }
}

class _FileRow extends StatelessWidget {
  final String name;
  final String meta;
  final bool selected;
  const _FileRow({required this.name, required this.meta, this.selected = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: selected ? NotelColors.primary.withValues(alpha: 0.08) : null,
        border: Border.all(
          color: selected
              ? NotelColors.primary.withValues(alpha: 0.6)
              : Colors.white.withValues(alpha: 0.06),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: NotelColors.error.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.description, size: 21, color: NotelColors.error),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary)),
                const SizedBox(height: 2),
                Text(meta,
                    style: TextStyle(
                        fontSize: 11.5, color: NotelColors.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Steps 2 + 3 — preview and landed (one route, phases) ───────────

enum _Phase { parsing, preview, saving, landed, notReadable, unrecognized }

class LabsImportScreen extends StatefulWidget {
  final LabsPickedPdf picked;
  final LabsApi api;
  final PdfTextLayerReader? reader;

  /// Smart-routing notice (labs_document_router.dart), shown above the
  /// preview when the document came from the coach documents upload.
  final String? routedNotice;
  final LabsAiEntry aiEntry;
  final ValueChanged<LabsAiExit>? onAiFinished;

  const LabsImportScreen({
    super.key,
    required this.picked,
    required this.api,
    this.reader,
    this.routedNotice,
    this.aiEntry = LabsAiEntry.labsImport,
    this.onAiFinished,
  });

  @override
  State<LabsImportScreen> createState() => _LabsImportScreenState();
}

class _LabsImportScreenState extends State<LabsImportScreen> {
  _Phase _phase = _Phase.parsing;
  LabParseOutcome? _outcome;
  LabImportReceipt? _receipt;
  String? _saveError;
  LabsAiScan? _scan;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  Future<void> _parse() async {
    final bytes = widget.picked.takeBytes();
    if (bytes == null) {
      setState(() {
        _outcome = const LabParseUnrecognized(
            LabUnrecognizedReason.unreadableFile,
            code: 'NO_BYTES');
        _phase = _Phase.unrecognized;
      });
      return;
    }
    // TODO(labs-perf): run in a background isolate (compute) once the
    // concrete reader is chosen; multi-page parses may jank the UI.
    final (outcome, scanEligible) = await inspectLabsAiPdf(bytes, reader: widget.reader);
    if (!mounted) {
      if (scanEligible) bytes.fillRange(0, bytes.length, 0);
      return;
    }
    if (scanEligible) {
      setState(() => _scan = LabsAiScan(bytes));
      return;
    }
    setState(() {
      _outcome = outcome;
      _phase = switch (outcome) {
        LabParseReadable() => _Phase.preview,
        LabParseNotReadableYet() => _Phase.notReadable,
        LabParseUnrecognized() => _Phase.unrecognized,
      };
    });
  }

  @override
  void dispose() {
    _scan?.dispose();
    super.dispose();
  }

  Future<void> _confirm(LabParseReadable r) async {
    setState(() {
      _phase = _Phase.saving;
      _saveError = null;
    });
    try {
      final receipt = await widget.api.importReport(r.report);
      if (!mounted) return;
      setState(() {
        _receipt = receipt;
        _phase = _Phase.landed;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.preview;
        _saveError = LabsCopy.importFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scan = _scan;
    if (scan != null) {
      return LabsAiScreen(
        fileName: widget.picked.name,
        scan: scan,
        api: widget.api,
        entry: widget.aiEntry,
        onExit: (result) {
          widget.onAiFinished?.call(result);
          final receipt = result.receipt;
          Navigator.of(context).pop(receipt == null
              ? null : LabsImportExit(receipt.reportId, viewRequested: false));
        },
      );
    }
    final landed = _phase == _Phase.landed;
    // System back on the landed step must still report the stored id
    // (the routing undo needs it), so it pops with the exit value.
    return PopScope<LabsImportExit>(
      canPop: !landed && _phase != _Phase.saving,
      onPopInvokedWithResult: (didPop, _) {
        final r = _receipt;
        if (!didPop && landed && r != null) {
          Navigator.of(context)
              .pop(LabsImportExit(r.reportId, viewRequested: false));
        }
      },
      child: _scaffold(landed),
    );
  }

  Widget _scaffold(bool landed) {
    return Scaffold(
      backgroundColor: NotelColors.background,
      appBar: AppBar(
        backgroundColor: NotelColors.background,
        elevation: 0,
        automaticallyImplyLeading: !landed,
        title: Text(
          landed ? LabsCopy.landedAppBar : LabsCopy.previewTitle,
          style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: NotelColors.textPrimary),
        ),
        actions: [
          if (!landed)
            IconButton(
              icon: Icon(Icons.close, color: NotelColors.textPrimary),
              tooltip: LabsCopy.cancel,
              onPressed: _phase == _Phase.saving
                  ? null
                  : () => Navigator.of(context).pop(),
            ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: switch (_phase) {
            _Phase.parsing => _centerProgress(LabsCopy.reading),
            _Phase.saving => _centerProgress(LabsCopy.importing),
            _Phase.preview => _preview(_outcome as LabParseReadable),
            _Phase.landed => _landed(_outcome as LabParseReadable, _receipt!),
            _Phase.notReadable => _refusal(
                LabsCopy.notReadableTitle,
                LabsAiCopy.unavailable),
            _Phase.unrecognized => _refusal(
                LabsCopy.unrecognizedTitle,
                switch ((_outcome as LabParseUnrecognized?)?.reason) {
                  LabUnrecognizedReason.noDrawDate =>
                    LabsCopy.unrecognizedNoDate,
                  LabUnrecognizedReason.noResultTable =>
                    LabsCopy.unrecognizedNoTable,
                  LabUnrecognizedReason.providerAmbiguous =>
                    LabsCopy.unrecognizedAmbiguous,
                  _ => LabsCopy.unrecognizedFile,
                }),
          },
        ),
      ),
    );
  }

  Widget _centerProgress(String label) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: NotelColors.primary),
            const SizedBox(height: 14),
            Text(label, style: TextStyle(color: NotelColors.textSecondary)),
          ],
        ),
      );

  // B3 / unrecognized: a first-class outcome, not an error state.
  Widget _refusal(String title, String body) {
    return Column(
      children: [
        const SizedBox(height: 40),
        Icon(Icons.hide_source, size: 48, color: NotelColors.textSecondary),
        const SizedBox(height: 16),
        Text(title,
            style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                color: NotelColors.textPrimary)),
        const SizedBox(height: 8),
        Text(body,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 13.5, height: 1.4, color: NotelColors.textSecondary)),
        const Spacer(),
        _primaryButton(LabsCopy.done, () => Navigator.of(context).pop()),
      ],
    );
  }

  Widget _preview(LabParseReadable r) {
    final report = r.report;
    final sample = <LabResultRow>[
      ...report.results.where((x) => x.isFlagged).take(2),
    ];
    for (final x in report.results) {
      if (sample.length >= 4) break;
      if (!x.isFlagged) sample.add(x);
    }
    final lookItems = <String>[
      for (final u in r.unreadable) _unreadableLine(u),
      if (r.skippedNoteBlocks > 0) LabsCopy.notesSkipped,
    ];
    final n = report.resultCount;
    return Column(
      children: [
        Expanded(
          child: ListView(
            children: [
              if (widget.routedNotice != null) ...[
                LabCard(
                  padding: const EdgeInsets.all(14),
                  tint: NotelColors.primary.withValues(alpha: 0.07),
                  child: Text(widget.routedNotice!,
                      style: TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: NotelColors.textPrimary)),
                ),
                const SizedBox(height: 12),
              ],
              LabCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                child: _FileRowBare(
                  name: widget.picked.name,
                  meta: LabsCopy.filePages(r.report.source, r.pageCount),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: _Stat('$n', LabsCopy.statResults)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: _Stat('${report.panelCount}', LabsCopy.statPanels)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: _Stat(formatLabDate(report.drawDate),
                          LabsCopy.statDate,
                          small: true)),
                ],
              ),
              if (sample.isNotEmpty) ...[
                const LabSectionLabel(LabsCopy.sampleSection),
                LabRowsCard(rows: [for (final s in sample) _PreviewRow(s)]),
              ],
              if (lookItems.isNotEmpty) _NeedsALook(lookItems),
              if (_saveError != null) ...[
                const SizedBox(height: 12),
                Text(_saveError!,
                    style: TextStyle(fontSize: 13, color: NotelColors.error)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _primaryButton(
          n == 0 ? LabsCopy.nothingToImport : LabsCopy.importN(n),
          n == 0 ? null : () => _confirm(r),
          key: const ValueKey('labs_import_confirm'),
        ),
        _ghostButton(LabsCopy.cancel, () => Navigator.of(context).pop()),
      ],
    );
  }

  String _unreadableLine(LabUnreadableRow u) => switch (u.reason) {
        LabUnreadableReason.unreadableResult => LabsCopy.unreadableResult(u.label),
        LabUnreadableReason.missingResult => LabsCopy.unreadableMissing(u.label),
        LabUnreadableReason.unreadablePrevious =>
          LabsCopy.unreadablePrevious(u.label),
        LabUnreadableReason.orphanCells => LabsCopy.unreadableOrphan(u.label),
        LabUnreadableReason.pageWithoutText => LabsCopy.unreadablePage(u.page),
      };

  Widget _landed(LabParseReadable r, LabImportReceipt receipt) {
    final already = receipt.reportAlreadyOnFile && receipt.resultsImported == 0;
    final title = labReportTitle(r.report.panels);
    final trend =
        receipt.trendUpdates.isEmpty ? null : receipt.trendUpdates.first;
    return Column(
      children: [
        Expanded(
          child: ListView(
            children: [
              const SizedBox(height: 34),
              Center(
                child: Container(
                  width: 84,
                  height: 84,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: NotelColors.success.withValues(alpha: 0.13),
                    border: Border.all(
                        color: NotelColors.success.withValues(alpha: 0.5),
                        width: 1.5),
                  ),
                  child: Icon(Icons.check, size: 42, color: NotelColors.success),
                ),
              ),
              const SizedBox(height: 18),
              Center(
                child: Text(
                  already ? LabsCopy.landedAlreadyTitle : LabsCopy.landedTitle,
                  style: TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.w800,
                      color: NotelColors.textPrimary),
                ),
              ),
              const SizedBox(height: 5),
              Center(
                child: Text(
                  LabsCopy.landedSub(formatLabDate(r.report.drawDate), title,
                      r.report.source),
                  style: TextStyle(
                      fontSize: 13.5, color: NotelColors.textSecondary),
                ),
              ),
              const SizedBox(height: 22),
              LabRowsCard(rows: [
                _LandedRow(
                  icon: Icons.science,
                  title: LabsCopy.rowResultsImported,
                  sub: LabsCopy.acrossPanels(receipt.panelCount),
                  value: receipt.resultsImported,
                ),
                _LandedRow(
                  icon: Icons.warning_amber,
                  iconColor: NotelColors.warning,
                  title: LabsCopy.rowFlagged,
                  sub: LabsCopy.rowFlaggedSub,
                  value: receipt.flaggedCount,
                ),
                if (trend != null)
                  _LandedRow(
                    icon: Icons.trending_up,
                    title: LabsCopy.rowTrendUpdated(trend.analyteName),
                    sub: LabsCopy.rowTrendSub(trend.drawsOnFile),
                    value: trend.drawsOnFile,
                  ),
                _LandedRow(
                  icon: Icons.check_circle,
                  title: LabsCopy.rowDuplicates,
                  sub: LabsCopy.rowDuplicatesSub,
                  value: receipt.duplicatesSkipped,
                ),
              ]),
            ],
          ),
        ),
        _primaryButton(
            LabsCopy.viewReport,
            () => Navigator.of(context).pop(
                LabsImportExit(receipt.reportId, viewRequested: true))),
        _ghostButton(
            LabsCopy.done,
            () => Navigator.of(context).pop(
                LabsImportExit(receipt.reportId, viewRequested: false))),
      ],
    );
  }

  Widget _primaryButton(String label, VoidCallback? onTap, {Key? key}) =>
      SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton(
          key: key,
          onPressed: onTap,
          style: FilledButton.styleFrom(
            backgroundColor: NotelColors.primary,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          child: Text(label,
              style:
                  const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
        ),
      );

  Widget _ghostButton(String label, VoidCallback onTap) => SizedBox(
        width: double.infinity,
        height: 48,
        child: TextButton(
          onPressed: _phase == _Phase.saving ? null : onTap,
          child: Text(label,
              style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.textSecondary)),
        ),
      );
}

class _FileRowBare extends StatelessWidget {
  final String name;
  final String meta;
  const _FileRowBare({required this.name, required this.meta});

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: NotelColors.error.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(Icons.description, size: 23, color: NotelColors.error),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: NotelColors.textPrimary)),
                const SizedBox(height: 2),
                Text(meta,
                    style: TextStyle(
                        fontSize: 12, color: NotelColors.textSecondary)),
              ],
            ),
          ),
        ],
      );
}

class _Stat extends StatelessWidget {
  final String value;
  final String label;
  final bool small;
  const _Stat(this.value, this.label, {this.small = false});

  @override
  Widget build(BuildContext context) => LabCard(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 13),
        child: Column(
          children: [
            Text(value,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: small ? 16.5 : 20,
                    fontWeight: FontWeight.w800,
                    color: NotelColors.primary)),
            const SizedBox(height: 3),
            Text(label,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 11, color: NotelColors.textSecondary)),
          ],
        ),
      );
}

class _PreviewRow extends StatelessWidget {
  final LabResultRow row;
  const _PreviewRow(this.row);

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      if (labRangeText(row).isNotEmpty) labRangeText(row),
      if (row.prevResultLiteral != null)
        LabsCopy.previousKept(row.prevResultLiteral!),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(row.analyteName,
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: NotelColors.textPrimary)),
                if (parts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(parts.join(' · '),
                      style: TextStyle(
                          fontSize: 11.5, color: NotelColors.textSecondary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text.rich(TextSpan(children: [
            TextSpan(
                text: row.resultLiteral,
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: NotelColors.textPrimary)),
            if (row.units.isNotEmpty)
              TextSpan(
                  text: ' ${row.units}',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.textSecondary)),
          ])),
          if (row.flag != null) ...[
            const SizedBox(width: 10),
            LabFlagChip(row.flag!),
          ],
        ],
      ),
    );
  }
}

class _NeedsALook extends StatelessWidget {
  final List<String> items;
  const _NeedsALook(this.items);

  @override
  Widget build(BuildContext context) {
    final amber = NotelColors.warning;
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(15, 14, 15, 14),
      decoration: BoxDecoration(
        color: amber.withValues(alpha: 0.07),
        border: Border.all(color: amber.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.warning_amber, size: 18, color: amber),
            const SizedBox(width: 8),
            Text(LabsCopy.needsALook(items.length),
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w700, color: amber)),
          ]),
          const SizedBox(height: 9),
          for (final t in items)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ',
                      style: TextStyle(color: NotelColors.textPrimary)),
                  Expanded(
                    child: Text(t,
                        style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            color: NotelColors.textPrimary)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _LandedRow extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String title;
  final String sub;
  final int value;
  const _LandedRow({
    required this.icon,
    required this.title,
    required this.sub,
    required this.value,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: NotelColors.surfaceHigh,
              ),
              child: Icon(icon, size: 18, color: iconColor ?? NotelColors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: NotelColors.textPrimary)),
                  const SizedBox(height: 1),
                  Text(sub,
                      style: TextStyle(
                          fontSize: 11.5, color: NotelColors.textSecondary)),
                ],
              ),
            ),
            Text('$value',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: NotelColors.textPrimary)),
          ],
        ),
      );
}
