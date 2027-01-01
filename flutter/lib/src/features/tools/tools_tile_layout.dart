/// Widget-style Tools sizing. One/two grid cells in either direction.
class ToolTileSpan {
  final int columns;
  final int rows;

  const ToolTileSpan(this.columns, this.rows)
      : assert(columns >= 1 && columns <= 2),
        assert(rows >= 1 && rows <= 2);

  static ToolTileSpan? fromJson(Object? value) {
    if (value is! List || value.length != 2) return null;
    final w = value[0];
    final h = value[1];
    if (w is! int || h is! int || w < 1 || w > 2 || h < 1 || h > 2) {
      return null;
    }
    return ToolTileSpan(w, h);
  }

  List<int> toJson() => [columns, rows];

  ToolTileSpan resize({required bool horizontal, required int step}) =>
      horizontal
          ? ToolTileSpan((columns + step).clamp(1, 2).toInt(), rows)
          : ToolTileSpan(columns, (rows + step).clamp(1, 2).toInt());

  @override
  bool operator ==(Object other) =>
      other is ToolTileSpan && other.columns == columns && other.rows == rows;

  @override
  int get hashCode => Object.hash(columns, rows);
}

class ToolTilePlacement {
  final int column;
  final int row;
  final ToolTileSpan span;

  const ToolTilePlacement(this.column, this.row, this.span);
}

/// Deterministic earliest-fit packing in the current section. Later smaller
/// tiles fill available cells; no two tiles overlap. Input order stays the
/// saved drag order, and the default featured arrangement packs identically.
List<ToolTilePlacement> packToolTiles(List<ToolTileSpan> spans, int columns) {
  if (columns < 1) throw ArgumentError.value(columns, 'columns');
  final occupied = <int>{};
  final result = <ToolTilePlacement>[];
  for (final requested in spans) {
    final span = ToolTileSpan(
      requested.columns.clamp(1, columns).toInt(), requested.rows,
    );
    search:
    for (var row = 0;; row++) {
      for (var col = 0; col <= columns - span.columns; col++) {
        final cells = [
          for (var y = row; y < row + span.rows; y++)
            for (var x = col; x < col + span.columns; x++) y * columns + x,
        ];
        if (cells.any(occupied.contains)) continue;
        occupied.addAll(cells);
        result.add(ToolTilePlacement(col, row, span));
        break search;
      }
    }
  }
  return List.unmodifiable(result);
}
