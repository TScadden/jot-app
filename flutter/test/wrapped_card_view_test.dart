import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:tabs_lab/src/features/wrapped/wrapped_card_view.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';

const _supplied = [
  WrappedRow(label: 'entries logged', value: '781'),
  WrappedRow(label: 'supplied two', value: '62'),
  WrappedRow(label: 'heart spikes', value: '1,833'),
  WrappedRow(label: 'hours slept', value: '694'),
];
const _fallbacks = [
  WrappedRow(label: 'entries logged', value: '787'),
  WrappedRow(label: 'longest streak', value: '68'),
  WrappedRow(label: 'heart spikes', value: '1,830'),
  WrappedRow(label: 'hours slept', value: '696'),
];

Future<void> _pumpCard(
  WidgetTester tester,
  String cardId,
  String fieldId, {
  List<WrappedRow> rows = const [],
  List<WrappedRow> closingRows = _fallbacks,
  String body = 'I tracked my health for 271 days with Tabs!',
  String? sourceLine,
}) async {
  const size = Size(540, 960);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: WrappedCardView(
        card: WrappedCard(
          cardId: cardId,
          streamId: cardId,
          fieldId: fieldId,
          kicker: '2026 Wrapped',
          heroValue: '42',
          heroLabel: 'things this year',
          body: body,
          sourceLine: sourceLine,
          rows: rows,
        ),
        year: 2026,
        width: size.width,
        height: size.height,
        closingRows: closingRows,
      ),
    ),
  ));
}

Iterable<Key?> _tileKeys(WidgetTester tester) => tester
    .widgetList(find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> && key.value.startsWith('wrappedRow_closing_');
    }))
    .map((widget) => widget.key);

