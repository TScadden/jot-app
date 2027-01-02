import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

abstract final class StagingHealthPromptCopy {
  static const version = 'staging-health-steps-prompt-v2';
  static const text =
      'Allow Tabs Staging to open the Android Health Connect Steps permission dialog for this founder test. Android may grant this app access to steps; on supported phones this can also activate Android on-device step counting. This permission test only checks whether permission is granted. It does not read step records, save or transfer health records, or share them with AI. A separate optional local preview requires a new confirmation. You can deny or revoke access in Android Health Connect settings.';
  static const steps = 'android.permission.health.READ_STEPS';
  static final sha256Hex = sha256.convert(utf8.encode(text)).toString();
}

enum StagingHealthPromptResult { granted, denied, unavailable, cancelled }

abstract final class StagingHealthPreviewCopy {
  static const version = 'staging-health-local-steps-preview-v2';
  static const text =
      'Show a one-time total of steps shared with Android Health Connect over the last 24 hours. If you selected a tracker app, only steps written by that app are included; phone preview uses Health Connect’s aggregate across available sources. This total is read on this phone and displayed only in this staging screen. It is not saved, synced, sent to the Tabs server, or shared with AI. You can close the preview, revoke the review, or remove Android permission at any time.';
  static final sha256Hex = sha256.convert(utf8.encode(text)).toString();
}

enum StagingHealthPreviewSource { phone, oura, googleHealth, garmin, galaxy, withings }
enum StagingHealthPreviewStatus { data, noData, denied, unavailable, cancelled }

/// One ephemeral UI-only total, never written to an app model/cache.
final class StagingHealthStepsPreview {
  const StagingHealthStepsPreview(this.status, {this.steps});
  final StagingHealthPreviewStatus status;
  final int? steps;

  static StagingHealthStepsPreview fromNative(Object? value) {
    if (value is! Map) {
      return const StagingHealthStepsPreview(StagingHealthPreviewStatus.unavailable);
    }
    if (value['status'] == 'data' &&
        value.keys.toSet().length == 2 &&
        value.containsKey('steps') &&
        value['steps'] is int &&
        (value['steps'] as int) >= 0) {
      return StagingHealthStepsPreview(
        StagingHealthPreviewStatus.data,
        steps: value['steps'] as int,
      );
    }
    if (value.length != 1) {
      return const StagingHealthStepsPreview(StagingHealthPreviewStatus.unavailable);
    }
    return StagingHealthStepsPreview(switch (value['status']) {
      'no_data' => StagingHealthPreviewStatus.noData,
      'denied' => StagingHealthPreviewStatus.denied,
      'cancelled' => StagingHealthPreviewStatus.cancelled,
      _ => StagingHealthPreviewStatus.unavailable,
    });
  }
}

abstract interface class StagingHealthPreviewPlatform {
  Future<bool> previewAvailable();
  Future<StagingHealthStepsPreview> preview({
    required StagingHealthPreviewSource source,
    required String leaseId,
    required String token,
    required int generation,
    required int expiresAtMs,
  });
}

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
    implements StagingHealthPromptPlatform, StagingHealthPreviewPlatform {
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
  Future<bool> previewAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('previewAvailable') == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<StagingHealthStepsPreview> preview({
    required StagingHealthPreviewSource source,
    required String leaseId,
    required String token,
    required int generation,
    required int expiresAtMs,
  }) async {
    try {
      return StagingHealthStepsPreview.fromNative(
        await _channel.invokeMethod<Object?>('previewSteps', {
          'source': source.name,
          'lease_id': leaseId,
          'token': token,
          'generation': generation,
          'expires_at_ms': expiresAtMs,
        }),
      );
    } catch (_) {
      return const StagingHealthStepsPreview(StagingHealthPreviewStatus.unavailable);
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
