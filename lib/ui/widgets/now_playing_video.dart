import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../../services/video_backend.dart';
import '../video_screen.dart';

/// Muted preview of the video that is playing, kept in sync with the audio
/// engine. Fades out on its left/top/bottom edges so it blends into the page.
/// Tap it to open the full-screen player.
class NowPlayingVideo extends StatefulWidget {
  const NowPlayingVideo({
    super.key,
    required this.song,
    this.decorative = false,
  });
  final Song song;

  /// Background use: no soft edges, no tap, just the picture (cover-fit).
  final bool decorative;

  @override
  State<NowPlayingVideo> createState() => _NowPlayingVideoState();
}

class _NowPlayingVideoState extends State<NowPlayingVideo> {
  VideoBackend? _backend;
  Timer? _sync;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void didUpdateWidget(NowPlayingVideo old) {
    super.didUpdateWidget(old);
    if (old.song.id != widget.song.id) {
      _close();
      _open();
    }
  }

  Future<void> _open() async {
    final b = VideoBackend.create();
    _backend = b;
    try {
      await b.open(
        library.musicPath(widget.song),
        startAt: player.position,
        volume: 0,
        play: player.playing,
        silent: true,
      );
      if (!mounted || _backend != b) {
        b.dispose();
        return;
      }
      setState(() => _ready = true);
      _sync = Timer.periodic(
        const Duration(milliseconds: 700),
        (_) => _keepInSync(b),
      );
    } catch (_) {
      if (_backend == b) _backend = null;
      b.dispose();
    }
  }

  /// Follows play/pause and corrects drift against the audio position.
  void _keepInSync(VideoBackend b) {
    if (player.currentSong.value?.id != widget.song.id) return;
    final audioPos = player.position;
    if (player.playing && !b.playing) {
      b.seek(audioPos);
      b.play();
      return;
    }
    if (!player.playing && b.playing) {
      b.pause();
      return;
    }
    if (player.playing) {
      final drift = (b.position - audioPos).inMilliseconds.abs();
      if (drift > 350) b.seek(audioPos);
    }
  }

  void _close() {
    _sync?.cancel();
    _sync = null;
    _backend?.dispose();
    _backend = null;
    _ready = false;
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final b = _backend;
    if (b == null || !_ready) return const SizedBox.shrink();
    if (widget.decorative) return b.buildView(fit: BoxFit.cover);
    return GestureDetector(
      onTap: () => openVideo(context, widget.song),
      child: ShaderMask(
        // Very subtle fade, only on the last few pixels of the left edge.
        shaderCallback: (r) => const LinearGradient(
          colors: [Color(0x66000000), Colors.black, Colors.black],
          stops: [0, 0.08, 1],
        ).createShader(r),
        blendMode: BlendMode.dstIn,
        child: ShaderMask(
          // Same for the top and bottom edges.
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x80000000),
              Colors.black,
              Colors.black,
              Color(0x80000000),
            ],
            stops: [0, 0.06, 0.94, 1],
          ).createShader(r),
          blendMode: BlendMode.dstIn,
          child: b.buildView(fit: BoxFit.cover),
        ),
      ),
    );
  }
}
