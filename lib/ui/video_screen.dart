import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:video_player/video_player.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'theme.dart';

/// Opens the full-screen video player for a song that is a video file.
///
/// While the video is on screen the normal audio player is paused; when the
/// screen closes, audio playback resumes from where the video stopped.
Future<void> openVideo(BuildContext context, Song song) async {
  if (!song.isVideo) return;
  await Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => VideoScreen(song: song),
    ),
  );
}

class VideoScreen extends StatefulWidget {
  const VideoScreen({super.key, required this.song});
  final Song song;

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  late final _VideoBackend _backend;
  bool _ready = false;
  bool _wasPlaying = false;
  bool _showControls = true;
  Timer? _hideTimer;
  String? _error;

  @override
  void initState() {
    super.initState();
    _backend = Platform.isAndroid || Platform.isIOS
        ? _ExoBackend()
        : _MpvBackend();
    _start();
  }

  Future<void> _start() async {
    final sameSong = player.currentSong.value?.id == widget.song.id;
    _wasPlaying = sameSong && player.playing;
    final startAt = sameSong ? player.position : Duration.zero;
    if (sameSong) await player.pause();
    try {
      await _backend.open(
        library.musicPath(widget.song),
        startAt: startAt,
        volume: settings.masterVolume * widget.song.gain,
      );
      if (!mounted) return;
      setState(() => _ready = true);
      _backend.onCompleted = () {
        if (mounted) Navigator.of(context).maybePop();
      };
      _scheduleHide();
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo abrir el vídeo: $e');
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showControls = false);
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    final pos = _backend.position;
    final completed = _backend.completed;
    _backend.dispose();
    // Hand playback back to the audio engine.
    if (player.currentSong.value?.id == widget.song.id) {
      if (completed) {
        player.skipToNext();
      } else {
        player.seek(pos).then((_) {
          if (_wasPlaying || _backend.playingAtDispose) player.play();
        });
      }
    } else if (!completed && _backend.playingAtDispose) {
      player.playSongs([widget.song]).then((_) => player.seek(pos));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          if (e is! KeyDownEvent) return KeyEventResult.ignored;
          if (e.logicalKey == LogicalKeyboardKey.space) {
            _backend.togglePlay();
            return KeyEventResult.handled;
          }
          if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
            _backend.seekBy(const Duration(seconds: 5));
            return KeyEventResult.handled;
          }
          if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
            _backend.seekBy(const Duration(seconds: -5));
            return KeyEventResult.handled;
          }
          if (e.logicalKey == LogicalKeyboardKey.escape) {
            Navigator.of(context).maybePop();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onDoubleTapDown: (d) {
            final w = MediaQuery.sizeOf(context).width;
            _backend.seekBy(
              d.localPosition.dx > w / 2
                  ? const Duration(seconds: 10)
                  : const Duration(seconds: -10),
            );
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      _error!,
                      style: const TextStyle(color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              else if (!_ready)
                const Center(child: CircularProgressIndicator())
              else
                Center(child: _backend.buildView()),
              AnimatedOpacity(
                opacity: _showControls || !_ready ? 1 : 0,
                duration: const Duration(milliseconds: 250),
                child: IgnorePointer(
                  ignoring: !_showControls,
                  child: _Overlay(song: widget.song, backend: _backend),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Overlay extends StatelessWidget {
  const _Overlay({required this.song, required this.backend});
  final Song song;
  final _VideoBackend backend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black87, Colors.transparent],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Row(
              children: [
                IconButton(
                  color: Colors.white,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const Spacer(),
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [Colors.black87, Colors.transparent],
            ),
          ),
          child: SafeArea(
            top: false,
            child: StreamBuilder<Duration>(
              stream: backend.positionStream,
              builder: (context, snap) {
                final pos = snap.data ?? Duration.zero;
                final dur = backend.duration;
                final total = dur.inMilliseconds <= 0
                    ? 1.0
                    : dur.inMilliseconds.toDouble();
                return Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            formatDuration(pos),
                            style: const TextStyle(color: Colors.white),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: scheme.primary,
                                inactiveTrackColor: Colors.white24,
                                thumbColor: scheme.primary,
                              ),
                              child: Slider(
                                value: pos.inMilliseconds.toDouble().clamp(
                                  0.0,
                                  total,
                                ),
                                max: total,
                                onChanged: (v) => backend.seek(
                                  Duration(milliseconds: v.round()),
                                ),
                              ),
                            ),
                          ),
                          Text(
                            formatDuration(dur),
                            style: const TextStyle(color: Colors.white),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            color: Colors.white,
                            iconSize: 32,
                            icon: const Icon(Icons.replay_10_rounded),
                            onPressed: () =>
                                backend.seekBy(const Duration(seconds: -10)),
                          ),
                          const SizedBox(width: 12),
                          StreamBuilder<bool>(
                            stream: backend.playingStream,
                            initialData: true,
                            builder: (context, s) => IconButton.filled(
                              iconSize: 40,
                              icon: Icon(
                                (s.data ?? false)
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                              ),
                              onPressed: backend.togglePlay,
                            ),
                          ),
                          const SizedBox(width: 12),
                          IconButton(
                            color: Colors.white,
                            iconSize: 32,
                            icon: const Icon(Icons.forward_10_rounded),
                            onPressed: () =>
                                backend.seekBy(const Duration(seconds: 10)),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

// ----------------------------------------------------------------- backends

/// Minimal abstraction so Android can use the light ExoPlayer-based
/// `video_player` while Windows/Linux use media_kit (libmpv), which the app
/// already ships for audio.
abstract class _VideoBackend {
  VoidCallback? onCompleted;
  bool playingAtDispose = false;

  Future<void> open(
    String path, {
    required Duration startAt,
    required double volume,
  });
  Widget buildView();
  Duration get position;
  Duration get duration;
  bool get completed;
  Stream<Duration> get positionStream;
  Stream<bool> get playingStream;
  Future<void> seek(Duration d);
  Future<void> togglePlay();
  void dispose();

  Future<void> seekBy(Duration delta) {
    final target = position + delta;
    return seek(
      target < Duration.zero
          ? Duration.zero
          : (target > duration && duration > Duration.zero ? duration : target),
    );
  }
}

class _ExoBackend extends _VideoBackend {
  VideoPlayerController? _c;
  final _pos = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  bool _done = false;

  @override
  Future<void> open(
    String path, {
    required Duration startAt,
    required double volume,
  }) async {
    final c = VideoPlayerController.file(File(path));
    _c = c;
    await c.initialize();
    await c.setVolume(volume.clamp(0.0, 1.0));
    if (startAt > Duration.zero) await c.seekTo(startAt);
    c.addListener(_onTick);
    await c.play();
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
  Widget buildView() {
    final c = _c!;
    return AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c));
  }

  @override
  Duration get position => _c?.value.position ?? Duration.zero;
  @override
  Duration get duration => _c?.value.duration ?? Duration.zero;
  @override
  bool get completed => _done;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Future<void> seek(Duration d) => _c?.seekTo(d) ?? Future.value();
  @override
  Future<void> togglePlay() async {
    final c = _c;
    if (c == null) return;
    if (c.value.isPlaying) {
      await c.pause();
    } else {
      await c.play();
    }
  }

  @override
  void dispose() {
    playingAtDispose = _c?.value.isPlaying ?? false;
    _c?.removeListener(_onTick);
    _c?.dispose();
    _pos.close();
    _playing.close();
  }
}

class _MpvBackend extends _VideoBackend {
  late final mk.Player _p = mk.Player();
  // Linux is only used for development, often without a GPU.
  late final mkv.VideoController _vc = mkv.VideoController(
    _p,
    configuration: mkv.VideoControllerConfiguration(
      enableHardwareAcceleration: !Platform.isLinux,
    ),
  );
  bool _done = false;
  StreamSubscription<bool>? _sub;

  @override
  Future<void> open(
    String path, {
    required Duration startAt,
    required double volume,
  }) async {
    await _p.setVolume((volume * 100).clamp(0, 100));
    _sub = _p.stream.completed.listen((c) {
      if (c && !_done) {
        _done = true;
        onCompleted?.call();
      }
    });
    await _p.open(mk.Media(path, start: startAt), play: true);
  }

  @override
  Widget buildView() =>
      mkv.Video(controller: _vc, controls: mkv.NoVideoControls);

  @override
  Duration get position => _p.state.position;
  @override
  Duration get duration => _p.state.duration;
  @override
  bool get completed => _done;
  @override
  Stream<Duration> get positionStream => _p.stream.position;
  @override
  Stream<bool> get playingStream => _p.stream.playing;
  @override
  Future<void> seek(Duration d) => _p.seek(d);
  @override
  Future<void> togglePlay() => _p.playOrPause();

  @override
  void dispose() {
    playingAtDispose = _p.state.playing;
    _sub?.cancel();
    _p.dispose();
  }
}
