import 'dart:convert';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/features/home/layered_bandit_view.dart';

/// Asset-level evidence for the Variant B tap reaction
/// (SHIP-STAGE, Dec 2, 2026):
///
/// * reaction_bandit_manifest.json records, per colorway, the
///   measured slot→unique map and, per stored frame, the file
///   name, byte size, and decoded-RGBA SHA-256; the manifest
///   also pins the masters / hands / chairs / books stills the
///   same way. The manifest's hashes were computed at encode
///   time from files verified pixel-exact against their
///   sources (the masters, hands, chairs and books are LOSSLESS
///   WebP whose decodes equal the approved master / completed-
///   still PNGs exactly), so verifying a bundled file's decode
///   against the manifest transitively pins it to those
///   sources — a stale or wrong asset cannot pass;
/// * every stored reaction frame exists, is 832×992, and
///   matches its manifest byte size and decoded-RGBA SHA-256
///   (the hash covers the rawRgba bytes this test reads —
///   premultiplied RGBA, dart:ui's raw byte format);
/// * hands pixel pins, per colorway: exactly 7,929
///   non-transparent pixels (the R17 paw mask total), every
///   non-transparent pixel equals the master still's pixel
///   there, and every transparent pixel is fully zero.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final suffixes =
      CosmeticCatalog.bandits.map((e) => e.assetSuffix).toList();

  Future<Map<String, dynamic>> loadManifest() async {
    final raw = await rootBundle
        .loadString('assets/bandit_store/reaction_bandit_manifest.json');
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<Uint8List> fileBytes(String path) async {
    final data = await rootBundle.load(path);
    return data.buffer.asUint8List();
  }

  Future<ui.Image> decode(String path) async {
    final codec = await ui.instantiateImageCodec(await fileBytes(path));
    return (await codec.getNextFrame()).image;
  }

  Future<Uint8List> rgba(ui.Image img) async =>
      (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();

  Future<void> expectManifestPin(
    Map<String, dynamic> entry,
    String reason,
  ) async {
    final path = 'assets/bandit_store/${entry['file']}';
    final bytes = await fileBytes(path);
    expect(bytes.length, entry['bytes'], reason: '$reason byte size');
    final img = await decode(path);
    expect(img.width, 832, reason: '$reason width');
    expect(img.height, 992, reason: '$reason height');
    final px = await rgba(img);
    expect(sha256.convert(px).toString(), entry['sha256'],
        reason: '$reason decoded-RGBA SHA-256');
    img.dispose();
  }

  group('reaction frames vs manifest', () {
    test('per-colorway maps, counts, byte sizes and decode hashes',
        () async {
      final manifest = await loadManifest();
      final colorways =
          (manifest['colorways'] as Map).cast<String, dynamic>();
      expect(colorways.keys.toSet(), suffixes.toSet());
      var totalFrames = 0;
      for (final suffix in suffixes) {
        final cw = (colorways[suffix] as Map).cast<String, dynamic>();
        // The manifest's measured map is the Dart table.
        expect(
          (cw['slotToUnique'] as List).cast<int>(),
          BanditTapReaction.slotToUniqueFor(suffix),
          reason: '$suffix slot→unique map',
        );
        final frames = (cw['frames'] as List).cast<Map<String, dynamic>>();
        expect(frames, hasLength(BanditTapReaction.storedFrameCount(suffix)),
            reason: '$suffix stored frame count');
        totalFrames += frames.length;
        for (final entry in frames) {
          final unique = entry['unique'] as int;
          expect(unique, inInclusiveRange(1, 22));
          expect(
            entry['file'],
            'reaction_bandit_${suffix}_u'
            '${unique.toString().padLeft(2, '0')}.webp',
          );
          await expectManifestPin(entry, '$suffix u$unique');
        }
      }
      // 22 Original + 15 per batch colorway.
      expect(totalFrames, 82);
    });
  });

  group('stills vs manifest (lossless pins)', () {
    test('masters, hands, chairs and books match their pins', () async {
      final manifest = await loadManifest();
      final stills = (manifest['stills'] as Map).cast<String, dynamic>();
      final groups = <String, List<String>>{
        'masters': suffixes,
        'hands': suffixes,
        'chairs':
            CosmeticCatalog.chairs.map((e) => e.assetSuffix).toList(),
        'books': CosmeticCatalog.books.map((e) => e.assetSuffix).toList(),
      };
      for (final group in groups.entries) {
        final entries =
            (stills[group.key] as Map).cast<String, dynamic>();
        expect(entries.keys.toSet(), group.value.toSet(),
            reason: '${group.key} coverage');
        for (final suffix in group.value) {
          final entry =
              (entries[suffix] as Map).cast<String, dynamic>();
          await expectManifestPin(entry, '${group.key} $suffix');
        }
      }
    });

    test('hands alpha is the paw mask over the master pixels', () async {
      final manifest = await loadManifest();
      final stills = (manifest['stills'] as Map).cast<String, dynamic>();
      final masters = (stills['masters'] as Map).cast<String, dynamic>();
      final hands = (stills['hands'] as Map).cast<String, dynamic>();
      for (final suffix in suffixes) {
        final masterImg = await decode(
            'assets/bandit_store/${masters[suffix]['file']}');
        final masterPx = await rgba(masterImg);
        final handsImg =
            await decode('assets/bandit_store/${hands[suffix]['file']}');
        final handsPx = await rgba(handsImg);
        var pawPx = 0;
        for (var i = 0; i < handsPx.length; i += 4) {
          if (handsPx[i + 3] == 0) {
            // Transparent elsewhere: fully zero pixels.
            expect(handsPx[i], 0, reason: '$suffix hands R at $i');
            expect(handsPx[i + 1], 0, reason: '$suffix hands G at $i');
            expect(handsPx[i + 2], 0, reason: '$suffix hands B at $i');
          } else {
            pawPx++;
            // The paw mask carries the master's own pixels.
            for (var c = 0; c < 4; c++) {
              expect(handsPx[i + c], masterPx[i + c],
                  reason: '$suffix hands pixel $i channel $c');
            }
          }
        }
        // The R17 paw mask total, identical for every colorway.
        expect(pawPx, 7929, reason: '$suffix paw mask pixel count');
        masterImg.dispose();
        handsImg.dispose();
      }
    });
  });
}
