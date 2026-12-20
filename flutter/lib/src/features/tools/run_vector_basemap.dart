import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:path_provider/path_provider.dart';

const osmRunMapAttribution = '© OpenStreetMap contributors';
const osmRunMapAttributionUrl = 'https://www.openstreetmap.org/copyright';

typedef RunMapCoordinate = ({double latitude, double longitude});

enum RunVectorKind { park, water, street, mainRoad, path, building }

class RunVectorFeature {
  const RunVectorFeature({
    required this.kind, required this.points, this.closed = false,
    this.holes = const [], this.heightMeters,
  });

  final RunVectorKind kind;
  final List<RunMapCoordinate> points;
  final bool closed;
  final List<List<RunMapCoordinate>> holes;
  /// Measured/tagged height only; never inferred from appearance.
  final double? heightMeters;
}

class RunVectorBasemap {
  const RunVectorBasemap({
    required this.features, this.attribution = osmRunMapAttribution,
    this.attributionUrl = osmRunMapAttributionUrl,
  });

  final List<RunVectorFeature> features;
  final String attribution;
  final String attributionUrl;
}

abstract interface class RunBasemapProvider {
  /// Returns null when the local install does not cover the whole viewport.
  Future<RunVectorBasemap?> load(RunMapViewport viewport);
}

const _mercatorLatitude = 85.05112878;
double _mercator(double lat) {
  final r = lat.clamp(-_mercatorLatitude, _mercatorLatitude) * math.pi / 180;
  return math.log(math.tan(math.pi / 4 + r / 2));
}

double _wrapNear(double longitude, double origin) =>
    origin + ((longitude - origin + 180) % 360) - 180;

class RunMapViewport {
  const RunMapViewport._(
      this.south, this.north, this.westUnwrapped, this.eastUnwrapped);

  /// Longitude is unwrapped around the first coordinate so a small route
  /// across the date line does not zoom the entire planet. The installed
  /// map pack may nevertheless not cover such a view.
  factory RunMapViewport.fit(
    Iterable<RunMapCoordinate> coordinates, {
      double padding = .13, double? aspectRatio,
    }
  ) {
    var west = double.infinity;
    var south = double.infinity;
    var east = -double.infinity;
    var north = -double.infinity;
    double? anchor;
    for (final c in coordinates) {
      if (!c.latitude.isFinite || !c.longitude.isFinite ||
          c.latitude.abs() > 90 || c.longitude.abs() > 180) {
        continue;
      }
      anchor ??= c.longitude;
      final lng = _wrapNear(c.longitude, anchor);
      west = math.min(west, lng);
      east = math.max(east, lng);
      south = math.min(south, c.latitude);
      north = math.max(north, c.latitude);
    }
    if (anchor == null) return const RunMapViewport._(-1, 1, -1, 1);
    final pad = padding.isFinite ? padding.clamp(0.0, 1.0) : .13;
    final dx = math.max(.0001, (east - west) * pad);
    final dy = math.max(.0001, (north - south) * pad);
    south = (south - dy).clamp(-_mercatorLatitude, _mercatorLatitude - .0001).toDouble();
    north = (north + dy).clamp(-_mercatorLatitude + .0001, _mercatorLatitude).toDouble();
    west -= dx;
    east += dx;
    if (aspectRatio != null && aspectRatio.isFinite && aspectRatio > 0) {
      const radians = math.pi / 180;
      final ratio = aspectRatio.clamp(.1, 10.0);
      final width = (east - west) * radians;
      final low = _mercator(south);
      final high = _mercator(north);
      final height = high - low;
      if (width < height * ratio) {
        final extraDegrees = (height * ratio - width) / (2 * radians);
        west -= extraDegrees;
        east += extraDegrees;
      } else if (width > height * ratio) {
        final middle = (high + low) / 2;
        final half = width / (ratio * 2);
        double latAt(double m) => ((2 * math.atan(math.exp(m)) -
                math.pi / 2) / radians)
            .clamp(-_mercatorLatitude, _mercatorLatitude).toDouble();
        south = latAt(middle - half);
        north = latAt(middle + half);
      }
    }
    return RunMapViewport._(south, north, west, east);
  }

  final double south;
  final double north;
  final double westUnwrapped;
  final double eastUnwrapped;

