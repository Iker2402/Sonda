import 'dart:math';
import 'dart:typed_data';

import 'mashup_analysis.dart';
import 'rhythm.dart' show keyDistance;

/// The layers of a studio mashup. [harmony] is the bass and the chords
/// (everything but the voice and the drums); [vocals2] is a second voice
/// answering the first in the final chorus.
enum MashupLayer { vocals, vocals2, drums, harmony }

enum SlotKind { intro, verse, chorus, bridge, finale, outro }

/// About 1:30, 2:30 or 3:15.
enum MashupLength { short, normal, long }

/// Where a layer of a part comes from: song 0 or 1, from bar [bar] of it.
class LayerSource {
  const LayerSource(this.song, this.bar);
  final int song;
  final int bar;

  @override
  String toString() => '${'AB'[song]}$bar';
}

/// One part of the new song: [bars] bars at the mashup's tempo, each layer
/// taken from a song, and the effects that dress it.
class MashupSlot {
  MashupSlot({
    required this.kind,
    required this.bars,
    required this.layers,
    this.fit,
    this.introSweep = false,
    this.build = false,
    this.impact = false,
    this.riser = false,
    this.answer = false,
    this.fade = false,
    this.drumsFrom,
    this.drumsUntil,
  });

  final SlotKind kind;
  final int bars;
  final Map<MashupLayer, LayerSource> layers;

  /// How well the voice sits on the chords (0..1), when it sings over the
  /// other song's.
  final double? fit;

  /// The music opens up from a muffled start.
  final bool introSweep;

  /// The drums stop for the last two beats, with a short rising noise.
  final bool build;

  /// A low hit on the first beat.
  final bool impact;

  /// Two bars of rising noise into the next part.
  final bool riser;

  /// The two voices take turns every two bars.
  final bool answer;

  /// Everything fades out.
  final bool fade;

  /// The drums only play from / until this bar of the part.
  final int? drumsFrom, drumsUntil;

  /// The song whose voice is heard (-1: none; 2: both).
  int get voice {
    final v = layers[MashupLayer.vocals]?.song;
    final v2 = layers[MashupLayer.vocals2]?.song;
    if (v == null) return -1;
    return v2 != null && v2 != v ? 2 : v;
  }

  int get music => layers[MashupLayer.harmony]!.song;
  int get drums => layers[MashupLayer.drums]!.song;
}

/// The whole new song.
class MashupPlan {
  MashupPlan({
    required this.tempo,
    required this.multB,
    required this.shift,
    required this.keyOk,
    required this.keyFit,
    required this.slots,
    required this.seed,
  });

  /// Beats a minute of the result.
  final double tempo;

  /// Song B counted at half or double its speed (0.5, 1 or 2) to meet A.
  final double multB;

  /// Semitones each song moves.
  final List<int> shift;

  /// The two keys go together after the moves (same key, relatives or
  /// neighbours), and how well the voices sit on the other song's chords.
  final bool keyOk;
  final double keyFit;
  final List<MashupSlot> slots;
  final int seed;

  double get barSec => 240 / tempo;
  int get totalBars => slots.fold(0, (a, s) => a + s.bars);

  /// Seconds, with the final echo.
  double get duration => totalBars * barSec + 2.5;

  /// Start of each part in seconds.
  List<double> get starts {
    final out = <double>[];
    var b = 0;
    for (final s in slots) {
      out.add(b * barSec);
      b += s.bars;
    }
    return out;
  }

  double mult(int song) => song == 0 ? 1 : multB;
}

// --------------------------------------------------------------- blocks

enum _Kind { intro, verse, chorus, inst, outro }

class _Block {
  _Block(this.a, this.b, this.e, this.sung);
  final int a, b;
  final double e, sung;
  _Kind kind = _Kind.inst;
}

