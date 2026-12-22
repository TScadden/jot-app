import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/run_file_picker.dart';
import 'package:tabs_lab/src/features/tools/run_offline_map_dialog.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';

RunMapCoordinate point(double lat, double lon) => (latitude: lat, longitude: lon);

Uint8List pack({Object? replacementHeight = 16}) => Uint8List.fromList(utf8.encode(
  jsonEncode({
    'format': 'tabs-osm-vector-1', 'source': 'OpenStreetMap',
    'license': 'ODbL-1.0', 'region': 'Synthetic geometry test',
    'bbox': [7.0, 43.0, 8.0, 44.0],
    'features': [
      {'kind': 'street', 'closed': false,
        'rings': [[[7.3, 43.3], [7.55, 43.55]]]},
      {'kind': 'building', 'closed': true, 'heightMeters': replacementHeight,
        'rings': [[[7.5, 43.5], [7.501, 43.5], [7.501, 43.501]],
                  [[7.5001, 43.5001], [7.5008, 43.5001], [7.5008, 43.5008]]]},
    ],
  }),
));

class _EmptyMapProvider extends LocalRunBasemapProvider {
  _EmptyMapProvider() : super(directory: () async => throw StateError('unused'));
  @override
  Future<String?> installedRegion() async => null;
}

void main() {
  test('Mercator projection keeps offscreen geometry and unwraps date line', () {
    final v = RunMapViewport.fit([point(43, 7), point(44, 8)], padding: 0);
    expect(v.project(point(v.north, v.westUnwrapped)).x, closeTo(0, 1e-9));
    expect(v.project(point(v.north, v.westUnwrapped)).y, closeTo(0, 1e-9));
    expect(v.project(point(v.south, v.eastUnwrapped)).y, closeTo(1, 1e-9));
    expect(v.project(point(43, 6)).x, lessThan(0));
    final d = RunMapViewport.fit([point(43, 179.9), point(43.2, -179.9)]);
    expect(d.eastUnwrapped - d.westUnwrapped, lessThan(1));
    expect(d.project(point(43.2, -179.9)).x, greaterThan(0.5));
    final a = RunMapViewport.fit([point(43, 7), point(44, 7.001)], aspectRatio: 2);
    expect(a.eastUnwrapped - a.westUnwrapped, greaterThan(2));
  });

  test('local install, process restart, coverage, real height/holes and removal', () async {
    final dir = await Directory.systemTemp.createTemp('tabs-map-test');
    addTearDown(() => dir.delete(recursive: true));
    final provider = LocalRunBasemapProvider(directory: () async => dir);
    final view = RunMapViewport.fit([point(43.4, 7.4), point(43.6, 7.6)]);
    expect(await provider.load(view), isNull);
    expect(await provider.install(pack()), 'Synthetic geometry test');
    final restored = LocalRunBasemapProvider(directory: () async => dir);
    final scene = (await restored.load(view))!;
    expect(scene.attribution, osmRunMapAttribution);
    final building = scene.features.firstWhere((v) => v.kind == RunVectorKind.building);
    expect(building.heightMeters, 16);
    expect(building.closed, isTrue);
    expect(building.holes.single, hasLength(3));
    expect(() => building.points.clear(), throwsUnsupportedError);
    expect(await restored.load(RunMapViewport.fit([point(80, -40)])), isNull);
    expect(await restored.load(RunMapViewport.fit([point(43.8, 7.8)])), isNull);
    await restored.remove();
    expect(await restored.installedRegion(), isNull);
  });

  test('bad import leaves previous map, unparseable height does not extrude', () async {
    final dir = await Directory.systemTemp.createTemp('tabs-map-bad-test');
    addTearDown(() => dir.delete(recursive: true));
    final p = LocalRunBasemapProvider(directory: () async => dir);
    await p.install(pack(replacementHeight: 'not a height'));
    await expectLater(p.install(Uint8List.fromList([123])), throwsFormatException);
    await expectLater(p.install(Uint8List(LocalRunBasemapProvider.maxPackBytes + 1)),
        throwsFormatException);
    expect(await p.installedRegion(), 'Synthetic geometry test');
    final scene = (await p.load(RunMapViewport.fit([point(43.5, 7.5)])))!;
    expect(scene.features.firstWhere((f) => f.kind == RunVectorKind.building).heightMeters,
        isNull);
  });

  testWidgets('map entry is opt-in and a canceled picker leaves no map', (tester) async {
    const channel = MethodChannel('tabs/offline-map-test-picker');
    var requested = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pickRunFile');
      requested++;
      return null;
    });
    final provider = _EmptyMapProvider();
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) =>
      TextButton(onPressed: () => manageOfflineRunMap(context,
        provider: provider, picker: RunFilePicker(channel: channel)),
        child: const Text('Open map settings')))));
    await tester.tap(find.text('Open map settings'));
    await tester.pumpAndSettle();
    expect(find.text('No map installed'), findsOneWidget);
    expect(requested, 0);
    await tester.tap(find.text('Import map'));
    await tester.pumpAndSettle();
    expect(requested, 1);
    expect(find.text('No map installed'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Offline maps'), findsNothing);
  });

  final realPack = Platform.environment['TABS_REAL_OFFLINE_MAP_PACK'];
  test('real Monaco OSM roads and building footprints have geographic coverage', () async {
    final dir = await Directory.systemTemp.createTemp('tabs-map-real-test');
    addTearDown(() => dir.delete(recursive: true));
    final p = LocalRunBasemapProvider(directory: () async => dir);
    expect(await p.install(await File(realPack!).readAsBytes()), 'Monaco');
    final view = RunMapViewport.fit([point(43.730, 7.422), point(43.7378, 7.4315)]);
    final data = (await p.load(view))!;
    expect(data.features.where((f) => f.kind == RunVectorKind.building).length,
        greaterThan(20));
    expect(data.features.where((f) => f.kind == RunVectorKind.street ||
       f.kind == RunVectorKind.mainRoad).length, greaterThan(5));
    expect(data.features.where((f) => f.heightMeters != null), isNotEmpty);
    expect(await p.load(RunMapViewport.fit([point(43.742, 7.428)])), isNull);
    expect(await p.load(RunMapViewport.fit([point(51.501, -.141)])), isNull);
  }, skip: realPack == null);
}
