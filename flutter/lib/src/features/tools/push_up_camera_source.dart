import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import 'package:tabs_lab/src/features/tools/push_up_signal_source.dart';

/// Push-Up View — the production signal source (ACCEPTANCE D1):
/// the front camera + on-device ML Kit face detection, fast
/// mode, landmarks / contours / classification OFF. Only the
/// face bounding box is consumed; each frame is reduced to one
/// scale number and dropped — no image is stored, written, or
/// transmitted.
///
/// Detection is throttled to ~11 fps and never overlaps itself
/// (frames are dropped while one is in flight) to bound heat
/// and battery, per D1's frame budget.
class CameraPushUpSignalSource implements PushUpSignalSource {
  static const _frameIntervalMs = 90;

  final _frames = StreamController<PushUpFrame>.broadcast();
  CameraController? _controller;
  FaceDetector? _detector;
  bool _busy = false;
  bool _disposed = false;
  int _lastFrameMs = 0;

  @override
  Stream<PushUpFrame> get frames => _frames.stream;

  @override
  Future<void> start() async {
    List<CameraDescription> cameras;
    try {
      cameras = await availableCameras();
    } catch (e) {
      throw PushUpSignalFailure(
        PushUpSignalFailureKind.failed,
        'CAMERAS_UNAVAILABLE',
      );
    }
    if (_disposed) return;
    CameraDescription? front;
    for (final c in cameras) {
      if (c.lensDirection == CameraLensDirection.front) {
        front = c;
        break;
      }
    }
    if (front == null) {
      throw const PushUpSignalFailure(
        PushUpSignalFailureKind.noFrontCamera,
        'NO_FRONT_CAMERA',
      );
    }

    _detector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: false,
        enableLandmarks: false,
        enableContours: false,
        enableTracking: false,
        minFaceSize: 0.15,
        performanceMode: FaceDetectorMode.fast,
      ),
    );

    final controller = CameraController(
      front,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );
    _controller = controller;
    try {
      await controller.initialize();
    } on CameraException catch (e) {
      if (e.code == 'CameraAccessDenied' ||
          e.code == 'CameraAccessDeniedWithoutPrompt' ||
          e.code == 'CameraAccessRestricted') {
        throw PushUpSignalFailure(
          PushUpSignalFailureKind.permissionDenied,
          e.code,
        );
      }
      throw PushUpSignalFailure(PushUpSignalFailureKind.failed, e.code);
    } catch (_) {
      throw const PushUpSignalFailure(
        PushUpSignalFailureKind.failed,
        'CAMERA_START_FAILED',
      );
    }

    if (_disposed) {
      await controller.dispose();
      return;
    }
    await controller.startImageStream(_onImage);
  }

  void _onImage(CameraImage image) {
    if (_disposed || _busy) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastFrameMs < _frameIntervalMs) return;
    _lastFrameMs = now;
    _busy = true;
    unawaited(_process(image, now));
  }

  Future<void> _process(CameraImage image, int timestampMs) async {
    try {
      final detector = _detector;
      final controller = _controller;
      if (detector == null || controller == null || _disposed) return;
      final input = _toInputImage(image, controller.description);
      if (input == null) {
        if (!_frames.isClosed && !_disposed) _frames.add(PushUpFrame(null, timestampMs));
        return;
      }
      final faces = await detector.processImage(input);
      if (_disposed) return;
      double? scale;
      if (faces.isNotEmpty) {
        // The largest face is the user's (the phone is under
        // their face); any other face in frame is farther away.
        var widest = faces.first;
        for (final f in faces) {
          if (f.boundingBox.width > widest.boundingBox.width) {
            widest = f;
          }
        }
        final uprightWidth = _uprightWidth(
          image,
          controller.description.sensorOrientation,
        );
        if (uprightWidth > 0) {
          scale = widest.boundingBox.width / uprightWidth;
        }
      }
      if (!_frames.isClosed) {
        _frames.add(PushUpFrame(scale, timestampMs));
      }
    } catch (_) {
      // Invalid frames are not measurements; a sustained failure
      // drives the same face-lost pause instead of silently freezing.
      if (!_frames.isClosed && !_disposed) _frames.add(PushUpFrame(null, timestampMs));
    } finally {
      _busy = false;
    }
  }

  /// The width of the image as the detector sees it (after the
  /// rotation in the metadata is applied): quarter turns swap
  /// the axes. The scale ratio only needs to be consistent
  /// across the session — calibration is relative (D1).
  double _uprightWidth(CameraImage image, int sensorOrientation) {
    final quarterTurn =
        sensorOrientation == 90 || sensorOrientation == 270;
    return (quarterTurn ? image.height : image.width).toDouble();
  }

  InputImage? _toInputImage(CameraImage image, CameraDescription camera) {
    final rotation =
        InputImageRotationValue.fromRawValue(camera.sensorOrientation) ??
        InputImageRotation.rotation0deg;
    final format = InputImageFormatValue.fromRawValue(image.format.raw);
    if (format == null) return null;

    if (Platform.isAndroid && format == InputImageFormat.yuv_420_888) {
      final nv21 = _yuv420ToNv21(image);
      if (nv21 == null) return null;
      return InputImage.fromBytes(
        bytes: nv21,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: image.width,
        ),
      );
    }

    // NV21 (Android, single plane) and BGRA (iOS) pass through.
    if (image.planes.isEmpty) return null;
    final plane = image.planes.first;
    return InputImage.fromBytes(
      bytes: plane.bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: plane.bytesPerRow,
      ),
    );
  }

  /// Converts a YUV_420_888 camera frame to NV21 (the format
  /// ML Kit accepts on Android), honouring each plane's row
  /// and pixel strides. Returns null on an unexpected shape.
  Uint8List? _yuv420ToNv21(CameraImage image) {
    if (image.planes.length < 3) return null;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];
    final width = image.width;
    final height = image.height;
    final ySize = width * height;
    final out = Uint8List(ySize + ySize ~/ 2);

    // Y plane.
    if (yPlane.bytesPerRow == width) {
      out.setRange(0, ySize, yPlane.bytes);
    } else {
      for (var row = 0; row < height; row++) {
        final start = row * yPlane.bytesPerRow;
        out.setRange(
          row * width,
          row * width + width,
          yPlane.bytes.sublist(start, start + width),
        );
      }
    }

    // Interleaved VU at quarter resolution.
    final chromaHeight = height ~/ 2;
    final chromaWidth = width ~/ 2;
    var offset = ySize;
    for (var row = 0; row < chromaHeight; row++) {
      for (var col = 0; col < chromaWidth; col++) {
        final uIndex =
            row * uPlane.bytesPerRow + col * uPlane.bytesPerPixel!;
        final vIndex =
            row * vPlane.bytesPerRow + col * vPlane.bytesPerPixel!;
        if (uIndex >= uPlane.bytes.length ||
            vIndex >= vPlane.bytes.length) {
          return null;
        }
        out[offset++] = vPlane.bytes[vIndex];
        out[offset++] = uPlane.bytes[uIndex];
      }
    }
    return out;
  }

  @override
  Widget buildPreview(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const SizedBox.shrink();
    }
    return CameraPreview(controller);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final controller = _controller;
    _controller = null;
    try {
      if (controller != null && controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {
      // Disposal is best-effort; the controller goes away next.
    }
    try {
      await controller?.dispose();
    } catch (_) {}
    try {
      await _detector?.close();
    } catch (_) {}
    _detector = null;
    await _frames.close();
  }
}
