import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart' show fft;
import 'rhythm.dart' show RhythmInfo, keyFromChroma, trackBeats;

/// What the studio mashup needs to know about one song, measured on its
/// separated parts: where every bar starts (on the drums, so live
/// recordings that drift keep their real bars), its key, and per bar the
/// chords of its music, the notes its voice sings and how loud each part
/// is.
class MashupMap {
  MashupMap({
    required this.bars,
    required this.steady,
    required this.key,
    required this.keyStrength,
    required this.harm,
    required this.voc,
    required this.vact,
    required this.energy,
    required this.sung,
    required this.edb,
  });

  /// Start of every bar in seconds, and the end of the last one.
  final List<double> bars;

  /// The tempo never changes (studio recording): the bars can be stretched
  /// as one piece. Otherwise each bar is fitted on its own.
  final bool steady;

  /// 0..11 major, 12..23 minor (as in rhythm.dart).
  final int key;
  final double keyStrength;

  /// Per bar: pitch classes of the music (bass and chords) and of the voice
  /// (weighted by how loud it sings), each of length 1.
  final List<Float64List> harm, voc;

  /// Per bar: level of the voice and of the whole song (RMS), whether it is
  /// sung, and the level in dB under the loud bars.
  final Float64List vact, energy, edb;
  final List<bool> sung;

  int get barCount => bars.length - 1;
  double get bpm {
    if (bars.length < 2) return 120;
    final d = [for (var i = 1; i < bars.length; i++) bars[i] - bars[i - 1]]
      ..sort();
    return 240 / d[d.length ~/ 2];
  }

  int get tonic => key % 12;
  bool get major => key < 12;
  String get keyName =>
      '${RhythmInfo.noteNames[tonic]} ${major ? 'mayor' : 'menor'}';

  Map<String, dynamic> toJson() => {
    'bars': [for (final b in bars) double.parse(b.toStringAsFixed(4))],
    'steady': steady,
    'key': key,
    'keyStrength': keyStrength,
    'harm': [for (final c in harm) _round(c)],
    'voc': [for (final c in voc) _round(c)],
    'vact': _round(vact, 6),
    'energy': _round(energy, 6),
    'sung': sung,
    'edb': _round(edb, 2),
  };

  static List<double> _round(List<double> v, [int d = 3]) => [
    for (final x in v) double.parse(x.toStringAsFixed(d)),
  ];

  static MashupMap fromJson(Map<String, dynamic> j) {
    List<double> nums(Object? o) => [
      for (final v in o as List) (v as num).toDouble(),
    ];
    return MashupMap(
      bars: nums(j['bars']),
      steady: j['steady'] as bool,
      key: j['key'] as int,
      keyStrength: (j['keyStrength'] as num).toDouble(),
      harm: [for (final c in j['harm'] as List) Float64List.fromList(nums(c))],
      voc: [for (final c in j['voc'] as List) Float64List.fromList(nums(c))],
      vact: Float64List.fromList(nums(j['vact'])),
      energy: Float64List.fromList(nums(j['energy'])),
      sung: [for (final v in j['sung'] as List) v as bool],
      edb: Float64List.fromList(nums(j['edb'])),
    );
  }
}

const _sr = 22050; // analysis rate
const _chromaRate = 11025; // finer bins for low notes
const _chromaN = 4096, _chromaHop = 512;

/// Analyses one song from its parts on disk (16-bit stereo raw at
/// [rate]): [voicePath] the voice, [musicPath] everything else and
/// [drumsPath] the drums of that music. Null if it is too short.
MashupMap? analyzeMashup({
  required String voicePath,
  required String musicPath,
  required String drumsPath,
  int rate = 44100,
}) {
  final voice = _mono(voicePath, rate);
  final music = _mono(musicPath, rate);
  final drums = _mono(drumsPath, rate);
  final n = min(voice.length, min(music.length, drums.length));
  if (n < _sr * 8) return null;
  final harmony = Float32List(n), mix = Float32List(n);
  for (var i = 0; i < n; i++) {
    harmony[i] = music[i] - drums[i];
    mix[i] = music[i] + voice[i];
  }
  return analyzeMashupParts(
    voice: Float32List.sublistView(voice, 0, n),
    drums: Float32List.sublistView(drums, 0, n),
    harmony: harmony,
    mix: mix,
  );
}

