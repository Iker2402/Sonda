import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/power.dart';

/// Bars that follow the real spectrum of the song that is playing (from the
/// analysis made at import time). Animates only while something plays and
/// the widget is on screen, at a low frame rate (see [FramePacer]).
class SpectrumBars extends StatefulWidget {
  const SpectrumBars({
    super.key,
    required this.color,
    this.alpha = 0.22,
    this.mirror = false,
    this.bandCount = 24,
    this.gap = 0.35,
    this.minHeight = 0.02,
    this.rounded = true,
    this.alignment = Alignment.bottomCenter,
  });

  final Color color;
  final double alpha;

  /// Draw the bands twice, mirrored, for a symmetric look.
  final bool mirror;
  final int bandCount;

  /// Space between bars as a fraction of the bar width.
  final double gap;
  final double minHeight;
  final bool rounded;
  final Alignment alignment;

  @override
  State<SpectrumBars> createState() => _SpectrumBarsState();
}

class _SpectrumBarsState extends State<SpectrumBars> {
  late final FramePacer _pacer = FramePacer(_tick);
  late final Float32List _target = Float32List(widget.bandCount);
  late final Float32List _shown = Float32List(widget.bandCount);
  final _repaint = ValueNotifier<int>(0);
  StreamSubscription<bool>? _playing;

  @override
  void initState() {
    super.initState();
    _playing = player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen((_) => _pacer.start());
    _pacer.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // False while another page covers this one.
    _pacer.enabled = TickerMode.valuesOf(context).enabled;
  }

  @override
  void dispose() {
    _playing?.cancel();
    _pacer.dispose();
    _repaint.dispose();
    super.dispose();
  }

  bool _tick(double dt) {
    player.currentBands(_target);
    var changed = false, resting = true;
    for (var i = 0; i < _shown.length; i++) {
      final t = _target[i];
      final s = _shown[i];
      // Fast attack, slower decay: feels like a real analyser.
      final k = t > s ? 1 - exp(-dt * 28) : 1 - exp(-dt * 9);
      final n = s + (t - s) * k;
      if ((n - s).abs() > 0.002) changed = true;
      if (n > 0.003) resting = false;
      _shown[i] = n;
    }
    if (changed) _repaint.value++;
    // Paused and the bars have fallen: no more frames until it plays again.
    return player.playing || !resting;
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _BarsPainter(
          levels: _shown,
          color: widget.color.withValues(alpha: widget.alpha),
          mirror: widget.mirror,
          gap: widget.gap,
          minHeight: widget.minHeight,
          rounded: widget.rounded,
          alignment: widget.alignment,
          repaint: _repaint,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.levels,
    required this.color,
    required this.mirror,
    required this.gap,
    required this.minHeight,
    required this.rounded,
    required this.alignment,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final Float32List levels;
  final Color color;
  final bool mirror;
  final double gap;
  final double minHeight;
  final bool rounded;
  final Alignment alignment;

  @override
  void paint(Canvas canvas, Size size) {
    final n = mirror ? levels.length * 2 : levels.length;
    if (n == 0 || size.isEmpty) return;
    final slot = size.width / n;
    final barW = slot / (1 + gap);
    final paint = Paint()..color = color;
    for (var i = 0; i < n; i++) {
      final idx = mirror
          ? (i < levels.length ? levels.length - 1 - i : i - levels.length)
          : i;
      final v = max(minHeight, levels[idx]);
      final h = v * size.height;
      final x = i * slot + (slot - barW) / 2;
      final top = alignment.y > 0
          ? size.height - h
          : alignment.y < 0
          ? 0.0
          : (size.height - h) / 2;
      final r = Rect.fromLTWH(x, top, barW, h);
      if (!rounded) {
        canvas.drawRect(r, paint);
      } else if (alignment.y > 0) {
        // Standing on the floor: flat base, rounded top only.
        final radius = Radius.circular(barW / 2);
        canvas.drawRRect(
          RRect.fromRectAndCorners(r, topLeft: radius, topRight: radius),
          paint,
        );
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r, Radius.circular(barW / 2)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.color != color || old.mirror != mirror || old.levels != levels;
}
