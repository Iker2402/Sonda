import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/spectrum.dart';
import 'widgets/entrance.dart';

/// Start-up: only the Sonda S. It draws itself while one of your songs
/// plays from a couple of seconds before the moment it "explodes" (its
/// chorus or drop, found in the song's spectrum). The bars inside the S
/// follow the music and the glow builds up; right on the hit, a flash and
/// the S opens like a door: the app appears through the letter and the
/// music simply carries on. Tap to skip.
class SplashGate extends StatefulWidget {
  const SplashGate({super.key, required this.child});
  final Widget child;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate>
    with SingleTickerProviderStateMixin {
  static const bands = 24;

  /// Seconds the S takes to draw itself.
  static const drawSeconds = 0.8;

  /// How long before the hit the song starts.
  static const lead = Duration(milliseconds: 2400);

  /// Without music (or while it loads), the S opens after this.
  static const quietOpenAt = 1.7;

  /// Never longer than this, whatever happens with the song.
  static const maxSeconds = 5.5;

  /// The opening itself.
  static const revealSeconds = 0.75;

  late final Ticker _ticker = createTicker(_tick);
  final _target = Float32List(bands);
  final _shown = Float32List(bands);
  final _frame = ValueNotifier<int>(0);
  double _t = 0; // seconds since start
  double _lastT = 0;
  double? _revealAt; // when the opening started
  bool _removed = false;

  // The song that opens the app and the moment it explodes.
  Song? _song;
  Duration? _dropAt;
  bool _musicPending = false;

  /// 0..1, grows during the last seconds before the hit.
  double _anticipation = 0;

  // The letter rendered once as a bitmap: clips the bars and cuts the hole.
  ui.Image? _mask;
  double _maskFontSize = 0;
  double _maskDpr = 0;

  @override
  void initState() {
    super.initState();
    _ticker.start();
    // Starting playback notifies the whole app (theme, mini player), so it
    // must not happen while the first frame is still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _startMusic());
  }

  /// Favourites first; among them prefer songs whose spectrum is ready, so
  /// the hit can be found and the S reacts to the real sound.
  Song? _pickSong() {
    final all = library.allSongs;
    if (all.isEmpty) return null;
    final favs = all.where((s) => s.favorite).toList();
    var pool = favs.isNotEmpty ? favs : library.sorted(all).take(12).toList();
    final analysed = pool.where((s) => s.spectrumFile != null).toList();
    if (analysed.isNotEmpty) pool = analysed;
    return pool[Random().nextInt(pool.length)];
  }

  Future<void> _startMusic() async {
    if (!settings.splashSound || player.playing) return;
    final song = _pickSong();
    if (song == null) return;
    _musicPending = true;
    try {
      final path = library.spectrumPath(song);
      final data = path == null ? null : await SpectrumData.load(path);
      final duration = song.durationMs > 0
          ? song.duration
          : const Duration(minutes: 3);
      // Unknown: choruses usually sit around a third of the way in.
      final drop = data?.findDrop() ?? duration * 0.38;
      final start = drop - lead;
      if (!mounted || _revealAt != null) return;
      _song = song;
      _dropAt = drop;
      await player.startFromSplash(
        song,
        start < Duration.zero ? Duration.zero : start,
        library.sorted(library.allSongs),
      );
    } catch (_) {
      // No sound is fine: the S opens on its own.
      _song = null;
    } finally {
      _musicPending = false;
    }
  }

  void _tick(Duration elapsed) {
    _t = elapsed.inMicroseconds / 1e6;
    final dt = (_t - _lastT).clamp(0.001, 0.1);
    _lastT = _t;

    // Bars: the real spectrum, or a gentle wave while there is none.
    player.currentBands(_target);
    if (player.spectrum.value == null || !player.playing) {
      for (var i = 0; i < bands; i++) {
        final x = i / (bands - 1);
        _target[i] =
            0.16 +
            0.14 * (0.5 + 0.5 * sin(_t * 2.4 + x * 5.5)) +
            0.06 * (0.5 + 0.5 * sin(_t * 3.9 - x * 9.0));
      }
    }
    for (var i = 0; i < bands; i++) {
      final t = _target[i], s = _shown[i];
      final k = t > s ? 1 - exp(-dt * 30) : 1 - exp(-dt * 10);
      _shown[i] = s + (t - s) * k;
    }

    if (_revealAt == null) {
      final playingOurs =
          _song != null &&
          player.playing &&
          player.currentSong.value?.id == _song!.id;
      if (playingOurs) {
        final left = _dropAt! - player.position;
        _anticipation = (1 - left.inMilliseconds / 2000).clamp(0.0, 1.0);
        if (left.inMilliseconds <= 20 && _t >= drawSeconds) _reveal();
      } else if (!_musicPending && _t >= quietOpenAt) {
        // No music (switched off, no songs, or it failed to start).
        _reveal();
      }
      if (_t >= maxSeconds) _reveal();
    } else if (_t - _revealAt! >= revealSeconds) {
      _ticker.stop();
      setState(() => _removed = true);
      return;
    }
    _frame.value++;
  }

  void _reveal() {
    if (_revealAt != null) return;
    _revealAt = _t;
    appRevealed.value = true;
  }

  Future<void> _buildMask(double fontSize, double dpr) async {
    if (_maskFontSize == fontSize && _maskDpr == dpr) return;
    _maskFontSize = fontSize;
    _maskDpr = dpr;
    final tp = _SplashPainter.letter(fontSize, Paint()..color = Colors.white);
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
    _mask = img;
    _frame.value++;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    _mask?.dispose();
    // If the splash goes away early (hot restart, tests), nothing waits.
    appRevealed.value = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (!_removed)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _reveal,
            child: LayoutBuilder(
              builder: (context, box) {
                final fontSize = _SplashPainter.fontSizeFor(box.biggest);
                _buildMask(fontSize, MediaQuery.devicePixelRatioOf(context));
                return CustomPaint(
                  painter: _SplashPainter(state: this, repaint: _frame),
                  child: const SizedBox.expand(),
                );
              },
            ),
          ),
      ],
    );
  }
}

