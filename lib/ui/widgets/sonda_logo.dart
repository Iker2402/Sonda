import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../app_state.dart';

/// The letter of the Sonda mark, rendered once to a bitmap. The bitmap clips
/// the bars to the letter (text with blend modes is unreliable on some GPUs)
/// and its measured ink lets the S fill its box edge to edge.
class SondaGlyph {
  SondaGlyph._();

  static const _fontSize = 320.0;
  static ui.Image? _mask;
  static Size _maskSize = Size.zero;
  static Rect _ink = Rect.zero;
  static Future<void>? _loading;

  /// The filled letter (white on transparent), or null until [ensure] ends.
  static ui.Image? get mask => _mask;

  /// Renders and measures the letter. Safe to call many times.
  static Future<void> ensure() => _loading ??= _render();

  static Future<void> _render() async {
    final tp = letter(_fontSize, Paint()..color = const Color(0xFFFFFFFF));
    final w = math.max(1, tp.width.ceil());
    final h = math.max(1, tp.height.ceil());
    final rec = ui.PictureRecorder();
    tp.paint(Canvas(rec), Offset.zero);
    final img = await rec.endRecording().toImage(w, h);
    var left = w, top = h, right = -1, bottom = -1;
    try {
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data != null) {
        final px = data.buffer.asUint8List();
        for (var y = 0; y < h; y++) {
          final row = y * w * 4;
          for (var x = 0; x < w; x++) {
            if (px[row + x * 4 + 3] < 24) continue;
            if (x < left) left = x;
            if (x > right) right = x;
            if (y < top) top = y;
            if (y > bottom) bottom = y;
          }
        }
      }
    } catch (e) {
      debugPrint('logo mask: $e');
    }
    _maskSize = Size(w.toDouble(), h.toDouble());
    _ink = right > left && bottom > top
        ? Rect.fromLTRB(
            left.toDouble(),
            top.toDouble(),
            right + 1.0,
            bottom + 1.0,
          )
        : _fallbackInk(_maskSize);
    _mask = img;
  }

  /// Where the ink of a Roboto Black "S" usually sits in its line box.
  static Rect _fallbackInk(Size s) => Rect.fromLTRB(
    s.width * 0.05,
    s.height * 0.14,
    s.width * 0.95,
    s.height * 0.9,
  );

  static TextPainter letter(double fontSize, Paint paint) => TextPainter(
    text: TextSpan(
      text: 'S',
      style: TextStyle(
        fontFamily: 'SondaLogo',
        fontWeight: FontWeight.w900,
        fontSize: fontSize,
        height: 1,
        foreground: paint,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  /// Places the letter so its ink fills [fill] of a [size] square, centred.
  static SondaLayout layoutFor(double size, {double fill = 0.96}) {
    if (_maskSize.isEmpty) {
      // Not measured yet: approximate with the text metrics.
      final tp = letter(_fontSize, Paint());
      _maskSize = Size(tp.width, tp.height);
    }
    final ink = _ink.isEmpty ? _fallbackInk(_maskSize) : _ink;
    final k = size * fill / math.max(ink.width, ink.height);
    final inkRect = Rect.fromLTWH(
      (size - ink.width * k) / 2,
      (size - ink.height * k) / 2,
      ink.width * k,
      ink.height * k,
    );
    final origin = inkRect.topLeft - ink.topLeft * k;
    return SondaLayout(
      fontSize: _fontSize * k,
      origin: origin,
      ink: inkRect,
      glyph: origin & (_maskSize * k),
    );
  }
}

class SondaLayout {
  const SondaLayout({
    required this.fontSize,
    required this.origin,
    required this.ink,
    required this.glyph,
  });

  /// Font size and top-left corner to paint the letter with.
  final double fontSize;
  final Offset origin;

  /// Visible ink of the letter.
  final Rect ink;

  /// Where the mask bitmap goes (the whole line box of the letter).
  final Rect glyph;
}

/// How many bars fit inside the letter at a given size.
int sondaBarsFor(double size) => size < 24
    ? 4
    : size < 40
    ? 5
    : size < 64
    ? 7
    : 9;

/// Bar heights of the logo at rest: a lively but fixed shape, the same one
/// the static app icon uses.
List<double> sondaIdleLevels(int n) => [
  for (var i = 0; i < n; i++)
    0.42 +
        0.34 * math.sin(math.pi * (i + 0.5) / n) +
        0.14 * math.sin(i * 2.3 + 0.4),
];

/// Draws the Sonda mark in a [size] square with a transparent background:
/// a big S with a dark inside (readable on light and dark backgrounds),
/// spectrum [levels] as bars, a purple [fill] for song changes and a light
/// outline.
void paintSondaMark(
  Canvas canvas,
  double size,
  List<double> levels, {
  double fill = 0,
  bool glow = false,
}) {
  final stroke = math.max(1.0, size * 0.035);
  final pad = stroke * 0.7 + (glow ? stroke * 1.4 : 0);
  final l = SondaGlyph.layoutFor(size, fill: (size - pad * 2) / size);
  final full = Offset.zero & Size.square(size);
  final mask = SondaGlyph.mask;
  fill = fill.clamp(0.0, 1.0);

  if (mask != null) {
    canvas.saveLayer(full, Paint());
    canvas.drawRect(
      l.ink,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2A1550), Color(0xFF120A24)],
        ).createShader(l.ink),
    );
    final n = levels.length;
    if (n > 0) {
      final slot = l.ink.width / n;
      final barW = slot * 0.66;
      final r = Radius.circular(barW / 2);
      final barPaint = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xFF7C3AED), Color(0xFFC084FC), Color(0xFFFDF4FF)],
          stops: [0, 0.55, 1],
        ).createShader(l.ink);
      for (var i = 0; i < n; i++) {
        final v = levels[i].clamp(0.06, 1.0);
        final h = v * l.ink.height;
        final x = l.ink.left + i * slot + (slot - barW) / 2;
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTWH(x, l.ink.bottom - h, barW, h),
            topLeft: r,
            topRight: r,
          ),
          barPaint,
        );
      }
    }
    if (fill > 0) {
      canvas.drawRect(
        l.ink,
        Paint()..color = const Color(0xFFA855F7).withValues(alpha: 0.9 * fill),
      );
    }
    canvas.drawImageRect(
      mask,
      Offset.zero & Size(mask.width.toDouble(), mask.height.toDouble()),
      l.glyph,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  if (glow) {
    SondaGlyph.letter(
      l.fontSize,
      Paint()
        ..color = const Color(0xFFA855F7).withValues(alpha: 0.45 + 0.4 * fill)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * 2.2
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke * 1.4),
    ).paint(canvas, l.origin);
  }
  SondaGlyph.letter(
    l.fontSize,
    Paint()
      ..color = Color.lerp(
        const Color(0xFFE9D5FF),
        const Color(0xFFFFFFFF),
        fill,
      )!
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeJoin = StrokeJoin.round,
  ).paint(canvas, l.origin);
}

