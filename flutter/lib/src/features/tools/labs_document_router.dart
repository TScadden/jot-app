import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/knowledge_documents.dart';
import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_document_classifier.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';
import 'package:tabs_lab/src/features/tools/labs_import_flow.dart';
import 'package:tabs_lab/src/features/tools/labs_report_detail_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Labs (DRAFT) — smart routing from the coach documents upload
/// (SPEC "Smart routing", ACCEPTANCE D1–D4).
///
/// Where it hooks in: settings_screen.dart `_pickAndAddDocument` and
/// `_showTextNoteDialog` call [LabsDocumentRouter] AFTER the pick and
/// BEFORE `KnowledgeDocumentService.addDocument` (which uploads the
/// bytes to `knowledge_documents`) and before `extractFromBytes` (which
/// sends them to Gemini). A detected lab therefore never reaches the
/// documents table, the extraction call, or the coach text index.
///
/// Routing moment (SPEC OPEN POINT 1): drafted per the recorded default
/// lean — AUTOMATIC routing with a clear notice and an undo:
///   - the notice sits at the top of the Labs import preview, and
///     nothing is stored until the user taps Import (C3);
///   - after a routed import lands, a SnackBar offers Undo, which
///     deletes the just-stored Labs report.
///
/// Declined routing (SPEC OPEN POINT 2 — Juno's to rule, NOT decided
/// here): the draft takes the SAFE POSTURE. If the user cancels the
/// routed preview or taps Undo, the document is NOT filed as a coach
/// document either — it is held out of the documents list, the
/// extraction call, and every AI surface, and the user is told so.
/// Whether it should instead be filed (text withheld from AI), or
/// refused outright, is Juno's ruling (DRAFT-STATUS R1).
enum LabsRouteDecision {
  /// Detected lab PDF → Labs import preview (notice + undo).
  routeToLabs,

  /// Detected lab text in a text note → held out (Labs imports PDFs
  /// only); nothing stored anywhere.
  holdOut,

  /// Not a lab (or Labs is off for this account) → filed as a coach
  /// document exactly as today (D2).
  fileAsDocument,
}

class LabsRouteResult {
  final LabsRouteDecision decision;
  final LabDocumentClassification classification;

  /// Decoded PDF bytes, present only for [LabsRouteDecision.routeToLabs].
  final Uint8List? pdfBytes;

  const LabsRouteResult(this.decision, this.classification, {this.pdfBytes});

  @override
  String toString() => 'LabsRouteResult(${decision.name})';
}

class LabsDocumentRouter {
  final PdfTextLayerReader? reader;

  /// Whether Labs exists for this account (ACCEPTANCE A1). Routing to
  /// a feature the user cannot see would strand the document; with
  /// Labs off, today's behavior is unchanged (DRAFT-STATUS R2).
  ///
  /// GATE FIX (Dec 4, 2026): callers that already hold a backend MUST
  /// bind this to that instance (`LabsGate.isEnabled(backend: …)`).
  /// The default evaluates the gate through a NEW default
  /// [TabsBackend] — a different secure-storage session and HTTP
  /// client than the caller's flow — whose async legs can stall a
  /// flow that is awaiting the decision (the VC 100235 gate failure:
  /// both Settings document flows wedged behind it in the r65 tests).
  final Future<bool> Function() labsEnabled;

  LabsDocumentRouter({this.reader, Future<bool> Function()? labsEnabled})
      : labsEnabled = labsEnabled ?? (() => LabsGate.isEnabled());

  static const _notLab =
      LabDocumentClassification(LabDocumentVerdict.notLab, {'labs_off'});

