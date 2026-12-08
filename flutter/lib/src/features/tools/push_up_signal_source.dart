import 'package:flutter/widgets.dart';

/// Push-Up View — the face-signal seam (ACCEPTANCE D1/D4).
///
/// The counting screen consumes an injectable stream of frames;
/// production binds the front camera + ML Kit face detection
/// (push_up_camera_source.dart), tests bind a fake. A frame is
/// ONE number — the face's scale in frame — or null when no
/// face is seen. Frames are reduced to that number in memory
/// and dropped: no image is stored, written, or transmitted
/// anywhere in this tool.
class PushUpFrame {
  /// Face bounding-box width ÷ frame width, or null when the
  /// frame held no face.
  final double? faceScale;

  /// When the frame was observed (milliseconds since epoch).
  final int timestampMs;

  const PushUpFrame(this.faceScale, this.timestampMs);
}

/// Why a signal source could not start. The screen maps each
/// kind to its Juno-ruled state (JUNO-STRING-PASS §§3, 14a, 14d)
/// — denial and missing hardware are forks to tap mode, never
/// dead ends.
enum PushUpSignalFailureKind { permissionDenied, noFrontCamera, failed }

class PushUpSignalFailure implements Exception {
  final PushUpSignalFailureKind kind;

  /// The short engineering code from the actual failure,
  /// rendered verbatim in brackets by the screen (Juno §14a —
  /// the team pattern for channel failures).
  final String code;

  const PushUpSignalFailure(this.kind, this.code);

  @override
  String toString() => 'PushUpSignalFailure($kind, $code)';
}

abstract class PushUpSignalSource {
  /// The frame stream. Live only between [start] and [dispose].
  Stream<PushUpFrame> get frames;

  /// Starts the source. Throws [PushUpSignalFailure] when the
  /// camera cannot start (denied, absent, or failed).
  Future<void> start();

  /// The live preview to embed on the setup screen (a
  /// placeholder until the source is running).
  Widget buildPreview(BuildContext context);

  Future<void> dispose();
}
