import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart';

/// Tempo, beat grid and key of a song, for the fusion: what is needed to
/// put two songs at the same speed, on the same beats and in tune.
class RhythmInfo {
  const RhythmInfo({
    required this.bpm,
    required this.beatSec,
    required this.key,
    this.keyStrength = 0,
    this.beatStrength = 0,
  });

  /// Beats per minute, precise to a few thousandths (from a line fitted to
  /// every beat of the song).
  final double bpm;

  /// Time of one beat (the first one of the grid), in seconds.
  final double beatSec;

  /// 0..11 = C..B major, 12..23 = C..B minor.
  final int key;

  /// How clear the key is (0 = could be anything, ~0.3 = very clear).
  final double keyStrength;

  /// How clear the beat is (0..1).
  final double beatStrength;

  double get beatPeriod => 60 / bpm;

  bool get minor => key >= 12;

  /// Pitch class of the key's tonic (0 = C).
  int get tonic => key % 12;

  /// "La menor", "Do♯ mayor"...
  String get keyName => '${noteNames[tonic]} ${minor ? 'menor' : 'mayor'}';

  /// Time of the beat nearest to [t].
  double nearestBeat(double t) =>
      beatSec + ((t - beatSec) / beatPeriod).roundToDouble() * beatPeriod;

  Map<String, dynamic> toJson() => {
    'bpm': bpm,
    'beat': beatSec,
    'key': key,
    'keyStrength': keyStrength,
    'beatStrength': beatStrength,
  };

  static RhythmInfo? fromJson(Object? j) {
    if (j is! Map) return null;
    final bpm = (j['bpm'] as num?)?.toDouble();
    final beat = (j['beat'] as num?)?.toDouble();
    final key = (j['key'] as num?)?.toInt();
    if (bpm == null || beat == null || key == null || bpm <= 0) return null;
    return RhythmInfo(
      bpm: bpm,
      beatSec: beat,
      key: key.clamp(0, 23),
      keyStrength: (j['keyStrength'] as num?)?.toDouble() ?? 0,
      beatStrength: (j['beatStrength'] as num?)?.toDouble() ?? 0,
    );
  }

  static const noteNames = [
    'Do',
    'Do♯',
    'Re',
    'Mi♭',
    'Mi',
    'Fa',
    'Fa♯',
    'Sol',
    'La♭',
    'La',
    'Si♭',
    'Si',
  ];
}

/// Analyses mono PCM (-1..1) at [sampleRate]. Works best at 8-22 kHz.
RhythmInfo analyzeRhythm(Float32List mono, int sampleRate) {
  final beat = _beatGrid(mono, sampleRate);
  final key = _key(mono, sampleRate);
  return RhythmInfo(
    bpm: beat.bpm,
    beatSec: beat.first,
    key: key.key,
    keyStrength: key.strength,
    beatStrength: beat.strength,
  );
}

/// 16-bit PCM to -1..1 floats.
Float32List floatsFromPcm16(Int16List pcm) {
  final out = Float32List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    out[i] = pcm[i] / 32768;
  }
  return out;
}

// ------------------------------------------------------------------- beat

/// Onset strength: how much the spectrum grows from one short frame to the
/// next (spectral flux on a log scale), about 86 values a second. [low] is
/// the same for the lows only (kick and bass, below 200 Hz), which mark
/// where the beats are; [env] mixes both.
({Float64List env, Float64List low, double rate}) onsetEnvelope(
  Float32List x,
  int sr,
) {
  const n = 1024;
  final hop = max(1, (sr / 86.0).round());
  final frames = max(0, (x.length - n) ~/ hop + 1);
  final all = Float64List(frames);
  final lowFlux = Float64List(frames);
  final rate = sr / hop;
  if (frames == 0) return (env: all, low: lowFlux, rate: rate);
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (n - 1));
  }
  final top = min(n ~/ 2, (5000 * n / sr).floor());
  final lowTop = max(2, (200 * n / sr).ceil());
  final re = Float64List(n), im = Float64List(n);
  var prev = Float64List(top);
  var cur = Float64List(top);
  for (var f = 0; f < frames; f++) {
    final o = f * hop;
    for (var i = 0; i < n; i++) {
      re[i] = x[o + i] * window[i];
      im[i] = 0;
    }
    fft(re, im);
    var flux = 0.0, lf = 0.0;
    for (var k = 1; k < top; k++) {
      final m = log(1 + 10 * sqrt(re[k] * re[k] + im[k] * im[k]));
      cur[k] = m;
      final d = m - prev[k];
      if (d > 0 && f > 0) {
        flux += d;
        if (k < lowTop) lf += d;
      }
    }
    all[f] = flux;
    lowFlux[f] = lf;
    final t = prev;
    prev = cur;
    cur = t;
  }
  final a = _detrend(all, rate), l = _detrend(lowFlux, rate);
  // Both in units of their spread, the lows counting more: hi-hats and
  // claps between the beats should not pull the grid off the kick.
  final sa = _rms(a), sl = _rms(l);
  final env = Float64List(frames);
  for (var i = 0; i < frames; i++) {
    env[i] = (sa > 0 ? a[i] / sa : 0) + 1.5 * (sl > 0 ? l[i] / sl : 0);
  }
  return (env: env, low: l, rate: rate);
}