/// [analyzeMashup] on mono parts at 22.05 kHz.
MashupMap? analyzeMashupParts({
  required Float32List voice,
  required Float32List drums,
  required Float32List harmony,
  required Float32List mix,
}) {
  final n = mix.length;
  // Beats from the drums, unless the song hardly has any.
  final drumShare = sqrt(_meanSq(drums) / (_meanSq(mix) + 1e-12));
  final useDrums = drumShare > 0.12;
  final on = _onsets(useDrums ? drums : mix);
  final rate = on.rate;
  final env = on.env;
  if (env.length < rate * 8) return null;
  final period = _tempo(env, rate);
  final tracked = [
    for (final f in trackBeats(env, period)) f / rate + _onsetDelay,
  ];
  if (tracked.length < 16) return null;
  var (beats, steady) = _gridFit(env, rate, tracked);
  // Counted between 70 and 160 BPM.
  var beat = _median([
    for (var i = 1; i < beats.length; i++) beats[i] - beats[i - 1],
  ]);
  if (60 / beat > 160) {
    beats = [for (var i = 0; i < beats.length; i += 2) beats[i]];
    beat *= 2;
  } else if (60 / beat < 70) {
    beats = [
      for (var i = 0; i < beats.length; i++) ...[
        beats[i],
        if (i + 1 < beats.length) (beats[i] + beats[i + 1]) / 2,
      ],
    ];
    beat /= 2;
  }
  final dur = n / _sr;
  beats = [
    for (final b in beats)
      if (b < dur) b,
  ];

  // Pitch classes of the music and the voice, ~21 frames a second.
  final hc = _chromaFrames(_decimate(harmony), 30, 2000);
  final vcf = _chromaFrames(_decimate(voice), 80, 3000);
  final vrms = _frameRms(_decimate(voice));
  int frameAt(double t) =>
      (t * _chromaRate / _chromaHop).round().clamp(0, hc.frames);

  // Downbeat: the beat of every four with the most kicks and chord changes.
  final low = useDrums ? on.low : _onsets(harmony).low;
  final beatChroma = <Float64List>[];
  for (var i = 0; i < beats.length; i++) {
    final a = frameAt(beats[i]);
    final b = i + 1 < beats.length ? frameAt(beats[i + 1]) : a + 4;
    beatChroma.add(hc.mean(a, max(a + 1, b)));
  }
  // Each candidate scored on kicks, chord changes and section changes
  // (where the level, the chords or the voice change for good, which tells
  // the first beat from the third), each relative to the other candidates.
  final nbt = beats.length;
  final beatDb = Float64List(nbt), beatVoice = Float64List(nbt);
  for (var i = 0; i < nbt; i++) {
    final a = (beats[i] * _sr).round();
    final b = i + 1 < nbt ? (beats[i + 1] * _sr).round() : min(n, a + 8000);
    beatDb[i] = 20 * log(_rms(mix, a, min(n, b)) + 1e-6) / ln10;
    beatVoice[i] = _rms(voice, a, min(n, b));
  }
  final vTop = _percentile(beatVoice, 95) + 1e-9;
  final kickP = Float64List(4), changeP = Float64List(4);
  final sectionP = Float64List(4);
  for (var p = 0; p < 4; p++) {
    var kn = 0, cn = 0, sn = 0;
    for (var i = p; i < nbt; i += 4) {
      final f = (beats[i] * rate).round();
      if (f >= 0 && f < low.length) {
        kickP[p] += max(
          low[f],
          max(f > 0 ? low[f - 1] : 0, f + 1 < low.length ? low[f + 1] : 0),
        );
        kn++;
      }
      if (i >= 1) {
        changeP[p] += 1 - _cos(beatChroma[i - 1], beatChroma[i]);
        cn++;
      }
      if (i >= 8 && i + 8 <= nbt) {
        var e0 = 0.0, e1 = 0.0, v0 = 0.0, v1 = 0.0;
        final c0 = Float64List(12), c1 = Float64List(12);
        for (var k = 0; k < 8; k++) {
          e0 += beatDb[i - 8 + k] / 8;
          e1 += beatDb[i + k] / 8;
          v0 += min(1.0, beatVoice[i - 8 + k] / vTop) / 8;
          v1 += min(1.0, beatVoice[i + k] / vTop) / 8;
          for (var c = 0; c < 12; c++) {
            c0[c] += beatChroma[i - 8 + k][c];
            c1[c] += beatChroma[i + k][c];
          }
        }
        final nov = (e1 - e0).abs() / 6 + (1 - _cos(c0, c1)) + (v1 - v0).abs();
        sectionP[p] += nov * nov;
        sn++;
      }
    }
    kickP[p] /= max(1, kn);
    changeP[p] /= max(1, cn);
    sectionP[p] /= max(1, sn);
  }
  double rel(Float64List v, int p) {
    final m = (v[0] + v[1] + v[2] + v[3]) / 4;
    return m > 0 ? v[p] / m : 1;
  }

  var phase = 0;
  var bestScore = -1e9;
  for (var p = 0; p < 4; p++) {
    final s = rel(kickP, p) + rel(changeP, p) + 0.5 * rel(sectionP, p);
    mashupLog?.call(
      'phase $p: kick ${rel(kickP, p).toStringAsFixed(2)} change '
      '${rel(changeP, p).toStringAsFixed(2)} section '
      '${rel(sectionP, p).toStringAsFixed(2)}',
    );
    if (s > bestScore) {
      bestScore = s;
      phase = p;
    }
  }
  final bars = [for (var i = phase; i < beats.length; i += 4) beats[i]];
  final nb = bars.length - 1;
  if (nb < 8) return null;

  // Per bar.
  final harm = <Float64List>[], voc = <Float64List>[];
  final vact = Float64List(nb), energy = Float64List(nb);
  for (var i = 0; i < nb; i++) {
    final fa = frameAt(bars[i]), fb = max(fa + 1, frameAt(bars[i + 1]));
    harm.add(_unit(hc.mean(fa, fb)));
    final w = Float64List(fb - fa);
    for (var k = fa; k < fb; k++) {
      final r = k < vrms.length ? vrms[k] : 0.0;
      w[k - fa] = r * r;
    }
    voc.add(_unit(vcf.weighted(fa, fb, w)));
    final sa = (bars[i] * _sr).round(),
        sb = min(n, (bars[i + 1] * _sr).round());
    vact[i] = _rms(voice, sa, sb);
    energy[i] = _rms(mix, sa, sb);
  }
  final vpk = _percentile(vact, 95) + 1e-9;
  final sung = [for (final v in vact) 20 * log(v / vpk + 1e-9) / ln10 > -18];
  final epk = _percentile(energy, 95) + 1e-9;
  final edb = Float64List.fromList([
    for (final e in energy) 20 * log(e / epk + 1e-9) / ln10,
  ]);
  final total = Float64List(12);
  for (final c in harm) {
    for (var k = 0; k < 12; k++) {
      total[k] += c[k];
    }
  }
  final key = keyFromChroma(total);
  return MashupMap(
    bars: bars,
    steady: steady,
    key: key.key,
    keyStrength: key.strength,
    harm: harm,
    voc: voc,
    vact: vact,
    energy: energy,
    sung: sung,
    edb: edb,
  );
}