void main() {
  for (final fieldId in kWrappedFields.keys) {
    testWidgets('$fieldId renders a centered glyph above the hero', (tester) async {
      final cardId = switch (fieldId) {
        'g1' => 'framing',
        'g12' => 'closing',
        _ => 'topic',
      };
      await _pumpCard(tester, cardId, fieldId);
      final glyph = switch (cardId) {
        'framing' => find.image(const AssetImage('assets/images/bandit_avatar.png')),
        'closing' => find.image(const AssetImage('assets/wrapped/heartgem.png')),
        _ => find.byKey(const ValueKey('wrappedIcon_topic')),
      };
      final hero = find.byKey(ValueKey('wrappedHero_$cardId'));
      expect(glyph, findsOneWidget);
      expect(tester.getCenter(glyph).dx, closeTo(270, 0.01));
      expect(tester.getBottomLeft(glyph).dy, lessThan(tester.getTopLeft(hero).dy));
    });
  }

  for (var count = 0; count <= 4; count++) {
    testWidgets('closing renders four ordered tiles with $count supplied rows', (tester) async {
      await _pumpCard(tester, 'closing', 'g12', rows: _supplied.take(count).toList());
      final supplied = _supplied.take(count);
      final suppliedLabels = supplied.map((row) => row.label).toSet();
      final fallbacks = _fallbacks
          .where((row) => !suppliedLabels.contains(row.label))
          .take(4 - count);
      final expected = [...supplied, ...fallbacks];
      expect(_tileKeys(tester), [
        for (final row in expected) ValueKey('wrappedRow_closing_${row.label}'),
      ]);
      for (final row in expected) {
        final tile = find.byKey(ValueKey('wrappedRow_closing_${row.label}'));
        expect(find.descendant(of: tile, matching: find.text(row.value)), findsOneWidget);
      }
      const iconNames = ['journal', 'fire_blue', 'heart_tile', 'moon_tile'];
      for (final row in fallbacks) {
        final icon = iconNames[_fallbacks.indexOf(row)];
        final tile = find.byKey(ValueKey('wrappedRow_closing_${row.label}'));
        expect(
          find.descendant(of: tile, matching: find.image(AssetImage('assets/wrapped/$icon.png'))),
          findsOneWidget,
        );
      }
    });
  }

  testWidgets('closing renders four placeholder tiles without summary data', (tester) async {
    await _pumpCard(tester, 'closing', 'g12', closingRows: const []);
    expect(_tileKeys(tester), [for (final row in _fallbacks) ValueKey('wrappedRow_closing_${row.label}')]);
    expect(find.text('\u2014'), findsNWidgets(4));
  });

  testWidgets('closing uses Montserrat with Anton reserved for the year hero', (tester) async {
    await _pumpCard(tester, 'closing', 'g12');
    for (final text in ['tabs', '2026 YEAR IN REVIEW', ..._fallbacks.map((row) => row.value)]) {
      expect(tester.widget<Text>(find.text(text)).style?.fontFamily, 'Montserrat', reason: text);
    }
    final lead = tester.widget<Text>(find.byKey(const ValueKey('wrappedBody_closing')));
    final hero = tester.widget<Text>(find.byKey(const ValueKey('wrappedHero_closing')));
    expect(lead.style?.fontFamily, 'Montserrat');
    expect(hero.style?.fontFamily, 'Anton');
  });

  testWidgets('closing long message uses the full width and footer clears tiles',
      (tester) async {
    const longBody = 'A 42-day best streak, and 982 entries. You kept track of '
        'the little things that mattered, especially the days that felt harder. '
        'Your notebook can help you review patterns, share questions with '
        'your care team, and prepare for the year ahead. See you in Wrapped 2027.';
    await _pumpCard(tester, 'closing', 'g12', body: longBody,
        sourceLine: 'Your Tabs year started March 3, 2026 — every card in this '
            'deck covers that window.');
    final body = find.byKey(const ValueKey('wrappedBody_closing'));
    final source = find.byKey(const ValueKey('wrappedSource_closing'));
    final footer = find.byKey(const ValueKey('wrappedFoot_closing'));
    final tiles = _tileKeys(tester).map((key) => find.byKey(key!)).toList();
    final bodyRect = tester.getRect(body);
    expect(bodyRect.width, greaterThanOrEqualTo(430));
    expect(tester.widget<Text>(body).style!.fontSize, greaterThanOrEqualTo(23));
    for (final tile in tiles) {
      expect(bodyRect.bottom, lessThan(tester.getTopLeft(tile).dy));
      expect(tester.getBottomLeft(tile).dy, lessThan(tester.getTopLeft(source).dy));
    }
    expect(tester.getBottomLeft(source).dy, lessThanOrEqualTo(tester.getTopLeft(footer).dy));
    expect(tester.getBottomLeft(footer).dy, lessThan(960));
    expect(tester.takeException(), isNull);
  });

  test('pubspec declares the nested Wrapped SVG assets and Flutter bundles them', () async {
    expect(File('pubspec.yaml').readAsStringSync(), matches(RegExp(r'^\s*- assets/wrapped/icons/\s*$', multiLine: true)));
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    expect(manifest.listAssets(), containsAll([
      for (final icon in ['fire_blue', 'heartgem', 'heart_tile', 'journal', 'labs', 'moon_tile', 'moon_topic', 'star'])
        'assets/wrapped/icons/$icon.svg',
    ]));
  });

  test('topic backdrop bands cross the former rectangle edges continuously', () {
    final backdrop = image.decodeWebP(File('assets/wrapped/swirl_topic.webp').readAsBytesSync())!;
    for (final (x1, y1, x2, y2) in [
      (409, 350, 410, 350),
      (410, 349, 410, 350),
      (364, 245, 365, 245),
      (456, 244, 456, 245),
      (636, 1589, 636, 1590),
      (969, 1589, 969, 1590),
      (969, 1315, 970, 1315),
    ]) {
      final before = backdrop.getPixel(x1, y1);
      final after = backdrop.getPixel(x2, y2);
      final jump = [
        (before.r - after.r).abs(),
        (before.g - after.g).abs(),
        (before.b - after.b).abs(),
      ].reduce(math.max);
      expect(jump, lessThanOrEqualTo(4), reason: '($x1,$y1) to ($x2,$y2)');
    }
  });
}
