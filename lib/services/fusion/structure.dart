import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart' show fft;
import 'rhythm.dart';
import 'stem_stats.dart';

/// What a part of a song is, as the fusion uses it.
enum SectionKind { intro, verse, chorus, bridge, instrumental, outro }

/// One part of a song: whole bars from [startBar] to [endBar] (not
/// included).
class SongSection {
  const SongSection({
    required this.startBar,
    required this.endBar,
    required this.kind,
    required this.group,
    required this.energy,
    required this.voice,
    required this.key,
  });

  final int startBar, endBar;
  final SectionKind kind;

  /// Sections with the same group sound alike (a chorus and its repeats).
  final int group;

  /// How strong it is within its song, 0..1.
  final double energy;

  /// How much of it has the voice singing, 0..1.
  final double voice;

  /// Its own key (0..23, see [RhythmInfo.key]), or -1 when unclear.
  final int key;

  int get bars => endBar - startBar;

  bool get sung => voice >= 0.3;

  SongSection copyWith({SectionKind? kind}) => SongSection(
    startBar: startBar,
    endBar: endBar,
    kind: kind ?? this.kind,
    group: group,
    energy: energy,
    voice: voice,
    key: key,
  );

  Map<String, dynamic> toJson() => {
    's': startBar,
    'e': endBar,
    'k': kind.name,
    'g': group,
    'en': energy,
    'v': voice,
    'key': key,
  };

  static SongSection fromJson(Map<String, dynamic> j) => SongSection(
    startBar: (j['s'] as num).toInt(),
    endBar: (j['e'] as num).toInt(),
    kind: SectionKind.values.firstWhere(
      (k) => k.name == j['k'],
      orElse: () => SectionKind.verse,
    ),
    group: (j['g'] as num?)?.toInt() ?? 0,
    energy: (j['en'] as num?)?.toDouble() ?? 0.5,
    voice: (j['v'] as num?)?.toDouble() ?? 0,
    key: (j['key'] as num?)?.toInt() ?? -1,
  );
}

/// A song's bars and parts: where each bar starts, how strong each bar is,
/// whether the voice sings in it, and the parts (intro, verses, choruses…)
/// they make up.
class SongMap {
  SongMap({
    required this.bpm,
    required this.firstBar,
    required this.bars,
    required this.sections,
    required this.barEnergy,
    required this.barVoice,
    required this.key,
  });

  final double bpm;

  /// Time of the first downbeat, in seconds.
  final double firstBar;

  /// Whole bars from [firstBar].
  final int bars;
  final List<SongSection> sections;

  /// Per bar: loudness 0..1 within the song, and share of it sung.
  final Float32List barEnergy, barVoice;

  /// The song's key.
  final int key;

  double get beatSec => 60 / bpm;
  double get barSec => 4 * beatSec;

  /// Time where bar [bar] starts (fractions allowed).
  double barTime(num bar) => firstBar + bar * barSec;

  Iterable<SongSection> of(SectionKind k) => sections.where((s) => s.kind == k);

  /// Section kinds in order, for descriptions and tests ("intro verse…").
  String get summary =>
      sections.map((s) => '${s.kind.name}:${s.bars}').join(' ');

  Map<String, dynamic> toJson() => {
    'bpm': bpm,
    'first': firstBar,
    'bars': bars,
    'key': key,
    'sections': [for (final s in sections) s.toJson()],
    'energy': [for (final e in barEnergy) (e * 1000).round()],
    'voice': [for (final v in barVoice) (v * 1000).round()],
  };

  static SongMap fromJson(Map<String, dynamic> j) {
    Float32List floats(Object? l) => Float32List.fromList([
      for (final v in (l as List? ?? const [])) (v as num) / 1000,
    ]);
    return SongMap(
      bpm: (j['bpm'] as num).toDouble(),
      firstBar: (j['first'] as num).toDouble(),
      bars: (j['bars'] as num).toInt(),
      key: (j['key'] as num?)?.toInt() ?? 0,
      sections: [
        for (final s in (j['sections'] as List))
          SongSection.fromJson((s as Map).cast<String, dynamic>()),
      ],
      barEnergy: floats(j['energy']),
      barVoice: floats(j['voice']),
    );
  }
}

