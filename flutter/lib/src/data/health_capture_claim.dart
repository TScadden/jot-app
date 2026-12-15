import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'health_connect_service.dart';

const _bridge = MethodChannel(HealthConnectService.channelName);
Future<void> _localTail = Future.value();
bool get usesAndroidHealthCaptureClaim => Platform.isAndroid;

/// Android Flutter engines share the claim on the native bridge. The local
/// queue provides the same ordering for callers in a single non-Android isolate.
Future<T> withHealthCaptureClaim<T>(Future<T> Function() run) async {
  if (usesAndroidHealthCaptureClaim) {
    final lease = await _bridge.invokeMethod<int>('acquireHealthCaptureClaim');
    if (lease == null) throw StateError('Health capture claim unavailable');
    try {
      return await run();
    } finally {
      await _bridge.invokeMethod<void>('releaseHealthCaptureClaim', lease);
    }
  }

  final pending = _localTail;
  final done = Completer<void>();
  _localTail = done.future;
  await pending;
  try {
    return await run();
  } finally {
    done.complete();
  }
}
