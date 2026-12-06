// Labs AI intake fallback (Dec 5, 2026) — server-flag gated (LABS_AI_FALLBACK_ENABLED). See ~/workspace/build-labs-ai-fallback/.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:pdfrx/pdfrx.dart';

/// Owned by a scan branch only after the deterministic parser refuses it.
class LabsAiScan {
  Uint8List? _bytes;
  late final Timer _expiry;

  LabsAiScan(Uint8List bytes) : _bytes = bytes {
    _expiry = Timer(const Duration(minutes: 5), dispose);
  }

  Uint8List? take() {
    final bytes = _bytes;
    _bytes = null;
    _expiry.cancel();
    return bytes;
  }

  void dispose() {
    final bytes = take();
    bytes?.fillRange(0, bytes.length, 0);
  }
}

const labsAiMaxPages = 12;
const labsAiMaxUploadChars = 16 * 1024 * 1024;

/// Every page is needed for mixed-document detection. Only raster surfaces
/// are produced here. A partially rendered document is never submitted.
Future<List<Uint8List>> renderLabsAiPages(
  Uint8List pdfBytes, {
  required bool Function() active,
}) async {
  final output = <Uint8List>[];
  try {
    await pdfrxFlutterInitialize();
    if (!active()) throw StateError('LABS_AI_RENDER_STOPPED');
    final doc = await PdfDocument.openData(pdfBytes);
    try {
      if (doc.pages.isEmpty || doc.pages.length > labsAiMaxPages) {
        throw StateError('LABS_AI_PAGE_LIMIT');
      }
      var encodedSize = 0;
      for (final page in doc.pages) {
        if (!active()) throw StateError('LABS_AI_RENDER_STOPPED');
        final scale = 2000 / math.max(page.width, page.height);
        final width = (page.width * scale).round();
        final height = (page.height * scale).round();
        final raster = await page.render(
          width: width,
          height: height,
          fullWidth: width.toDouble(),
          fullHeight: height.toDouble(),
        );
        if (raster == null) throw StateError('LABS_AI_RENDER_FAILED');
        try {
          if (!active()) throw StateError('LABS_AI_RENDER_STOPPED');
          final image = await raster.createImage();
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            if (data == null) throw StateError('LABS_AI_RENDER_FAILED');
            final bytes = data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
            output.add(bytes);
            encodedSize += ((bytes.length + 2) ~/ 3) * 4;
            if (encodedSize > labsAiMaxUploadChars) {
              throw StateError('LABS_AI_PAGE_LIMIT');
            }
          } finally {
            image.dispose();
          }
        } finally {
          raster.dispose();
        }
      }
    } finally {
      await doc.dispose();
    }
    return output;
  } catch (_) {
    for (final bytes in output) {
      bytes.fillRange(0, bytes.length, 0);
    }
    rethrow;
  } finally {
    pdfBytes.fillRange(0, pdfBytes.length, 0);
  }
}
