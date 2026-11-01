import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../../services/power.dart';
import '../../services/spectrum.dart';

/// A background of soft colour lights that follow the music, for songs
/// without a video:
///  - the intensity: louder moments make the colours bigger, brighter and
///    more saturated, the kick and the bass make the warm light pulse;
///  - the kind of music: a song heavy on bass and loud (reggaeton, trap,
///    electronic) leans to warm colours (red, magenta) and moves fast; a
///    bright, calm one (acoustic, ballads) to cool colours (cyan, blue) and
///    moves slowly. Everything starts from the song's own colour.
///
/// It uses the spectrum analysed at import, so it costs no audio work. It
/// only animates while the music plays and the app is on screen, at a low
/// frame rate ([FramePacer]); still with "Fondos animados" off or in light
/// mode.
class MusicAura extends StatefulWidget {
  const MusicAura({super.key, required this.song, this.strength = 1.0});

  final Song song;

  /// How strong the colours are (1 behind the player, less behind lists).
  final double strength;

  @override
  State<MusicAura> createState() => _MusicAuraState();
}

class _MusicAuraState extends State<MusicAura> {
  late final FramePacer _pacer = FramePacer(_tick);
  final _bands = Float32List(24);
  final _mood = AuraMood();
  final _repaint = ValueNotifier<int>(0);
  StreamSubscription<bool>? _playing;

