import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_ai_api.dart';
import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:tabs_lab/src/data/labs_ai_preflight.dart';
import 'package:tabs_lab/src/data/labs_ai_scan.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_ai_strings.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_import_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Labs batch import (Dec 2026) — multi-select import with a review
/// step and a per-file outcome list (ACCEPTANCE B-1…B-6).
///
/// Phases: parse (sequential, on-device) → review (every file's
/// state shown, ONE confirm) → import (sequential
/// [LabsApi.importReport]) → final outcome list.
///
/// Invariants carried from v1 (do not regress):
/// - C3: nothing is stored before the user's confirm tap on the
///   review. Parsing is on-device only.
/// - A5: PDF bytes live only in memory, dropped per file right
///   after its parse via [LabsPickedPdf.takeBytes]; the import
///   payload ([LabReportDraft.toImportJson]) carries no bytes and
///   no file names.
/// - A4: no logging anywhere in this file; failures surface as
///   copy + stable codes only.
/// - B2: a readable file's row carries its unreadable-row lines
///   (expandable) with the same LabsCopy lines the single-file
///   preview uses.
/// - B3: an image-only PDF ends at "Not readable yet" — nothing
///   saved. No OCR, no model fallback.

/// Ship marker for the Labs batch import feature. It rides a
/// runtime object on this path ([LabsBatchDecision], the
/// LabsGateDecision pattern from PR #248): an instance getter +
/// toString() interpolation + a stored static — never a bare const
/// reference, which AOT const-folds away.
const String labsBatchImportMarker = 'labs_batch_import_v1';

/// The outcome of one batch-flow decision: how many files the batch
/// was opened with. Runtime object created and stored on the batch
/// path so [marker] flows through non-const-foldable code.
class LabsBatchDecision {
  final int fileCount;

  const LabsBatchDecision({required this.fileCount});

  String get marker => labsBatchImportMarker;

  bool get on => marker.isNotEmpty && fileCount > 0;

  @override
  String toString() =>
      'LabsBatchDecision($marker files=$fileCount on=$on)';
}

/// Records [LabsBatchDecision]s for the batch flow (the
/// LabsGate.lastDecision pattern).
abstract final class LabsBatchGate {
  static LabsBatchDecision? lastDecision;

  static bool enabledForCount(int fileCount) {
    final decision = LabsBatchDecision(fileCount: fileCount);
    lastDecision = decision;
    return decision.on;
  }
}

/// One picked file entering the batch flow, converted from a
/// [PickedDocumentEntry]. Exactly one shape holds:
/// - [picked] set: the file's bytes are in memory, ready to parse;
/// - [errorCode] set: the picker could not read the file
///   (`BATCH_LIMIT` past the batch cap, otherwise a read failure) —
///   the file still gets an explained row;
/// - [isPdf] false: the file was read but is not a PDF.
class LabsBatchEntry {
  final String name;
  final LabsPickedPdf? picked;
  final String? errorCode;
  final bool isPdf;

  const LabsBatchEntry({
    required this.name,
    this.picked,
    this.errorCode,
    this.isPdf = true,
  });

  /// Converts one multi-picker entry: picker failures keep their
  /// code, non-PDFs are flagged (their bytes are dropped, never
  /// parsed), and PDF bytes are decoded in memory only (A5).
  factory LabsBatchEntry.fromPick(PickedDocumentEntry entry) {
    final f = entry.file;
    if (entry.errorCode != null || f == null) {
      return LabsBatchEntry(
        name: entry.name,
        errorCode: entry.errorCode ?? 'READ_FAILED',
      );
    }
    final isPdf = f.mimeType == 'application/pdf' ||
        f.name.toLowerCase().endsWith('.pdf');
    if (!isPdf) return LabsBatchEntry(name: f.name, isPdf: false);
    final Uint8List bytes;
    try {
      bytes = base64Decode(f.base64Data);
    } catch (_) {
      return LabsBatchEntry(name: f.name, errorCode: 'READ_FAILED');
    }
    return LabsBatchEntry(
      name: f.name,
      picked: LabsPickedPdf(name: f.name, bytes: bytes),
    );
  }