/// The beat period in onset frames: the lag (60..200 BPM) whose multiples
/// (1 to 4 times) repeat the onsets best, with a mild preference for the
/// speeds songs are usually counted at. On the normalised autocorrelation
/// (mean taken away), so the comb is not won by a steady background.
double _tempo(Float64List env, double rate) {
  final n = env.length;
  var mean = 0.0;
  for (final v in env) {
    mean += v;
  }
  mean /= n;
  final x = Float64List(n);
  var e0 = 0.0;
  for (var i = 0; i < n; i++) {
    x[i] = env[i] - mean;
    e0 += x[i] * x[i];
  }
  final minLag = (rate * 60 / 200).floor();
  final maxLag = (rate * 60 / 60).ceil();
  final ac = Float64List(maxLag * 4 + 3);
  for (var lag = 1; lag < ac.length && lag < n; lag++) {
    var s = 0.0;
    for (var i = lag; i < n; i++) {
      s += x[i] * x[i - lag];
    }
    ac[lag] = e0 > 0 ? s / e0 : 0;
  }
  double peak(double lag) {
    final i = lag.round();
    var m = -1.0;
    for (var d = -1; d <= 1; d++) {
      if (i + d > 0 && i + d < ac.length) m = max(m, ac[i + d]);
    }
    return m;
  }

  var best = minLag.toDouble();
  var bestScore = -1e9;
  for (var lag = minLag; lag <= maxLag; lag++) {
    final bpm = 60 * rate / lag;
    final oct = log(bpm / 110) / ln2;
    final prior = exp(-0.5 * oct * oct);
    var comb = 0.0;
    for (var k = 1; k <= 4; k++) {
      comb += peak(lag * k.toDouble());
    }
    final score = comb / 4 * (0.7 + 0.3 * prior);
    if (score > bestScore) {
      bestScore = score;
      best = lag.toDouble();
    }
  }
  final i = best.toInt();
  if (i > 1 && i + 1 < ac.length) {
    final a = ac[i - 1], b = ac[i], c = ac[i + 1];
    final d = a - 2 * b + c;
    if (d < 0) best += (0.5 * (a - c) / d).clamp(-0.5, 0.5);
  }
  mashupLog?.call('tempo ${(60 * rate / best).toStringAsFixed(1)} bpm');
  return best;
}