/// Paints the splash from the state's current values.
class _SplashPainter extends CustomPainter {
  _SplashPainter({required this.state, required Listenable repaint})
    : super(repaint: repaint);

  final _SplashGateState state;

  static double fontSizeFor(Size size) => min(size.width, size.height) * 0.56;

  static const _bgCentre = Color(0xFF2B1456);
  static const _bgEdge = Color(0xFF07040F);
  static const _outline = Color(0xFFF3E8FF);
  static const _glow = Color(0xFFA855F7);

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
    final s = state;
    final t = s._t;
    final full = Offset.zero & size;
    final short = min(size.width, size.height);
    final fontSize = fontSizeFor(size);
    final stroke = max(3.0, fontSize * 0.026);

    final probe = letter(fontSize, Paint()..color = Colors.white);
    final glyphW = probe.width, glyphH = probe.height;
    final origin = Offset(
      (size.width - glyphW) / 2,
      (size.height - glyphH) / 2,
    );
    final glyphRect = Rect.fromLTWH(origin.dx, origin.dy, glyphW, glyphH);
    // The visible ink sits roughly in the middle of the line box.
    final inkTop = glyphRect.top + glyphH * 0.13;
    final inkBottom = glyphRect.bottom - glyphH * 0.09;
    final inkH = inkBottom - inkTop;
    final centre = Offset(glyphRect.center.dx, (inkTop + inkBottom) / 2);

    // Opening: 0 before the hit, 1 when the app is fully visible.
    final r = s._revealAt == null
        ? 0.0
        : ((t - s._revealAt!) / _SplashGateState.revealSeconds).clamp(0.0, 1.0);
    final a = s._anticipation;
    // The S breathes with the music and swells just before the hit; when it
    // opens it rushes towards the viewer.
    final beat = s._shown.isEmpty
        ? 0.0
        : s._shown.take(6).reduce((x, y) => x + y) / 6;
    final grow = r > 0
        ? 1 + pow(r, 2.6) * 34
        : 1 + 0.03 * a + 0.015 * beat * (0.4 + a);

    // The last part of the opening fades what is left of the curtain.
    final curtain =
        1 - Curves.easeIn.transform(((r - 0.55) / 0.45).clamp(0.0, 1.0));
    canvas.saveLayer(
      full,
      Paint()..color = Colors.black.withValues(alpha: curtain),
    );