  /// Normalized Mercator, 0 at the top-left. Out-of-view features remain
  /// un-clamped so the scene painter can apply accurate canvas clipping.
  ({double x, double y}) project(RunMapCoordinate coordinate) {
    final longitude = _wrapNear(
        coordinate.longitude, (westUnwrapped + eastUnwrapped) / 2);
    final top = _mercator(north);
    return (
      x: (longitude - westUnwrapped) / (eastUnwrapped - westUnwrapped),
      y: (top - _mercator(coordinate.latitude)) / (top - _mercator(south)),
    );
  }
}

/// Local base data is deliberately separate from all user route data. This
/// provider offers no network operation, library, URL/tile protocol, cloud sync,
/// logging, dynamic styles or telemetry. Install only a user-chosen pack.
class LocalRunBasemapProvider implements RunBasemapProvider {
  LocalRunBasemapProvider({required this.directory});

  static final instance = LocalRunBasemapProvider(
    directory: getApplicationSupportDirectory,
  );
  static const maxPackBytes = 2 * 1024 * 1024;

  final Future<Directory> Function() directory;
  Future<_RunMapPack?>? _current;
  Future<void> _writes = Future.value();

  Future<File> _file() async =>
      File('${(await directory()).path}/offline-run-maps/region-v1.json');

