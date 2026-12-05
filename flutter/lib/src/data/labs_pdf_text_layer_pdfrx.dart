import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart' as pdfrx;

import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';

/// Labs — the pdfrx implementation of the PDF text-layer seam
/// (decision record: ~/workspace/team/memory/decisions/
/// 2026-12-04-labs-pdf-library-pdfrx.md; pdfrx pinned in pubspec.yaml).
///
/// ENGINE API ONLY: `pdfrx.PdfDocument.openData` → `pdfrx.PdfPage.loadText()` /
/// `loadStructuredText()`. No pdfrx viewer widgets are used.
///
/// Contract (from labs_pdf_text_layer.dart):
/// - ON-DEVICE ONLY. The bytes never leave the device; no server
///   call, no cloud OCR. Text layer only — no OCR fallback in v1.
/// - Coordinates normalized HERE, once: PDFium reports PDF page
///   coordinates (origin bottom-left, y up, `pdfrx.PdfRect.top > bottom`);
///   the seam wants top-left origin, y down. Conversion per run:
///   x = bounds.left, y = pageHeight - bounds.top,
///   width = bounds.width, height = bounds.height (the fragment
///   height is the parser's size signal — pdfrx exposes no font
///   metadata, so [PdfTextRun.fontSize]/[PdfTextRun.bold] stay null).
/// - pdfrx initialization is owned HERE: the first read initializes
///   the engine exactly once.
/// - Never logs; failures surface as [PdfTextLayerException] with a
///   CODE only (a pdfrx exception message may carry file details).
/// - Holds no copy of the bytes after [read] returns: the document
///   is disposed and only the extracted runs are returned.
class PdfrxPdfTextLayerReader extends PdfTextLayerReader {
  const PdfrxPdfTextLayerReader();

  static bool _initialized = false;

  static Future<void> _ensureInitialized() async {
    if (_initialized) return;
    try {
      await pdfrx.pdfrxFlutterInitialize();
    } catch (_) {
      // Non-Flutter host (e.g. a Dart-only spike/test harness): fall
      // back to the engine's Dart initialization.
      await pdfrx.pdfrxInitialize();
    }
    _initialized = true;
  }

  @override
  Future<PdfTextDocument> read(Uint8List pdfBytes) async {
    await _ensureInitialized();
    final pdfrx.PdfDocument doc;
    try {
      doc = await pdfrx.PdfDocument.openData(pdfBytes);
    } on pdfrx.PdfPasswordException {
      throw const PdfTextLayerException('ENCRYPTED');
    } on pdfrx.PdfException {
      throw const PdfTextLayerException('MALFORMED');
    } catch (_) {
      throw const PdfTextLayerException('READ_FAILED');
    }
    try {
      final pages = <PdfPageText>[];
      for (final page in doc.pages) {
        pages.add(await _readPage(page));
      }
      return PdfTextDocument(pages);
    } on PdfTextLayerException {
      rethrow;
    } catch (_) {
      throw const PdfTextLayerException('READ_FAILED');
    } finally {
      await doc.dispose();
    }
  }

  Future<PdfPageText> _readPage(pdfrx.PdfPage page) async {
    final structured = await page.loadStructuredText();
    final runs = <PdfTextRun>[];
    for (final f in structured.fragments) {
      final text = f.text;
      if (text.trim().isEmpty) continue;
      final b = f.bounds;
      if (b.height <= 0) continue;
      runs.add(PdfTextRun(
        text: text,
        page: page.pageNumber,
        x: b.left,
        y: page.height - b.top,
        height: b.height,
        width: b.width,
      ));
    }
    if (runs.isEmpty && structured.fullText.trim().isNotEmpty) {
      // Fallback: group the raw per-character rects into line runs.
      runs.addAll(_runsFromCharRects(page, structured));
    }
    return PdfPageText(
      pageNumber: page.pageNumber,
      width: page.width,
      height: page.height,
      runs: runs,
      imageCount: null, // pdfrx engine API does not expose it.
    );
  }

  List<PdfTextRun> _runsFromCharRects(pdfrx.PdfPage page, pdfrx.PdfPageText text) {
    final rects = text.charRects;
    final chars = <({String ch, pdfrx.PdfRect r})>[];
    for (var i = 0; i < rects.length && i < text.fullText.length; i++) {
      final ch = text.fullText[i];
      if (ch.trim().isEmpty) continue;
      chars.add((ch: ch, r: rects[i]));
    }
    chars.sort((a, b) {
      final cy = (a.r.top + a.r.bottom) / 2;
      final cy2 = (b.r.top + b.r.bottom) / 2;
      final c = cy2.compareTo(cy); // PDF y grows upward
      return c != 0 ? c : a.r.left.compareTo(b.r.left);
    });
    final runs = <PdfTextRun>[];
    var buf = StringBuffer();
    pdfrx.PdfRect? last;
    double? lineCenter;
    var runLeft = 0.0;
    var runTop = 0.0;
    var runHeight = 0.0;
    void flush() {
      if (buf.isEmpty || last == null) return;
      runs.add(PdfTextRun(
        text: buf.toString(),
        page: page.pageNumber,
        x: runLeft,
        y: page.height - runTop,
        height: runHeight,
        width: last.right - runLeft,
      ));
      buf = StringBuffer();
    }

    for (final c in chars) {
      final center = (c.r.top + c.r.bottom) / 2;
      final newLine = lineCenter == null ||
          (center - lineCenter).abs() > c.r.height * 0.5;
      final gap = last == null ? 0.0 : c.r.left - last.right;
      if (newLine || gap > c.r.height * 0.8) {
        flush();
        runLeft = c.r.left;
        runTop = c.r.top;
        runHeight = c.r.height;
        lineCenter = center;
      }
      buf.write(c.ch);
      last = c.r;
    }
    flush();
    return runs;
  }
}