    // --- Background with a soft light behind the S ----------------------
    canvas.drawRect(
      full,
      Paint()
        ..shader = ui.Gradient.radial(centre, size.longestSide * 0.75, [
          Color.lerp(_bgCentre, _glow, 0.18 * a)!,
          _bgEdge,
        ]),
    );
    final haloAlpha = (0.10 + 0.25 * a + 0.12 * beat) * (1 - r);
    canvas.drawCircle(
      centre,
      short * (0.42 + 0.08 * a),
      Paint()
        ..shader = ui.Gradient.radial(centre, short * (0.42 + 0.08 * a), [
          _glow.withValues(alpha: haloAlpha),
          _glow.withValues(alpha: 0),
        ]),
    );

    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    canvas.scale(grow.toDouble());
    canvas.translate(-centre.dx, -centre.dy);

    // --- Bars clipped to the letter -------------------------------------
    final barsAlpha =
        ((t - 0.25) / 0.5).clamp(0.0, 1.0) * (1 - r * 4).clamp(0.0, 1.0);
    final m = s._mask;
    if (barsAlpha > 0 && m != null) {
      canvas.saveLayer(glyphRect.inflate(stroke * 3), Paint());
      final n = s._shown.length;
      final slot = glyphW / n;
      final barW = slot * 0.62;
      final hot = Color.lerp(const Color(0xFFFDF4FF), Colors.white, a)!;
      final barPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            const Color(0xFF7C3AED).withValues(alpha: barsAlpha),
            const Color(0xFFC084FC).withValues(alpha: barsAlpha),
            hot.withValues(alpha: barsAlpha),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(Rect.fromLTRB(0, inkTop, size.width, inkBottom));
      for (var i = 0; i < n; i++) {
        final v = max(0.04, s._shown[i]);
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

    // --- Outline drawn top to bottom, glowing more before the hit -------
    final drawT = Curves.easeOutCubic.transform(
      (t / _SplashGateState.drawSeconds).clamp(0.0, 1.0),
    );
    final lineAlpha = (1 - r * 3).clamp(0.0, 1.0);
    if (lineAlpha > 0) {
      final glowPaint = Paint()
        ..color = _glow.withValues(
          alpha:
              (0.45 + 0.45 * a + 0.2 * beat).clamp(0.0, 1.0) *
              drawT *
              lineAlpha,
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * (2.4 + 1.6 * a)
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          stroke * (2.5 + 3 * a),
        );
      final outlinePaint = Paint()
        ..color = _outline.withValues(alpha: lineAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeJoin = StrokeJoin.round;
      if (drawT < 1) {
        canvas.save();
        canvas.clipRect(
          Rect.fromLTRB(
            glyphRect.left - stroke * 6,
            glyphRect.top,
            glyphRect.right + stroke * 6,
            glyphRect.top + glyphH * drawT,
          ),
        );
      }
      letter(fontSize, glowPaint).paint(canvas, origin);
      letter(fontSize, outlinePaint).paint(canvas, origin);
      if (drawT < 1) canvas.restore();
    }

    // --- The opening: the app shows through the letter ------------------
    if (r > 0 && m != null) {
      canvas.drawImageRect(
        m,
        Rect.fromLTWH(0, 0, m.width.toDouble(), m.height.toDouble()),
        glyphRect,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..filterQuality = FilterQuality.low,
      );
    }
    canvas.restore(); // scale

    // Flash on the hit, and the last bit of the curtain fading away.
    if (r > 0) {
      final flash = (1 - r / 0.25).clamp(0.0, 1.0);
      if (flash > 0) {
        canvas.drawRect(
          full,
          Paint()
            ..shader = ui.Gradient.radial(
              centre,
              size.longestSide * 0.8,
              [
                Colors.white.withValues(alpha: 0.55 * flash),
                _glow.withValues(alpha: 0.25 * flash),
                _glow.withValues(alpha: 0),
              ],
              [0, 0.45, 1],
            ),
        );
      }
    }
    canvas.restore(); // layer
  }

  @override
  bool shouldRepaint(_SplashPainter old) => old.state != state;
}