  @override
  String toString() => 'LabsBatchEntry($name, '
      '${picked != null ? 'picked' : errorCode ?? 'notPdf'})';
}

/// The per-file state of one batch row. Every picked file ends in
/// exactly one explained outcome state (ACCEPTANCE §3).
enum LabsBatchItemState {
  pending,
  ready,
  notALabReport,
  notReadableYet,
  couldNotRead,
  notPdf,
  batchLimit,
  importing,
  imported,
  alreadyImported,
  saveFailed,
}

class _BatchItem {
  final LabsBatchEntry entry;
  LabsBatchItemState state = LabsBatchItemState.pending;
  LabParseReadable? readable;
  String? subLine;
  List<String> lookLines = const [];
  LabImportReceipt? receipt;
  LabsAiScan? scan;

  _BatchItem(this.entry);

  String get name => entry.name;
}

enum _BatchPhase { reading, review, importing, done }

class LabsBatchImportScreen extends StatefulWidget {
  final List<LabsBatchEntry> entries;
  final LabsApi? api;
  final PdfTextLayerReader? reader;

  const LabsBatchImportScreen({
    super.key,
    required this.entries,
    this.api,
    this.reader,
  });

  @override
  State<LabsBatchImportScreen> createState() =>
      _LabsBatchImportScreenState();
}

class _LabsBatchImportScreenState extends State<LabsBatchImportScreen> {
  late final LabsApi _api = widget.api ?? LabsApi();
  late final List<_BatchItem> _items = [
    for (final e in widget.entries) _BatchItem(e),
  ];
  _BatchPhase _phase = _BatchPhase.reading;
  int _progressK = 0;
  int _progressN = 0;

  @override
  void initState() {
    super.initState();
    // The ship marker rides this runtime decision on the batch
    // path (see labsBatchImportMarker).
    LabsBatchGate.enabledForCount(widget.entries.length);
    _progressN = _items.length;
    _progressK = _items.isEmpty ? 0 : 1;
    _parseAll();
  }

  int get _readyCount =>
      _items.where((i) => i.state == LabsBatchItemState.ready).length;

  @override
  void dispose() {
    for (final item in _items) {
      item.scan?.dispose();
      final remaining = item.entry.picked?.takeBytes();
      remaining?.fillRange(0, remaining.length, 0);
    }
    super.dispose();
  }

