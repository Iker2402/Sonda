import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../app_state.dart';
import '../models/song.dart';

/// Start-up animation: musical notes fly in from the left and line up to
/// form the Sonda "S", pulsing to a beat while a short snippet of one of the
/// user's songs plays. Never longer than 3 seconds; tap to skip.
class SplashGate extends StatefulWidget {
  const SplashGate({super.key, required this.child});
  final Widget child;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate>
    with SingleTickerProviderStateMixin {
  static const total = Duration(milliseconds: 3000);
  static const fadeOut = Duration(milliseconds: 450);

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: total,
  );
  AudioPlayer? _snippet;
  bool _done = false;
  bool _removed = false;
  // Beats per second the dots pulse to.
  double _bps = 2.0;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _c.forward();
    _startSnippet();
  }

  Song? _pickSong() {
    final all = library.allSongs;
    if (all.isEmpty) return null;
    final favs = all.where((s) => s.favorite).toList();
    final pool = favs.isNotEmpty
        ? favs
        : (library.sorted(all).take(10).toList());
    return pool[Random().nextInt(pool.length)];
  }

  Future<void> _startSnippet() async {
    if (!settings.splashSound || player.playing) return;
    final song = _pickSong();
    if (song == null) return;
    final p = AudioPlayer();
    _snippet = p;
    try {
      // Choruses usually sit around a third of the way in.
      final d = song.durationMs > 0
          ? song.duration
          : const Duration(minutes: 3);
      final start = d * 0.38;
      await p.setVolume(0);
      await p.setFilePath(library.musicPath(song), initialPosition: start);
      if (_done) return;
      unawaited(p.play());
      // Fade in over 300 ms, hold, fade out with the animation.
      final target = (settings.masterVolume * song.gain).clamp(0.0, 1.0);
      final sw = Stopwatch()..start();
      Timer.periodic(const Duration(milliseconds: 50), (t) {
        if (_snippet != p) {
          t.cancel();
          return;
        }
        final ms = sw.elapsedMilliseconds;
        final remaining = total.inMilliseconds - ms;
        double v;
        if (ms < 300) {
          v = ms / 300;
        } else if (remaining < 600) {
          v = max(0, remaining / 600);
        } else {
          v = 1;
        }
        p.setVolume(target * v);
        if (remaining <= 0) t.cancel();
      });
      // Slightly vary the pulse so it does not feel mechanical.
      _bps = 1.9 + Random().nextDouble() * 0.4;
    } catch (_) {
      // No sound is fine; the animation still plays.
    }
  }

  Future<void> _finish() async {
    if (_done) return;
    setState(() => _done = true);
    Future<void>.delayed(fadeOut, () {
      if (mounted) setState(() => _removed = true);
    });
    final p = _snippet;
    _snippet = null;
    if (p != null) {
      // Quick fade so a tap-to-skip does not cut the audio abruptly.
      for (var i = 5; i >= 0; i--) {
        await p.setVolume(p.volume * i / 5);
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      await p.dispose();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _snippet?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (!_removed)
          IgnorePointer(
            ignoring: _done,
            child: AnimatedOpacity(
              opacity: _done ? 0 : 1,
              duration: fadeOut,
              curve: Curves.easeOut,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _finish,
                child: AnimatedBuilder(
                  animation: _c,
                  builder: (context, _) => CustomPaint(
                    painter: _NotesPainter(t: _c.value, bps: _bps),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _NotesPainter extends CustomPainter {
  _NotesPainter({required this.t, required this.bps});
  final double t; // 0..1 over the 3 s
  final double bps;

  static const _count = 22;
  static final _rand = Random(7);
  static final List<double> _startY = List.generate(
    _count,
    (_) => _rand.nextDouble(),
  );
  static final List<double> _delay = List.generate(
    _count,
    (i) => i / _count * 0.5 + _rand.nextDouble() * 0.05,
  );

  /// The same S as the app icon, in a 1024 box.
  static final Path _sPath = Path()
    ..moveTo(700, 300)
    ..cubicTo(690, 190, 340, 170, 330, 320)
    ..cubicTo(322, 450, 700, 470, 700, 640)
    ..cubicTo(700, 800, 340, 830, 310, 720);

  static List<Offset>? _targetsCache;
  static List<Offset> _targets() {
    if (_targetsCache != null) return _targetsCache!;
    final metric = _sPath.computeMetrics().first;
    final out = <Offset>[];
    for (var i = 0; i < _count; i++) {
      final tangent = metric.getTangentForOffset(
        metric.length * i / (_count - 1),
      );
      out.add(tangent!.position);
    }
    return _targetsCache = out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Background
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2A1550), Color(0xFF120A24)],
        ).createShader(Offset.zero & size),
    );

    final box = min(size.width, size.height) * 0.62;
    final origin = Offset((size.width - box) / 2, (size.height - box) / 2);
    final scale = box / 1024;
    final targets = _targets();

    // Timing (seconds): 0-1.7 fly in, then pulse, last 0.45 handled by opacity.
    final seconds = t * 3;
    final beat = pow(max(0.0, sin(seconds * bps * 2 * pi)), 3).toDouble();
    final allArrived = seconds > 1.75;

    final glow = Paint()
      ..color = const Color(0xFFA855F7).withValues(alpha: 0.5)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14);
    final dot = Paint();

    for (var i = 0; i < _count; i++) {
      final target = origin + targets[i] * scale;
      final local = ((seconds - _delay[i]) / 1.1).clamp(0.0, 1.0);
      final eased = Curves.easeOutBack.transform(local);
      final start = Offset(-size.width * 0.15, size.height * _startY[i]);
      // Slight arc so the notes look like they "float" in.
      final arc = Offset(0, -sin(local * pi) * 60);
      final pos = Offset.lerp(start, target, eased)! + arc;

      final pulse = allArrived ? 1 + 0.28 * beat : 1.0;
      final r = 29 * scale * pulse;
      final shade = Color.lerp(
        const Color(0xFFC084FC),
        const Color(0xFFF3E8FF),
        i / _count,
      )!;
      dot.color = shade;
      if (allArrived) canvas.drawCircle(pos, r * 1.15, glow);
      canvas.drawCircle(pos, r, dot);

      // First and last note get a stem while flying so they read as notes.
      if ((i == 0 || i == _count - 1) && local < 1) {
        final stem = Paint()
          ..color = const Color(0xFFF3E8FF)
          ..strokeWidth = 5 * scale
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
        final top = pos + Offset(r * 0.9, -r * 3.2);
        canvas.drawLine(pos + Offset(r * 0.9, 0), top, stem);
        canvas.drawLine(top, top + Offset(r * 1.6, r * 0.6), stem);
      }
    }

    // Word mark fades in once the S is formed.
    if (allArrived) {
      final a = ((seconds - 1.75) / 0.5).clamp(0.0, 1.0);
      final tp = TextPainter(
        text: TextSpan(
          text: 'Sonda',
          style: TextStyle(
            color: Colors.white.withValues(alpha: a),
            fontSize: box * 0.13,
            fontWeight: FontWeight.w800,
            letterSpacing: box * 0.02,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(
          (size.width - tp.width) / 2,
          origin.dy + box + box * 0.06 + (1 - a) * 12,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(_NotesPainter old) => old.t != t || old.bps != bps;
}
