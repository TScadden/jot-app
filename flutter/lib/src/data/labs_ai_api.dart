// Labs AI intake fallback (Dec 5, 2026) — server-flag gated (LABS_AI_FALLBACK_ENABLED). See ~/workspace/build-labs-ai-fallback/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:tabs_lab/src/data/labs_ai_models.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_models.dart';

extension LabsAiApi on LabsApi {
  static const _base = '/api/labs/ai-intake';

  Future<Map<String, dynamic>> _intakeCall(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final response = await backend.labsJsonRequest(method, path, body: body);
    if (response?.status == 200 && response?.body != null) {
      return response!.body!;
    }
    final code = switch (response?.body?['code']) {
      'LABS_AI_DISABLED' => 'LABS_AI_DISABLED',
      'LABS_AI_UPLOAD_INVALID' => 'LABS_AI_UPLOAD_INVALID',
      'LABS_AI_NOT_FOUND' => 'LABS_AI_NOT_FOUND',
      'LABS_AI_CONFIRM_INVALID' => 'LABS_AI_CONFIRM_INVALID',
      _ => 'LABS_AI_REQUEST_FAILED',
    };
    throw LabsApiException(code);
  }

  Future<bool> aiIntakeAvailable() async {
    try {
      final json = await _intakeCall('GET', '$_base/availability');
      return json['available'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<String> reserveAiIntake(LabsAiEntry entry) async {
    final json = await _intakeCall(
      'POST',
      '$_base/attempts',
      body: {
        'entry': entry.wire,
        'collection_consent': true,
        'model_processing_consent': true,
      },
    );
    final attemptId = json['attempt_id'];
    if (attemptId is! String ||
        !RegExp(r'^[a-f0-9-]{36}$').hasMatch(attemptId)) {
      throw const LabsApiException('LABS_AI_REQUEST_FAILED');
    }
    return attemptId;
  }

  Future<LabsAiOutcome> uploadAiIntake(
    String id,
    LabsAiEntry entry,
    List<Uint8List> pages,
  ) async {
    final body = await _intakeCall(
      'POST',
      '$_base/${Uri.encodeComponent(id)}',
      body: {
        'entry': entry.wire,
        'pages': pages.map(base64Encode).toList(growable: false),
      },
    );
    final outcome = LabsAiOutcome.fromJson(body);
    // Live consumption of the ship marker on the intake path (the
    // getter must be evaluated by real code, not const-folded).
    if (outcome.marker != labsAiFallbackMarker) {
      throw const LabsApiException('LABS_AI_REQUEST_FAILED');
    }
    return outcome;
  }

  Future<LabImportReceipt> confirmAiIntake(
    String id,
    LabsAiEntry entry,
    List<Map<String, dynamic>> verifiedRows,
  ) async {
    final body = await _intakeCall(
      'POST',
      '$_base/${Uri.encodeComponent(id)}/confirm',
      body: {'entry': entry.wire, 'verified_rows': verifiedRows},
    );
    final receipt = LabImportReceipt.fromJson(body);
    if (receipt == null) throw const LabsApiException('LABS_AI_REQUEST_FAILED');
    return receipt;
  }

  Future<void> cancelAiIntake(String id) async {
    try {
      await _intakeCall('DELETE', '$_base/${Uri.encodeComponent(id)}');
    } on LabsApiException catch (error) {
      if (error.code != 'LABS_AI_NOT_FOUND') rethrow;
    }
  }
}
