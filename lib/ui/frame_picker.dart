import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/video_backend.dart';
import '../services/video_frames.dart';
import 'theme.dart';

/// Pick the exact frame of a video to use as its cover.
///
/// On the PC it is the video itself, paused: the slider, steps of a second
/// or of one frame, and play/pause move it, and the frame seen is the one
/// used (decoded again from the file, exactly). On Android, frames are
/// grabbed one by one with MediaMetadataRetriever.
class FramePickerScreen extends StatefulWidget {
  const FramePickerScreen({super.key, required this.song});
  final Song song;

  @override
  State<FramePickerScreen> createState() => _FramePickerScreenState();
}

class _FramePickerScreenState extends State<FramePickerScreen> {
  static final bool _live = !Platform.isAndroid && !Platform.isIOS;

  late final String _path = library.musicPath(widget.song);

  // PC: the video, paused.
  VideoBackend? _video;
  bool _videoReady = false;
  bool _playing = false;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _playSub;
  bool _seeking = false;
  Duration? _pendingSeek;

  // Android: one frame at a time.
  FrameGrabber? _grabber;
  Duration? _shownAt;
  Uint8List? _frame;
  bool _loading = false;

  late Duration _target;
  bool _saving = false;
  String? _error;

  /// Roughly one frame of a 25-30 fps video.
  static const _oneFrame = Duration(milliseconds: 40);

  Duration get _duration => widget.song.duration;