/// The song in phrases of 8 bars, placed so that the changes (chords,
/// level, voice) fall on their starts.
List<(int, int)> _phrases(MashupMap m, {int size = 8}) {
  final nb = m.barCount;
  final nov = Float64List(nb);
  for (var i = 1; i < nb; i++) {
    final lo = max(0, i - 4), hi = min(nb, i + 4);
    final a = Float64List(12), b = Float64List(12);
    var e0 = 0.0, e1 = 0.0, v0 = 0.0, v1 = 0.0;
    for (var k = lo; k < i; k++) {
      for (var c = 0; c < 12; c++) {
        a[c] += m.harm[k][c];
      }
      e0 += m.edb[k];
      v0 += m.sung[k] ? 1 : 0;
    }
    for (var k = i; k < hi; k++) {
      for (var c = 0; c < 12; c++) {
        b[c] += m.harm[k][c];
      }
      e1 += m.edb[k];
      v1 += m.sung[k] ? 1 : 0;
    }
    nov[i] =
        (1 - _cos(a, b)) +
        (e1 / (hi - i) - e0 / (i - lo)).abs() / 6 +
        (v1 / (hi - i) - v0 / (i - lo)).abs();
  }
  var best = 0;
  var bestScore = -1.0;
  for (var o = 0; o < size; o++) {
    var s = 0.0, c = 0;
    for (var i = o; i < nb; i += size) {
      s += nov[i];
      c++;
    }
    final mean = c > 0 ? s / c : 0.0;
    if (mean > bestScore) {
      bestScore = mean;
      best = o;
    }
  }
  final starts = [if (best > 0) 0, for (var s = best; s < nb; s += size) s];
  return [
    for (var i = 0; i < starts.length; i++)
      (
        starts[i],
        i + 1 < starts.length ? starts[i + 1] : min(nb, starts[i] + size),
      ),
  ].where((b) => b.$2 - b.$1 >= 2).toList();
}

/// Phrases named: sung ones are verses or (the loudest) choruses; the rest
/// intro, outro or instrumental.
List<_Block> _labelBlocks(MashupMap m) {
  final out = <_Block>[];
  for (final (a, b) in _phrases(m)) {
    var e = 0.0, s = 0.0;
    for (var i = a; i < b; i++) {
      e += m.edb[i];
      s += m.sung[i] ? 1 : 0;
    }
    out.add(_Block(a, b, e / (b - a), s / (b - a)));
  }
  final sung = out.where((x) => x.sung >= 0.5).toList();
  if (sung.isNotEmpty) {
    final es = [for (final x in sung) x.e]..sort();
    final thr = es.length > 2 ? es[(es.length * 0.6).floor()] : es.last;
    for (final x in sung) {
      x.kind = x.e >= thr ? _Kind.chorus : _Kind.verse;
    }
  }
  for (var i = 0; i < out.length; i++) {
    if (out[i].sung >= 0.5) continue;
    out[i].kind = i == 0
        ? _Kind.intro
        : (i == out.length - 1 ? _Kind.outro : _Kind.inst);
  }
  return out;
}

/// How well [x]'s voice over its bars [i].. sits on [y]'s chords over bars
/// [j].., with the songs moved [dx] and [dy] semitones (0..1).
double _fit(MashupMap x, int i, MashupMap y, int j, int n, int dx, int dy) {
  var s = 0.0, w = 0.0;
  for (var k = 0; k < n; k++) {
    if (i + k >= x.barCount || j + k >= y.barCount) break;
    final v = x.voc[i + k], h = y.harm[j + k];
    var d = 0.0;
    for (var c = 0; c < 12; c++) {
      d += v[((c - dx) % 12 + 12) % 12] * h[((c - dy) % 12 + 12) % 12];
    }
    final wk = x.vact[i + k];
    s += wk * d;
    w += wk;
  }
  return w > 0 ? s / w : 0;
}

// ----------------------------------------------------------------- plan

