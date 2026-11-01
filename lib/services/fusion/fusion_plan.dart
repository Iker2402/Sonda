import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart';
import 'rhythm.dart';

/// How two songs become one: the first ("base") keeps its speed, its key,
/// its bass and its length; the second ("encima") is brought to the same
/// tempo and a compatible key, placed so its big moment (the drop or the
/// chorus) lands on the base's, beat on beat, and sounds without its own
/// bass so the two kicks never fight.
class FusionPlan {
  FusionPlan({
    required this.durationSec,
    required this.bpm,
    required this.speedB,
    required this.semitonesB,
    required this.offsetSec,
    required this.bStart,
    required this.bEnd,
    required this.fadeInSec,
    required this.fadeOutSec,
    required this.gainA,
    required this.gainB,
    required this.beatSec,
    this.foldB = 1,
    this.tempoWarning = false,
    this.keyWarning = false,
    this.focusSec = 0,
  });

  /// Length of the result: the base song's.
  final double durationSec;

  /// Tempo of the result (the base's).
  final double bpm;

  /// Time of one beat of the result.
  final double beatSec;

  /// Speed the second song plays at (1.04 = 4 % faster).
  final double speedB;

  /// Semitones the second song is moved (-3..+3).
  final int semitonesB;

  /// Where, in the result, the second song's start would be (negative: it
  /// comes in already started).
  final double offsetSec;

  /// Part of the result where the second song sounds.
  final double bStart, bEnd;
  final double fadeInSec, fadeOutSec;

  /// Linear gains of each song (loudness matched, balance applied).
  final double gainA, gainB;

  /// 0.5: the second song's beat was counted double; 2: half.
  final double foldB;

  /// The tempos are far apart: it may sound stretched.
  final bool tempoWarning;

  /// No compatible key within three semitones.
  final bool keyWarning;

  /// Where both big moments meet in the result (what a preview plays).
  final double focusSec;

  double get pitchRatio => pow(2, semitonesB / 12).toDouble();

  /// Second song's own time playing at result time [t].
  double bSourceAt(double t) => (t - offsetSec) * speedB;

  /// How loud the second song is at result time [t] (0..1, with fades).
  double bEnvelope(double t) {
    if (t <= bStart || t >= bEnd) return 0;
    var e = 1.0;
    if (fadeInSec > 0 && t < bStart + fadeInSec) {
      e = (t - bStart) / fadeInSec;
    }
    if (fadeOutSec > 0 && t > bEnd - fadeOutSec) {
      e = min(e, (bEnd - t) / fadeOutSec);
    }
    // Equal-power curve: fades sound even.
    return sin(e.clamp(0.0, 1.0) * pi / 2);
  }

  /// Result time of the second song's own time [tau].
  double resultTimeOf(double tau) => offsetSec + tau / speedB;

  Map<String, dynamic> toJson() => {
    'duration': durationSec,
    'bpm': bpm,
    'beat': beatSec,
    'speedB': speedB,
    'semitonesB': semitonesB,
    'offset': offsetSec,
    'bStart': bStart,
    'bEnd': bEnd,
    'fadeIn': fadeInSec,
    'fadeOut': fadeOutSec,
    'gainA': gainA,
    'gainB': gainB,
    'focus': focusSec,
  };

  static FusionPlan fromJson(Map<String, dynamic> j) => FusionPlan(
    durationSec: (j['duration'] as num).toDouble(),
    bpm: (j['bpm'] as num).toDouble(),
    beatSec: (j['beat'] as num).toDouble(),
    speedB: (j['speedB'] as num).toDouble(),
    semitonesB: (j['semitonesB'] as num).toInt(),
    offsetSec: (j['offset'] as num).toDouble(),
    bStart: (j['bStart'] as num).toDouble(),
    bEnd: (j['bEnd'] as num).toDouble(),
    fadeInSec: (j['fadeIn'] as num).toDouble(),
    fadeOutSec: (j['fadeOut'] as num).toDouble(),
    gainA: (j['gainA'] as num).toDouble(),
    gainB: (j['gainB'] as num).toDouble(),
    focusSec: (j['focus'] as num?)?.toDouble() ?? 0,
  );
}

