import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:video_player/video_player.dart';

import 'mpv_tuning.dart';

/// Small abstraction over the two video engines the app ships:
///  - Android/iOS: `video_player` (ExoPlayer), light and battery friendly.
///  - Windows/Linux: media_kit (libmpv), already present for audio.
abstract class VideoBackend {
  static VideoBackend create() {
    final b = Platform.isAndroid || Platform.isIOS
        ? _ExoBackend()
        : _MpvBackend();
    alive.add(b);
    return b;
  }

  /// The engines open right now (the automatic tester reads what each one
  /// is doing with [debugState]).
  static final alive = <VideoBackend>{};

  /// One line: size, playing or not, position and, on PC, the picture.
  String get debugState;

  VoidCallback? onCompleted;
  bool playingAtDispose = false;

  /// [silent] is for the muted previews (the background video): no sound
  /// at all and, above all, it never takes the audio focus from the music
  /// player. Otherwise Android pauses the song as soon as the preview starts.
  /// [exact] is for picking a frame: every frame decoded in full and seeks
  /// landing on the exact frame (PC only).
  /// [lowRes] is for the blurred background: the picture is drawn at a
  /// third of its size (PC only; on Android the phone's chip already
  /// scales it for free). Nobody sees the difference under the blur.
  Future<void> open(
    String path, {
    required Duration startAt,
    required double volume,
    bool play = true,
    bool silent = false,
    bool exact = false,
    bool lowRes = false,
  });
  Widget buildView({BoxFit fit = BoxFit.contain});
  Duration get position;
  Duration get duration;
  bool get playing;
  bool get completed;
  Stream<Duration> get positionStream;
  Stream<bool> get playingStream;
  Future<void> seek(Duration d);
  Future<void> play();
  Future<void> pause();
  Future<void> setVolume(double v);
  double get speed;
  Future<void> setSpeed(double v);

  /// The position read from the engine right now. [position] can be up to
  /// half a second old on Android (video_player only refreshes it twice a
  /// second), too coarse to keep the picture in step with the music.
  Future<Duration> currentPosition() async => position;
  void dispose();

  Future<void> togglePlay() => playing ? pause() : play();

  Future<void> seekBy(Duration delta) {
    final target = position + delta;
    return seek(
      target < Duration.zero
          ? Duration.zero
          : (target > duration && duration > Duration.zero ? duration : target),
    );
  }
}

class _ExoBackend extends VideoBackend {
  VideoPlayerController? _c;
  final _pos = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  bool _done = false;

  @override
  Future<void> open(
    String path, {
    required Duration startAt,
    required double volume,
    bool play = true,
    bool silent = false,
    bool exact = false,
    bool lowRes = false,
  }) async {
    final c = VideoPlayerController.file(
      File(path),
      // Without "mix with others" ExoPlayer asks Android for the audio
      // focus when it plays, and the music player (which owns the focus)
      // pauses: the song would stop half a second after starting. The
      // option is shared by every player, so it is always set explicitly.
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: silent),
    );
    _c = c;
    try {
      await c.initialize();
    } catch (_) {
      // Give the decoder back right away instead of leaving it open.
      _c = null;
      unawaited(c.dispose());
      rethrow;
    }
    await c.setVolume(silent ? 0 : volume.clamp(0.0, 1.0));
    if (startAt > Duration.zero) await c.seekTo(startAt);
    c.addListener(_onTick);
    if (play) await c.play();
  }

  void _onTick() {
    final c = _c;
    if (c == null) return;
    _pos.add(c.value.position);
    _playing.add(c.value.isPlaying);
    if (c.value.isCompleted && !_done) {
      _done = true;
      onCompleted?.call();
    }
  }

  @override
  Widget buildView({BoxFit fit = BoxFit.contain}) {
    final c = _c;
    // Nothing to show until the video is open.
    if (c == null || !c.value.isInitialized || c.value.size.isEmpty) {
      return const SizedBox.expand();
    }
    return SizedBox.expand(
      child: FittedBox(
        fit: fit,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: c.value.size.width,
          height: c.value.size.height,
          child: VideoPlayer(c),
        ),
      ),
    );
  }

  @override
  Duration get position => _c?.value.position ?? Duration.zero;
  @override
  Duration get duration => _c?.value.duration ?? Duration.zero;
  @override
  bool get playing => _c?.value.isPlaying ?? false;
  @override
  bool get completed => _done;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Future<void> seek(Duration d) => _c?.seekTo(d) ?? Future.value();
  @override
  Future<void> play() => _c?.play() ?? Future.value();
  @override
  Future<void> pause() => _c?.pause() ?? Future.value();
  @override
  Future<void> setVolume(double v) =>
      _c?.setVolume(v.clamp(0.0, 1.0)) ?? Future.value();
  @override
  Future<Duration> currentPosition() async =>
      await _c?.position ?? Duration.zero;
  @override
  double get speed => _c?.value.playbackSpeed ?? 1;
  @override
  Future<void> setSpeed(double v) => _c?.setPlaybackSpeed(v) ?? Future.value();

  @override
  String get debugState {
    final v = _c?.value;
    if (v == null) return 'exo cerrado';
    return 'exo ${v.size.width.round()}x${v.size.height.round()} '
        '${v.isPlaying ? 'sonando' : 'parado'} ${v.position.inMilliseconds} ms'
        '${v.hasError ? ' error ${v.errorDescription}' : ''}';
  }

  bool _disposed = false;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    VideoBackend.alive.remove(this);
    playingAtDispose = playing;
    _c?.removeListener(_onTick);
    _c?.dispose();
    _c = null;
    _pos.close();
    _playing.close();
  }
}

