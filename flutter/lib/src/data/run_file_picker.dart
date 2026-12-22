import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';

/// Runs tool (Nov 29, 2026) — failure from the run-file picker
/// channel. [code] is the Kotlin side's stable error code
/// (`TOO_LARGE`, `READ_FAILED`, `UNAVAILABLE`, `IN_FLIGHT`,
/// `LAUNCH_FAILED`); [message] is the user-facing text the
/// native side supplies. Codes/messages only — never file
/// content (Juno §F.5).
class RunPickException implements Exception {
  final String code;
  final String? message;

  const RunPickException(this.code, [this.message]);

  @override
  String toString() => 'RunPickException($code)';
}

/// A file chosen through the run picker: display name + raw
/// bytes (the parser is bytes-in so the v1.1 FIT parser slots
/// in without a picker change — RECON §5).
class PickedRunFile {
  final String name;
  final Uint8List bytes;
  const PickedRunFile({required this.name, required this.bytes});
}

/// Picks ONE run file through the Android Storage Access
/// Framework (the Flutter host's MainActivity registers a
/// GetContent launcher on the existing file_picker channel,
/// cloned from the KnowledgeDocumentPicker launcher) and
/// returns its display name and bytes — base64 on the channel,
/// the KnowledgeDocumentPicker pattern, capped at 25 MB on the
/// Kotlin side (and re-checked in the parser).
///
/// Returns null when the user cancels the picker. Throws
/// [RunPickException] on too-large / unreadable / unavailable.
class RunFilePicker {
  static const String channelName =
      'com.notel.notel.playground.flutter/file_picker';

  final MethodChannel _channel;

  RunFilePicker({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  Future<PickedRunFile?> pickRunFile() async {
    try {
      final res =
          await _channel.invokeMapMethod<String, dynamic>('pickRunFile');
      if (res == null) return null;
      final name = '${res['name'] ?? ''}';
      final b64 = '${res['base64Data'] ?? ''}';
      if (name.isEmpty || b64.isEmpty) {
        throw const RunPickException(
            'READ_FAILED', "Couldn't read this file. Please try a different file.");
      }
      return PickedRunFile(name: name, bytes: await compute(base64Decode, b64));
    } on RunPickException {
      rethrow;
    } on PlatformException catch (e) {
      throw RunPickException(e.code, e.message);
    } on MissingPluginException {
      throw const RunPickException(
          'UNAVAILABLE', "Couldn't open the file picker.");
    } on FormatException {
      throw const RunPickException(
          'READ_FAILED', "Couldn't read this file. Please try a different file.");
    }
  }
}
