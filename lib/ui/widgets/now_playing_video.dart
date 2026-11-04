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
    this.lowRes = false,
  });
  final Song song;

  /// Drawn small (the blurred background), see [VideoBackend.open].
  final bool lowRes;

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
    if (old.song.id != widget.song.id || old.lowRes != widget.lowRes) {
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
        lowRes: widget.lowRes,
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

  /// When the last correction seek was made, and how far apart audio and
  /// video may drift before the next one.
  DateTime _lastSeek = DateTime.fromMillisecondsSinceEpoch(0);
  int _tolerance = _baseTolerance;
  static const _baseTolerance = 400; // ms
  bool _checking = false;

  /// Follows play/pause and speed, and corrects drift against the audio.
  ///
  /// A seek is not instant: the decoder goes back to the previous keyframe
  /// and decodes up to the target, and meanwhile the picture lags. Seeking
  /// again during that time (the old behaviour, every 0.7 s) made videos
  /// with keyframes far apart, or any video while the app was busy starting
  /// up, jump back and forth for ever: the "tirones". Now there is a pause
  /// after each correction, and if the video still lags the tolerance grows
  /// instead of seeking in a loop.
  Future<void> _keepInSync(VideoBackend b) async {
    if (_checking) return;
    _checking = true;
    try {
      await _syncOnce(b);
    } catch (_) {
      // The player went away meanwhile (song changed, screen closed).
    } finally {
      _checking = false;
    }
  }

  Future<void> _syncOnce(VideoBackend b) async {
    if (player.currentSong.value?.id != widget.song.id) return;
    if (b.speed != player.speed) b.setSpeed(player.speed);
    if (player.playing && !b.playing) {
      _seek(b, player.position);
      b.play();
      return;
    }
    if (!player.playing && b.playing) {
      b.pause();
      return;
    }
    if (!player.playing) return;
    final videoPos = await b.currentPosition();
    if (_backend != b) return;
    final drift = (videoPos - player.position).inMilliseconds.abs();
    if (drift <= _tolerance) {
      // In step again: back to the normal tolerance.
      if (drift < _baseTolerance) _tolerance = _baseTolerance;
      return;
    }
    final since = DateTime.now().difference(_lastSeek);
    if (since < const Duration(milliseconds: 2500)) return; // still settling
    if (since < const Duration(seconds: 8)) {
      // The previous correction did not hold: allow more drift next time.
      _tolerance = (_tolerance * 2).clamp(_baseTolerance, 3000);
    }
    _seek(b, player.position);
  }

  void _seek(VideoBackend b, Duration to) {
    _lastSeek = DateTime.now();
    b.seek(to);
  }

  void _close() {
    _sync?.cancel();
    _sync = null;
    _backend?.dispose();
    _backend = null;
    _ready = false;
    _tolerance = _baseTolerance;
    _lastSeek = DateTime.fromMillisecondsSinceEpoch(0);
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
