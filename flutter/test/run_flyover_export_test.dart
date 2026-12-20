import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/tools/run_flyover_export.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('tabs/run_flyover');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('owner change during image rendering cancels before sending pixels', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    var owner = true;
    final running = RunFlyoverExport(verifyOwner: () async => owner);
    await expectLater(running.render((_) async {
      owner = false;
      return Uint8List.fromList([1, 2, 3, 4]);
    }, (_, _) {}), throwsA(isA<FlyoverExportCancelled>()));
    expect(calls.map((c) => c.method), ['start', 'cancel']);
    expect(calls.first.arguments.keys, ['id']);
    expect(await running.share(), false);
  });

  test('cancel while a frame is awaiting prevents later encode and delivery', () async {
    final frames = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      frames.add(call);
      return true;
    });
    final frame = Completer<Uint8List>();
    final withFrame = Completer<void>();
    final running = RunFlyoverExport(verifyOwner: () async => true);
    final result = running.render((_) { withFrame.complete(); return frame.future; }, (_, _) {});
    final asserted = expectLater(result, throwsA(isA<FlyoverExportCancelled>()));
    await withFrame.future;
    await running.cancel();
    frame.complete(Uint8List(8));
    await asserted;
    expect(frames.map((c) => c.method), ['start', 'cancel']);
  });

  test('frames, progress and actions are explicit and terminal owner is verified', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final args = call.arguments as Map;
      if (call.method == 'finish') return '/synthetic/cache/${args['id']}.mp4';
      if (call.method == 'frame') expect(args.keys.toSet(), {'id', 'bytes'});
      return true;
    });
    var owner = true;
    final last = <int>[];
    final session = RunFlyoverExport(verifyOwner: () async => owner);
    final file = await session.render((_) async => Uint8List(2), (n, _) => last.add(n));
    expect(file, endsWith('.mp4'));
    expect(calls.where((c) => c.method == 'frame').length, 225);
    expect(last, List.generate(225, (i) => i + 1));
    expect(calls.any((c) => c.method == 'share' || c.method == 'save'), false);
    expect(await session.save(), true);
    owner = false;
    await expectLater(session.share(), throwsA(isA<FlyoverExportCancelled>()));
    expect(calls.any((c) => c.method == 'share'), false);
    await session.cancel();
    expect(calls.last.method, 'cancel');
  });
}