double _rms(Float64List v) {
  var s = 0.0;
  for (final x in v) {
    s += x * x;
  }
  return v.isEmpty ? 0 : sqrt(s / v.length);
}

/// Takes away the slow trend (about half a second): only the hits stay.
Float64List _detrend(Float64List env, double rate) {
  final frames = env.length;
  final w = max(1, (rate * 0.25).round());
  final sum = Float64List(frames + 1);
  for (var i = 0; i < frames; i++) {
    sum[i + 1] = sum[i] + env[i];
  }
  final out = Float64List(frames);
  for (var i = 0; i < frames; i++) {
    final a = max(0, i - w), b = min(frames, i + w + 1);
    final mean = (sum[b] - sum[a]) / (b - a);
    out[i] = max(0.0, env[i] - mean);
  }
  return out;
}

({double bpm, double first, double strength}) _beatGrid(Float32List x, int sr) {
  final o = onsetEnvelope(x, sr);
  final env = o.env, low = o.low, rate = o.rate;
  final n = env.length;
  if (n < rate * 4) return (bpm: 120, first: 0, strength: 0);

  final period = tempoPeriod(env, rate);
  final b = trackBeats(env, period);
  if (b.length < 8) {
    return (bpm: 60 * rate / period, first: 0, strength: 0);
  }

  // A straight line through all the beats: the exact tempo and phase for
  // the whole song (beats the tracker missed or doubled are skipped by
  // numbering each one by its distance to the first).
  var p = period, phase = b.first.toDouble();
  for (var iter = 0; iter < 3; iter++) {
    double sk = 0, st = 0, skk = 0, skt = 0;
    var m = 0;
    for (final t in b) {
      final k = ((t - phase) / p).roundToDouble();
      final err = (t - phase) - k * p;
      if (err.abs() > p * 0.25) continue;
      sk += k;
      st += t;
      skk += k * k;
      skt += k * t;
      m++;
    }
    final den = m * skk - sk * sk;
    if (m < 8 || den.abs() < 1e-9) break;
    p = (m * skt - sk * st) / den;
    phase = (st - p * sk) / m;
  }
  // On the beat or between beats? The kick and the bass fall on the beat:
  // if the lows hit harder half a beat later, the grid moves there.
  double lowAt(double shift) {
    var s = 0.0;
    for (var k = 0; ; k++) {
      final t = (phase + shift + k * p).round();
      if (t >= n) break;
      if (t < 0) continue;
      for (var d = -1; d <= 1; d++) {
        if (t + d >= 0 && t + d < n) s += low[t + d];
      }
    }
    return s;
  }

  if (lowAt(p / 2) > lowAt(0) * 1.15) phase += p / 2;
  // A hit enters a frame from its end; it shows in the flux when it is
  // about a sixth of the window in.
  final offset = (1 - 0.166) * 1024 / sr;
  var first = phase / rate + offset;
  final beatSec = p / rate;
  first = first - (first / beatSec).floorToDouble() * beatSec;

  // How strongly the onsets follow the grid (phase coherence).
  double on = 0, all = 0;
  for (var i = 0; i < n; i++) {
    all += env[i];
    final k = ((i - phase) / p).roundToDouble();
    if (((i - phase) - k * p).abs() <= 1.5) on += env[i];
  }
  final expected = 3 / p;
  final strength = all > 0
      ? ((on / all - expected) / (1 - expected)).clamp(0.0, 1.0)
      : 0.0;
  return (bpm: 60 / beatSec, first: first, strength: strength);
}

