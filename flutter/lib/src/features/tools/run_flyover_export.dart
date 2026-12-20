import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';

const runFlyoverVideoWidth = 720;
const runFlyoverVideoHeight = 1280;
const runFlyoverVideoFps = 15;
const runFlyoverVideoSeconds = 15;
const runFlyoverVideoFrames = runFlyoverVideoFps * runFlyoverVideoSeconds;

typedef FlyoverRenderFrame = Future<Uint8List> Function(double progress);
typedef FlyoverOwnerGuard = Future<bool> Function();
typedef FlyoverExportProgress = void Function(int completedFrames, Duration elapsed);

class FlyoverExportCancelled implements Exception {
  const FlyoverExportCancelled();
}

class FlyoverExportPlatform {
  const FlyoverExportPlatform([this.channel = const MethodChannel('tabs/run_flyover')]);
  final MethodChannel channel;

  Future<({bool encode, bool save})> capability() async {
    try {
      final response = await channel.invokeMapMethod<String, bool>('capability')
          .timeout(const Duration(seconds: 5));
      return (encode: response?['encode'] == true, save: response?['save'] == true);
    } catch (_) {
      return (encode: false, save: false);
    }
  }

  Future<T?> invoke<T>(String type, String id, [Uint8List? frame]) =>
      channel.invokeMethod<T>(type, {
        'id': id,
        if (frame != null) 'bytes': frame,
      }).timeout(const Duration(seconds: 12));
}

/// One owner-bound, cancellable local encode. Only anonymous job IDs and
/// rendered pixels cross the in-app channel. No raw points or network calls.
class RunFlyoverExport {
  RunFlyoverExport({
    required this.verifyOwner,
    this.platform = const FlyoverExportPlatform(),
  }) : _id = _lease();

  final FlyoverOwnerGuard verifyOwner;
  final FlyoverExportPlatform platform;
  final String _id;
  bool _cancelled = false;
  bool _started = false;
  bool _complete = false;

  static String _lease() {
    final random = Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> ensureCurrent() async {
    if (_cancelled || !await verifyOwner() || _cancelled) {
      throw const FlyoverExportCancelled();
    }
  }

  Future<String> render(FlyoverRenderFrame renderFrame, FlyoverExportProgress onProgress) async {
    if (_started || _cancelled) throw const FlyoverExportCancelled();
    _started = true;
    final watch = Stopwatch()..start();
    try {
      await ensureCurrent();
      if (await platform.invoke<bool>('start', _id) != true) throw StateError('Encoder unavailable');
      for (var i = 0; i < runFlyoverVideoFrames; i++) {
        await ensureCurrent();
        final rgba = await renderFrame(i / (runFlyoverVideoFrames - 1));
        await ensureCurrent();
        if (await platform.invoke<bool>('frame', _id, rgba) != true) {
          throw StateError('Frame not encoded');
        }
        onProgress(i + 1, watch.elapsed);
      }
      await ensureCurrent();
      final file = await platform.invoke<String>('finish', _id);
      await ensureCurrent();
      if (file == null || !file.endsWith('/$_id.mp4')) throw StateError('Invalid video output');
      _complete = true;
      return file;
    } finally {
      if (!_complete) await cancel();
    }
  }

  Future<bool> save() => _deliver('save');
  Future<bool> share() => _deliver('share');

  Future<bool> _deliver(String method) async {
    if (!_complete) return false;
    await ensureCurrent();
    return await platform.invoke<bool>(method, _id) == true;
  }

  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    try {
      await platform.invoke<void>('cancel', _id);
    } catch (_) {
      // The Android foreground lifecycle also releases and removes the job.
    }
  }
}