/// Debug output of the analysis (tests).
void Function(String)? mashupLog;

/// A hit peaks in [_onsets] this long before it sounds (the frame is
/// centred on its time and the hit enters it from its end).
const _onsetDelay = 0.036;
const _onsetHop = 256;

/// Onset strength like librosa's: the rise of a log spectrum on a mel-like
/// scale, averaged over its bands, every 256 samples (86 a second); [low]
/// is the same below 150 Hz (kicks and bass notes).
({Float64List env, Float64List low, double rate}) _onsets(Float32List x) {
  const n = 2048, bands = 64;
  final frames = x.length ~/ _onsetHop + 1;
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / n);
  }
  // Band edges evenly spaced in mel from 30 Hz to 8 kHz.
  double mel(double f) => 2595 * log(1 + f / 700) / ln10;
  double hz(double m) => 700 * (pow(10, m / 2595) - 1);
  final edges = [
    for (var b = 0; b <= bands; b++)
      (hz(mel(30) + (mel(8000) - mel(30)) * b / bands) * n / _sr).round(),
  ];
  final lowTop = (150 * n / _sr).ceil();
  final re = Float64List(n), im = Float64List(n);
  var prev = Float64List(bands), cur = Float64List(bands);
  var prevLow = 0.0;
  final env = Float64List(frames), low = Float64List(frames);
  var top = -1e9;
  final db = Float64List(frames * bands);
  final lowMag = Float64List(frames);
  for (var f = 0; f < frames; f++) {
    final start = f * _onsetHop - n ~/ 2;
    for (var i = 0; i < n; i++) {
      final j = start + i;
      re[i] = j >= 0 && j < x.length ? x[j] * window[i] : 0.0;
      im[i] = 0;
    }
    fft(re, im);
    for (var b = 0; b < bands; b++) {
      var e = 0.0;
      final hi = max(edges[b] + 1, edges[b + 1]);
      for (var k = edges[b]; k < hi; k++) {
        e += re[k] * re[k] + im[k] * im[k];
      }
      final v = 10 * log(e / (hi - edges[b]) + 1e-10) / ln10;
      db[f * bands + b] = v;
      if (v > top) top = v;
    }
    var e = 0.0;
    for (var k = 1; k <= lowTop; k++) {
      e += re[k] * re[k] + im[k] * im[k];
    }
    lowMag[f] = sqrt(e);
  }
  // 80 dB below the loudest, like librosa.
  final floor = top - 80;
  for (var f = 0; f < frames; f++) {
    var s = 0.0;
    for (var b = 0; b < bands; b++) {
      cur[b] = max(floor, db[f * bands + b]);
      if (f > 0) s += max(0.0, cur[b] - prev[b]);
    }
    env[f] = s / bands;
    final l = lowMag[f];
    low[f] = f > 0 ? max(0.0, l - prevLow) : 0;
    prevLow = l;
    final t = prev;
    prev = cur;
    cur = t;
  }
  return (env: env, low: low, rate: _sr / _onsetHop);
}