/// Plans a mashup of songs A ([a]) and B ([b]). Each [seed] gives another
/// version: who starts, and which verses and choruses are used.
MashupPlan planMashup(
  MashupMap a,
  MashupMap b, {
  int seed = 0,
  MashupLength length = MashupLength.normal,
}) {
  final maps = [a, b];
  final blocks = [_labelBlocks(a), _labelBlocks(b)];
  final variant = seed ~/ 2;

  // Tempo: B at half, the same or double speed, whichever is nearer A, and
  // both meeting in the middle.
  var m = 1.0, r = b.bpm / a.bpm;
  for (final mm in [0.5, 1.0, 2.0]) {
    final rr = b.bpm * mm / a.bpm;
    if (log(rr).abs() < log(r).abs() - 1e-9) {
      m = mm;
      r = rr;
    }
  }
  final tempo = a.bpm * sqrt(r);

  // Key: the moves (A -2..+2, B -3..+3) that make the keys go together and
  // the voices sit best on the other song's chords, moving as little as
  // possible.
  bool sungKind(_Block x) => x.kind == _Kind.chorus || x.kind == _Kind.verse;
  var key = (1e9, 0, 0, false, 0.0);
  for (var da = -2; da <= 2; da++) {
    for (var db = -3; db <= 3; db++) {
      final ka = (a.tonic + da) % 12 + (a.major ? 0 : 12);
      final kb = (b.tonic + db) % 12 + (b.major ? 0 : 12);
      final dist = keyDistance(ka % 24, kb % 24);
      final cost = da.abs() + db.abs() + 0.5 * max(da.abs(), db.abs());
      final f = <double>[];
      for (final x in blocks[0].where(sungKind)) {
        for (final y in blocks[1].where(sungKind)) {
          f.add(_fit(a, x.a, b, y.a, 8, da, db));
        }
      }
      for (final x in blocks[1].where(sungKind)) {
        for (final y in blocks[0].where(sungKind)) {
          f.add(_fit(b, x.a, a, y.a, 8, db, da));
        }
      }
      f.sort();
      final top = f.isEmpty
          ? <double>[]
          : f.sublist(f.length - max(1, f.length ~/ 3));
      final fs = top.isEmpty ? 0.0 : top.reduce((p, q) => p + q) / top.length;
      final penalty = dist == 0 ? 0.0 : (dist == 1 ? 0.08 : 0.15);
      final score = penalty + 0.04 * cost - fs;
      if (score < key.$1 - 1e-12) key = (score, da, db, dist <= 1, fs);
    }
  }
  final shift = [key.$2, key.$3];

  bool hasVoice(int s) =>
      blocks[s]
          .where((x) => x.sung >= 0.5)
          .fold<int>(0, (t, x) => t + x.b - x.a) >=
      8;
  final voice = [hasVoice(0), hasVoice(1)];
  final used = <(int, int)>{};

  _Block pick(int s, Set<_Kind> kinds, {bool fresh = true}) {
    final bl = blocks[s];
    var c = bl
        .where(
          (x) => kinds.contains(x.kind) && !(fresh && used.contains((x.a, s))),
        )
        .toList();
    if (c.isEmpty) c = bl.where((x) => kinds.contains(x.kind)).toList();
    // Whole phrases rather than the scraps at the start or the end.
    final whole = c.where((x) => x.b - x.a >= 6).toList();
    if (whole.isNotEmpty) c = whole;
    if (c.isEmpty) {
      // An instrumental: its blocks by level.
      c = bl
          .where((x) => x.kind != _Kind.intro && x.kind != _Kind.outro)
          .toList();
      if (c.isEmpty) c = bl;
    }
    if (kinds.contains(_Kind.chorus)) {
      c.sort((p, q) => q.e.compareTo(p.e));
    }
    return c[variant % c.length];
  }

  _Block take(int s, Set<_Kind> kinds) {
    final x = pick(s, kinds);
    used.add((x.a, s));
    return x;
  }

  /// The chords (song, block) where voice block [vx] of song [vs] fits
  /// best, in favour of the other song's (that is the mashup).
  (double, int, _Block) bestHarm(int vs, _Block vx, Set<_Kind> kinds) {
    var best = (-1.0, 0, blocks[0].first);
    for (var hs = 0; hs < 2; hs++) {
      var c = blocks[hs].where((y) => kinds.contains(y.kind)).toList();
      if (c.isEmpty) {
        c = blocks[hs]
            .where((y) => y.kind != _Kind.intro && y.kind != _Kind.outro)
            .toList();
      }
      if (c.isEmpty) c = blocks[hs];
      final whole = c.where((y) => y.b - y.a >= 6).toList();
      if (whole.isNotEmpty) c = whole;
      for (final y in c) {
        final f =
            _fit(
              maps[vs],
              vx.a,
              maps[hs],
              y.a,
              vx.b - vx.a,
              shift[vs],
              shift[hs],
            ) +
            (hs != vs ? 0.06 : 0) +
            // Full music for a chorus, not a quiet intro.
            0.01 * y.e;
        if (f > best.$1) best = (f, hs, y);
      }
    }
    return best;
  }

  const verse = {_Kind.verse}, chorus = {_Kind.chorus};
  const sungKinds = {_Kind.chorus, _Kind.verse};
  final first = seed.isEven ? 0 : 1, second = 1 - first;
  int singer(int s) => voice[s] ? s : 1 - s;
  LayerSource at(int s, _Block x) => LayerSource(s, x.a);
  final slots = <MashupSlot>[];

  // Intro: the first song's music, the second's drums coming in halfway.
  final hi = take(first, {_Kind.intro, _Kind.inst});
  slots.add(
    MashupSlot(
      kind: SlotKind.intro,
      bars: 8,
      layers: {
        MashupLayer.harmony: at(first, hi),
        MashupLayer.drums: at(second, pick(second, sungKinds, fresh: false)),
      },
      introSweep: true,
      drumsFrom: 4,
    ),
  );
  // Verse 1: the first singer with their own music, the other's beat.
  final v1 = take(first, verse);
  final dsrc = pick(second, {_Kind.verse, _Kind.chorus}, fresh: false);
  slots.add(
    MashupSlot(
      kind: SlotKind.verse,
      bars: 8,
      layers: {
        MashupLayer.vocals: at(first, v1),
        MashupLayer.harmony: at(first, v1),
        MashupLayer.drums: at(second, dsrc),
      },
      build: true,
    ),
  );
  // Chorus 1: the second singer's chorus over the music it fits best.
  final s2 = singer(second);
  final c2 = take(s2, chorus);
  final (f1, hs1, hy1) = bestHarm(s2, c2, sungKinds);
  slots.add(
    MashupSlot(
      kind: SlotKind.chorus,
      bars: 8,
      fit: f1,
      layers: {
        MashupLayer.vocals: at(s2, c2),
        MashupLayer.harmony: at(hs1, hy1),
        MashupLayer.drums: s2 == second
            ? at(second, c2)
            : at(second, pick(second, chorus, fresh: false)),
      },
      impact: true,
    ),
  );
  // Verse 2: the second singer with their own music, the first's beat.
  final v2 = take(s2, verse);
  slots.add(
    MashupSlot(
      kind: SlotKind.verse,
      bars: 8,
      layers: {
        MashupLayer.vocals: at(s2, v2),
        MashupLayer.harmony: at(s2, v2),
        MashupLayer.drums: at(first, v1),
      },
      build: true,
    ),
  );
  // Chorus 2: the first singer's chorus over the music it fits best.
  final c1 = take(first, chorus);
  final (f2, hs2, hy2) = bestHarm(first, c1, sungKinds);
  slots.add(
    MashupSlot(
      kind: SlotKind.chorus,
      bars: 8,
      fit: f2,
      layers: {
        MashupLayer.vocals: at(first, c1),
        MashupLayer.harmony: at(hs2, hy2),
        MashupLayer.drums: at(first, c1),
      },
      impact: true,
    ),
  );
  if (length == MashupLength.long) {
    // Another verse of the first singer, now over the other song's music.
    final v3 = take(first, verse);
    final (f3, hs3, hy3) = bestHarm(first, v3, sungKinds);
    slots.add(
      MashupSlot(
        kind: SlotKind.verse,
        bars: 8,
        fit: f3,
        layers: {
          MashupLayer.vocals: at(first, v3),
          MashupLayer.harmony: at(hs3, hy3),
          MashupLayer.drums: at(second, dsrc),
        },
        build: true,
      ),
    );
  }
  // Bridge: the second song's music, half the drums, rising into the end.
  final br = take(second, {_Kind.inst, _Kind.intro, _Kind.outro});
  slots.add(
    MashupSlot(
      kind: SlotKind.bridge,
      bars: 8,
      layers: {
        MashupLayer.harmony: at(second, br),
        MashupLayer.drums: at(second, br),
      },
      build: true,
      riser: true,
      drumsUntil: 4,
    ),
  );
  // Final chorus: both choruses answering each other over the music where
  // both fit.
  var fin = (-1.0, 0, blocks[0].first);
  for (var hs = 0; hs < 2; hs++) {
    var c = blocks[hs].where((y) => sungKinds.contains(y.kind)).toList();
    if (c.isEmpty) {
      c = blocks[hs]
          .where((y) => y.kind != _Kind.intro && y.kind != _Kind.outro)
          .toList();
    }
    if (c.isEmpty) c = blocks[hs];
    final whole = c.where((y) => y.b - y.a >= 6).toList();
    if (whole.isNotEmpty) c = whole;
    for (final y in c) {
      final s =
          _fit(maps[first], c1.a, maps[hs], y.a, 8, shift[first], shift[hs]) +
          _fit(maps[s2], c2.a, maps[hs], y.a, 8, shift[s2], shift[hs]) +
          0.02 * y.e;
      if (s > fin.$1) fin = (s, hs, y);
    }
  }
  slots.add(
    MashupSlot(
      kind: SlotKind.finale,
      bars: 8,
      fit: fin.$1 / 2,
      layers: {
        MashupLayer.vocals: at(first, c1),
        MashupLayer.vocals2: at(s2, c2),
        MashupLayer.harmony: at(fin.$2, fin.$3),
        MashupLayer.drums: at(first, c1),
      },
      impact: true,
      answer: true,
    ),
  );
  // Ending: the first song's music, fading with an echo.
  final oc = pick(first, {_Kind.outro, _Kind.inst, _Kind.intro}, fresh: false);
  slots.add(
    MashupSlot(
      kind: SlotKind.outro,
      bars: 4,
      layers: {
        MashupLayer.harmony: at(first, oc),
        MashupLayer.drums: at(first, oc),
      },
      fade: true,
    ),
  );
  if (length == MashupLength.short) {
    // Intro, a verse, a chorus, the final chorus and the ending.
    slots.removeRange(3, 6);
  }
  return MashupPlan(
    tempo: tempo,
    multB: m,
    shift: shift,
    keyOk: key.$4,
    keyFit: key.$5,
    slots: slots,
    seed: seed,
  );
}

/// Name of a part, for the screen.
String slotName(SlotKind k) => switch (k) {
  SlotKind.intro => 'Intro',
  SlotKind.verse => 'Estrofa',
  SlotKind.chorus => 'Estribillo',
  SlotKind.bridge => 'Puente',
  SlotKind.finale => 'Estribillo final',
  SlotKind.outro => 'Final',
};

double _cos(Float64List a, Float64List b) {
  var d = 0.0, na = 0.0, nb = 0.0;
  for (var k = 0; k < 12; k++) {
    d += a[k] * b[k];
    na += a[k] * a[k];
    nb += b[k] * b[k];
  }
  return d / (sqrt(na * nb) + 1e-9);
}