/// Finds the bars and parts of a song.
///
/// [mono] is the song's music without the voice (or the whole song) at
/// [rate] (about 11 kHz is plenty); [voice] says where the voice sings.
///  1. One spectrum per beat: chroma (which notes sound), the balance of
///     lows to highs (timbre) and the level.
///  2. The downbeat: of the four beats of a bar, the one where the chords
///     change and the bass hits.
///  3. Per bar, how much each bar resembles every other (self-similarity)
///     and where the song changes (novelty with a checkerboard kernel, plus
///     the voice coming in or out and jumps in level).
///  4. Boundaries on the 4-bar phrase grid where the change is strongest;
///     parts of 4 to 16 bars.
///  5. Parts that resemble each other form a group; the strongest sung
///     group that repeats is the chorus, the rest is named by its place,
///     level and voice.
SongMap analyzeStructure({
  required Float32List mono,
  required int rate,
  required RhythmInfo rhythm,
  StemStats? voice,
  Float32List? voiceMono,
}) {
  // Bars of 1.6 to 3.4 s: a beat counted double (or half) is taken in
  // pairs (or halves), so parts of 8 or 16 bars last what parts last.
  var bpm = rhythm.bpm;
  while (bpm > 150) {
    bpm /= 2;
  }
  while (bpm < 70) {
    bpm *= 2;
  }
  final period = 60 / bpm;
  final dur = mono.length / rate;
  List<double> grid(double from) => [
    for (var t = from; t + period <= dur; t += period) t,
  ];
  var beats = grid(rhythm.beatSec);
  if (beats.length < 16) {
    return _single(rhythm, dur, voice);
  }
  // Beats taken in pairs: on the beats, or between them? The grid on the
  // beats is where the hits are (sound rises right after it).
  final pairs = (rhythm.bpm / bpm).round();
  if (pairs >= 2) {
    final w = (0.07 * rate).round();
    double attack(List<double> g) {
      var s = 0.0;
      for (final t in g) {
        final c = (t * rate).round();
        var after = 0.0, before = 0.0;
        for (var i = 0; i < w; i++) {
          if (c + i < mono.length) after += mono[c + i] * mono[c + i];
          if (c - w + i >= 0) before += mono[c - w + i] * mono[c - w + i];
        }
        s += max(0.0, after - before);
      }
      return s / max(1, g.length);
    }

    var best = attack(beats);
    for (var j = 1; j < pairs; j++) {
      final other = grid(rhythm.beatSec + j * rhythm.beatPeriod);
      final s = attack(other);
      if (s > best) {
        best = s;
        beats = other;
      }
    }
  }
  final f = _beatFeatures(mono, rate, beats, period);
  // The tune: the voice's notes, so a verse and a chorus over the same
  // chords still tell apart.
  final fv = voiceMono == null
      ? null
      : _beatFeatures(voiceMono, rate, beats, period);
  final phase = _downbeatPhase(f);
  final nBars = (beats.length - phase) ~/ 4;
  if (nBars < 4) return _single(rhythm, dur, voice);
  final firstBar = beats[phase];
  final barSec = 4 * period;

  // Per bar: chroma, timbre, level, voice.
  final chroma = List.generate(nBars, (_) => Float64List(12));
  final tune = List.generate(nBars, (_) => Float64List(12));
  final timbre = List.generate(nBars, (_) => Float64List(_bands));
  final level = Float64List(nBars);
  final sung = Float32List(nBars);
  for (var b = 0; b < nBars; b++) {
    for (var k = 0; k < 4; k++) {
      final i = phase + b * 4 + k;
      for (var c = 0; c < 12; c++) {
        chroma[b][c] += f.chroma[i][c];
        if (fv != null) tune[b][c] += fv.chroma[i][c] * fv.rms[i];
      }
      for (var c = 0; c < _bands; c++) {
        timbre[b][c] += f.timbre[i][c] / 4;
      }
      // The whole mix: a chorus is often stronger in the voice only.
      level[b] += f.rms[i] * f.rms[i] / 4;
      if (fv != null) level[b] += fv.rms[i] * fv.rms[i] / 4;
    }
    _normalize(chroma[b]);
    _normalize(tune[b]);
    level[b] = 10 * log(level[b] + 1e-12) / ln10;
    if (voice != null) {
      sung[b] = _sungShare(voice, firstBar + b * barSec, barSec);
    }
  }
  final energy = _relative(level);

  // Timbre standardised per band, so each band counts the same.
  for (var c = 0; c < _bands; c++) {
    var m = 0.0, s = 0.0;
    for (var b = 0; b < nBars; b++) {
      m += timbre[b][c];
    }
    m /= nBars;
    for (var b = 0; b < nBars; b++) {
      s += (timbre[b][c] - m) * (timbre[b][c] - m);
    }
    s = sqrt(s / nBars) + 1e-6;
    for (var b = 0; b < nBars; b++) {
      timbre[b][c] = (timbre[b][c] - m) / s;
    }
  }

  // How alike two bars are in notes: the chords, and the tune when both
  // are sung (one sung and the other not: different).
  double notes(int i, int j) {
    var dc = 0.0;
    for (var c = 0; c < 12; c++) {
      dc += chroma[i][c] * chroma[j][c];
    }
    if (fv == null) return dc;
    final si = sung[i] >= 0.3, sj = sung[j] >= 0.3;
    if (!si && !sj) return dc;
    if (si != sj) return 0.5 * dc;
    var dt = 0.0;
    for (var c = 0; c < 12; c++) {
      dt += tune[i][c] * tune[j][c];
    }
    return 0.5 * dc + 0.5 * dt;
  }

  // Self-similarity of bars.
  final sim = List.generate(nBars, (_) => Float64List(nBars));
  for (var i = 0; i < nBars; i++) {
    for (var j = i; j < nBars; j++) {
      final dc = notes(i, j);
      var dt = 0.0;
      for (var c = 0; c < _bands; c++) {
        final d = timbre[i][c] - timbre[j][c];
        dt += d * d;
      }
      final st = exp(-dt / (2 * _bands));
      final sv = 1 - (sung[i] - sung[j]).abs();
      final v = 0.5 * dc + 0.3 * st + 0.2 * sv;
      sim[i][j] = v;
      sim[j][i] = v;
    }
  }

  // Where the song changes: the four bars before against the four after,
  // in chords (bar by bar, and as a whole), sound, level and voice. Each
  // measure is scaled by how much it moves in this song, so a song that
  // only changes chords still finds its parts.
  double mean(Float32List x, int from, int to) {
    var s = 0.0, c = 0;
    for (var i = max(0, from); i < min(nBars, to); i++) {
      s += x[i];
      c++;
    }
    return c == 0 ? 0 : s / c;
  }

  // Chords bar by bar: bar b-L+k against bar b+k. With L = 8 too, so a
  // verse whose chords go round every eight bars is not split in half.
  double aligned(int b, int lag) {
    var d = 0.0, c = 0;
    for (var k = 0; k < lag; k++) {
      final i = b - lag + k, j = b + k;
      if (i < 0 || j >= nBars) continue;
      d += 1 - notes(i, j);
      c++;
    }
    return c < 2 ? -1 : d / c;
  }

  final measures = List.generate(4, (_) => Float64List(nBars + 1));
  for (var b = 1; b < nBars; b++) {
    final d4 = aligned(b, 4), d8 = aligned(b, 8);
    final seq = d8 < 0 ? max(0.0, d4) : min(max(0.0, d4), d8);
    // Chords as a whole and sound: window means.
    final ca = Float64List(12), cb = Float64List(12);
    final ta = Float64List(_bands), tb = Float64List(_bands);
    for (var k = 1; k <= 4; k++) {
      if (b - k >= 0) {
        for (var c = 0; c < 12; c++) {
          ca[c] += chroma[b - k][c];
        }
        for (var c = 0; c < _bands; c++) {
          ta[c] += timbre[b - k][c] / 4;
        }
      }
      if (b + k - 1 < nBars) {
        for (var c = 0; c < 12; c++) {
          cb[c] += chroma[b + k - 1][c];
        }
        for (var c = 0; c < _bands; c++) {
          tb[c] += timbre[b + k - 1][c] / 4;
        }
      }
    }
    _normalize(ca);
    _normalize(cb);
    var hist = 0.0, td = 0.0;
    for (var c = 0; c < 12; c++) {
      hist += ca[c] * cb[c];
    }
    for (var c = 0; c < _bands; c++) {
      td += (ta[c] - tb[c]) * (ta[c] - tb[c]);
    }
    measures[0][b] = 0.6 * seq + 0.4 * (1 - hist);
    measures[1][b] = sqrt(td / _bands);
    // Level and voice: a change that lasts (two bars and four bars
    // after against before), not a gap between two lines.
    double lasting(Float32List x) => min(
      (mean(x, b, b + 2) - mean(x, b - 2, b)).abs(),
      (mean(x, b, b + 4) - mean(x, b - 4, b)).abs(),
    );
    measures[2][b] = lasting(energy);
    measures[3][b] = lasting(sung);
  }
  final novelty = Float64List(nBars + 1);
  const weights = [1.2, 1.0, 1.0, 0.8];
  for (var m = 0; m < 4; m++) {
    final sorted = Float64List.fromList(measures[m].sublist(1, nBars))..sort();
    // A measure that hardly moves (no voice at all) counts for nothing.
    final scale = max(
      sorted[min(sorted.length - 1, (sorted.length * 0.9).floor())],
      const [0.05, 0.15, 0.08, 0.15][m],
    );
    for (var b = 1; b < nBars; b++) {
      novelty[b] += weights[m] * min(2.0, measures[m][b] / scale) / 4;
    }
  }

  final bounds = _pickBounds(novelty, nBars);
  structureLog?.call(
    'novelty ${[for (var b = 0; b < nBars; b++) '$b:${novelty[b].toStringAsFixed(2)}'].join(' ')}\n'
    'bounds $bounds',
  );

  // Parts, their groups and their names.
  final parts = <(int, int)>[];
  for (var i = 0; i + 1 < bounds.length; i++) {
    parts.add((bounds[i], bounds[i + 1]));
  }
  var groups = _group(parts, sim);
  // Two halves of one part (the same four bars twice) are one part.
  for (var i = parts.length - 1; i > 0; i--) {
    if (groups[i] == groups[i - 1] && parts[i].$2 - parts[i - 1].$1 <= 16) {
      parts[i - 1] = (parts[i - 1].$1, parts[i].$2);
      parts.removeAt(i);
      groups = [...groups]..removeAt(i);
    }
  }
  final sections = _name(parts, groups, energy, sung, chroma, rhythm.key);
  return SongMap(
    bpm: bpm,
    firstBar: firstBar,
    bars: nBars,
    sections: sections,
    barEnergy: energy,
    barVoice: sung,
    key: rhythm.key,
  );
}