/// A constant-tempo grid fitted to the onsets, to the sample; or the
/// tracker's beats if the song really drifts (a live recording).
(List<double>, bool) _gridFit(
  Float64List env,
  double rate,
  List<double> tracked,
) {
  // Slightly smoothed onsets.
  final n = env.length;
  final o = Float64List(n);
  const k = [0.054, 0.242, 0.399, 0.242, 0.054];
  for (var i = 0; i < n; i++) {
    var s = 0.0;
    for (var d = -2; d <= 2; d++) {
      final j = i + d;
      if (j >= 0 && j < n) s += env[j] * k[d + 2];
    }
    o[i] = s;
  }
  final tEnd = n / rate;
  final p0 = _median([
    for (var i = 1; i < tracked.length; i++) tracked[i] - tracked[i - 1],
  ]);
  double score(double p, double phi) {
    var s = 0.0;
    var m = 0;
    for (var t = phi; t < tEnd; t += p) {
      final f = (t - _onsetDelay) * rate;
      if (f < 0) continue;
      final fi = f.floor();
      if (fi + 1 >= n) break;
      final fr = f - fi;
      s += o[fi] * (1 - fr) + o[fi + 1] * fr;
      m++;
    }
    return m > 0 ? s / m : 0;
  }

  var best = (-1.0, p0, 0.0);
  for (var i = 0; i <= 160; i++) {
    final p = p0 * (0.98 + 0.04 * i / 160);
    for (var j = 0; j < 120; j++) {
      final phi = p * j / 120;
      final s = score(p, phi);
      if (s > best.$1) best = (s, p, phi);
    }
  }
  final (_, pc, phic) = best;
  for (var i = 0; i <= 40; i++) {
    final p = pc * (0.999 + 0.002 * i / 40);
    for (var j = 0; j <= 40; j++) {
      final phi = phic - 0.02 + 0.04 * j / 40;
      final s = score(p, phi);
      if (s > best.$1) best = (s, p, phi);
    }
  }
  final (_, p, phi) = best;
  final grid = <double>[
    for (var t = phi - (phi / p).floor() * p; t < tEnd; t += p) t,
  ];
  // Drift (a live recording): stretches where the tracker's beats are far
  // from the grid and land on clearly stronger onsets than the grid's. Where
  // both are weak (a break without drums) the tracker may just wander.
  double at(double t) {
    final f = (t - _onsetDelay) * rate;
    if (f < 0) return 0;
    final fi = f.floor();
    if (fi + 1 >= n) return 0;
    final fr = f - fi;
    return o[fi] * (1 - fr) + o[fi + 1] * fr;
  }

  final far = <bool>[];
  final gridAt = <double>[];
  var g = 0;
  for (final b in tracked) {
    while (g + 1 < grid.length && grid[g + 1] <= b) {
      g++;
    }
    var near = grid[g];
    if (g + 1 < grid.length && (grid[g + 1] - b).abs() < (near - b).abs()) {
      near = grid[g + 1];
    }
    far.add((near - b).abs() > 0.06);
    gridAt.add(near);
  }
  var drifting = 0, windows = 0;
  for (var i = 0; i + 16 <= tracked.length; i += 8) {
    var f = 0;
    var st = 0.0, sg = 0.0;
    for (var j = i; j < i + 16; j++) {
      if (far[j]) f++;
      st += at(tracked[j]);
      sg += at(gridAt[j]);
    }
    windows++;
    if (f >= 8 && st > 1.3 * sg) drifting++;
  }
  mashupLog?.call(
    'grid ${(60 / p).toStringAsFixed(2)} bpm; far beats '
    '${far.where((f) => f).length}/${far.length}; drifting windows '
    '$drifting/$windows',
  );
  if (windows > 0 && drifting / windows > 0.15) return (tracked, false);
  return (grid, true);
}

// ------------------------------------------------------------- helpers

/// Mono floats at 22.05 kHz from 16-bit stereo raw at [rate].
Float32List _mono(String path, int rate) {
  final bytes = File(path).readAsBytesSync();
  final pcm = Int16List.sublistView(bytes, 0, bytes.length ~/ 4 * 4);
  final step = max(1, (rate / _sr).round());
  final n = pcm.length ~/ 2 ~/ step;
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    var s = 0;
    for (var k = 0; k < step; k++) {
      final j = 2 * (i * step + k);
      s += pcm[j] + pcm[j + 1];
    }
    out[i] = s / (65536.0 * step);
  }
  return out;
}

/// Half the rate (pairs averaged: enough for pitch below 4 kHz).
Float32List _decimate(Float32List x) {
  final out = Float32List(x.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = 0.5 * (x[2 * i] + x[2 * i + 1]);
  }
  return out;
}

class _Chroma {
  _Chroma(this.data, this.frames);
  final Float64List data; // frames x 12, each frame scaled to max 1
  final int frames;

  Float64List mean(int a, int b) {
    final out = Float64List(12);
    final hi = min(b, frames);
    for (var f = a; f < hi; f++) {
      for (var k = 0; k < 12; k++) {
        out[k] += data[f * 12 + k];
      }
    }
    return out;
  }

