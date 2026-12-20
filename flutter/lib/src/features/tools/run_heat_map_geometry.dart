import 'dart:math' as math;

/// Memory-only geometry. Coordinates never leave the app or the isolate group.
typedef HeatCoordinate = ({double latitude, double longitude});
typedef HeatRoute = List<List<HeatCoordinate>>;
typedef HeatPoint = ({double x, double y});
typedef HeatCell = ({int column, int row, int visits});
typedef HeatEdge = ({int start, int end, int visits});

const int heatGridSize = 72;
const int heatRouteLimit = 160;
const int _pointLimit = 512;

class RunHeatMapGeometry {
  const RunHeatMapGeometry(this.traces, this.cells, this.peak, this.edges);
  final List<List<HeatPoint>> traces;
  final List<HeatCell> cells;
  final int peak;
  final List<HeatEdge> edges;
}

/// Count at most one vote per activity for each grid cell. Sampling a route
/// more often or looping in one run therefore does not inflate its density.
RunHeatMapGeometry buildRunHeatMap(List<HeatRoute> routes) {
  const empty = RunHeatMapGeometry([], [], 0, []);
  final valid = <HeatRoute>[];
  double latSum = 0;
  double lonSin = 0;
  double lonCos = 0;
  var points = 0;
  for (final activity in routes.take(heatRouteLimit)) {
    final segments = <List<HeatCoordinate>>[];
    var remaining = _pointLimit;
    for (final segment in activity) {
      if (remaining < 2) break;
      final clean = segment.take(remaining).where((p) =>
          p.latitude.isFinite && p.longitude.isFinite &&
          p.latitude.abs() <= 90 && p.longitude.abs() <= 180).toList();
      if (clean.length < 2) continue;
      remaining -= clean.length;
      segments.add(clean);
      for (final point in clean) {
        latSum += point.latitude;
        final radians = point.longitude * math.pi / 180;
        lonSin += math.sin(radians);
        lonCos += math.cos(radians);
        points++;
      }
    }
    if (segments.isNotEmpty) valid.add(segments);
  }
  if (points == 0) return empty;
  final center = math.atan2(lonSin, lonCos) * 180 / math.pi;
  final scale = math.max(0.01, math.cos(latSum / points * math.pi / 180));
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  final projected = <List<List<HeatPoint>>>[];
  for (final route in valid) {
    final line = <List<HeatPoint>>[];
    for (final segment in route) {
      final trace = <HeatPoint>[];
      for (final p in segment) {
        final x = (((p.longitude - center + 540) % 360) - 180) * scale;
        final y = -p.latitude;
        minX = math.min(minX, x);
        minY = math.min(minY, y);
        maxX = math.max(maxX, x);
        maxY = math.max(maxY, y);
        trace.add((x: x, y: y));
      }
      line.add(trace);
    }
    projected.add(line);
  }
  final width = math.max(0.00007, maxX - minX);
  final height = math.max(0.00007, maxY - minY);
  final size = math.max(width, height);
  final traces = <List<HeatPoint>>[];
  final tally = List<int>.filled(heatGridSize * heatGridSize, 0);
  final edgeSet = <(int, int)>{};
  HeatPoint transform(HeatPoint p) => (
    x: ((p.x - (minX + maxX) / 2) / size + 0.5).clamp(0.0, 1.0).toDouble(),
    y: ((p.y - (minY + maxY) / 2) / size + 0.5).clamp(0.0, 1.0).toDouble(),
  );

  int cell(double n) => (n * heatGridSize).floor().clamp(0, heatGridSize - 1).toInt();
  for (final route in projected) {
    final visited = <int>{};
    for (final segment in route) {
      final trace = segment.map(transform).toList(growable: false);
      traces.add(trace);
      HeatPoint? previous;
      for (final point in trace) {
        final start = previous ?? point;
        final dx = point.x - start.x;
        final dy = point.y - start.y;
        final steps = math.max(1, (heatGridSize *
            math.max(dx.abs(), dy.abs())).ceil());
        int? priorCell;
        for (var step = 0; step <= steps; step++) {
          final t = step / steps;
          final x = cell(start.x + dx * t);
          final y = cell(start.y + dy * t);
          final index = y * heatGridSize + x;
          visited.add(index);
          if (priorCell != null && priorCell != index) {
            edgeSet.add((math.min(priorCell, index), math.max(priorCell, index)));
          }
          priorCell = index;
        }
        previous = point;
      }
    }
    for (final index in visited) {
      tally[index]++;
    }
  }
  var max = 0;
  final cells = <HeatCell>[];
  for (var index = 0; index < tally.length; index++) {
    final visits = tally[index];
    if (visits == 0) continue;
    max = math.max(max, visits);
    cells.add((column: index % heatGridSize, row: index ~/ heatGridSize, visits: visits));
  }
  final edges = [for (final (start, end) in edgeSet)
    (start: start, end: end, visits: math.min(tally[start], tally[end]))
  ]..sort((a, b) => a.visits.compareTo(b.visits));
  return RunHeatMapGeometry(traces, cells, max, edges);
}
