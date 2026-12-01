import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../../services/power.dart';
import '../../services/spectrum.dart';
import '../../services/video_backend.dart';
import 'cover_art.dart';

/// The player's big cover, alive (Ajustes › «Portadas vivas»): it floats
/// and leans slowly, a light crosses it and it beats with the bass of the
/// song. A video shows its best 8 seconds in a loop, without sound, instead
/// of the still picture. Everything stops while the music is paused.
class LivingCover extends StatefulWidget {
  const LivingCover({
    super.key,
    required this.song,
    required this.size,
    this.radius = 28,
  });

  final Song song;
  final double size;
  final double radius;

  @override
  State<LivingCover> createState() => _LivingCoverState();
}

class _LivingCoverState extends State<LivingCover> {
  late final FramePacer _pacer = FramePacer(_tick);
  final Float32List _bands = Float32List(24);
  final _motion = ValueNotifier<int>(0);
  StreamSubscription<bool>? _playing;

  /// Seconds of movement (only advances while it plays).
  double _t = 0;

  /// The bass, smoothed: 0 silent, 1 a full kick.
  double _beat = 0;

  @override
  void initState() {
    super.initState();
    _playing = player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen(_onPlaying);
    _pacer.start();
    _openLoop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pacer.enabled = TickerMode.valuesOf(context).enabled;
  }

  @override
  void didUpdateWidget(LivingCover old) {
    super.didUpdateWidget(old);
    if (old.song.id != widget.song.id) {
      _closeLoop();
      _openLoop();
    }
  }

  @override
  void dispose() {
    _playing?.cancel();
    _pacer.dispose();
    _motion.dispose();
    _closeLoop();
    super.dispose();
  }

  void _onPlaying(bool playing) {
    _pacer.start();
    final v = _video;
    if (v == null) return;
    playing ? v.play() : v.pause();
  }

  bool _tick(double dt) {
    final playing = player.playing;
    if (playing) _t += dt;
    player.currentBands(_bands);
    // Kick and bass live in the first bands.
    final bass = (_bands[0] + _bands[1] + _bands[2]) / 3;
    final target = playing ? pow(bass.clamp(0.0, 1.0), 1.6).toDouble() : 0.0;
    final k = target > _beat ? 1 - exp(-dt * 30) : 1 - exp(-dt * 6);
    _beat += (target - _beat) * k;
    _motion.value++;
    return playing || _beat > 0.004;
  }

  // ------------------------------------------------------------ video loop

  VideoBackend? _video;
  StreamSubscription<Duration>? _videoPos;

  /// Opened: its picture can be put on screen (on Android there is none
  /// before, and asking for it broke the whole cover).
  bool _videoReady = false;
  bool _videoShown = false;
  Duration _loopStart = Duration.zero;
  static const _loopLength = Duration(seconds: 8);

  /// Not on the light mode: a second decoder is not worth it there. Not on
  /// the phone for now (1.22.2): a second video decoder next to the music
  /// was never tried on a real phone, and Sonda must not close.
  bool get _wantsLoop =>
      widget.song.isVideo && !Power.instance.lite && !Platform.isAndroid;

  Future<void> _openLoop() async {
    if (!_wantsLoop) return;
    final song = widget.song;
    final b = VideoBackend.create();
    _video = b;
    // The best moment: where the song "explodes" (chorus or drop), or a
    // third of the way in when that cannot be told.
    final spectrumFile = library.spectrumPath(song);
    final drop = spectrumFile == null
        ? null
        : (await SpectrumData.load(spectrumFile))?.findDrop();
    if (!mounted || _video != b) {
      b.dispose();
      return;
    }
    final total = song.duration;
    var start = drop != null
        ? drop - const Duration(milliseconds: 600)
        : total * 0.33;
    if (total > _loopLength && start + _loopLength > total) {
      start = total - _loopLength;
    }
    if (start < Duration.zero) start = Duration.zero;
    _loopStart = start;
    try {
      await b.open(
        library.musicPath(song),
        startAt: start,
        volume: 0,
        play: player.playing,
        silent: true,
      );
      if (!mounted || _video != b) {
        b.dispose();
        return;
      }
      setState(() => _videoReady = true);
      _videoPos = b.positionStream.listen((pos) {
        if (_video != b) return;
        // Shown once the picture really moves (no black first frame).
        if (!_videoShown && pos > _loopStart) {
          setState(() => _videoShown = true);
        }
        if (pos >= _loopStart + _loopLength ||
            (b.duration > Duration.zero &&
                pos >= b.duration - const Duration(milliseconds: 300))) {
          b.seek(_loopStart);
        }
      });
      b.onCompleted = () {
        if (_video == b) b.seek(_loopStart).then((_) => b.play());
      };
    } catch (_) {
      if (_video == b) _video = null;
      b.dispose();
    }
  }

  void _closeLoop() {
    _videoPos?.cancel();
    _videoPos = null;
    _video?.dispose();
    _video = null;
    _videoReady = false;
    _videoShown = false;
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(widget.radius);
    final video = _video;
    final picture = RepaintBoundary(
      child: ClipRRect(
        borderRadius: r,
        child: SizedBox.square(
          dimension: widget.size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CoverArt(song: widget.song, size: widget.size, radius: 0),
              if (video != null && _videoReady)
                AnimatedOpacity(
                  opacity: _videoShown ? 1 : 0,
                  duration: const Duration(milliseconds: 500),
                  child: video.buildView(fit: BoxFit.cover),
                ),
            ],
          ),
        ),
      ),
    );
    return ValueListenableBuilder<int>(
      valueListenable: _motion,
      builder: (context, _, child) {
        final t = _t;
        final tiltX = sin(t * 0.52) * 0.055;
        final tiltY = sin(t * 0.37 + 1.3) * 0.075;
        final m = Matrix4.identity()
          ..setEntry(3, 2, 0.0011)
          ..rotateX(tiltX)
          ..rotateY(tiltY)
          ..scaleByDouble(1 + _beat * 0.035, 1 + _beat * 0.035, 1, 1);
        // The light moves the other way to the lean, as on a real print.
        final light = Alignment(-tiltY * 9, -tiltX * 9);
        return Transform(
          alignment: Alignment.center,
          transform: m,
          child: Stack(
            children: [
              child!,
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: r,
                      gradient: RadialGradient(
                        center: light,
                        radius: 1.1,
                        colors: [
                          Colors.white.withValues(alpha: 0.05 + _beat * 0.16),
                          Colors.white.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      child: picture,
    );
  }
}