  @override
  void initState() {
    super.initState();
    // Start where the song is playing now, if it is this one.
    final playingThis = player.currentSong.value?.id == widget.song.id;
    _target = playingThis
        ? player.position
        : Duration(milliseconds: (_duration.inMilliseconds * 0.3).round());
    if (_live) {
      _openVideo();
    } else {
      _grabber = FrameGrabber(_path);
      _fetch();
    }
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _playSub?.cancel();
    _video?.dispose();
    _grabber?.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------ PC

  Future<void> _openVideo() async {
    final v = VideoBackend.create();
    _video = v;
    try {
      await v.open(
        _path,
        startAt: _target,
        volume: 0,
        play: false,
        silent: true,
        exact: true,
      );
      if (!mounted) return;
      _posSub = v.positionStream.listen((d) {
        // While it plays, the slider follows the video.
        if (mounted && _playing && !_seeking) setState(() => _target = d);
      });
      _playSub = v.playingStream.listen((p) {
        if (mounted && p != _playing) setState(() => _playing = p);
      });
      setState(() => _videoReady = true);
    } catch (e) {
      debugPrint('frame picker video: $e');
      if (mounted) setState(() => _error = 'No se pudo abrir el vídeo');
    }
  }

  /// Seeks the paused video. While a seek is running, newer targets wait
  /// and only the last one is sent.
  Future<void> _seekVideo(Duration t) async {
    final v = _video;
    if (v == null || !_videoReady) return;
    _pendingSeek = t;
    if (_seeking) return;
    _seeking = true;
    try {
      while (mounted && _pendingSeek != null) {
        final next = _pendingSeek!;
        _pendingSeek = null;
        await v.seek(next);
      }
    } catch (e) {
      debugPrint('frame picker seek: $e');
    } finally {
      _seeking = false;
    }
  }

  Future<void> _togglePlay() async {
    final v = _video;
    if (v == null || !_videoReady) return;
    if (v.playing) {
      await v.pause();
      // The frame it stopped on is the one chosen.
      if (mounted) setState(() => _target = v.position);
    } else {
      if (_target >= _duration - const Duration(milliseconds: 200)) {
        await v.seek(Duration.zero);
      }
      await v.play();
    }
  }

  // ------------------------------------------------------------- Android

  /// Grabs the frame at [_target]. While one is being decoded, newer
  /// targets wait and only the last one is fetched.
  Future<void> _fetch() async {
    final g = _grabber;
    if (g == null || _loading) return;
    setState(() => _loading = true);
    while (mounted && _shownAt != _target) {
      final t = _target;
      final f = await g.at(t);
      if (!mounted) return;
      setState(() {
        if (f != null) _frame = f;
        _shownAt = t;
      });
    }
    if (mounted) setState(() => _loading = false);
  }

  // -------------------------------------------------------------- common

  void _moveTo(Duration t) {
    final max = _duration;
    _target = t < Duration.zero ? Duration.zero : (t > max ? max : t);
    setState(() {});
    if (_live) {
      final v = _video;
      if (v != null && v.playing) v.pause();
      _seekVideo(_target);
    } else {
      _fetch();
    }
  }

  bool get _canUse => _live ? _videoReady : _frame != null;

  Future<void> _use() async {
    setState(() => _saving = true);
    Uint8List? f;
    if (_live) {
      final v = _video!;
      if (v.playing) {
        await v.pause();
        _target = v.position;
      }
      // Paused, the video shows exactly the frame at the slider (exact
      // seeks).
      f = await VideoFrames.exactFrame(_path, _target);
    } else {
      f = _frame;
    }
    final ok = f != null && await library.coverFromFrame(widget.song, f);
    if (ok && player.currentSong.value?.id == widget.song.id) {
      player.refreshCurrent();
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No se pudo usar ese fotograma')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = _duration.inMilliseconds <= 0
        ? 1.0
        : _duration.inMilliseconds.toDouble();
    // The whole picker fits on the screen: the picture takes what the
    // controls leave.
    final screen = MediaQuery.sizeOf(context);
    final maxH = math.max(180.0, screen.height - 330);
    return Scaffold(
      appBar: AppBar(title: const Text('Elegir fotograma')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: maxH,
                  maxWidth: maxH * 16 / 9,
                ),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: ColoredBox(color: Colors.black, child: _picture()),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 48,
                          child: Text(
                            formatDuration(_target),
                            style: const TextStyle(
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _target.inMilliseconds.toDouble().clamp(
                              0,
                              total,
                            ),
                            max: total,
                            onChanged: (v) =>
                                _moveTo(Duration(milliseconds: v.round())),
                          ),
                        ),
                        Text(formatDuration(_duration)),
                      ],
                    ),
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      children: [
                        IconButton(
                          tooltip: '1 segundo antes',
                          icon: const Icon(Icons.fast_rewind_rounded),
                          onPressed: () =>
                              _moveTo(_target - const Duration(seconds: 1)),
                        ),
                        IconButton(
                          tooltip: 'Fotograma anterior',
                          icon: const Icon(Icons.chevron_left_rounded),
                          onPressed: () => _moveTo(_target - _oneFrame),
                        ),
                        if (_live)
                          IconButton.filledTonal(
                            tooltip: _playing ? 'Pausar' : 'Reproducir',
                            icon: Icon(
                              _playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                            onPressed: _videoReady ? _togglePlay : null,
                          ),
                        IconButton(
                          tooltip: 'Fotograma siguiente',
                          icon: const Icon(Icons.chevron_right_rounded),
                          onPressed: () => _moveTo(_target + _oneFrame),
                        ),
                        IconButton(
                          tooltip: '1 segundo después',
                          icon: const Icon(Icons.fast_forward_rounded),
                          onPressed: () =>
                              _moveTo(_target + const Duration(seconds: 1)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _live
                          ? 'Mueve el vídeo o dale a reproducir y páralo '
                                'donde quieras: el fotograma que ves es la '
                                'portada. Se recorta en cuadrado sola, sin '
                                'bandas negras.'
                          : 'Se recorta en cuadrado sola, sin bandas negras '
                                'y centrada en lo importante.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: !_canUse || _saving ? null : _use,
                        icon: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                ),
                              )
                            : const Icon(Icons.check_rounded),
                        label: const Text('Usar como portada'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _picture() {
    if (_error != null) {
      return Center(
        child: Text(_error!, style: const TextStyle(color: Colors.white70)),
      );
    }
    if (_live) {
      final v = _video;
      if (v == null || !_videoReady) {
        return const Center(
          child: CircularProgressIndicator(color: Colors.white70),
        );
      }
      return v.buildView();
    }
    final f = _frame;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (f != null)
          Image.memory(f, fit: BoxFit.contain, gaplessPlayback: true),
        if (_loading)
          const Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: EdgeInsets.all(10),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white70,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