const _bands = 8;

/// For tests: where the analysis says what it found.
void Function(String)? structureLog;

class _BeatFeatures {
  _BeatFeatures(int n)
    : chroma = List.generate(n, (_) => Float64List(12)),
      timbre = List.generate(n, (_) => Float64List(_bands)),
      rms = Float64List(n),
      low = Float64List(n);
  final List<Float64List> chroma, timbre;
  final Float64List rms, low;
}

_BeatFeatures _beatFeatures(
  Float32List x,
  int sr,
  List<double> beats,
  double period,
) {
  const n = 4096;
  final out = _BeatFeatures(beats.length);
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (n - 1));
  }
  final re = Float64List(n), im = Float64List(n);
  final lo = max(1, (55 * n / sr).ceil());
  final hi = min(n ~/ 2 - 1, (2000 * n / sr).floor());
  final pc = Int32List(n ~/ 2);
  for (var b = lo; b <= hi; b++) {
    final fr = b * sr / n;
    pc[b] = ((12 * log(fr / 261.6256) / ln2).round() % 12 + 12) % 12;
  }
  // Timbre bands: log-spaced from 60 Hz to 5 kHz (or Nyquist).
  final top = min(5000.0, sr / 2 * 0.95);
  final edges = [
    for (var i = 0; i <= _bands; i++) 60 * pow(top / 60, i / _bands),
  ];
  final band = Int32List(n ~/ 2)..fillRange(0, n ~/ 2, -1);
  for (var b = 1; b < n ~/ 2; b++) {
    final fr = b * sr / n;
    for (var i = 0; i < _bands; i++) {
      if (fr >= edges[i] && fr < edges[i + 1]) band[b] = i;
    }
  }
  final lowTop = max(2, (150 * n / sr).floor());
  final len = (period * sr).round();
  for (var k = 0; k < beats.length; k++) {
    final start = (beats[k] * sr).round();
    // Level over the whole beat.
    var e = 0.0;
    for (var i = start; i < min(x.length, start + len); i++) {
      e += x[i] * x[i];
    }
    out.rms[k] = sqrt(e / max(1, len));
    // One spectrum in the middle of the beat.
    final c = start + len ~/ 2 - n ~/ 2;
    for (var i = 0; i < n; i++) {
      final j = c + i;
      re[i] = j >= 0 && j < x.length ? x[j] * window[i] : 0;
      im[i] = 0;
    }
    fft(re, im);
    final ch = out.chroma[k], tb = out.timbre[k];
    var low = 0.0;
    for (var b = 1; b < n ~/ 2; b++) {
      final p = re[b] * re[b] + im[b] * im[b];
      if (b >= lo && b <= hi) ch[pc[b]] += sqrt(p);
      final bi = band[b];
      if (bi >= 0) tb[bi] += p;
      if (b <= lowTop) low += p;
    }
    for (var i = 0; i < _bands; i++) {
      tb[i] = log(tb[i] + 1e-9);
    }
    _normalize(ch);
    out.low[k] = low;
  }
  return out;
}