  /// Decision for a picked document (the Settings "Select Document /
  /// PDF" path).
  Future<LabsRouteResult> decidePicked(PickedKnowledgeFile f) async {
    if (!await labsEnabled()) {
      return const LabsRouteResult(LabsRouteDecision.fileAsDocument, _notLab);
    }
    final isPdf = f.mimeType == 'application/pdf' ||
        f.name.toLowerCase().endsWith('.pdf');
    if (isPdf) {
      final Uint8List bytes;
      try {
        bytes = base64Decode(f.base64Data);
      } catch (_) {
        return const LabsRouteResult(
            LabsRouteDecision.fileAsDocument,
            LabDocumentClassification(
                LabDocumentVerdict.unknown, {'undecodable'}));
      }
      final c = await classifyLabPdfBytes(bytes, reader: reader);
      if (c.isLab) {
        return LabsRouteResult(LabsRouteDecision.routeToLabs, c, pdfBytes: bytes);
      }
      if (c.verdict == LabDocumentVerdict.unknown) {
        // Labs AI fallback (Dec 2026, VERA-DRAFT-RULING (c1)): the sole
        // new case in this table. Labs access is already established by
        // the early return above; the Labs import flow's own eligibility
        // checks (deterministic LabParseNotReadableYet + zero native
        // text), the server flag gate, and the Juno §1C consents govern
        // whether any fallback is actually offered. With the flag OFF
        // the flow shows S-05 and stores nothing.
        return LabsRouteResult(LabsRouteDecision.routeToLabs, c, pdfBytes: bytes);
      }
      // notLab → today's behavior; R3.
      return LabsRouteResult(LabsRouteDecision.fileAsDocument, c);
    }
    if (f.mimeType.startsWith('text/')) {
      String text;
      try {
        text = utf8.decode(base64Decode(f.base64Data), allowMalformed: true);
      } catch (_) {
        return const LabsRouteResult(
            LabsRouteDecision.fileAsDocument,
            LabDocumentClassification(
                LabDocumentVerdict.unknown, {'undecodable'}));
      }
      final c = classifyLabText(text);
      return LabsRouteResult(
          c.isLab ? LabsRouteDecision.holdOut : LabsRouteDecision.fileAsDocument,
          c);
    }
    // Images and other types cannot be classified on-device without OCR
    // (none in v1) → today's behavior; DRAFT-STATUS R3.
    return const LabsRouteResult(
        LabsRouteDecision.fileAsDocument,
        LabDocumentClassification(LabDocumentVerdict.unknown, {'not_pdf_or_text'}));
  }

  /// Decision for a typed/pasted text note ("Add Text Note").
  Future<LabsRouteResult> decideTextNote(String body) async {
    if (!await labsEnabled()) {
      return const LabsRouteResult(LabsRouteDecision.fileAsDocument, _notLab);
    }
    final c = classifyLabText(body);
    return LabsRouteResult(
        c.isLab ? LabsRouteDecision.holdOut : LabsRouteDecision.fileAsDocument,
        c);
  }
}

/// UI for a routed lab PDF: the Labs import preview with the routing
/// notice, then a SnackBar with Undo (or a held-out note when nothing
/// was stored). Never files anything as a coach document.
Future<void> runLabsRouting(
  BuildContext context, {
  required String fileName,
  required Uint8List pdfBytes,
  LabsApi? api,
  PdfTextLayerReader? reader,
  Future<void> Function()? onOrdinaryCoachEligibility,
}) async {
  final labsApi = api ?? LabsApi();
  final messenger = ScaffoldMessenger.of(context);
  var usedScanFlow = false;
  var ordinaryCoachEligibility = false;
  final exit = await LabsImportFlow.startWithPicked(
    context,
    LabsPickedPdf(name: fileName, bytes: pdfBytes),
    api: labsApi,
    reader: reader,
    routedNotice: LabsCopy.routedNotice,
    aiEntry: LabsAiEntry.coachUpload,
    onAiFinished: (result) {
      usedScanFlow = true;
      ordinaryCoachEligibility = result.ordinaryCoachEligibility;
    },
  );
  if (!context.mounted) return;
  if (usedScanFlow) {
    // The AI intake screen owned the outcome (consents, S-01…S-37).
    // Only the S-04 "other document" outcome hands control back, and
    // only to the caller's own eligibility + explicit filing flow —
    // the intake path itself never files or indexes a coach document.
    if (ordinaryCoachEligibility) await onOrdinaryCoachEligibility?.call();
    return;
  }
  if (exit == null) {
    // Declined / refused / failed: held out of documents AND Labs
    // (safe posture, OPEN POINT 2).
    messenger.showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text(LabsCopy.routedNotSaved)));
    return;
  }
  messenger.showSnackBar(SnackBar(
    duration: kAppSnackBarDuration,
    persist: false,
    content: const Text(LabsCopy.routedSaved),
    action: SnackBarAction(
      label: LabsCopy.undo,
      onPressed: () async {
        try {
          await labsApi.deleteReport(exit.reportId);
          messenger.showSnackBar(
              const SnackBar(duration: kAppSnackBarDuration, content: Text(LabsCopy.routedUndone)));
        } catch (_) {
          messenger.showSnackBar(
              const SnackBar(duration: kAppSnackBarDuration, content: Text(LabsCopy.deleteFailed)));
        }
      },
    ),
  ));
  if (exit.viewRequested && context.mounted) {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          LabsReportDetailScreen(reportId: exit.reportId, api: labsApi),
    ));
  }
}

/// UI for a held-out text note that reads as lab results.
Future<void> showLabsTextHeldOut(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: NotelColors.surface,
      title: Text(LabsCopy.heldOutTitle,
          style: TextStyle(
              color: NotelColors.textPrimary, fontWeight: FontWeight.bold)),
      content: Text(LabsCopy.heldOutBody,
          style: TextStyle(color: NotelColors.textSecondary)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