class _MpvBackend extends VideoBackend {
  late final mk.Player _p = mk.Player();
  // The graphics card draws the picture and decodes the video. On Linux
  // (since 1.19) only when the system has one: without a GPU driver the
  // OpenGL path hangs the window, so the picture is drawn by the processor.
  late final mkv.VideoController _vc = mkv.VideoController(
    _p,
    configuration: mkv.VideoControllerConfiguration(
      enableHardwareAcceleration: !Platform.isLinux || _linuxHasGpu,
    ),
  );

  static final bool _linuxHasGpu = Directory('/dev/dri').existsSync();
  bool _done = false;
  StreamSubscription<bool>? _sub;
  StreamSubscription<mk.VideoParams>? _sizeSub;

  /// Share of the video's size the picture is drawn at with `lowRes`.
  static const _lowResScale = 1 / 3;

  @override
  Future<void> open(
    String path, {
    required Duration startAt,
    required double volume,
    bool play = true,
    bool silent = false,
    bool exact = false,
    bool lowRes = false,
  }) async {
    // The controller must exist before open(): it enables video decoding.
    _vc;
    if (lowRes) {
      // media_kit sets the picture to the video's full size as soon as it
      // knows it; a moment later it is made smaller, keeping its shape.
      _sizeSub = _p.stream.videoParams.listen((v) {
        final w = v.dw ?? 0, h = v.dh ?? 0;
        if (w <= 0 || h <= 0) return;
        final sideways = v.rotate == 90 || v.rotate == 270;
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          if (_disposed) return;
          final sw = max(64, ((sideways ? h : w) * _lowResScale).round());
          final sh = max(36, ((sideways ? w : h) * _lowResScale).round());
          _vc.setSize(width: sw, height: sh).catchError((_) {});
        });
      });
    }
    await tuneMpv(_p, decorativeVideo: silent && !exact);
    final np = _p.platform;
    if (np is mk.NativePlayer) {
      // The preview needs no audio track: nothing to decode or output.
      if (silent) await np.setProperty('aid', 'no');
      if (exact) await np.setProperty('hr-seek', 'yes');
    }
    await _p.setVolume(silent ? 0 : (volume * 100).clamp(0, 100));
    _sub = _p.stream.completed.listen((c) {
      if (c && !_done) {
        _done = true;
        onCompleted?.call();
      }
    });
    await _p.open(mk.Media(path, start: startAt), play: play);
  }

  @override
  Widget buildView({BoxFit fit = BoxFit.contain}) => SizedBox.expand(
    child: mkv.Video(controller: _vc, controls: mkv.NoVideoControls, fit: fit),
  );

  @override
  Duration get position => _p.state.position;
  @override
  Duration get duration => _p.state.duration;
  @override
  bool get playing => _p.state.playing;
  @override
  bool get completed => _done;
  @override
  Stream<Duration> get positionStream => _p.stream.position;
  @override
  Stream<bool> get playingStream => _p.stream.playing;
  @override
  Future<void> seek(Duration d) => _p.seek(d);
  @override
  Future<void> play() => _p.play();
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> setVolume(double v) => _p.setVolume((v * 100).clamp(0, 100));
  @override
  double get speed => _p.state.rate;
  @override
  Future<void> setSpeed(double v) => _p.setRate(v);

  @override
  String get debugState =>
      'mpv ${_p.state.width}x${_p.state.height} '
      '${playing ? 'sonando' : 'parado'} ${position.inMilliseconds} ms, '
      'imagen ${_vc.id.value} ${_vc.rect.value?.size}';

  bool _disposed = false;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    VideoBackend.alive.remove(this);
    playingAtDispose = _p.state.playing;
    _sub?.cancel();
    _sizeSub?.cancel();
    _p.dispose();
  }
}