/// Which beat of four starts the bars: chords change and the bass hits on
/// the downbeat.
int _downbeatPhase(_BeatFeatures f) {
  final n = f.rms.length;
  final change = Float64List(n);
  for (var k = 1; k < n; k++) {
    var d = 0.0;
    for (var c = 0; c < 12; c++) {
      d += f.chroma[k][c] * f.chroma[k - 1][c];
    }
    change[k] = 1 - d;
  }
  var lowMean = 0.0;
  for (var k = 0; k < n; k++) {
    lowMean += f.low[k];
  }
  lowMean = lowMean / n + 1e-12;
  var best = 0;
  var bestScore = -1e9;
  for (var p = 0; p < 4; p++) {
    var s = 0.0, c = 0;
    for (var k = p == 0 ? 4 : p; k < n; k += 4) {
      s += change[k] + 0.15 * min(3.0, f.low[k] / lowMean);
      c++;
    }
    s /= max(1, c);
    if (s > bestScore) {
      bestScore = s;
      best = p;
    }
  }
  return best;
}

/// Boundaries (bar numbers, 0 and [nBars] included) by dynamic
/// programming: each boundary earns the change there minus a cost, and each
/// part a bonus for its length: 8 and 16 bars are the norm, 4 and 12 fine,
/// 2 and 6 (a phrase stretched or cut short) need a clear change. The first
/// part may have any length (a pickup), and so may the last (the ending).
List<int> _pickBounds(Float64List novelty, int nBars) {
  const cost = 0.3;
  double prior(int len, bool first, bool last) {
    if (len > 16) return double.negativeInfinity;
    if (last) return len < 2 ? -1 : 0;
    if (first) return len % 4 == 0 ? 0 : -0.1;
    return switch (len) {
      8 || 16 => 0,
      4 => -0.05,
      12 => -0.1,
      2 => -0.35,
      1 => -1,
      _ => len.isEven ? -0.3 : -0.6,
    };
  }

  final best = Float64List(nBars + 1)..fillRange(1, nBars + 1, -1e18);
  final from = Int32List(nBars + 1);
  for (var j = 1; j <= nBars; j++) {
    // The change spreads over the bars around it: only its peak counts
    // in full.
    final around = max(novelty[j - 1], j + 1 < nBars ? novelty[j + 1] : 0.0);
    final gain = j < nBars
        ? novelty[j] - cost - 0.5 * max(0.0, around - novelty[j])
        : 0.0;
    for (var i = max(0, j - 16); i < j; i++) {
      if (best[i] <= -1e17) continue;
      final pr = prior(j - i, i == 0, j == nBars);
      final v = best[i] + pr + gain;
      if (v > best[j]) {
        best[j] = v;
        from[j] = i;
      }
    }
  }
  final bounds = <int>[nBars];
  for (var j = nBars; j > 0; j = from[j]) {
    bounds.insert(0, from[j]);
  }
  return bounds;
}