/// The purple flash of the logo when the song changes: fills in, holds a
/// couple of seconds and fades back.
class SongPulse {
  SongPulse._() {
    _lastId = player.currentSong.value?.id;
    player.currentSong.addListener(_onSong);
  }

  static final SongPulse instance = SongPulse._();

  static const _fadeIn = 0.35;
  static const _holdUntil = 2.4;
  static const _end = 3.2;

  final _clock = Stopwatch();
  String? _lastId;

  /// Bumped on every song change so animations can wake up.
  final ValueNotifier<int> changes = ValueNotifier(0);

  void _onSong() {
    final id = player.currentSong.value?.id;
    if (id == _lastId) return;
    final hadSong = _lastId != null;
    _lastId = id;
    // The first song of the session is not a "change".
    if (!hadSong || id == null) return;
    _clock
      ..reset()
      ..start();
    changes.value++;
  }

  /// How full of purple the logo is now (0..1).
  double get fill {
    if (!_clock.isRunning) return 0;
    final t = _clock.elapsedMilliseconds / 1000;
    if (t >= _end) {
      _clock.stop();
      return 0;
    }
    if (t < _fadeIn) return Curves.easeOut.transform(t / _fadeIn);
    if (t < _holdUntil) return 1;
    return 1 -
        Curves.easeInOut.transform((t - _holdUntil) / (_end - _holdUntil));
  }
}