  Future<void> _parseAll() async {
    Future<bool>? availability;
    for (var idx = 0; idx < _items.length; idx++) {
      if (!mounted) return;
      if (idx > 0) {
        setState(() => _progressK = idx + 1);
      }
      final item = _items[idx];
      final entry = item.entry;
      if (entry.errorCode == 'BATCH_LIMIT') {
        item.state = LabsBatchItemState.batchLimit;
      } else if (entry.errorCode != null) {
        item.state = LabsBatchItemState.couldNotRead;
        item.subLine = LabsCopy.unrecognizedFile;
      } else if (!entry.isPdf) {
        item.state = LabsBatchItemState.notPdf;
        item.subLine = LabsCopy.fileNotPdf;
      } else if (entry.picked == null) {
        item.state = LabsBatchItemState.couldNotRead;
        item.subLine = LabsCopy.unrecognizedFile;
      } else {
        final inspection = entry.picked!.takeInspection();
        final bytes = entry.picked!.takeBytes();
        if (bytes == null) {
          item.state = LabsBatchItemState.couldNotRead;
          item.subLine = LabsCopy.unrecognizedFile;
        } else {
          final (outcome, scanEligible) =
              await (inspection ?? inspectLabsAiPdf(bytes, reader: widget.reader));
          if (!mounted) {
            if (scanEligible) bytes.fillRange(0, bytes.length, 0);
            return;
          }
          switch (outcome) {
            case LabParseReadable():
              item.state = LabsBatchItemState.ready;
              item.readable = outcome;
              item.lookLines = [
                for (final u in outcome.unreadable) _unreadableLine(u),
                if (outcome.skippedNoteBlocks > 0) LabsCopy.notesSkipped,
              ];
            case LabParseNotReadableYet():
              item.state = LabsBatchItemState.notReadableYet;
              item.subLine = LabsAiCopy.unavailable;
              if (scanEligible) {
                final scan = LabsAiScan(bytes);
                item.scan = scan;
                // Juno condition (Item 5(a)): S-37 may render only on a
                // live availability check at display time. The check is
                // deliberately NOT awaited here — parsing must never
                // stall behind a network leg; the row upgrades to S-37
                // when the check resolves true, and the scan is dropped
                // when it resolves false.
                unawaited(_upgradeScanRow(
                    item, scan, availability ??= _api.aiIntakeAvailable()));
              }
            case LabParseUnrecognized():
              switch (outcome.reason) {
                case LabUnrecognizedReason.noResultTable:
                  item.state = LabsBatchItemState.notALabReport;
                  item.subLine = LabsCopy.unrecognizedNoTable;
                case LabUnrecognizedReason.providerAmbiguous:
                  item.state = LabsBatchItemState.notALabReport;
                  item.subLine = LabsCopy.unrecognizedAmbiguous;
                case LabUnrecognizedReason.noDrawDate:
                  item.state = LabsBatchItemState.notALabReport;
                  item.subLine = LabsCopy.unrecognizedNoDate;
                case LabUnrecognizedReason.unreadableFile:
                  item.state = LabsBatchItemState.couldNotRead;
                  item.subLine = LabsCopy.unrecognizedFile;
              }
          }
        }
      }
      if (mounted) setState(() {});
    }
    if (!mounted) return;
    setState(() => _phase = _BatchPhase.review);
  }

  String _unreadableLine(LabUnreadableRow u) => switch (u.reason) {
        LabUnreadableReason.unreadableResult =>
          LabsCopy.unreadableResult(u.label),
        LabUnreadableReason.missingResult =>
          LabsCopy.unreadableMissing(u.label),
        LabUnreadableReason.unreadablePrevious =>
          LabsCopy.unreadablePrevious(u.label),
        LabUnreadableReason.orphanCells => LabsCopy.unreadableOrphan(u.label),
        LabUnreadableReason.pageWithoutText =>
          LabsCopy.unreadablePage(u.page),
      };

  Future<void> _importAll() async {
    final ready = [
      for (final i in _items)
        if (i.state == LabsBatchItemState.ready) i,
    ];
    if (ready.isEmpty) return;
    setState(() {
      _phase = _BatchPhase.importing;
      _progressK = 1;
      _progressN = ready.length;
    });
    for (var idx = 0; idx < ready.length; idx++) {
      if (!mounted) return;
      if (idx > 0) setState(() => _progressK = idx + 1);
      await _importOne(ready[idx]);
      if (!mounted) return;
      setState(() {});
    }
    if (!mounted) return;
    setState(() => _phase = _BatchPhase.done);
  }

  /// One import attempt for [item]; maps the receipt to the file's
  /// outcome (a receipt with 0 new results on an already-on-file
  /// report is "already imported" — the v1 dedupe identity, which
  /// also makes a file picked twice in one batch read
  /// already-on-file on its second import).
  Future<void> _importOne(_BatchItem item) async {
    final readable = item.readable;
    if (readable == null) return;
    setState(() => item.state = LabsBatchItemState.importing);
    try {
      final receipt = await _api.importReport(readable.report);
      item.receipt = receipt;
      item.state =
          receipt.reportAlreadyOnFile && receipt.resultsImported == 0
              ? LabsBatchItemState.alreadyImported
              : LabsBatchItemState.imported;
    } catch (_) {
      item.state = LabsBatchItemState.saveFailed;
    }
  }

  /// Per-file retry for a save failure. The row itself is the tap
  /// target (Juno item 7's binding condition for outcomeSaveFailed).
  Future<void> _retry(_BatchItem item) async {
    if (item.state != LabsBatchItemState.saveFailed) return;
    await _importOne(item);
    if (mounted) setState(() {});
  }

