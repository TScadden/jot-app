import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'wrapped_models.dart';
import 'wrapped_share.dart';
import 'wrapped_video_store.dart';

/// Full-screen player for a Wrapped video: plays a locally persisted
/// copy ([VideoPlayerController.file]) when available, or streams
/// from [VideoPlayerController.networkUrl] as a fallback when local
/// persistence was unavailable.
class WrappedVideoPlayerScreen extends StatefulWidget {
  final WrappedVideoPlaybackSource source;
  final int year;

  const WrappedVideoPlayerScreen({
    super.key,
    required this.source,
    required this.year,
  });

  @override
  State<WrappedVideoPlayerScreen> createState() =>
      _WrappedVideoPlayerScreenState();
}

class _WrappedVideoPlayerScreenState extends State<WrappedVideoPlayerScreen> {
  VideoPlayerController? _controller;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_initPlayer());
  }

  Future<void> _initPlayer() async {
    try {
      final controller = widget.source.isLocal
          ? VideoPlayerController.file(widget.source.file!)
          : VideoPlayerController.networkUrl(Uri.parse(widget.source.url!));
      _controller = controller;
      await controller.initialize();
      await controller.setLooping(true);
      await controller.play();
      if (mounted) {
        setState(() => _loading = false);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = "Couldn't play your Wrapped video.";
        });
      }
    }
  }

  @override
  void dispose() {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      unawaited(controller.dispose());
    }
    super.dispose();
  }

  void _togglePlayPause() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isPlaying) {
      unawaited(controller.pause());
    } else {
      unawaited(controller.play());
    }
    setState(() {});
  }

  Future<void> _shareLocal() async {
    final file = widget.source.file;
    if (file == null) return;
    try {
      await WrappedShareService.shareFile(file);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final topPad = MediaQuery.paddingOf(context).top;
    return Scaffold(
      key: const ValueKey('wrappedVideoPlayerScreen'),
      backgroundColor: kWrappedNavy,
      body: Stack(
        children: [
          Center(
            child: _loading
                ? const CircularProgressIndicator(color: Colors.white)
                : _error != null
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          _error!,
                          key: const ValueKey('wrappedVideoPlayerError'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                          ),
                        ),
                      )
                    : GestureDetector(
                        onTap: _togglePlayPause,
                        child: AspectRatio(
                          aspectRatio: controller!.value.aspectRatio > 0
                              ? controller.value.aspectRatio
                              : 9 / 16,
                          child: VideoPlayer(controller),
                        ),
                      ),
          ),
          Positioned(
            top: topPad + 16,
            left: 8,
            child: IconButton(
              key: const ValueKey('wrappedVideoPlayerCloseButton'),
              tooltip: 'Close',
              icon: const Icon(Icons.close, size: 24, color: Colors.white),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
          if (widget.source.isLocal)
            Positioned(
              top: topPad + 16,
              right: 16,
              child: IconButton(
                key: const ValueKey('wrappedVideoPlayerShareButton'),
                tooltip: 'Share',
                icon:
                    const Icon(Icons.ios_share, size: 22, color: Colors.white),
                onPressed: () => unawaited(_shareLocal()),
              ),
            ),
        ],
      ),
    );
  }
}