  @override
  void initState() {
    super.initState();
    _mood.color = Color(widget.song.themeColor);
    _mood.target = _mood.color;
    _setProfile();
    _playing = player.playbackState
        .map((s) => s.playing)
        .distinct()
        .listen((_) => _sync());
    player.spectrum.addListener(_onSpectrum);
    settings.addListener(_sync);
    Power.instance.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(MusicAura old) {
    super.didUpdateWidget(old);
    if (old.song.id != widget.song.id ||
        old.song.themeColor != widget.song.themeColor) {
      _mood.target = Color(widget.song.themeColor);
      _setProfile();
      _sync();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pacer.enabled = TickerMode.valuesOf(context).enabled;
  }

  void _onSpectrum() {
    _setProfile();
    _sync();
  }

  /// The song's character, from its analysis (or neutral until analysed).
  void _setProfile() {
    final d = player.spectrum.value;
    final current = player.currentSong.value?.id == widget.song.id;
    final p = current && d != null ? d.profile : null;
    _mood.setProfile(p, widget.song.loudnessDb);
  }

  bool get _animated => settings.animatedBackground && !Power.instance.lite;

  void _sync() {
    if (!mounted) return;
    if (_animated) {
      _pacer.start();
    } else {
      _pacer.stop();
      _mood.settle();
      _repaint.value++;
    }
  }

  bool _tick(double dt) {
    player.currentBands(_bands);
    final playing = player.playing;
    final moving = _mood.step(
      dt,
      _bands,
      player.currentLevel(),
      playing: playing,
    );
    _repaint.value++;
    // Paused and everything has settled: no more frames until it plays.
    return playing || moving;
  }

  @override
  void dispose() {
    _playing?.cancel();
    player.spectrum.removeListener(_onSpectrum);
    settings.removeListener(_sync);
    Power.instance.removeListener(_sync);
    _pacer.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: AuraPainter(
            mood: _mood,
            surface: theme.colorScheme.surface,
            dark: theme.brightness == Brightness.dark,
            strength: widget.strength,
            repaint: _repaint,
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

/// The state of the lights: the song's character (slow) and what sounds
/// right now (fast). Kept apart from the widget so it can be tested.
class AuraMood {
  /// Colour shown now and the song colour it is moving to.
  Color color = const Color(0xFF7C4DFF);
  Color target = const Color(0xFF7C4DFF);

  // The song as a whole.
  double songLow = 0.5, songMid = 0.5, songHigh = 0.4;

  /// 0 = calm and quiet, 1 = loud and dense.
  double drive = 0.5;

  // Right now (follows the music).
  double low = 0, mid = 0, high = 0, energy = 0;

  /// Position of the lights along their slow paths.
  double phase = Random().nextDouble() * 10;

  /// Warm (bass) against cool (highs), -1..1, for the song.
  double get warmth {
    final total = songLow + songHigh + 1e-6;
    return ((songLow - songHigh) / total * 1.6).clamp(-1.0, 1.0);
  }

  void setProfile(
    ({double low, double mid, double high, double level})? p,
    double? loudnessDb,
  ) {
    if (p != null) {
      songLow = p.low;
      songMid = p.mid;
      songHigh = p.high;
    }
    // Loud masters (around -8 dB) are dense, energetic music; quiet ones
    // (around -20 dB) calm. Without an analysis, in between.
    final loud = loudnessDb == null || loudnessDb <= SpectrumData.silentDb + 1
        ? 0.5
        : ((loudnessDb + 21) / 13).clamp(0.0, 1.0);
    final busy = p == null ? 0.5 : (p.level * 1.6).clamp(0.0, 1.0);
    drive = 0.7 * loud + 0.3 * busy;
  }

  // At rest (paused, or no animation): the song's character, calm.
  double get _restLow => songLow * 0.6;
  double get _restMid => songMid * 0.6;
  double get _restHigh => songHigh * 0.6;
  double get _restEnergy => 0.3 + 0.3 * drive;

  /// Still picture (no animation): the song's character, no live levels.
  void settle() {
    color = target;
    low = _restLow;
    mid = _restMid;
    high = _restHigh;
    energy = _restEnergy;
  }

  /// Moves everything [dt] seconds towards what sounds now ([bands] 0..1
  /// low to high, [level] 0..1), or towards the resting picture when not
  /// [playing]. Returns whether anything still moves.
  bool step(
    double dt,
    Float32List bands,
    double level, {
    required bool playing,
  }) {
    final n = bands.length;
    final lowEnd = max(1, (n * 0.3).round());
    final midEnd = max(lowEnd + 1, (n * 0.65).round());
    double l = 0, m = 0, h = 0;
    for (var i = 0; i < n; i++) {
      if (i < lowEnd) {
        l += bands[i];
      } else if (i < midEnd) {
        m += bands[i];
      } else {
        h += bands[i];
      }
    }
    l /= lowEnd;
    m /= midEnd - lowEnd;
    h /= max(1, n - midEnd);
    // Contrast: what is above the band's usual level counts double, so the
    // lights react to hits and not just to a constant hum.
    double lift(double v, double usual) =>
        (v + (v - usual).clamp(0.0, 1.0)).clamp(0.0, 1.0);
    l = lift(l, songLow);
    m = lift(m, songMid);
    h = lift(h, songHigh);
    if (!playing) {
      l = _restLow;
      m = _restMid;
      h = _restHigh;
      level = _restEnergy;
    }

    double follow(double v, double t, double up, double down) {
      final k = 1 - exp(-dt * (t > v ? up : down));
      return v + (t - v) * k;
    }

    final before = (low, mid, high, energy);
    // Fast attack and slower release, like a light rig. On pause it calms
    // down quicker, so it stops asking for frames sooner.
    final r = playing ? 1.0 : 3.0;
    low = follow(low, l, 16, 3.2 * r);
    mid = follow(mid, m, 9, 2.4 * r);
    high = follow(high, h, 14, 3.5 * r);
    energy = follow(energy, level, 1.2 * r, 0.5 * r);
    final c = Color.lerp(color, target, 1 - exp(-dt * 1.8))!;
    final colourMoving = _distance(c, target) > 0.004;
    color = colourMoving ? c : target;
    // Calm songs drift slowly, energetic ones faster, and more when loud.
    phase += dt * (0.02 + 0.035 * drive + 0.05 * energy);

    final moved =
        (low - before.$1).abs() +
        (mid - before.$2).abs() +
        (high - before.$3).abs() +
        (energy - before.$4).abs();
    return colourMoving || moved > 0.001;
  }

  static double _distance(Color a, Color b) =>
      (a.r - b.r).abs() + (a.g - b.g).abs() + (a.b - b.b).abs();
}

class AuraPainter extends CustomPainter {
  AuraPainter({
    required this.mood,
    required this.surface,
    required this.dark,
    required this.strength,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final AuraMood mood;
  final Color surface;
  final bool dark;
  final double strength;

  /// Hue of [base] moved [amount] (0..1) of the short way towards [to].
  static double _towards(double base, double to, double amount) {
    var d = (to - base) % 360;
    if (d > 180) d -= 360;
    return (base + d * amount) % 360;
  }

  /// The three lights: warm (bass), the song's colour (mids), cool (highs).
  ({Color warm, Color main, Color cool}) palette() {
    final base = Hct.fromInt(mood.color.toARGB32());
    // Grey covers still get colour: Sonda's violet.
    final hue = base.chroma < 10 ? 285.0 : base.hue;
    final w = mood.warmth; // -1 (bright) .. 1 (bass heavy)
    final e = mood.energy, drive = mood.drive;
    final chroma = (max(base.chroma, 48.0) * (0.85 + 0.25 * drive + 0.3 * e))
        .clamp(36.0, 100.0);
    final tone = dark ? 62 + 10 * e : 62 + 6 * e;
    Color c(double h, double chromaScale, double t) =>
        Color(Hct.from(h, chroma * chromaScale, t).toInt());
    return (
      warm: c(_towards(hue, 350, 0.38 + 0.32 * max(0.0, w)), 1.05, tone),
      main: c(hue, 1, tone + 2),
      cool: c(_towards(hue, 195, 0.38 + 0.32 * max(0.0, -w)), 0.95, tone + 6),
    );
  }

  /// The lights are soft, so they are drawn on a picture 1/[_shrink] of the
  /// size and stretched with smooth filtering: the same look for a fraction
  /// of the work (one stretched image instead of four gradients over the
  /// whole window, which matters on old PCs drawing without a graphics
  /// card).
  static const _shrink = 12.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = max(16, (size.width / _shrink).ceil());
    final h = max(16, (size.height / _shrink).ceil());
    // Two spare pixels all round, stretched past the window's edges and
    // clipped: some renderers darken the outermost half pixel of a
    // stretched picture, and that now falls outside.
    const spare = 2;
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder)..translate(spare.toDouble(), spare.toDouble());
    paintLights(c, Size(w.toDouble(), h.toDouble()), bleed: spare.toDouble());
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w + 2 * spare, h + 2 * spare);
    picture.dispose();
    final sx = size.width / w, sy = size.height / h;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, w + 2.0 * spare, h + 2.0 * spare),
      Rect.fromLTRB(
        -spare * sx,
        -spare * sy,
        size.width + spare * sx,
        size.height + spare * sy,
      ),
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    // The frame being built keeps its own reference.
    image.dispose();
  }

  /// Draws the background and the lights on [canvas] of [size] (the
  /// background [bleed]s that far past it).
  void paintLights(Canvas canvas, Size size, {double bleed = 0}) {
    final rect = (Offset.zero & size).inflate(bleed);
    final pal = palette();
    final e = mood.energy;
    final s = strength;

    // A wash of the song's colour from the top.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              pal.main.withValues(alpha: (0.2 + 0.14 * e) * s),
              surface,
            ),
            surface,
            Color.alphaBlend(pal.warm.withValues(alpha: 0.1 * s), surface),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(rect),
    );

    final a = mood.phase * 2 * pi;
    final big = size.longestSide;
    // On dark backgrounds the lights add up like real light ("screen"), so
    // they glow instead of looking muddy; on light ones they tint.
    final blend = dark ? BlendMode.screen : BlendMode.srcOver;
    void light(Color color, Offset at, double radius, double alpha) {
      final c = Offset(at.dx * size.width, at.dy * size.height);
      final r = radius * big;
      final al = alpha.clamp(0.0, 1.0);
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..blendMode = blend
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: al),
              color.withValues(alpha: al * 0.45),
              color.withValues(alpha: 0),
            ],
            stops: const [0, 0.4, 1],
          ).createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    // Bass: low on the left, pulses with the kick.
    light(
      pal.warm,
      Offset(0.14 + 0.1 * sin(a), 0.86 + 0.06 * cos(a * 1.3)),
      0.42 + 0.24 * mood.low,
      (0.2 + 0.5 * mood.low) * s,
    );
    // Mids (voices): top right, the song's own colour.
    light(
      pal.main,
      Offset(0.86 + 0.09 * cos(a * 0.9), 0.14 + 0.08 * sin(a * 1.1)),
      0.38 + 0.16 * mood.mid,
      (0.2 + 0.36 * mood.mid) * s,
    );
    // Highs: a smaller, cooler light that wanders through the middle.
    light(
      pal.cool,
      Offset(0.5 + 0.26 * sin(a * 0.7 + 1), 0.5 + 0.18 * cos(a * 0.8)),
      0.22 + 0.18 * mood.high,
      (0.1 + 0.45 * mood.high) * s,
    );
  }

  @override
  bool shouldRepaint(AuraPainter old) =>
      old.mood != mood ||
      old.surface != surface ||
      old.dark != dark ||
      old.strength != strength;
}

/// For tests: the palette of a song with the given character.
@visibleForTesting
({Color warm, Color main, Color cool}) auraPaletteFor(
  AuraMood mood, {
  bool dark = true,
}) => AuraPainter(
  mood: mood,
  surface: Colors.black,
  dark: dark,
  strength: 1,
  repaint: ValueNotifier(0),
).palette();
