import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';

/// Start-up animation: a hollow "S" that fills with real spectrum bars of
/// the song that starts playing, then the word "Sonda" pops in with a ripple.
/// The music does not stop when the logo goes away: it simply keeps playing.
/// Never longer than ~3 seconds; tap to skip.
class SplashGate extends StatefulWidget {
  const SplashGate({super.key, required this.child});
  final Widget child;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate>
    with SingleTickerProviderStateMixin {
  static const total = Duration(milliseconds: 2800);
  static const fadeOut = Duration(milliseconds: 450);
  static const bands = 24;

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: total,
  );
  final _target = Float32List(bands);
  final _shown = Float32List(bands);
  int _lastMs = 0;
  bool _done = false;
  bool _removed = false;
  bool _hasSpectrum = false;
  // Idle wave phase used only when the song has not been analysed yet.
  final _idlePhase = Random().nextDouble() * pi * 2;
  // The letter rendered once as a bitmap: used to clip the bars to it.
  ui.Image? _mask;
  double _maskFontSize = 0;
  double _maskDpr = 0;

  @override
  void initState() {
    super.initState();
    _c.addListener(_tick);
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    _c.forward();
    // Starting playback notifies the whole app (theme, mini player), so it
    // must not happen while the first frame is still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _startMusic());
  }

  /// Favourites first; among them prefer songs whose spectrum is ready so the
  /// logo reacts to the real sound.
  Song? _pickSong() {
    final all = library.allSongs;
    if (all.isEmpty) return null;
    final favs = all.where((s) => s.favorite).toList();
    var pool = favs.isNotEmpty ? favs : library.sorted(all).take(10).toList();
    final analysed = pool.where((s) => s.spectrumFile != null).toList();
    if (analysed.isNotEmpty) pool = analysed;
    return pool[Random().nextInt(pool.length)];
  }

  Future<void> _startMusic() async {
    if (!settings.splashSound || player.playing) return;
    final song = _pickSong();
    if (song == null) return;
    try {
      // Choruses usually sit around a third of the way in.
      final d = song.durationMs > 0
          ? song.duration
          : const Duration(minutes: 3);
      await player.startFromSplash(
        song,
        d * 0.38,
        library.sorted(library.allSongs),
      );
    } catch (_) {
      // No sound is fine; the animation still plays.
    }
  }

  void _tick() {
    final ms = (_c.value * total.inMilliseconds).round();
    final dt = max(1, ms - _lastMs) / 1000;
    _lastMs = ms;
    player.currentBands(_target);
    final data = player.spectrum.value;
    _hasSpectrum = data != null;
    if (!_hasSpectrum) {
      // Gentle idle wave so the logo is never dead.
      final t = ms / 1000;
      for (var i = 0; i < bands; i++) {
        final x = i / (bands - 1);
        _target[i] =
            0.18 +
            0.16 * (0.5 + 0.5 * sin(t * 2.2 + x * 5.5 + _idlePhase)) +
            0.08 * (0.5 + 0.5 * sin(t * 3.7 - x * 9.0));
      }
    }
    for (var i = 0; i < bands; i++) {
      final t = _target[i], s = _shown[i];
      final k = t > s ? 1 - exp(-dt * 30) : 1 - exp(-dt * 10);
      _shown[i] = s + (t - s) * k;
    }
  }

  void _finish() {
    if (_done) return;
    setState(() => _done = true);
    Future<void>.delayed(fadeOut, () {
      if (mounted) setState(() => _removed = true);
    });
  }

