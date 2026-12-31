import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'wrapped_card_view.dart';
import 'wrapped_models.dart';

/// Per-slide share for Wrapped (SPEC per-slide ruling, ACCEPTANCE
/// D-1..D-9), built on the house pattern — [StreakShareService]'s
/// RepaintBoundary → PNG → `SharePlus` system sheet. Tapping a
/// slide's share button renders THAT slide (its payload share
/// variant, when one is carried) at story size and hands exactly
/// that one file to the system share sheet. Nothing auto-posts;
/// there is no direct-to-platform path anywhere in this module
/// (D-4/D-8).
typedef WrappedShareFn = Future<void> Function(File file);

class WrappedShareService {
  WrappedShareService._();

  static WrappedShareFn? _shareOverride;
  static Future<Directory> Function()? _dirOverride;

  @visibleForTesting
  static void debugSetShareFn(
    WrappedShareFn? share, {
    Future<Directory> Function()? tempDir,
  }) {
    _shareOverride = share;
    _dirOverride = tempDir;
  }

  /// Whether the system share sheet's [status] means the user
  /// actually COMPLETED the share. Only `success` counts:
  /// `dismissed` is an opened-then-cancelled sheet, and
  /// `unavailable` is a platform that cannot tell a finished share
  /// from a cancelled one, so it is never treated as completed.
  static bool isCompleted(ShareResultStatus status) =>
      status == ShareResultStatus.success;

  /// The production share: opens the system sheet and answers
  /// whether the user completed the share ([isCompleted]).
  static Future<bool> _defaultShare(File file) async {
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        fileNameOverrides: [file.path.split(Platform.pathSeparator).last],
      ),
    );
    return isCompleted(result.status);
  }

  /// Hands [file] to the sheet (or the test override) and answers
  /// whether the share completed. The override has no sheet to
  /// cancel, so an override share counts as completed.
  static Future<bool> _handOff(File file) async {
    final override = _shareOverride;
    if (override != null) {
      await override(file);
      return true;
    }
    return _defaultShare(file);
  }

  /// Each video job owns its temporary frames, so a second share or
  /// navigation cannot overwrite them. The caller removes this directory.
  static Future<Directory> createVideoWorkDirectory() async {
    final root = _dirOverride != null
        ? await _dirOverride!()
        : await getTemporaryDirectory();
    return root.createTemp('wrapped-export-');
  }

  /// Renders [boundaryKey]'s RepaintBoundary to a PNG file in the
  /// temp directory, named for [card] alone — slide N's export
  /// carries no data beyond slide N's face (D-7: image, filename
  /// and share payload are all per-slide). Returns null on any
  /// failure.
  static Future<File?> renderCardPng(
    GlobalKey boundaryKey, {
    required WrappedCard card,
    required int year,
    Directory? outputDirectory,
  }) async {
    final context = boundaryKey.currentContext;
    if (context == null) return null;
    await WrappedCardView.preloadArtwork(context, card);
    if (!context.mounted) return null;
    await WidgetsBinding.instance.endOfFrame;
    if (!context.mounted) return null;
    final boundary = context.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final image = await boundary.toImage(pixelRatio: 1.0);
    final byteData = await image
        .toByteData(format: ui.ImageByteFormat.png)
        .whenComplete(image.dispose);
    if (byteData == null) return null;
    final bytes = byteData.buffer.asUint8List();
    final dir = outputDirectory ?? (_dirOverride != null
        ? await _dirOverride!()
        : await getTemporaryDirectory());
    // J-5 ruled filename form: tabs-wrapped-{year}-{cardId}.png
    // (hyphens, no user identifier).
    final file = File(
      '${dir.path}${Platform.pathSeparator}'
      'tabs-wrapped-$year-${card.cardId}.png',
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// Hands one already-rendered [file] (a slide PNG or the
  /// stitched video mp4) to the system share sheet — the same
  /// seam the per-slide path uses, so tests record video shares
  /// through [debugSetShareFn] too.
  static Future<void> shareFile(File file) async {
    await _handOff(file);
  }

  /// Renders exactly [card] from [boundaryKey] and hands exactly
  /// that file to the system share sheet. No network call exists
  /// on this path. Answers true only when the user COMPLETED the
  /// share (see [isCompleted]); false on a render failure or an
  /// opened-then-cancelled sheet.
  static Future<bool> shareFromBoundary(
    GlobalKey boundaryKey, {
    required WrappedCard card,
    required int year,
  }) async {
    final file = await renderCardPng(boundaryKey, card: card, year: year);
    if (file == null) return false;
    return _handOff(file);
  }
}

/// Hosts the offscreen RepaintBoundary one slide's PNG is rendered
/// from, at full story size (1080×1920) — the [StreakShareCardHost]
/// shape: a 1×1 clipped sliver composites on screen while the
/// boundary renders its subtree at full size for `toImage`.
///
/// The host renders the card's SHARE variant (see
/// [WrappedCard.shareVariant]) — redaction, where the Juno ruling
/// requires it, was decided by the server payload, never here.
class WrappedShareCardHost extends StatelessWidget {
  final GlobalKey boundaryKey;
  final WrappedCard card;

  /// The Wrapped year, for the J-5 foot line on the rendered
  /// card (see [WrappedCardView.year]).
  final int year;
  final List<WrappedRow> closingRows;

  const WrappedShareCardHost({
    super.key,
    required this.boundaryKey,
    required this.card,
    required this.year,
    this.closingRows = const [],
  });

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: SizedBox(
        width: 1,
        height: 1,
        child: OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: 0,
          maxWidth: WrappedCardView.storyWidth,
          minHeight: 0,
          maxHeight: WrappedCardView.storyHeight,
          child: RepaintBoundary(
            key: boundaryKey,
            child: WrappedCardView(
              card: card.shareVariant,
              year: year,
              width: WrappedCardView.storyWidth,
              height: WrappedCardView.storyHeight,
              closingRows: closingRows,
            ),
          ),
        ),
      ),
    );
  }
}