  Future<_RunMapPack?> _read() async {
    try {
      final f = await _file();
      if (await f.length() > maxPackBytes) return null;
      // The persisted file may be corrupt; use the exact same validation.
      return await compute(_decodeRunMapPack, await f.readAsBytes());
    } on PathNotFoundException {
      return null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<_RunMapPack?> _pack() => _current ??= _read();

  Future<String?> installedRegion() async => (await _pack())?.region;

  /// Validate before replacing; malformed/oversized files leave the working
  /// region untouched. Atomic rename is in the same private directory.
  Future<String> install(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxPackBytes) {
      return Future.error(const FormatException('Invalid map pack size.'));
    }
    final data = Uint8List.fromList(bytes);
    final result = _writes.then((_) async {
      final pack = await compute(_decodeRunMapPack, data);
      final file = await _file();
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.install');
      await temporary.writeAsBytes(data, flush: true);
      await temporary.rename(file.path);
      _current = Future.value(pack);
      return pack.region;
    });
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> remove() {
    final result = _writes.then((_) async {
      final file = await _file();
      if (await file.exists()) await file.delete();
      _current = Future.value(null);
    });
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<RunVectorBasemap?> load(RunMapViewport viewport) async {
    final pack = await _pack();
    if (pack == null || !pack.bounds.contains(viewport)) return null;
    // A single dense street layer must not crowd out buildings or water.
    // Reserve budgets by kind; the draw list stays bounded and stable.
    const budgets = {
      RunVectorKind.park: 80,
      RunVectorKind.water: 40,
      RunVectorKind.mainRoad: 150,
      RunVectorKind.street: 300,
      RunVectorKind.path: 180,
      RunVectorKind.building: 450,
    };
    final scenes = <RunVectorKind, List<_BoundFeature>>{};
    for (final f in pack.features) {
      if (!f.bounds.intersects(viewport)) continue;
      scenes.putIfAbsent(f.feature.kind, () => []).add(f);
    }
    if (scenes.isEmpty) return null;
    final centerX = (viewport.westUnwrapped + viewport.eastUnwrapped) / 2;
    final centerY = (viewport.south + viewport.north) / 2;
    double distance(_RunMapBounds b) {
      final dx = centerX - (b.w + b.e) / 2;
      final dy = centerY - (b.s + b.n) / 2;
      return dx * dx + dy * dy;
    }
    final scene = <RunVectorFeature>[];
    for (final item in budgets.entries) {
      final features = scenes[item.key];
      if (features == null) continue;
      if (features.length > item.value) {
        features.sort((a, b) {
          // Keep a real tagged height visible when there is one.
          if ((a.feature.heightMeters == null) != (b.feature.heightMeters == null)) {
            return a.feature.heightMeters == null ? 1 : -1;
          }
          return distance(a.bounds).compareTo(distance(b.bounds));
        });
      }
      scene.addAll(features.take(item.value).map((f) => f.feature));
    }
    return RunVectorBasemap(features: List.unmodifiable(scene));
  }
}

class _RunMapBounds {
  const _RunMapBounds(this.w, this.s, this.e, this.n);
  final double w, s, e, n;
  bool contains(RunMapViewport v) => w <= v.westUnwrapped &&
      s <= v.south && e >= v.eastUnwrapped && n >= v.north;
  bool intersects(RunMapViewport v) => w <= v.eastUnwrapped &&
      s <= v.north && e >= v.westUnwrapped && n >= v.south;
}

typedef _BoundFeature = ({_RunMapBounds bounds, RunVectorFeature feature});
typedef _RunMapPack = ({
  String region, _RunMapBounds bounds, List<_BoundFeature> features,
});

double _number(Object? value, double limit) {
  if (value is! num || !value.isFinite || value.abs() > limit) {
    throw const FormatException('Invalid map coordinate.');
  }
  return value.toDouble();
}

_RunMapPack _decodeRunMapPack(Uint8List bytes) {
  if (bytes.length > LocalRunBasemapProvider.maxPackBytes) {
    throw const FormatException('Map pack exceeds the limit.');
  }
  final json = jsonDecode(utf8.decode(bytes));
  if (json is! Map<String, dynamic> || json['format'] != 'tabs-osm-vector-1' ||
      json['license'] != 'ODbL-1.0' || json['source'] != 'OpenStreetMap') {
    throw const FormatException('Unsupported offline map pack.');
  }
  final name = json['region'];
  final bbox = json['bbox'];
  final input = json['features'];
  if (name is! String || name.trim().isEmpty || name.length > 80 ||
      RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]').hasMatch(name) ||
      bbox is! List || bbox.length != 4 ||
      input is! List || input.isEmpty || input.length > 7000) {
    throw const FormatException('Invalid offline map pack.');
  }
  final bounds = _RunMapBounds(_number(bbox[0], 180),
      _number(bbox[1], _mercatorLatitude), _number(bbox[2], 180),
      _number(bbox[3], _mercatorLatitude));
  if (bounds.e <= bounds.w || bounds.n <= bounds.s ||
      bounds.e - bounds.w > 20 || bounds.n - bounds.s > 20) {
    throw const FormatException('Unsupported map pack bounds.');
  }
  var vertexCount = 0;
  final features = <_BoundFeature>[];
  for (final entry in input) {
    if (entry is! Map<String, dynamic>) {
      throw const FormatException('Invalid map feature.');
    }
    final kindName = entry['kind'];
    final kind = RunVectorKind.values.where((v) => v.name == kindName).firstOrNull;
    final rings = entry['rings'];
    final closed = entry['closed'];
    if (kind == null || rings is! List || rings.isEmpty || rings.length > 24 ||
        closed is! bool || (!closed && rings.length != 1) ||
        (kind == RunVectorKind.building && !closed)) {
      throw const FormatException('Invalid map geometry.');
    }
    var w = 180.0, e = -180.0, s = 90.0, n = -90.0;
    final decoded = <List<RunMapCoordinate>>[];
    for (final ring in rings) {
      if (ring is! List || ring.length < (closed ? 3 : 2) ||
          ring.length > 2048 || (vertexCount += ring.length) > 90000) {
        throw const FormatException('Invalid map vertices.');
      }
      final points = <RunMapCoordinate>[];
      for (final point in ring) {
        if (point is! List || point.length != 2) {
          throw const FormatException('Invalid map point.');
        }
        final lng = _number(point[0], 180);
        final lat = _number(point[1], _mercatorLatitude);
        // Pack geometry is clipped/selected within a bounded extract; tolerate
        // ways reaching just outside coverage, but reject wrapped/outlier geometry.
        if (lng < bounds.w - .5 || lng > bounds.e + .5 ||
            lat < bounds.s - .5 || lat > bounds.n + .5) {
          throw const FormatException('Map point outside region.');
        }
        points.add((latitude: lat, longitude: lng));
        w = math.min(w, lng); e = math.max(e, lng);
        s = math.min(s, lat); n = math.max(n, lat);
      }
      decoded.add(List.unmodifiable(points));
    }
    final rawHeight = entry['heightMeters'];
    final height = rawHeight is num && rawHeight.isFinite &&
        rawHeight > 0 && rawHeight <= 1000 && kind == RunVectorKind.building
        ? rawHeight.toDouble() : null;
    features.add((bounds: _RunMapBounds(w, s, e, n), feature: RunVectorFeature(
      kind: kind, points: decoded.first, closed: closed,
      holes: List.unmodifiable(decoded.skip(1)), heightMeters: height,
    )));
  }
  return (region: name.trim(), bounds: bounds, features: List.unmodifiable(features));
}
