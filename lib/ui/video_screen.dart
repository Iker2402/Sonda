import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/video_backend.dart';
import '../services/video_frames.dart';
import 'theme.dart';
import 'widgets/video_backdrop.dart';

/// Opens the full-screen video player for a song that is a video file.
///
/// While the video is on screen the normal audio player is paused; when the
/// screen closes, audio playback resumes from where the video stopped.
Future<void> openVideo(BuildContext context, Song song) async {
  if (!song.isVideo) return;
  await Navigator.of(context).push(
    MaterialPageRoute(
      settings: fullScreenRoute,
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
  late final VideoBackend _backend;
  bool _ready = false;
  bool _wasPlaying = false;
  bool _showControls = true;
  Timer? _hideTimer;
  String? _error;

  @override
  void initState() {
    super.initState();
    _backend = VideoBackend.create();
    _start();
  }

  Future<void> _start() async {
    final sameSong = player.currentSong.value?.id == widget.song.id;
    _wasPlaying = sameSong && player.playing;
    final startAt = sameSong ? player.position : Duration.zero;
    if (sameSong) await player.pause();
    // PC exclusive mode: the video needs the sound card the music holds.
    await player.releaseExclusiveDevice();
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
                _backend.buildView(),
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
  final VideoBackend backend;

  /// The frame on screen right now becomes the song's cover.
  Future<void> _frameAsCover(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final at = backend.position;
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Sacando el fotograma…'),
        duration: Duration(seconds: 2),
      ),
    );
    final frame = await VideoFrames.exactFrame(library.musicPath(song), at);
    final ok = frame != null && await library.coverFromFrame(song, frame);
    if (ok && player.currentSong.value?.id == song.id) player.refreshCurrent();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Portada cambiada (${formatDuration(at)})'
                : 'No se pudo sacar ese fotograma',
          ),
        ),
      );
  }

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
                IconButton(
                  color: Colors.white,
                  tooltip: 'Poner este fotograma de portada',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: () => _frameAsCover(context),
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