  Future<void> _buildMask(double fontSize, double dpr) async {
    if (_maskFontSize == fontSize && _maskDpr == dpr) return;
    _maskFontSize = fontSize;
    _maskDpr = dpr;
    final tp = _LogoPainter.letter(fontSize, Paint()..color = Colors.white);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec)..scale(dpr);
    tp.paint(canvas, Offset.zero);
    final img = await rec.endRecording().toImage(
      (tp.width * dpr).ceil(),
      (tp.height * dpr).ceil(),
    );
    if (!mounted || _maskFontSize != fontSize || _maskDpr != dpr) {
      img.dispose();
      return;
    }
    _mask?.dispose();
    setState(() => _mask = img);
  }

  @override
  void dispose() {
    _c.dispose();
    _mask?.dispose();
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
                child: LayoutBuilder(
                  builder: (context, box) {
                    final fontSize = _LogoPainter.fontSizeFor(box.biggest);
                    final dpr = MediaQuery.devicePixelRatioOf(context);
                    _buildMask(fontSize, dpr);
                    return AnimatedBuilder(
                      animation: _c,
                      builder: (context, _) => CustomPaint(
                        painter: _LogoPainter(
                          t: _c.value * total.inMilliseconds / 1000,
                          levels: _shown,
                          mask: _mask,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Draws the Sonda logo: hollow S outline, spectrum bars clipped to the
/// letter, and the word mark with its impulse + ripple.
class _LogoPainter extends CustomPainter {
  _LogoPainter({required this.t, required this.levels, required this.mask});

  /// Seconds since the splash started.
  final double t;
  final Float32List levels;

  /// The filled letter, used to clip the bars. `null` until rendered.
  final ui.Image? mask;

  static double fontSizeFor(Size size) => min(size.width, size.height) * 0.52;

  static const _bg = [Color(0xFF2A1550), Color(0xFF120A24)];
  static const _outline = Color(0xFFE9D5FF);
  static const _glow = Color(0xFFA855F7);

  // Timeline (seconds).
  static const _drawEnd = 0.75; // S outline finished drawing
  static const _barsIn = 0.35; // bars start to show
  static const _wordAt = 1.0; // "Sonda" impulse

  static TextPainter letter(double fontSize, Paint paint) => TextPainter(
    text: TextSpan(
      text: 'S',
      style: TextStyle(
        fontFamily: 'SondaLogo',
        fontWeight: FontWeight.w900,
        fontSize: fontSize,
        foreground: paint,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final full = Offset.zero & size;
    canvas.drawRect(
      full,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: _bg,
        ).createShader(full),
    );

    final short = min(size.width, size.height);
    final fontSize = fontSizeFor(size);
    final stroke = max(3.0, fontSize * 0.028);

    // Measure the glyph once to centre it.
    final probe = letter(fontSize, Paint()..color = Colors.white);
    final glyphW = probe.width, glyphH = probe.height;
    final origin = Offset(
      (size.width - glyphW) / 2,
      (size.height - glyphH) / 2 - short * 0.08,
    );
    final glyphRect = Rect.fromLTWH(origin.dx, origin.dy, glyphW, glyphH);
    // Visible ink of the glyph sits roughly in the middle 78% of the line box.
    final inkTop = glyphRect.top + glyphH * 0.13;
    final inkBottom = glyphRect.bottom - glyphH * 0.09;
    final inkH = inkBottom - inkTop;

    // --- Bars clipped to the letter -------------------------------------
    final barsAlpha = ((t - _barsIn) / 0.6).clamp(0.0, 1.0);
    final m = mask;
    if (barsAlpha > 0 && m != null) {
      final layer = glyphRect.inflate(stroke * 3);
      canvas.saveLayer(layer, Paint());
      final n = levels.length;
      final slot = glyphW / n;
      final barW = slot * 0.62;
      final barPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            const Color(0xFF7C3AED).withValues(alpha: barsAlpha),
            const Color(0xFFC084FC).withValues(alpha: barsAlpha),
            const Color(0xFFFDF4FF).withValues(alpha: barsAlpha),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(Rect.fromLTRB(0, inkTop, size.width, inkBottom));
      for (var i = 0; i < n; i++) {
        final v = max(0.04, levels[i]);
        final h = v * inkH;
        final x = glyphRect.left + i * slot + (slot - barW) / 2;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, inkBottom - h, barW, h),
            Radius.circular(barW / 2),
          ),
          barPaint,
        );
      }
      // Keep only what lies inside the letter.
      canvas.drawImageRect(
        m,
        Rect.fromLTWH(0, 0, m.width.toDouble(), m.height.toDouble()),
        glyphRect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..filterQuality = FilterQuality.medium,
      );
      canvas.restore();
    }

    // --- Hollow outline, drawn progressively ----------------------------
    final drawT = Curves.easeOutCubic.transform((t / _drawEnd).clamp(0.0, 1.0));
    final glowPaint = Paint()
      ..color = _glow.withValues(alpha: 0.55 * drawT)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke * 2.6
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke * 3);
    final outlinePaint = Paint()
      ..color = _outline
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeJoin = StrokeJoin.round;
    if (drawT < 1) {
      // Reveal the letter top to bottom while it "draws" itself.
      canvas.save();
      canvas.clipRect(
        Rect.fromLTRB(
          glyphRect.left - stroke * 4,
          glyphRect.top,
          glyphRect.right + stroke * 4,
          glyphRect.top + glyphH * drawT,
        ),
      );
    }
    letter(fontSize, glowPaint).paint(canvas, origin);
    letter(fontSize, outlinePaint).paint(canvas, origin);
    if (drawT < 1) canvas.restore();

    // --- Word mark with impulse and ripple ------------------------------
    final w = ((t - _wordAt) / 0.7).clamp(0.0, 1.0);
    if (w > 0) {
      final scale = 0.6 + 0.4 * Curves.elasticOut.transform(w);
      final alpha = (w / 0.25).clamp(0.0, 1.0);
      final tp = TextPainter(
        text: TextSpan(
          text: 'Sonda',
          style: TextStyle(
            fontFamily: 'SondaLogo',
            color: Colors.white.withValues(alpha: alpha),
            fontSize: short * 0.11,
            fontWeight: FontWeight.w900,
            letterSpacing: short * 0.018,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final centre = Offset(size.width / 2, inkBottom + short * 0.12);

      // Ripple: three soft rings leaving the word in every direction
      // (filled circles with a radial gradient: cheap and renders the same
      // on every GPU).
      for (var r = 0; r < 3; r++) {
        final rt = ((t - _wordAt - r * 0.12) / 0.9).clamp(0.0, 1.0);
        if (rt <= 0 || rt >= 1) continue;
        final e = Curves.easeOutCubic.transform(rt);
        final radius = short * 0.06 + e * short * 0.75;
        final ring = _outline.withValues(alpha: (1 - rt) * 0.3);
        final thickness = (0.025 + (1 - rt) * 0.05).clamp(0.02, 0.2);
        canvas.drawCircle(
          centre,
          radius,
          Paint()
            ..shader = RadialGradient(
              colors: [
                Colors.transparent,
                Colors.transparent,
                ring,
                Colors.transparent,
              ],
              stops: [0, 1 - thickness * 2, 1 - thickness, 1],
            ).createShader(Rect.fromCircle(center: centre, radius: radius)),
        );
      }

      canvas.save();
      canvas.translate(centre.dx, centre.dy);
      canvas.scale(scale);
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_LogoPainter old) => true;
}
