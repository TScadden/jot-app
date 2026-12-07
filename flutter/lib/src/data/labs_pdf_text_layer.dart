import 'dart:typed_data';

import 'package:tabs_lab/src/data/labs_pdf_text_layer_pdfrx.dart';

/// Labs (DRAFT) — the PDF text-layer adapter seam (PARSER-DESIGN §2.1).
///
/// The LabCorp parser core (labcorp_pdf_parser.dart) works ONLY on the
/// abstract positioned text runs defined here, so every piece of row
/// reconstruction, panel segmentation, field parsing, and image-only
/// detection is testable with hand-built fixtures and no PDF library.
///
/// ── TODO(labs-pdf-library) ─────────────────────────────────────────
/// The concrete PDF text-layer library is NOT decided (DRAFT-STATUS,
/// "PDF library decision"). pubspec.yaml is deliberately untouched.
/// When the crew picks one, implement [PdfTextLayerReader] in a new
/// file (e.g. `labs_pdf_text_layer_<lib>.dart`) and wire it through
/// [LabsPdfTextLayer.reader]. Requirements on the implementation:
///   1. ON-DEVICE ONLY. The bytes never leave the device (A5 / the
///      pick sheet's "nothing is uploaded anywhere" copy). No server
///      call, no cloud OCR, no Gemini — `/api/ai/process-document`
///      must NEVER see a lab PDF.
///   2. Reads the TEXT LAYER only. No OCR fallback in v1 (decision
///      record, choice 3): a page with no text layer yields zero
///      runs, and the parser classifies it.
///   3. Coordinates normalized to PDF points with the origin at the
///      TOP-LEFT of the page and y increasing downward (many
///      libraries report bottom-left origin — flip it here, once).
///   4. One run per positioned text chunk the library reports (word
///      or span granularity are both fine — the parser re-joins runs
///      within a cell). Supply [PdfTextRun.bold] / [fontSize] when the
///      library exposes them (panel-header detection uses them as a
///      strong hint) and leave them null otherwise.
///   5. [PdfPageText.imageCount]: the number of image XObjects drawn
///      on the page when the library exposes it, else null.
///   6. Never logs, never throws with document text in the message:
///      failures surface as [PdfTextLayerException] with a CODE only
///      (A4 — exception messages reach the crash scrubber, which
///      drops values anyway, but nothing should depend on that).
///   7. Holds no copy of the bytes after [read] returns (A5).
/// ───────────────────────────────────────────────────────────────────

/// One positioned text run from the PDF text layer.
class PdfTextRun {
  final String text;

  /// 1-based page number.
  final int page;

  /// Left edge, PDF points from the page's left edge.
  final double x;

  /// TOP edge, PDF points from the page's top edge (y grows downward).
  final double y;

  /// Run width / height in points. Width may be null when the library
  /// cannot measure it (the parser then estimates from [fontSize]).
  final double? width;
  final double height;

  final double? fontSize;
  final bool? bold;

  const PdfTextRun({
    required this.text,
    required this.page,
    required this.x,
    required this.y,
    required this.height,
    this.width,
    this.fontSize,
    this.bold,
  });

  double get centerY => y + height / 2;

  /// Right edge; estimated at 0.5em per character when unmeasured.
  double get right => x + (width ?? text.length * (fontSize ?? height) * 0.5);

  @override
  String toString() => 'PdfTextRun(page: $page)';
}

class PdfPageText {
  final int pageNumber;
  final double width;
  final double height;
  final List<PdfTextRun> runs;

  /// Image XObjects drawn on this page, when the library reports it.
  final int? imageCount;

  const PdfPageText({
    required this.pageNumber,
    required this.width,
    required this.height,
    required this.runs,
    this.imageCount,
  });

  /// Non-whitespace characters in the text layer.
  int get textCharCount =>
      runs.fold(0, (n, r) => n + r.text.replaceAll(RegExp(r'\s'), '').length);

  @override
  String toString() => 'PdfPageText(page: $pageNumber, runs: ${runs.length})';
}

class PdfTextDocument {
  final List<PdfPageText> pages;

  const PdfTextDocument(this.pages);

  int get pageCount => pages.length;

  @override
  String toString() => 'PdfTextDocument(pages: $pageCount)';
}

/// Failure reading the PDF container itself (not a parse outcome).
/// [code]: `ENCRYPTED`, `MALFORMED`, `TOO_LARGE`, `UNSUPPORTED`,
/// `NO_READER` (no library wired yet).
class PdfTextLayerException implements Exception {
  final String code;
  const PdfTextLayerException(this.code);

  @override
  String toString() => 'PdfTextLayerException($code)';
}

/// The adapter contract. See the TODO block above.
abstract class PdfTextLayerReader {
  const PdfTextLayerReader();

  Future<PdfTextDocument> read(Uint8List pdfBytes);
}

/// Placeholder reader used until the library decision lands: every
/// read fails honestly with `NO_READER`, so the import flow shows its
/// "couldn't read this file" state instead of pretending.
class UnwiredPdfTextLayerReader extends PdfTextLayerReader {
  const UnwiredPdfTextLayerReader();

  @override
  Future<PdfTextDocument> read(Uint8List pdfBytes) async =>
      throw const PdfTextLayerException('NO_READER');
}

/// Process-wide reader slot (tests and the eventual library adapter
/// set it). Kept as a single seam so the Labs import flow and the
/// documents-upload classifier (labs_document_router.dart) read PDFs
/// through the SAME on-device path.
abstract final class LabsPdfTextLayer {
  /// Wired to the pdfrx adapter (decision record, Dec 4, 2026:
  /// pdfrx, engine API only). Tests substitute fixture readers here.
  static PdfTextLayerReader reader = const PdfrxPdfTextLayerReader();
}