  void _openReport(_BatchItem item) {
    final receipt = item.receipt;
    if (receipt == null) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          LabsReportDetailScreen(reportId: receipt.reportId, api: _api),
    ));
  }

  /// Resolves the live availability check for a retained scan row:
  /// upgrades the row to the S-37 line when the fallback is available
  /// at display time; drops the retained scan when it is not.
  Future<void> _upgradeScanRow(
      _BatchItem item, LabsAiScan scan, Future<bool> availability) async {
    final available = await availability;
    if (!mounted || !identical(item.scan, scan)) return;
    if (available) {
      if (item.state == LabsBatchItemState.notReadableYet) {
        setState(() => item.subLine = LabsAiCopy.scan(item.name));
      }
    } else {
      scan.dispose();
      item.scan = null;
    }
  }

  Future<void> _openScan(_BatchItem item) async {
    final scan = item.scan;
    if (scan == null || _phase != _BatchPhase.review) return;
    setState(() {
      item.scan = null;
      item.subLine = null;
    });
    final exit = await Navigator.of(context).push<LabsAiExit>(MaterialPageRoute(
      builder: (_) => LabsAiScreen(
        fileName: item.name, scan: scan, api: _api, entry: LabsAiEntry.labsImport,
        onExit: (result) => Navigator.of(context).pop(result),
      ),
    ));
    scan.dispose();
    if (!mounted) return;
    final receipt = exit?.receipt;
    if (receipt != null) {
      setState(() {
        item.receipt = receipt;
        item.state = receipt.resultsImported == 0
            ? LabsBatchItemState.alreadyImported : LabsBatchItemState.imported;
      });
    }
  }

  void _onRowTap(_BatchItem item) {
    switch (item.state) {
      case LabsBatchItemState.notReadableYet:
        _openScan(item);
      case LabsBatchItemState.saveFailed:
        _retry(item);
      case LabsBatchItemState.imported:
      case LabsBatchItemState.alreadyImported:
        _openReport(item);
      default:
        break;
    }
  }

  String _stateLabel(_BatchItem item) => switch (item.state) {
        LabsBatchItemState.pending => LabsCopy.reading,
        LabsBatchItemState.ready => LabsCopy.filePages(
            item.readable?.report.source ?? 'labcorp_pdf',
            item.readable?.pageCount ?? 0),
        LabsBatchItemState.notALabReport => LabsCopy.outcomeNotALab,
        LabsBatchItemState.notReadableYet => LabsCopy.outcomeNotReadable,
        LabsBatchItemState.couldNotRead => LabsCopy.outcomeUnreadable,
        LabsBatchItemState.notPdf => LabsCopy.outcomeUnreadable,
        LabsBatchItemState.batchLimit => LabsCopy.outcomeBatchLimit,
        LabsBatchItemState.importing => LabsCopy.importing,
        LabsBatchItemState.imported => LabsCopy.outcomeImported,
        LabsBatchItemState.alreadyImported =>
          LabsCopy.outcomeAlreadyImported,
        LabsBatchItemState.saveFailed => LabsCopy.outcomeSaveFailed,
      };

  @override
  Widget build(BuildContext context) {
    final busy = _phase == _BatchPhase.reading ||
        _phase == _BatchPhase.importing;
    return PopScope<void>(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: NotelColors.background,
        appBar: AppBar(
          backgroundColor: NotelColors.background,
          elevation: 0,
          title: Text(
            LabsCopy.batchReviewTitle,
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: NotelColors.textPrimary),
          ),
          actions: [
            IconButton(
              icon: Icon(Icons.close, color: NotelColors.textPrimary),
              tooltip: LabsCopy.cancel,
              onPressed: busy ? null : () => Navigator.of(context).pop(),
            ),
          ],
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: _phase == _BatchPhase.reading
                ? _centerProgress(
                    LabsCopy.batchReading(_progressK, _progressN))
                : _body(),
          ),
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

  Widget _body() {
    final ready = _readyCount;
    return Column(
      children: [
        Expanded(
          child: ListView(
            children: [
              if (_phase == _BatchPhase.importing) ...[
                Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.5, color: NotelColors.primary),
                    ),
                    const SizedBox(width: 10),
                    Text(LabsCopy.batchImporting(_progressK, _progressN),
                        style:
                            TextStyle(color: NotelColors.textSecondary)),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (_phase == _BatchPhase.review) ...[
                Text(LabsCopy.batchReviewSummary(ready, _items.length),
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: NotelColors.textPrimary)),
                if (ready == 0) ...[
                  const SizedBox(height: 6),
                  Text(LabsCopy.batchNothingReady,
                      style: TextStyle(
                          fontSize: 13.5,
                          color: NotelColors.textSecondary)),
                ],
                const SizedBox(height: 12),
              ],
              for (var i = 0; i < _items.length; i++) ...[
                _BatchRow(
                  key: ValueKey('labs_batch_row_$i'),
                  item: _items[i],
                  label: _stateLabel(_items[i]),
                  onTap: () => _onRowTap(_items[i]),
                ),
                const SizedBox(height: 10),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_phase == _BatchPhase.review && ready > 0)
          _primaryButton(
            LabsCopy.importNReports(ready),
            _importAll,
            key: const ValueKey('labs_batch_import_confirm'),
          ),
        if (_phase == _BatchPhase.review)
          _ghostButton(
              LabsCopy.cancel, () => Navigator.of(context).pop()),
        if (_phase == _BatchPhase.done)
          _primaryButton(
              LabsCopy.done, () => Navigator.of(context).pop()),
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
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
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
          onPressed: onTap,
          child: Text(label,
              style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: NotelColors.textSecondary)),
        ),
      );
}

class _BatchRow extends StatefulWidget {
  final _BatchItem item;
  final String label;
  final VoidCallback onTap;
  const _BatchRow({super.key, required this.item, required this.label,
      required this.onTap});

  @override
  State<_BatchRow> createState() => _BatchRowState();
}

class _BatchRowState extends State<_BatchRow> {
  bool _expanded = false;

  _BatchItem get item => widget.item;

  bool get _tappable =>
      item.scan != null ||
      item.state == LabsBatchItemState.saveFailed ||
      item.state == LabsBatchItemState.imported ||
      item.state == LabsBatchItemState.alreadyImported;

  @override
  Widget build(BuildContext context) {
    final failed = item.state == LabsBatchItemState.saveFailed;
    return LabCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            // For a save failure the ROW ITSELF is the retry tap
            // target (Juno item 7); for an imported file it opens
            // the report detail. All other states are inert.
            onTap: _tappable ? widget.onTap : null,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: NotelColors.error.withValues(alpha: 0.13),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.description,
                        size: 21, color: NotelColors.error),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: NotelColors.textPrimary)),
                        const SizedBox(height: 2),
                        Text(widget.label,
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: failed
                                    ? NotelColors.error
                                    : NotelColors.textSecondary)),
                        if (item.scan != null) const Text(LabsAiCopy.pickScan),
                        if (item.subLine != null) ...[
                          const SizedBox(height: 2),
                          Text(item.subLine!,
                              style: TextStyle(
                                  fontSize: 12,
                                  height: 1.35,
                                  color: NotelColors.textSecondary)),
                        ],
                      ],
                    ),
                  ),
                  if (item.state == LabsBatchItemState.imported ||
                      item.state == LabsBatchItemState.alreadyImported)
                    Icon(Icons.chevron_right,
                        size: 20, color: NotelColors.textSecondary),
                ],
              ),
            ),
          ),
          if (item.lookLines.isNotEmpty) ...[
            // B2 expansion, hand-rolled: an ExpansionTile's ListTile
            // paints on the nearest Material ancestor, which the
            // LabCard's decorated box hides (framework assertion).
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                          LabsCopy.needsALook(item.lookLines.length),
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: NotelColors.warning)),
                    ),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 20,
                      color: NotelColors.warning,
                    ),
                  ],
                ),
              ),
            ),
            if (_expanded)
              for (final line in item.lookLines)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(line,
                        style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: NotelColors.textPrimary)),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}