/// Works out the fusion of [a] (the base) and [b] (on top).
///  - [dropA]/[dropB]: their big moments in seconds (see
///    [SpectrumData.findDrop]); a third of the song when unknown.
///  - [loudA]/[loudB]: integrated loudness in dB, to level them.
///  - [shiftBars]: moves the second song that many bars later (negative:
///    earlier) from the automatic position.
///  - [balance]: 0 only the base, 1 only the second, 0.5 equal.
FusionPlan planFusion({
  required RhythmInfo a,
  required RhythmInfo b,
  required double durA,
  required double durB,
  double? dropA,
  double? dropB,
  double? loudA,
  double? loudB,
  int shiftBars = 0,
  double balance = 0.5,
}) {
  // Tempo: the second song's beat counted at the closest of half, normal
  // or double to the base's.
  var fold = 1.0;
  var bpmB = b.bpm;
  while (a.bpm / bpmB > sqrt2) {
    bpmB *= 2;
    fold *= 2;
  }
  while (a.bpm / bpmB < 1 / sqrt2) {
    bpmB /= 2;
    fold /= 2;
  }
  final rawSpeed = a.bpm / bpmB;
  final speed = rawSpeed.clamp(0.75, 1.33).toDouble();
  final tempoWarning = (rawSpeed - 1).abs() > 0.12;

  // Key.
  final shift = bestShift(a.key, b.key);
  final shifted = (b.key % 12 + shift + 12) % 12 + (b.key >= 12 ? 12 : 0);
  final keyWarning =
      keyDistance(a.key, shifted) > 1 &&
      a.keyStrength > 0.02 &&
      b.keyStrength > 0.02;

  // Big moments on the beat grid of each song, then one on the other.
  final beatA = a.beatPeriod;
  final tA = a.nearestBeat((dropA ?? durA / 3).clamp(0, durA));
  final tauB = b.nearestBeat((dropB ?? durB / 3).clamp(0, durB));
  var offset = tA - tauB / speed + shiftBars * 4 * beatA;

  // Where it sounds: from its start (or the start of the result) to its
  // end (or the end of the result).
  final start = max(0.0, offset);
  final end = min(durA, offset + durB / speed);
  final bar = 4 * beatA;
  // Coming in already started, or going out before its own end: fade
  // over a bar; at its own start or end, a beat is enough.
  final fadeIn = offset < 0 ? bar : beatA;
  final fadeOut = offset + durB / speed > durA ? 2 * bar : beatA;

  // Level: both to the same loudness, then the balance (equal power), and
  // some room for the sum.
  double norm(double? l) {
    if (l == null || l <= SpectrumData.silentDb + 1) return 1;
    return pow(10, ((-14 - l).clamp(-12.0, 12.0)) / 20).toDouble();
  }

  final bal = balance.clamp(0.0, 1.0);
  final ga = norm(loudA) * cos(bal * pi / 2) * sqrt2 * 0.7;
  final gb = norm(loudB) * sin(bal * pi / 2) * sqrt2 * 0.7;

  var focus = tA + shiftBars * bar;
  if (end - start < bar) {
    // Shifted out of the base song: nothing of the second would sound.
    offset = tA - tauB / speed;
    focus = tA;
  }
  final bStart = max(0.0, offset);
  final bEnd = min(durA, offset + durB / speed);
  return FusionPlan(
    durationSec: durA,
    bpm: a.bpm,
    beatSec: beatA,
    speedB: speed,
    semitonesB: shift,
    offsetSec: offset,
    bStart: bStart,
    bEnd: bEnd,
    fadeInSec: fadeIn,
    fadeOutSec: fadeOut,
    gainA: ga,
    gainB: gb,
    foldB: fold,
    tempoWarning: tempoWarning,
    keyWarning: keyWarning,
    focusSec: focus.clamp(bStart, max(bStart, bEnd)).toDouble(),
  );
}

/// For the video: how much of the second song's picture shows (0..1) at
/// each step of [stepSec] through the result. Each song shows more when it
/// is the more intense of the two at that moment (its level relative to
/// its own loudest part), never completely hiding the other while both
/// sound; only the base outside the second's part.
Float32List videoMix(
  FusionPlan plan, {
  SpectrumData? a,
  SpectrumData? b,
  double stepSec = 0.2,
}) {
  final n = max(1, (plan.durationSec / stepSec).ceil() + 1);
  final out = Float32List(n);
  double level(SpectrumData? d, double t) {
    if (d == null) return 0.6;
    // Average over half a second around t: steadier than one frame.
    var s = 0.0;
    for (var k = -2; k <= 2; k++) {
      s += d.levelAt(Duration(milliseconds: ((t + k * 0.1) * 1000).round()));
    }
    return s / 5;
  }

  var w = 0.0;
  final k = 1 - exp(-stepSec / 0.6);
  for (var i = 0; i < n; i++) {
    final t = i * stepSec;
    final env = plan.bEnvelope(t);
    double target = 0;
    if (env > 0) {
      final ea = pow(level(a, t), 2).toDouble();
      final eb = pow(level(b, plan.bSourceAt(t)), 2).toDouble();
      final ratio = eb / (ea + eb + 1e-6);
      target = env * (0.15 + 0.7 * ratio);
    }
    w += (target - w) * k;
    out[i] = w.clamp(0.0, 1.0);
  }
  return out;
}