/// The beat period, in onset frames, of an onset envelope at [rate] frames
/// a second (autocorrelation, between 60 and 200 BPM).
double tempoPeriod(Float64List env, double rate) {
  final n = env.length;
  // Autocorrelation of the onsets. A real beat repeats at 2, 3 and 4
  // times its period too (this tells it from the gap between a kick and a
  // hi-hat); a mild preference for the speeds songs are usually counted at
  // settles half or double.
  final minLag = (rate * 60 / 200).floor();
  final maxLag = (rate * 60 / 60).ceil();
  final ac = Float64List(maxLag * 4 + 2);
  for (var lag = 1; lag < ac.length && lag < n; lag++) {
    var s = 0.0;
    for (var i = lag; i < n; i++) {
      s += env[i] * env[i - lag];
    }
    ac[lag] = s / (n - lag);
  }
  double acAt(double lag) {
    final i = lag.floor();
    if (i + 1 >= ac.length) return 0;
    final t = lag - i;
    return ac[i] * (1 - t) + ac[i + 1] * t;
  }

  var bestLag = minLag;
  var bestScore = -1.0;
  for (var lag = minLag; lag <= maxLag; lag++) {
    final bpm = 60 * rate / lag;
    final octaves = log(bpm / 120) / ln2;
    final prior = exp(-0.5 * (octaves / 0.9) * (octaves / 0.9));
    var comb = 0.0;
    for (var k = 1; k <= 4; k++) {
      comb += acAt(lag * k.toDouble());
    }
    final s = comb * prior;
    if (s > bestScore) {
      bestScore = s;
      bestLag = lag;
    }
  }
  var period = bestLag.toDouble();
  if (bestLag > 1 && bestLag + 1 < ac.length) {
    final a = ac[bestLag - 1], b = ac[bestLag], c = ac[bestLag + 1];
    final d = a - 2 * b + c;
    if (d < 0) period += (0.5 * (a - c) / d).clamp(-0.5, 0.5);
  }
  return period;
}

/// The beats (onset frame numbers) of an onset envelope whose beat lasts
/// about [period] frames.
List<int> trackBeats(Float64List env, double period) {
  final n = env.length;
  if (n == 0) return [];
  // Dynamic programming (Ellis 2007): each beat is an onset, and the gap
  // to the previous beat stays close to the period.
  // Onsets in units of their spread, as the method expects.
  var sq = 0.0;
  for (final v in env) {
    sq += v * v;
  }
  final std = sqrt(sq / n);
  final norm = Float64List(n);
  for (var i = 0; i < n; i++) {
    norm[i] = std > 0 ? env[i] / std : 0;
  }
  final score = Float64List(n);
  final from = Int32List(n)..fillRange(0, n, -1);
  final lo = max(1, (period * 0.5).round()), hi = (period * 2).round();
  final penalty = Float64List(hi + 1);
  for (var d = lo; d <= hi; d++) {
    final r = log(d / period);
    penalty[d] = 100 * r * r;
  }
  for (var i = 0; i < n; i++) {
    var best = 0.0;
    var arg = -1;
    for (var j = max(0, i - hi); j <= i - lo; j++) {
      final v = score[j] - penalty[i - j];
      if (arg < 0 || v > best) {
        best = v;
        arg = j;
      }
    }
    final link = arg >= 0 && best > 0;
    score[i] = norm[i] + (link ? best : 0);
    from[i] = link ? arg : -1;
  }
  // Best ending in the last period, then back to the start.
  var end = n - 1;
  for (var i = max(0, n - period.ceil() - 1); i < n; i++) {
    if (score[i] > score[end]) end = i;
  }
  final beats = <int>[];
  for (var i = end; i >= 0; i = from[i]) {
    beats.add(i);
    if (from[i] < 0) break;
  }
  return beats.reversed.toList();
}

// -------------------------------------------------------------------- key

// Krumhansl-Kessler key profiles.
const _major = [
  6.35,
  2.23,
  3.48,
  2.33,
  4.38,
  4.09,
  2.52,
  5.19,
  2.39,
  3.66,
  2.29,
  2.88,
];
const _minor = [
  6.33,
  2.68,
  3.52,
  5.38,
  2.60,
  3.53,
  2.54,
  4.75,
  3.98,
  2.69,
  3.34,
  3.17,
];

