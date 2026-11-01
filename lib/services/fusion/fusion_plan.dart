import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart';
import 'rhythm.dart';
import 'stem_stats.dart';

/// How two songs become one (a mashup): the first gives its music, with
/// its own voice taken out, and keeps its speed, key and length; the
/// second gives only its voice, brought to the same tempo and a compatible
/// key and placed so its chorus lands on the music's, beat on beat.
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
    this.gateDb = -200,
  });

  /// Length of the result: the music's.
  final double durationSec;

  /// Tempo of the result (the music's).
  final double bpm;

  /// Time of one beat of the result.
  final double beatSec;

  /// Speed the voice plays at (1.04 = 4 % faster).
  final double speedB;

  /// Semitones the voice is moved (-3..+3).
  final int semitonesB;

  /// Where, in the result, the voice song's start would be (negative: it
  /// comes in already started).
  final double offsetSec;

  /// Part of the result where the voice sounds.
  final double bStart, bEnd;
  final double fadeInSec, fadeOutSec;

  /// Linear gains of the music and the voice (levels matched, balance
  /// applied).
  final double gainA, gainB;

  /// 0.5: the second song's beat was counted double; 2: half.
  final double foldB;

  /// The tempos are far apart: it may sound stretched.
  final bool tempoWarning;

  /// No compatible key within three semitones.
  final bool keyWarning;

  /// Where both big moments meet in the result (what a preview plays).
  final double focusSec;

  /// Below this level (dBFS, before [gainB]) the voice part is taken for
  /// what leaked from the other instruments and turned down: what is left
  /// of the drums between phrases would fight the music's.
  final double gateDb;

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
    'gate': gateDb,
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
    gateDb: (j['gate'] as num?)?.toDouble() ?? -200,
  );
}

/// Works out the mashup of the music of [a] and the voice of [b].
///  - [dropA]/[dropB]: their big moments in seconds (see
///    [SpectrumData.findDrop]); a third of the song when unknown.
///  - [musicDb]: how loud the music part is (dBFS RMS).
///  - [voice]: the voice part's levels, to come in and go out between
///    phrases and to level it.
///  - [shiftBars]: moves the voice that many bars later (negative:
///    earlier) from the automatic position.
///  - [balance]: 0.5 the voice a bit over the music, as in a record; less,
///    quieter voice; more, louder.
FusionPlan planFusion({
  required RhythmInfo a,
  required RhythmInfo b,
  required double durA,
  required double durB,
  double? dropA,
  double? dropB,
  double? musicDb,
  StemStats? voice,
  int shiftBars = 0,
  double balance = 0.5,
}) {
  // Tempo: the voice song's beat counted at the closest of half, normal
  // or double to the music's.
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
  // A voice stretched much more than this sounds dragged or rushed.
  final speed = rawSpeed.clamp(0.8, 1.25).toDouble();
  final tempoWarning = (rawSpeed - 1).abs() > 0.10;

  // Key.
  final shift = bestShift(a.key, b.key);
  final shifted = (b.key % 12 + shift + 12) % 12 + (b.key >= 12 ? 12 : 0);
  final keyWarning =
      keyDistance(a.key, shifted) > 1 &&
      a.keyStrength > 0.02 &&
      b.keyStrength > 0.02;

  // Big moments on the beat grid of each song, then one on the other.
  final beatA = a.beatPeriod;
  final bar = 4 * beatA;
  final tA = a.nearestBeat((dropA ?? durA / 3).clamp(0, durA));
  final tauB = b.nearestBeat((dropB ?? durB / 3).clamp(0, durB));
  var offset = tA - tauB / speed + shiftBars * bar;
  var focus = tA + shiftBars * bar;
  if (min(durA, offset + durB / speed) - max(0.0, offset) < 2 * bar) {
    // Shifted out of the music: nothing of the voice would sound.
    offset = tA - tauB / speed;
    focus = tA;
  }
  final voiceEnd = offset + durB / speed;

  // In: with the voice song's own start, or, coming in already started,
  // where its singer takes a breath, not in the middle of a word.
  var start = max(0.0, offset);
  var fadeIn = 0.03;
  if (offset < 0) {
    final from = -offset * speed;
    final rest =
        voice?.nextRest(from, within: 10, rest: 0.5) ??
        voice?.nextRest(from, within: 10);
    if (rest != null) {
      start = offset + rest / speed;
    } else {
      fadeIn = bar;
    }
  }
  // Out: with its own end, or, if it would go on after the music, at the
  // end of a phrase a bar before, and the music finishes alone.
  var end = min(durA, voiceEnd);
  var fadeOut = 0.05;
  if (voiceEnd > durA) {
    final until = (durA - bar - offset) * speed;
    final rest =
        voice?.previousRest(until, within: 15, rest: 0.6) ??
        voice?.previousRest(until, within: 15);
    final cut = rest == null ? null : offset + rest / speed + 0.12;
    if (cut != null && cut > start + 2 * bar) {
      end = cut;
      fadeOut = 0.1;
    } else {
      end = durA;
      fadeOut = 2 * bar;
    }
  }

  // Levels: the music at about -18 dBFS RMS, the voice where it sings
  // 3 dB over it (as in most records), moved by the balance.
  double db(double v) => pow(10, v / 20).toDouble();
  final mDb = musicDb ?? -18;
  final gainA = db((-18 - mDb).clamp(-12.0, 12.0));
  final vDb = voice?.voiceDb ?? -16;
  final rel = 3 + (balance.clamp(0.0, 1.0) - 0.5) * 20;
  final gainB = db((-18 + rel - vDb).clamp(-12.0, 18.0));

  return FusionPlan(
    durationSec: durA,
    bpm: a.bpm,
    beatSec: beatA,
    speedB: speed,
    semitonesB: shift,
    offsetSec: offset,
    bStart: start,
    bEnd: max(start, end),
    fadeInSec: fadeIn,
    fadeOutSec: fadeOut,
    gainA: gainA,
    gainB: gainB,
    foldB: fold,
    tempoWarning: tempoWarning,
    keyWarning: keyWarning,
    focusSec: focus.clamp(start, max(start, end)).toDouble(),
    gateDb: voice == null ? -200 : vDb - 26,
  );
}

/// For the video: how much of the voice song's picture shows (0..1) at
/// each step of [stepSec] through the result: more while its singer sings
/// (from [voice]), less when only the music plays; only the music's
/// picture outside the voice's part. Without [voice], by how intense each
/// song is ([a], [b]).
Float32List videoMix(
  FusionPlan plan, {
  SpectrumData? a,
  SpectrumData? b,
  StemStats? voice,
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

  double singing(double tau) {
    var s = 0.0;
    for (var k = -2; k <= 2; k++) {
      s += voice!.activityAt(tau + k * 0.1);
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
      if (voice != null) {
        target = env * (0.12 + 0.73 * singing(plan.bSourceAt(t)));
      } else {
        final ea = pow(level(a, t), 2).toDouble();
        final eb = pow(level(b, plan.bSourceAt(t)), 2).toDouble();
        final ratio = eb / (ea + eb + 1e-6);
        target = env * (0.15 + 0.7 * ratio);
      }
    }
    w += (target - w) * k;
    out[i] = w.clamp(0.0, 1.0);
  }
  return out;
}