/// Groups parts that sound alike (same chords and sound, bar by bar).
List<int> _group(List<(int, int)> parts, List<Float64List> sim) {
  final n = parts.length;
  final pair = List.generate(n, (_) => Float64List(n));
  final all = <double>[];
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      final li = parts[i].$2 - parts[i].$1, lj = parts[j].$2 - parts[j].$1;
      final l = min(li, lj);
      var s = 0.0;
      for (var k = 0; k < l; k++) {
        s += sim[parts[i].$1 + k][parts[j].$1 + k];
      }
      s /= max(1, l);
      // Very different lengths are less likely the same part.
      if (max(li, lj) > 2 * l) s -= 0.05;
      pair[i][j] = s;
      pair[j][i] = s;
      all.add(s);
    }
  }
  if (all.isEmpty) return List.filled(n, 0);
  final mean = all.reduce((a, b) => a + b) / all.length;
  var sd = 0.0;
  for (final v in all) {
    sd += (v - mean) * (v - mean);
  }
  sd = sqrt(sd / all.length);
  final threshold = max(mean + 0.7 * sd, 0.55);
  final group = List.filled(n, -1);
  var next = 0;
  for (var i = 0; i < n; i++) {
    if (group[i] >= 0) continue;
    group[i] = next;
    for (var j = i + 1; j < n; j++) {
      if (group[j] < 0 && pair[i][j] >= threshold) group[j] = next;
    }
    next++;
  }
  return group;
}

