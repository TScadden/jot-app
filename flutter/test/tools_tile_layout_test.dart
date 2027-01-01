import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/tools/tools_tile_layout.dart';

void main() {
  test('default bento placement matches the existing tall + stack', () {
    final items = packToolTiles(const [
      ToolTileSpan(1, 2),
      ToolTileSpan(1, 1),
      ToolTileSpan(1, 1),
    ], 2);
    expect(items.map((p) => (p.column, p.row)), [(0, 0), (1, 0), (1, 1)]);
  });

  test('larger width and height move neighboring tools without overlap', () {
    final items = packToolTiles(const [
      ToolTileSpan(2, 2),
      ToolTileSpan(1, 1),
      ToolTileSpan(1, 1),
    ], 2);
    expect(items.map((p) => (p.column, p.row)), [(0, 0), (0, 2), (1, 2)]);
  });

  test('all supported sizes pack without overlap on phone and tablet', () {
    const sizes = [
      ToolTileSpan(2, 1), ToolTileSpan(1, 2), ToolTileSpan(2, 2),
      ToolTileSpan(1, 1),
    ];
    for (final columns in [2, 4, 6]) {
      final inputs = List.generate(36, (i) => sizes[i % sizes.length]);
      final placed = packToolTiles(inputs, columns);
      expect(placed.length, inputs.length);
      final occupied = <(int, int)>{};
      for (final tile in placed) {
        expect(tile.column + tile.span.columns, lessThanOrEqualTo(columns));
        for (var y = tile.row; y < tile.row + tile.span.rows; y++) {
          for (var x = tile.column; x < tile.column + tile.span.columns; x++) {
            expect(occupied.add((x, y)), isTrue);
          }
        }
      }
    }
  });

  test('resize snaps one cell and clamps dimensions; malformed storage rejected', () {
    const small = ToolTileSpan(1, 1);
    expect(small.resize(horizontal: true, step: 1), const ToolTileSpan(2, 1));
    expect(small.resize(horizontal: false, step: 1), const ToolTileSpan(1, 2));
    expect(small.resize(horizontal: true, step: -1), small);
    expect(const ToolTileSpan(2, 2).resize(horizontal: false, step: 1),
        const ToolTileSpan(2, 2));
    expect(ToolTileSpan.fromJson([2, 1]), const ToolTileSpan(2, 1));
    for (final bad in [null, [], [3, 1], [0, 2], [1, 2.0], ['1', 1], 'junk']) {
      expect(ToolTileSpan.fromJson(bad), isNull);
    }
  });
}
