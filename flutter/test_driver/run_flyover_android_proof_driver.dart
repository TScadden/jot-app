import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(responseDataCallback: (data) async {
  final clip = data?['synthetic_native_mp4'];
  if (clip is! String || clip.isEmpty) throw StateError('No synthetic clip returned');
  final output = Directory('build/flyover-e2e');
  await output.create(recursive: true);
  await File('${output.path}/Tabs-Real-Monaco-Streets-Flyover.mp4').writeAsBytes(base64Decode(clip));
});
