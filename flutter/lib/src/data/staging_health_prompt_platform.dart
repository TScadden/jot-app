import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

abstract final class StagingHealthPromptCopy {
  static const version = 'staging-health-steps-prompt-v1';
  static const text =
      'Allow Tabs Staging to open the Android Health Connect Steps permission dialog for this founder test. Android may grant this app access to steps. This build checks only whether permission is granted: it does not read step records, transfer health records to Tabs servers, or share them with AI. You can deny or revoke access in Android Health Connect settings.';
  static const steps = 'android.permission.health.READ_STEPS';
  static final sha256Hex = sha256.convert(utf8.encode(text)).toString();
}

enum StagingHealthPromptResult { granted, denied, unavailable, cancelled }

/// No health reads. The visible Android Activity independently consumes the
/// one-use server lease over its manifest-pinned origin before an OS prompt.
abstract interface class StagingHealthPromptPlatform {
  Future<bool> available();
  Future<StagingHealthPromptResult> request({
    required String leaseId,
    required String token,
    required int generation,
    required int expiresAtMs,
  });
  Future<void> cancel();
}

final class AndroidStagingHealthPromptPlatform
    implements StagingHealthPromptPlatform {
  const AndroidStagingHealthPromptPlatform();
  static const _channel = MethodChannel(
    'com.notel.notel.staging/health_permission_prompt',
  );

  @override
  Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('available') == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<StagingHealthPromptResult> request({
    required String leaseId,
    required String token,
    required int generation,
    required int expiresAtMs,
  }) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'requestStepsPermission',
        {
          'lease_id': leaseId,
          'token': token,
          'generation': generation,
          'expires_at_ms': expiresAtMs,
        },
      );
      return switch (result) {
        'granted' => StagingHealthPromptResult.granted,
        'denied' => StagingHealthPromptResult.denied,
        'cancelled' => StagingHealthPromptResult.cancelled,
        _ => StagingHealthPromptResult.unavailable,
      };
    } catch (_) {
      return StagingHealthPromptResult.unavailable;
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {
      // Fail closed; any response is still discarded by the session gate.
    }
  }
}
