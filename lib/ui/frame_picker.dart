import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/video_frames.dart';
import 'theme.dart';

/// Pick the exact frame of a video to use as its cover: a slider over the
/// whole video, steps of a second or a single frame, and a preview of the
/// square that will be cut from it.
class FramePickerScreen extends StatefulWidget {
  const FramePickerScreen({super.key, required this.song});
  final Song song;

  @override
  State<FramePickerScreen> createState() => _FramePickerScreenState();
}

class _FramePickerScreenState extends State<FramePickerScreen> {
  late final FrameGrabber _grabber = FrameGrabber(
    library.musicPath(widget.song),
  );
  late Duration _target;
  Duration? _shownAt;
  Uint8List? _frame;
  bool _loading = false;
  bool _saving = false;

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
    _fetch();
  }

  @override
  void dispose() {
    _grabber.dispose();
    super.dispose();
  }

  /// Grabs the frame at [_target]. While one is being decoded, newer
  /// targets wait and only the last one is fetched.
  Future<void> _fetch() async {
    if (_loading) return;
    setState(() => _loading = true);
    while (mounted && _shownAt != _target) {
      final t = _target;
      final f = await _grabber.at(t);
      if (!mounted) return;
      setState(() {
        if (f != null) _frame = f;
        _shownAt = t;
      });
    }
    if (mounted) setState(() => _loading = false);
  }

  void _moveTo(Duration t) {
    final max = _duration;
    _target = t < Duration.zero ? Duration.zero : (t > max ? max : t);
    setState(() {});
    _fetch();
  }

  Future<void> _use() async {
    final f = _frame;
    if (f == null) return;
    setState(() => _saving = true);
    final ok = await library.coverFromFrame(widget.song, f);
    if (player.currentSong.value?.id == widget.song.id) {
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
    final f = _frame;
    return Scaffold(
      appBar: AppBar(title: const Text('Elegir fotograma')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: ColoredBox(
                  color: Colors.black,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (f != null)
                        Image.memory(
                          f,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                        ),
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
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(formatDuration(_target)),
                Expanded(
                  child: Slider(
                    value: _target.inMilliseconds.toDouble().clamp(0, total),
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
              'Se recorta en cuadrado sola, sin bandas negras y centrada en '
              'lo importante.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: f == null || _saving ? null : _use,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : const Icon(Icons.check_rounded),
              label: const Text('Usar como portada'),
            ),
          ],
        ),
      ),
    );
  }
}