List<SongSection> _name(
  List<(int, int)> parts,
  List<int> groups,
  Float32List energy,
  Float32List sung,
  List<Float64List> chroma,
  int songKey,
) {
  final n = parts.length;
  final e = Float64List(n), v = Float64List(n);
  final keys = List.filled(n, -1);
  for (var i = 0; i < n; i++) {
    final (a, b) = parts[i];
    final c = Float64List(12);
    for (var bar = a; bar < b; bar++) {
      e[i] += energy[bar];
      v[i] += sung[bar];
      for (var k = 0; k < 12; k++) {
        c[k] += chroma[bar][k];
      }
    }
    e[i] /= b - a;
    v[i] /= b - a;
    final key = keyFromChroma(c);
    keys[i] = key.strength >= 0.08 ? key.key : songKey;
  }
  final count = <int, int>{};
  for (final g in groups) {
    count[g] = (count[g] ?? 0) + 1;
  }

  // The chorus: the strongest sung group, better if it repeats.
  final sungSong = v.fold<double>(0, (a, b) => max(a, b)) >= 0.3;
  final score = <int, double>{};
  final members = <int, int>{};
  for (var i = 0; i < n; i++) {
    if (sungSong && v[i] < 0.3) continue;
    final g = groups[i];
    final s =
        e[i] + 0.5 * v[i] + 0.25 * min(2, count[g]! - 1) + (i == 0 ? -0.5 : 0);
    score[g] = (score[g] ?? 0) + s;
    members[g] = (members[g] ?? 0) + 1;
  }
  int? chorus;
  var best = -1e9;
  for (final g in score.keys) {
    final s = score[g]! / members[g]!;
    if (s > best) {
      best = s;
      chorus = g;
    }
  }

  final kinds = List.filled(n, SectionKind.verse);
  final firstSung = sungSong ? v.indexWhere((x) => x >= 0.3) : -1;
  final lastSung = sungSong ? v.lastIndexWhere((x) => x >= 0.3) : -1;
  final firstChorus = groups.indexOf(chorus ?? -1);
  final lastChorus = groups.lastIndexOf(chorus ?? -1);
  var meanE = 0.0;
  for (final x in e) {
    meanE += x;
  }
  meanE /= max(1, n);
  for (var i = 0; i < n; i++) {
    if (groups[i] == chorus) {
      kinds[i] = SectionKind.chorus;
    } else if (sungSong && i < firstSung) {
      kinds[i] = SectionKind.intro;
    } else if (!sungSong && i == 0 && e[i] < meanE) {
      kinds[i] = SectionKind.intro;
    } else if (sungSong && i > lastSung && i > lastChorus) {
      kinds[i] = SectionKind.outro;
    } else if (!sungSong && i == n - 1 && e[i] < meanE) {
      kinds[i] = SectionKind.outro;
    } else if (v[i] < 0.3) {
      kinds[i] = e[i] < meanE - 0.1
          ? SectionKind.bridge
          : SectionKind.instrumental;
    } else if (firstChorus >= 0 &&
        i > firstChorus &&
        count[groups[i]] == 1 &&
        e[i] < meanE) {
      // Sung, heard once, after the first chorus and quieter: the bridge.
      kinds[i] = SectionKind.bridge;
    } else {
      kinds[i] = SectionKind.verse;
    }
  }
  return [
    for (var i = 0; i < n; i++)
      SongSection(
        startBar: parts[i].$1,
        endBar: parts[i].$2,
        kind: kinds[i],
        group: groups[i],
        energy: e[i],
        voice: v[i],
        key: keys[i],
      ),
  ];
}

