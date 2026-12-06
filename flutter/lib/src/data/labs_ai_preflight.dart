// Labs AI intake fallback (Dec 5, 2026) — server-flag gated (LABS_AI_FALLBACK_ENABLED). See ~/workspace/build-labs-ai-fallback/.

import 'dart:typed_data';

import 'package:tabs_lab/src/data/labcorp_pdf_parser.dart';
import 'package:tabs_lab/src/data/labs_pdf_text_layer.dart';

/// Observe the same local read the parser already makes. The extra check
/// narrows the fallback to pages with no native text, including footers.
Future<(LabParseOutcome, bool)> inspectLabsAiPdf(
  Uint8List pdfBytes, {
  PdfTextLayerReader? reader,
}) async {
  final inspection = _InspectedReader(reader ?? LabsPdfTextLayer.reader);
  final parsed = await parseLabReportPdf(pdfBytes, reader: inspection);
  return (parsed, parsed is LabParseNotReadableYet && inspection.textless);
}

class _InspectedReader extends PdfTextLayerReader {
  final PdfTextLayerReader delegate;
  bool textless = false;

  _InspectedReader(this.delegate);

  @override
  Future<PdfTextDocument> read(Uint8List bytes) async {
    final document = await delegate.read(bytes);
    textless =
        document.pages.isNotEmpty &&
        document.pages.every((page) => page.textCharCount == 0);
    return document;
  }
}