  Float64List weighted(int a, int b, Float64List w) {
    final out = Float64List(12);
    var ws = 0.0;
    final hi = min(b, frames);
    for (var f = a; f < hi; f++) {
      final wf = w[f - a];
      ws += wf;
      for (var k = 0; k < 12; k++) {
        out[k] += data[f * 12 + k] * wf;
      }
    }
    if (ws > 0) {
      for (var k = 0; k < 12; k++) {
        out[k] /= ws;
      }
    }
    return out;
  }
}

/// Pitch classes frame by frame (frames centred every [_chromaHop]
/// samples of 11.025 kHz audio), counting [lo]..[hi] Hz. Each bin goes to
/// the nearest semitone, less the further it is from it.
_Chroma _chromaFrames(Float32List x, double lo, double hi) {
  const n = _chromaN;
  final frames = x.length ~/ _chromaHop + 1;
  final out = Float64List(frames * 12);
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / n);
  }
  final kLo = max(1, (lo * n / _chromaRate).ceil());
  final kHi = min(n ~/ 2 - 1, (hi * n / _chromaRate).floor());
  final pc = Int32List(kHi + 1);
  final wt = Float64List(kHi + 1);
  for (var k = kLo; k <= kHi; k++) {
    final semis = 12 * log(k * _chromaRate / n / 261.6256) / ln2;
    final near = semis.roundToDouble();
    pc[k] = (near.toInt() % 12 + 12) % 12;
    final c = cos(pi * (semis - near));
    wt[k] = c * c;
  }
  final re = Float64List(n), im = Float64List(n);
  for (var f = 0; f < frames; f++) {
    final start = f * _chromaHop - n ~/ 2;
    var any = false;
    for (var i = 0; i < n; i++) {
      final j = start + i;
      final v = j >= 0 && j < x.length ? x[j] : 0.0;
      if (v != 0) any = true;
      re[i] = v * window[i];
      im[i] = 0;
    }
    if (!any) continue;
    fft(re, im);
    final base = f * 12;
    for (var k = kLo; k <= kHi; k++) {
      out[base + pc[k]] += wt[k] * sqrt(re[k] * re[k] + im[k] * im[k]);
    }
    var m = 0.0;
    for (var c = 0; c < 12; c++) {
      m = max(m, out[base + c]);
    }
    if (m > 1e-6) {
      for (var c = 0; c < 12; c++) {
        out[base + c] /= m;
      }
    } else {
      out.fillRange(base, base + 12, 0);
    }
  }
  return _Chroma(out, frames);
}

/// RMS of the frames of [_chromaFrames].
Float64List _frameRms(Float32List x) {
  final frames = x.length ~/ _chromaHop + 1;
  final out = Float64List(frames);
  for (var f = 0; f < frames; f++) {
    final a = max(0, f * _chromaHop - _chromaN ~/ 4);
    final b = min(x.length, f * _chromaHop + _chromaN ~/ 4);
    out[f] = b > a ? _rms(x, a, b) : 0;
  }
  return out;
}

double _meanSq(Float32List x) {
  var s = 0.0;
  for (final v in x) {
    s += v * v;
  }
  return x.isEmpty ? 0 : s / x.length;
}

double _rms(Float32List x, int a, int b) {
  if (b <= a) return 0;
  var s = 0.0;
  for (var i = a; i < b; i++) {
    s += x[i] * x[i];
  }
  return sqrt(s / (b - a) + 1e-12);
}

double _median(List<double> v) {
  if (v.isEmpty) return 0.5;
  final s = List.of(v)..sort();
  return s[s.length ~/ 2];
}

double _percentile(List<double> v, double q) {
  final s = List.of(v)..sort();
  if (s.isEmpty) return 0;
  final pos = (s.length - 1) * q / 100;
  final i = pos.floor();
  final t = pos - i;
  return i + 1 < s.length ? s[i] * (1 - t) + s[i + 1] * t : s[i];
}

double _cos(Float64List a, Float64List b) {
  var d = 0.0, na = 0.0, nb = 0.0;
  for (var k = 0; k < 12; k++) {
    d += a[k] * b[k];
    na += a[k] * a[k];
    nb += b[k] * b[k];
  }
  return d / (sqrt(na * nb) + 1e-9);
}

Float64List _unit(Float64List c) {
  var s = 0.0;
  for (final v in c) {
    s += v * v;
  }
  final r = sqrt(s) + 1e-9;
  return Float64List.fromList([for (final v in c) v / r]);
}