/// Share of [len] seconds from [from] where the voice sings.
double _sungShare(StemStats s, double from, double len) {
  final a = (from / stemStepSec).floor();
  final b = ((from + len) / stemStepSec).ceil();
  var on = 0, all = 0;
  final threshold = s.voiceDb - 15;
  for (var i = max(0, a); i < min(s.voiceLevel.length, b); i++) {
    final db = 20 * log(s.voiceLevel[i] + 1e-9) / ln10;
    if (db > threshold) on++;
    all++;
  }
  return all == 0 ? 0 : on / all;
}

/// dB values to 0..1 between the song's quiet (10th percentile) and loud
/// (95th) bars.
Float32List _relative(Float64List db) {
  final sorted = Float64List.fromList(db)..sort();
  final lo = sorted[(sorted.length * 0.1).floor()];
  final hi = sorted[min(sorted.length - 1, (sorted.length * 0.95).floor())];
  final out = Float32List(db.length);
  for (var i = 0; i < db.length; i++) {
    out[i] = hi - lo < 0.5 ? 0.5 : ((db[i] - lo) / (hi - lo)).clamp(0.0, 1.0);
  }
  return out;
}

void _normalize(Float64List v) {
  var s = 0.0;
  for (final x in v) {
    s += x * x;
  }
  s = sqrt(s);
  if (s < 1e-12) return;
  for (var i = 0; i < v.length; i++) {
    v[i] /= s;
  }
}

/// A song too short to have parts: one section.
SongMap _single(RhythmInfo r, double dur, StemStats? voice) {
  final barSec = 4 * r.beatPeriod;
  final bars = max(1, ((dur - r.beatSec) / barSec).floor());
  final v = voice == null ? 0.0 : _sungShare(voice, r.beatSec, bars * barSec);
  return SongMap(
    bpm: r.bpm,
    firstBar: r.beatSec,
    bars: bars,
    key: r.key,
    sections: [
      SongSection(
        startBar: 0,
        endBar: bars,
        kind: v >= 0.3 ? SectionKind.chorus : SectionKind.instrumental,
        group: 0,
        energy: 0.5,
        voice: v,
        key: r.key,
      ),
    ],
    barEnergy: Float32List(bars)..fillRange(0, bars, 0.5),
    barVoice: Float32List(bars)..fillRange(0, bars, v),
  );
}