/// How much of each pitch class (C..B) the song has, 0..1.
Float64List chroma(Float32List x, int sr) {
  const n = 4096;
  final out = Float64List(12);
  final hop = max(1, sr ~/ 2);
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (n - 1));
  }
  final re = Float64List(n), im = Float64List(n);
  final lo = max(1, (55 * n / sr).ceil());
  final hi = min(n ~/ 2 - 1, (2000 * n / sr).floor());
  final pc = Int32List(hi + 1);
  for (var k = lo; k <= hi; k++) {
    final f = k * sr / n;
    pc[k] = ((12 * log(f / 261.6256) / ln2).round() % 12 + 12) % 12;
  }
  final frame = Float64List(12);
  for (var o = 0; o + n <= x.length; o += hop) {
    for (var i = 0; i < n; i++) {
      re[i] = x[o + i] * window[i];
      im[i] = 0;
    }
    fft(re, im);
    frame.fillRange(0, 12, 0);
    for (var k = lo; k <= hi; k++) {
      frame[pc[k]] += sqrt(re[k] * re[k] + im[k] * im[k]);
    }
    // Each frame counts the same, loud or quiet.
    final total = frame.fold<double>(0, (a, b) => a + b);
    if (total <= 1e-9) continue;
    for (var c = 0; c < 12; c++) {
      out[c] += frame[c] / total;
    }
  }
  final m = out.reduce(max);
  if (m > 0) {
    for (var c = 0; c < 12; c++) {
      out[c] /= m;
    }
  }
  return out;
}

double _correlation(List<double> a, List<double> b) {
  final n = a.length;
  final ma = a.reduce((x, y) => x + y) / n, mb = b.reduce((x, y) => x + y) / n;
  double num = 0, da = 0, db = 0;
  for (var i = 0; i < n; i++) {
    num += (a[i] - ma) * (b[i] - mb);
    da += (a[i] - ma) * (a[i] - ma);
    db += (b[i] - mb) * (b[i] - mb);
  }
  return da > 0 && db > 0 ? num / sqrt(da * db) : 0;
}

/// Key with the Krumhansl-Schmuckler method.
({int key, double strength}) keyFromChroma(Float64List c) {
  final scores = <double>[];
  for (var mode = 0; mode < 2; mode++) {
    final profile = mode == 0 ? _major : _minor;
    for (var tonic = 0; tonic < 12; tonic++) {
      final rotated = [
        for (var i = 0; i < 12; i++) profile[(i - tonic + 12) % 12],
      ];
      scores.add(_correlation(c, rotated));
    }
  }
  var best = 0;
  for (var i = 1; i < 24; i++) {
    if (scores[i] > scores[best]) best = i;
  }
  final sorted = List.of(scores)..sort();
  return (key: best, strength: max(0.0, sorted[23] - sorted[22]));
}

({int key, double strength}) _key(Float32List x, int sr) =>
    keyFromChroma(chroma(x, sr));

/// Position of a key on the Camelot wheel: number 1..12 and A (minor) or B
/// (major). Neighbours on the wheel mix well.
({int number, bool major}) camelot(int key) {
  final tonic = key % 12;
  final major = key < 12;
  // C major = 8B; each fifth up adds one. A minor (relative of C) = 8A.
  final ref = major ? tonic : (tonic + 3) % 12;
  final number = ((ref * 7) % 12 + 7) % 12 + 1;
  return (number: number, major: major);
}

/// How far apart two keys sound (0 = same or relative; 1 = a fifth away or
/// the relative of one; more = worse).
int keyDistance(int a, int b) {
  final ca = camelot(a), cb = camelot(b);
  var d = (ca.number - cb.number).abs();
  d = min(d, 12 - d);
  return d + (ca.major == cb.major ? 0 : (d == 0 ? 0 : 1));
}

/// Semitones (-3..+3) to move key [b] so it sits best with [a]: the
/// smallest move that makes them the same key, relatives or neighbours on
/// the wheel.
int bestShift(int a, int b, {int maxShift = 3}) {
  var best = 0;
  var bestCost = 1e9;
  for (var s = -maxShift; s <= maxShift; s++) {
    final shifted = (b % 12 + s + 12) % 12 + (b >= 12 ? 12 : 0);
    final d = keyDistance(a, shifted);
    // Every semitone moved costs a little sound quality.
    final cost = d * 1.0 + s.abs() * 0.3;
    if (cost < bestCost - 1e-9) {
      bestCost = cost;
      best = s;
    }
  }
  return best;
}
