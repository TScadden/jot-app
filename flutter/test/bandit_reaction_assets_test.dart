import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

/// Asset-level evidence for the round-4 per-layer reaction
/// (DESIGN-R4 §4.4, Vera conditions V-R4-2 / V-R4-3):
///
/// * the manifest covers exactly 5/4/4/3 variants × steps 1–8,
///   its timing table equals BanditTapReaction's, and each
///   manifest byte count matches the actual bundled file;
/// * every reaction asset decodes to exactly its manifest
///   storage-rect size;
/// * V-R4-2 pixel pinning, for EVERY variant × steps 1–8:
///   body band rows in the zero-field zones (frame y ≤ 470 and
///   seat rows frame y ≥ 735) are pixel-identical to the
///   shipped still; chair band rows frame y < 748 are
///   pixel-identical to the still; shades frames are
///   pixel-identical to the still crop.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const rects = <String, List<int>>{
    'bandit': [0, 456, 832, 300],
    'chair': [0, 736, 832, 88],
    'book': [256, 480, 320, 216],
    'shades': [176, 264, 480, 140],
  };
  final suffixes = <String, List<String>>{
    'bandit': CosmeticCatalog.bandits.map((e) => e.assetSuffix).toList(),
    'chair': CosmeticCatalog.chairs.map((e) => e.assetSuffix).toList(),
    'book': CosmeticCatalog.books.map((e) => e.assetSuffix).toList(),
    'shades': CosmeticCatalog.shades.map((e) => e.assetSuffix).toList(),
  };
  String stillOf(String slot, String suffix) =>
      'assets/bandit_store/${slot == 'bandit' ? 'bandit' : slot}_$suffix.webp';

  Future<Map<String, dynamic>> loadManifest() async {
    final raw =
        await rootBundle.loadString('assets/bandit_store/reaction_manifest.json');
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<ui.Image> decode(String path) async {
    final data = await rootBundle.load(path);
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    return (await codec.getNextFrame()).image;
  }

  Future<Uint8List> rgba(ui.Image img) async =>
      (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();

  /// Asserts the rect of [a] starting at (ax, ay) equals the
  /// rect of [b] starting at (bx, by), pixel for pixel.
  void expectRegionIdentical(
    Uint8List a,
    int aw,
    int ax,
    int ay,
    Uint8List b,
    int bw,
    int bx,
    int by,
    int w,
    int h,
    String reason,
  ) {
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final ai = ((ay + y) * aw + (ax + x)) * 4;
        final bi = ((by + y) * bw + (bx + x)) * 4;
        for (var c = 0; c < 4; c++) {
          if (a[ai + c] != b[bi + c]) {
            fail('$reason: pixel mismatch at ($x, $y) channel $c: '
                '${a[ai + c]} != ${b[bi + c]}');
          }
        }
      }
    }
  }

  group('reaction manifest', () {
    test('coverage 5/4/4/3 × steps 1–8, table and byte counts', () async {
      final manifest = await loadManifest();
      final assets = (manifest['assets'] as List).cast<Map<String, dynamic>>();
      expect(assets, hasLength(128));
      for (final slot in rects.keys) {
        final slotAssets = assets.where((a) => a['slot'] == slot).toList();
        expect(slotAssets, hasLength(suffixes[slot]!.length * 8),
            reason: slot);
        for (final suffix in suffixes[slot]!) {
          for (var step = 1; step <= 8; step++) {
            final matches = slotAssets.where(
              (a) => a['suffix'] == suffix && a['step'] == step,
            );
            expect(matches, hasLength(1), reason: '$slot $suffix s$step');
            final entry = matches.single;
            expect(entry['file'], 'reaction_${slot}_${suffix}_s$step.webp');
            expect(entry['rect'], rects[slot]);
            // V-R4-3: manifest byte count == actual bundled file.
            final data = await rootBundle.load(
              'assets/bandit_store/${entry['file']}',
            );
            expect(data.lengthInBytes, entry['bytes'],
                reason: '${entry['file']} byte count');
          }
        }
      }
      // The manifest timing table equals the Dart table.
      final table = (manifest['table'] as List).cast<Map<String, dynamic>>();
      expect(table, hasLength(BanditTapReaction.steps.length));
      for (var i = 0; i < table.length; i++) {
        expect(table[i]['durationMs'], BanditTapReaction.steps[i].durationMs);
        expect(table[i]['eyeState'], BanditTapReaction.steps[i].eyeState);
        expect(
          (table[i]['depth'] as num).toDouble(),
          BanditTapReaction.steps[i].depth,
        );
      }
    });
  });

  group('reaction asset dimensions', () {
    for (final slot in rects.keys) {
      test('$slot frames decode to their storage-rect size', () async {
        final manifest = await loadManifest();
        final assets =
            (manifest['assets'] as List).cast<Map<String, dynamic>>()
                .where((a) => a['slot'] == slot);
        for (final entry in assets) {
          final img =
              await decode('assets/bandit_store/${entry['file']}');
          expect(img.width, rects[slot]![2], reason: '${entry['file']} w');
          expect(img.height, rects[slot]![3], reason: '${entry['file']} h');
          img.dispose();
        }
      });
    }
  });

  group('V-R4-2 pixel-pinned zero-field zones', () {
    test('body band top rows and seat rows identical to the still',
        () async {
      for (final suffix in suffixes['bandit']!) {
        final still = await decode(stillOf('bandit', suffix));
        final stillPx = await rgba(still);
        for (var step = 1; step <= 8; step++) {
          final frame = await decode(
            'assets/bandit_store/reaction_bandit_${suffix}_s$step.webp',
          );
          final framePx = await rgba(frame);
          // Band top rows: frame y 456–470 (band rows 0–14).
          expectRegionIdentical(
            framePx, 832, 0, 0, stillPx, 832, 0, 456, 832, 15,
            'bandit $suffix s$step top zero-field rows',
          );
          // Seat rows: frame y 735–755 (band rows 279–299).
          expectRegionIdentical(
            framePx, 832, 0, 279, stillPx, 832, 0, 735, 832, 21,
            'bandit $suffix s$step seat rows',
          );
          frame.dispose();
        }
        still.dispose();
      }
    });

    test('chair band rows frame y < 748 identical to the still', () async {
      for (final suffix in suffixes['chair']!) {
        final still = await decode(stillOf('chair', suffix));
        final stillPx = await rgba(still);
        for (var step = 1; step <= 8; step++) {
          final frame = await decode(
            'assets/bandit_store/reaction_chair_${suffix}_s$step.webp',
          );
          final framePx = await rgba(frame);
          // Band rows 0–11 == frame y 736–747.
          expectRegionIdentical(
            framePx, 832, 0, 0, stillPx, 832, 0, 736, 832, 12,
            'chair $suffix s$step rows above the field',
          );
          frame.dispose();
        }
        still.dispose();
      }
    });

    test('shades frames identical to the still crop', () async {
      for (final suffix in suffixes['shades']!) {
        final still = await decode(stillOf('shades', suffix));
        final stillPx = await rgba(still);
        for (var step = 1; step <= 8; step++) {
          final frame = await decode(
            'assets/bandit_store/reaction_shades_${suffix}_s$step.webp',
          );
          final framePx = await rgba(frame);
          expectRegionIdentical(
            framePx, 480, 0, 0, stillPx, 832, 176, 264, 480, 140,
            'shades $suffix s$step identical to still crop',
          );
          frame.dispose();
        }
        still.dispose();
      }
    });
  });
}