/// Smoothed bar heights for the logo: the real spectrum while a song plays,
/// a soft wave if the song is not analysed yet, the rest shape otherwise.
class LogoMeter {
  LogoMeter(this.count)
    : _idle = sondaIdleLevels(count),
      shown = Float32List.fromList(sondaIdleLevels(count));

  final int count;
  final List<double> _idle;
  final Float32List shown;
  final _bands = Float32List(24);
  final _target = Float32List(24);

  /// Moves the bars [dt] seconds forward; [t] is a running clock for the
  /// wave. Returns false once the bars have settled.
  bool step(double dt, double t) {
    final target = _target;
    if (player.playing && player.spectrum.value != null) {
      player.currentBands(_bands);
      final per = _bands.length / count;
      for (var i = 0; i < count; i++) {
        final a = (i * per).floor();
        final b = math.max(a + 1, ((i + 1) * per).floor());
        var sum = 0.0, peak = 0.0;
        for (var j = a; j < b; j++) {
          sum += _bands[j];
          peak = math.max(peak, _bands[j]);
        }
        final v = 0.5 * sum / (b - a) + 0.5 * peak;
        // A gentle boost: the letter is small, quiet bands still show.
        target[i] = 0.1 + 0.9 * math.pow(v.clamp(0.0, 1.0), 0.75);
      }
    } else if (player.playing) {
      for (var i = 0; i < count; i++) {
        final x = i / math.max(1, count - 1);
        target[i] =
            0.3 +
            0.3 * (0.5 + 0.5 * math.sin(t * 2.6 + x * 5.5)) +
            0.15 * (0.5 + 0.5 * math.sin(t * 4.1 - x * 9));
      }
    } else {
      for (var i = 0; i < count; i++) {
        target[i] = _idle[i];
      }
    }
    var moving = false;
    for (var i = 0; i < count; i++) {
      final s = shown[i], g = target[i];
      // Fast attack, slower decay, like a real analyser.
      final k = g > s ? 1 - math.exp(-dt * 26) : 1 - math.exp(-dt * 8);
      final n = s + (g - s) * k;
      if ((n - g).abs() > 0.004) moving = true;
      shown[i] = n;
    }
    return moving;
  }
}

/// The Sonda mark for the app (navigation rail): bars move with the music
/// and it flashes purple when the song changes. Animates only while needed.
class SondaLogo extends StatefulWidget {
  const SondaLogo({super.key, this.size = 46});

  final double size;

  @override
  State<SondaLogo> createState() => _SondaLogoState();
}

class _SondaLogoState extends State<SondaLogo>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  late final LogoMeter _meter = LogoMeter(sondaBarsFor(widget.size));
  final _repaint = ValueNotifier<int>(0);
  StreamSubscription<bool>? _playing;
  Duration? _last;
  double _fill = 0;

  @override
  void initState() {
    super.initState();
    SondaGlyph.ensure().then((_) {
      if (mounted) _repaint.value++;
    });
    _playing = player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen((_) => _wake());
    SongPulse.instance.changes.addListener(_wake);
    _wake();
  }

  void _wake() {
    if (!mounted || _ticker.isActive) return;
    _last = null;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final last = _last;
    // ~30 fps is plenty for a small logo.
    if (last != null && elapsed - last < const Duration(milliseconds: 33)) {
      return;
    }
    final dt = last == null ? 0.033 : (elapsed - last).inMicroseconds / 1e6;
    _last = elapsed;
    final moving = _meter.step(dt, elapsed.inMicroseconds / 1e6);
    _fill = SongPulse.instance.fill;
    _repaint.value++;
    if (!moving && _fill == 0 && !player.playing) _ticker.stop();
  }

  @override
  void dispose() {
    _playing?.cancel();
    SongPulse.instance.changes.removeListener(_wake);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Sonda',
      image: true,
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _MarkPainter(
            levels: _meter.shown,
            fill: () => _fill,
            repaint: _repaint,
          ),
        ),
      ),
    );
  }
}

class _MarkPainter extends CustomPainter {
  _MarkPainter({
    required this.levels,
    required this.fill,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final Float32List levels;
  final double Function() fill;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    paintSondaMark(canvas, s, levels, fill: fill(), glow: s >= 40);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}
