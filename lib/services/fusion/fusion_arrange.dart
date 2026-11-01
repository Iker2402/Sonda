import 'dart:math';

import 'rhythm.dart';
import 'stem_stats.dart';
import 'structure.dart';

/// Which part of a song a clip plays.
///  - full: the song as it is (its own decoded sound, the best quality);
///  - voice / music: the two halves of the split;
///  - drums: the drums of the music; harmony: the music without them;
///  - noise: no song, a white-noise rise for build-ups.
enum Stem { full, voice, music, drums, harmony, noise }

/// A curve over the result's time: straight lines between points.
class Env {
  const Env(this.points);
  Env.flat(double v) : points = [(0, v)];

  final List<(double, double)> points;

  double at(double t) {
    final p = points;
    if (p.length == 1 || t <= p.first.$1) return p.first.$2;
    if (t >= p.last.$1) return p.last.$2;
    for (var i = 1; i < p.length; i++) {
      if (t <= p[i].$1) {
        final (t0, v0) = p[i - 1];
        final (t1, v1) = p[i];
        final f = t1 - t0 < 1e-9 ? 1.0 : (t - t0) / (t1 - t0);
        return v0 + (v1 - v0) * f;
      }
    }
    return p.last.$2;
  }

  bool get isFlat => points.every((p) => p.$2 == points.first.$2);
}

/// One piece of sound in the result: [stem] of song [song] from its second
/// [srcStart], placed from [outStart] to [outEnd] of the result.
class Clip {
  Clip({
    required this.song,
    required this.stem,
    required this.outStart,
    required this.outEnd,
    this.srcStart = 0,
    this.speed = 1,
    this.semitones = 0,
    Env? gain,
    this.highPass,
    this.lowPass,
    this.echoAt,
    this.echoDelay = 0,
    this.echoTail = 0,
    this.stopAt,
    this.fade = 0.012,
  }) : gain = gain ?? Env.flat(1);

  final int song;
  final Stem stem;
  double outStart, outEnd;
  final double srcStart;

  /// Seconds of the song per second of the result (1.05: 5 % faster; the
  /// pitch stays).
  final double speed;

  /// Moves the pitch (the voice brought to the other song's key).
  final int semitones;
  Env gain;

  /// Cut-off of a high-pass / low-pass filter over time (Hz), if any.
  Env? highPass, lowPass;

  /// From [echoAt] the clip also feeds an echo every [echoDelay] seconds;
  /// the echo goes on for [echoTail] seconds after [outEnd].
  double? echoAt;
  double echoDelay, echoTail;

  /// From [stopAt] to [outEnd] it slows down to a halt (a tape stop).
  double? stopAt;

  /// Short fades at both ends against clicks.
  final double fade;

  double get length => outEnd - outStart;
  double get end => outEnd + (echoAt == null ? 0 : echoTail);
}

/// How one part hands over to the next.
enum Move {
  /// Straight on (or a jump inside the same song, on a bar line).
  cut,

  /// Beats matched for two bars, the bass swapped on the bar line.
  blend,

  /// The last beat echoes away while the next part starts.
  echo,

  /// Rising noise and filter for two bars, a beat of silence, and in.
  riser,

  /// Slows down to a halt like a turntable switched off.
  stop,

  /// The next song's voice alone for two bars, then the rest comes in.
  acapella,

  /// The drums keep going and the next song's voice sings over them.
  drumsVoice,
}

/// What the screen shows: one part of the result.
class FusionBlock {
  const FusionBlock({
    required this.song,
    required this.label,
    required this.start,
    required this.end,
    this.move,
    this.mashup = false,
  });

  /// 0 or 1; for a mashup, the song whose music plays.
  final int song;
  final String label;
  final double start, end;

  /// How this part came in (null: the start, or straight on).
  final Move? move;

  /// Both songs at once: one's music with the other's voice.
  final bool mashup;
}

/// Which song's picture shows from [outStart] to [outEnd], and from where
/// in its video.
class VisualCut {
  const VisualCut(this.song, this.outStart, this.outEnd, this.srcStart);
  final int song;
  final double outStart, outEnd, srcStart;
  double get length => outEnd - outStart;
}

/// The finished plan: every clip, the parts to show, the pictures.
class Arrangement {
  Arrangement({
    required this.clips,
    required this.blocks,
    required this.visuals,
    required this.duration,
    required this.songGain,
    required this.seed,
  });

  final List<Clip> clips;
  final List<FusionBlock> blocks;
  final List<VisualCut> visuals;
  final double duration;

  /// Linear gain per song (their loudness matched).
  final List<double> songGain;
  final int seed;

  bool get hasMashup => blocks.any((b) => b.mashup);

  Set<Move> get moves => {
    for (final b in blocks)
      if (b.move != null && b.move != Move.cut) b.move!,
  };
}

/// Everything the arrangement needs from one song.
class FusionSong {
  FusionSong({
    required this.map,
    required this.rhythm,
    required this.duration,
    required this.loudDb,
    this.stats,
    this.hasDrums = true,
  });

  final SongMap map;
  final RhythmInfo rhythm;
  final double duration;

  /// How loud it is (dBFS RMS of its loud parts).
  final double loudDb;

  /// Where its voice sings (null: not split).
  final StemStats? stats;
  final bool hasDrums;

  double get barSec => map.barSec;
  double get beatSec => map.beatSec;
}

enum FusionLength { short, normal, long }

/// Seconds the result aims at.
({double min, double max}) lengthRange(FusionLength l) => switch (l) {
  FusionLength.short => (min: 60, max: 115),
  FusionLength.normal => (min: 130, max: 200),
  FusionLength.long => (min: 200, max: 290),
};

String moveName(Move m) => switch (m) {
  Move.cut => 'Corte',
  Move.blend => 'Mezcla',
  Move.echo => 'Eco',
  Move.riser => 'Subida',
  Move.stop => 'Parón',
  Move.acapella => 'A capela',
  Move.drumsVoice => 'Voz sobre batería',
};

String sectionName(SectionKind k) => switch (k) {
  SectionKind.intro => 'Intro',
  SectionKind.verse => 'Estrofa',
  SectionKind.chorus => 'Estribillo',
  SectionKind.bridge => 'Puente',
  SectionKind.instrumental => 'Instrumental',
  SectionKind.outro => 'Final',
};

/// Tempo of [b] against [a] brought near 1 (a song counted at double
/// speed is the same tempo): b's seconds per a's second, and how many of
/// b's bars make one of a's (1, 2 or 0.5).
({double speed, double bars}) tempoMatch(FusionSong a, FusionSong b) {
  var r = b.map.bpm / a.map.bpm;
  var bars = 1.0;
  if (r > 1.42) {
    r /= 2;
    bars = 2;
  } else if (r < 0.71) {
    r *= 2;
    bars = 0.5;
  }
  return (speed: r, bars: bars);
}

/// Makes one new song out of two: whole parts of each (verses, choruses,
/// intro, ending) taking turns, each at its own tempo, joined the way a DJ
/// would (a blend when the beats can meet, an echo, a build-up, a stop,
/// the next voice alone, or its voice over the drums still going), and,
/// when tempo and key allow it, a mashup chorus: one song's music with the
/// other's chorus sung over it.
///
/// [first] starts; [balance] (0..1) is how much of the result is song 1
/// (index 1); [seed] picks among the good options ("another version").
Arrangement arrangeFusion(
  List<FusionSong> songs, {
  FusionLength length = FusionLength.normal,
  double balance = 0.5,
  int seed = 0,
}) {
  assert(songs.length == 2);
  final rnd = Random(seed * 7919 + 13);
  final first = seed.isOdd ? 1 : 0;
  final range = lengthRange(length);
  final picks = [_Picks(songs[0]), _Picks(songs[1])];

  // Chapters: runs of parts of one song, taking turns.
  var chapters = _template(picks, first, length, balance, rnd);
  // Too short: verses added, then another turn each; too long: verses cut
  // down, then whole chapters left out.
  double total() => chapters.fold<double>(0, (a, c) => a + c.seconds(songs));
  for (var tries = 0; tries < 6 && total() < range.min; tries++) {
    if (!_lengthen(chapters, picks, first)) break;
  }
  for (var tries = 0; tries < 12 && total() > range.max; tries++) {
    if (!_shorten(chapters, songs)) break;
  }
  // The mashup chorus: the last chorus of the song that does not end,
  // with the other's chorus voice.
  final host = chapters[chapters.length - 2];
  host.mashupWith = 1 - host.song;

  // Loudness: both at the quieter one's level (the limiter does the rest).
  final target = min(songs[0].loudDb, songs[1].loudDb);
  final songGain = [
    for (final s in songs)
      pow(10, ((target - s.loudDb) / 20).clamp(-0.6, 0.3)).toDouble(),
  ];

  final b = _Builder(songs, songGain, rnd);
  for (var i = 0; i < chapters.length; i++) {
    b.add(chapters[i], last: i == chapters.length - 1);
  }
  return b.finish(seed);
}

/// The useful parts of one song.
class _Picks {
  _Picks(this.song) {
    final secs = song.map.sections;
    for (var i = 0; i < secs.length; i++) {
      final s = secs[i];
      switch (s.kind) {
        case SectionKind.chorus:
          choruses.add(i);
        case SectionKind.verse:
          verses.add(i);
        case SectionKind.bridge || SectionKind.instrumental:
          if (i > 0 && i < secs.length - 1) breaks.add(i);
        default:
      }
    }
    if (choruses.isEmpty) {
      // No chorus found: the strongest parts (sung if any) stand in.
      final order = [for (var i = 0; i < secs.length; i++) i]
        ..sort((a, b) => _strength(secs[b]).compareTo(_strength(secs[a])));
      choruses.addAll(order.take(max(1, secs.length ~/ 3)).toList()..sort());
      verses.removeWhere(choruses.contains);
      breaks.removeWhere(choruses.contains);
    }
  }

  final FusionSong song;
  final choruses = <int>[], verses = <int>[], breaks = <int>[];

  List<SongSection> get secs => song.map.sections;

  static double _strength(SongSection s) => s.energy + 0.4 * s.voice;

  int? get intro {
    final s = secs.first;
    return s.kind == SectionKind.intro || !s.sung ? 0 : null;
  }

  int? get outro {
    final i = secs.length - 1;
    return i > 0 && secs[i].kind == SectionKind.outro ? i : null;
  }

  /// The parts that lead into chorus [c] (its verse, and whatever is
  /// between), up to [maxBars] bars just before it.
  List<int> leadInto(int c, {int maxBars = 16}) {
    final out = <int>[];
    var bars = 0;
    for (var i = c - 1; i >= 0; i--) {
      final k = secs[i].kind;
      if (k == SectionKind.chorus || k == SectionKind.intro) break;
      if (bars + secs[i].bars > maxBars && out.isNotEmpty) break;
      out.insert(0, i);
      bars += secs[i].bars;
      if (k == SectionKind.verse && bars >= 8) break;
    }
    return out;
  }

  /// The chorus to use for the [n]th time (0 = first): earlier ones
  /// first, the last one kept for the end.
  int chorus(int n) => choruses[min(n, choruses.length - 1)];
}

/// A run of parts of one song: section indices, played in order (a jump
/// where they are not next to each other).
class _Chapter {
  _Chapter(this.song, this.parts);
  final int song;
  final List<int> parts;

  /// The other song whose chorus voice sings over this chapter's last
  /// chorus (when the two fit).
  int? mashupWith;

  double seconds(List<FusionSong> songs) {
    final s = songs[song];
    return parts.fold<double>(
      0,
      (a, i) => a + s.map.sections[i].bars * s.barSec,
    );
  }
}

List<_Chapter> _template(
  List<_Picks> picks,
  int first,
  FusionLength length,
  double balance,
  Random rnd,
) {
  final f = first, s = 1 - first;
  final pf = picks[f], ps = picks[s];
  // More of one song: its verses stay, the other's go.
  final weightF = f == 1 ? balance : 1 - balance;
  final versesF = weightF >= 0.35, versesS = weightF <= 0.65;
  final out = <_Chapter>[];

  List<int> run(
    _Picks p,
    int chorusN, {
    bool verse = true,
    bool intro = false,
  }) {
    final c = p.chorus(chorusN);
    final parts = <int>[];
    if (intro && p.intro != null && p.intro! < c) parts.add(p.intro!);
    if (verse) {
      for (final i in p.leadInto(c)) {
        if (!parts.contains(i)) parts.add(i);
      }
    }
    parts.add(c);
    return parts;
  }

  // Which chorus of the second song first: its first, or (another version)
  // its second.
  final sAlt = ps.choruses.length > 2 && rnd.nextBool() ? 1 : 0;
  // Another version also starts the first song at another chorus.
  final fAlt = pf.choruses.length > 2 && rnd.nextDouble() < 0.3 ? 1 : 0;
  switch (length) {
    case FusionLength.short:
      out.add(_Chapter(f, run(pf, fAlt, verse: false, intro: true)));
      out.add(_Chapter(s, run(ps, sAlt, verse: false)));
      out.add(_Chapter(f, [pf.chorus(9)]));
      out.add(_Chapter(s, [ps.chorus(9), if (ps.outro != null) ps.outro!]));
    case FusionLength.normal:
      out.add(_Chapter(f, run(pf, fAlt, verse: versesF, intro: true)));
      out.add(_Chapter(s, run(ps, sAlt, verse: versesS)));
      final brk = pf.breaks.where((i) => i > pf.chorus(0)).firstOrNull;
      out.add(_Chapter(f, [?brk, pf.chorus(9)]));
      out.add(_Chapter(s, [ps.chorus(9), if (ps.outro != null) ps.outro!]));
    case FusionLength.long:
      out.add(_Chapter(f, run(pf, 0, verse: true, intro: true)));
      out.add(_Chapter(s, run(ps, 0, verse: versesS)));
      out.add(_Chapter(f, run(pf, 1, verse: versesF)));
      final brk = ps.breaks.where((i) => i > ps.chorus(0)).firstOrNull;
      out.add(_Chapter(s, [?brk, ps.chorus(1)]));
      out.add(_Chapter(f, [pf.chorus(9)]));
      out.add(_Chapter(s, [ps.chorus(9), if (ps.outro != null) ps.outro!]));
  }
  // The same chorus twice in a row of one song's chapters is fine (it is
  // how songs go), but the same chapter twice is not.
  for (var i = 2; i < out.length; i++) {
    final a = out[i - 2], b = out[i];
    if (a.song == b.song && _same(a.parts, b.parts) && b.parts.length > 1) {
      b.parts.removeAt(0);
    }
  }
  return out;
}

bool _same(List<int> a, List<int> b) =>
    a.length == b.length &&
    [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);

/// Makes the plan longer: a verse before a chorus that has none, or
/// else another turn of each song (their next choruses) before the end.
/// False when there is nothing more to add.
bool _lengthen(List<_Chapter> chapters, List<_Picks> picks, int first) {
  for (var i = 0; i < chapters.length - 1; i++) {
    final c = chapters[i];
    final p = picks[c.song];
    final chorus = c.parts.last;
    if (c.parts.length > 1 || !p.choruses.contains(chorus)) continue;
    final lead = p.leadInto(chorus).where((x) => !c.parts.contains(x));
    if (lead.isEmpty) continue;
    c.parts.insertAll(0, lead);
    return true;
  }
  if (chapters.length >= 8) return false;
  final turn = (chapters.length - 2) ~/ 2;
  final added = <_Chapter>[];
  for (final song in [first, 1 - first]) {
    final p = picks[song];
    final c = p.chorus(turn);
    added.add(_Chapter(song, [...p.leadInto(c), c]));
  }
  chapters.insertAll(chapters.length - 2, added);
  return true;
}

/// Cuts the longest chapter down: its first part out (keeping at least
/// the chorus). False when nothing more can go.
bool _shorten(List<_Chapter> chapters, List<FusionSong> songs) {
  _Chapter? longest;
  var most = 0.0;
  for (final c in chapters) {
    if (c.parts.length < 2) continue;
    final s = c.seconds(songs);
    if (s > most) {
      most = s;
      longest = c;
    }
  }
  if (longest != null) {
    longest.parts.removeAt(0);
    return true;
  }
  // Chapters of one part each: drop a middle pair.
  if (chapters.length > 4) {
    chapters.removeRange(1, 3);
    return true;
  }
  return false;
}

/// Lays chapters on the result's timeline, choosing each hand-over.
class _Builder {
  _Builder(this.songs, this.songGain, this.rnd);

  final List<FusionSong> songs;
  final List<double> songGain;
  final Random rnd;
  final clips = <Clip>[];
  final blocks = <FusionBlock>[];
  final visuals = <VisualCut>[];

  /// The clip playing at the cursor (the last song's part).
  Clip? _last;
  int? _lastSection;
  double _t = 0;
  final _used = <Move>[];

  Env _flat(int song) => Env.flat(songGain[song]);

  void add(_Chapter ch, {required bool last}) {
    final song = songs[ch.song];
    final secs = song.map.sections;
    for (var k = 0; k < ch.parts.length; k++) {
      final i = ch.parts[k];
      final sec = secs[i];
      final firstOfAll = _last == null;
      final firstHere = k == 0;
      var src0 = song.map.barTime(sec.startBar);
      var src1 = song.map.barTime(sec.endBar);
      // The very start of the song (what comes before the first bar), and
      // its very end.
      if (firstOfAll && sec.startBar == 0) src0 = 0;
      final endsSong = i == secs.length - 1;
      if (endsSong) src1 = song.duration;
      src0 = max(0.0, src0);

      var move = Move.cut;
      var label = sectionName(sec.kind);
      if (!firstOfAll && firstHere) {
        move = _chooseMove(ch.song, sec, src0);
      }
      final mashup =
          ch.mashupWith != null &&
          sec.kind == SectionKind.chorus &&
          k == ch.parts.length - 1 &&
          sec.bars >= 8;
      final contiguous =
          !firstOfAll &&
          !firstHere &&
          !mashup &&
          _lastSection == i - 1 &&
          _last!.song == ch.song;
      if (contiguous) {
        // Straight on: the clip already playing goes on.
        final c = _last!;
        c.outEnd += src1 - song.map.barTime(sec.startBar);
        _addBlock(ch.song, label, _t, c.outEnd, null);
        _visual(ch.song, _t, c.outEnd, song.map.barTime(sec.startBar));
        _t = c.outEnd;
        _lastSection = i;
        continue;
      }
      // A long intro: only its last eight bars, faded in.
      var fadeIn = 0.0;
      if (firstOfAll && sec.kind == SectionKind.intro && sec.bars > 8) {
        src0 = song.map.barTime(sec.endBar - 8);
        fadeIn = song.barSec;
      }
      final start = firstOfAll ? 0.0 : _handOver(move, ch.song, sec, src0);
      // What the hand-over already played of this part (and whether it
      // showed its own block).
      final skip = _skipSrc;
      _skipSrc = 0;
      if (_handBlock) move = Move.cut;
      _handBlock = false;
      if (mashup && _mashup(ch, sec, start, src0 + skip, src1, move)) {
        _lastSection = i;
        continue;
      }
      final c = Clip(
        song: ch.song,
        stem: Stem.full,
        outStart: start,
        outEnd: start + (src1 - src0 - skip),
        srcStart: src0 + skip,
        gain: fadeIn > 0
            ? Env([(start, 0), (start + fadeIn, songGain[ch.song])])
            : _flat(ch.song),
      );
      clips.add(c);
      _addBlock(ch.song, label, start, c.outEnd, move);
      _visual(ch.song, start, c.outEnd, src0 + skip);
      _last = c;
      _lastSection = i;
      _t = c.outEnd;
    }
    if (last) _ending();
  }

  /// Seconds of the next part's source that the hand-over already played
  /// (its voice alone, or over the drums), and whether it showed a block
  /// of its own.
  double _skipSrc = 0;
  bool _handBlock = false;

  void _addBlock(int song, String label, double a, double b, Move? move) {
    blocks.add(
      FusionBlock(
        song: song,
        label: label,
        start: a,
        end: b,
        move: move == Move.cut ? null : move,
      ),
    );
  }

  void _visual(int song, double a, double b, double src) {
    if (b - a <= 0.01) return;
    final prev = visuals.isEmpty ? null : visuals.last;
    if (prev != null &&
        prev.song == song &&
        (prev.outEnd - a).abs() < 0.02 &&
        (prev.srcStart + prev.length - src).abs() < 0.05) {
      visuals[visuals.length - 1] = VisualCut(
        song,
        prev.outStart,
        b,
        prev.srcStart,
      );
      return;
    }
    visuals.add(VisualCut(song, a, b, src));
  }

  // ------------------------------------------------------------ moves

  Move _chooseMove(int to, SongSection sec, double src0) {
    final x = _last!;
    final from = songs[x.song], next = songs[to];
    if (x.song == to) return Move.cut;
    final tm = tempoMatch(from, next);
    final close = (tm.speed - 1).abs();
    final options = <Move, double>{};
    options[Move.echo] = 1.4;
    if (sec.kind == SectionKind.chorus) options[Move.riser] = 2.4;
    if (!_used.contains(Move.stop)) options[Move.stop] = 0.9;
    final barsBefore = sec.startBar;
    if (close <= 0.06 && barsBefore >= 2 && src0 > 2 * next.barSec) {
      options[Move.blend] = 3.2;
    }
    // The voice alone has to carry two bars: only where it sings out.
    final nb = next.barSec;
    final loudStart = _activity(next, src0, src0 + 2 * nb);
    final loudBefore = _activity(next, src0 - 2 * nb, src0);
    if ((loudStart >= 0.6 || loudBefore >= 0.6) &&
        (sec.kind == SectionKind.chorus || sec.energy >= 0.6)) {
      options[Move.acapella] = sec.kind == SectionKind.chorus ? 2.6 : 1.6;
    }
    final srcEnd = x.srcStart + x.length * x.speed;
    final after = _barAt(from, srcEnd);
    var drumsEnergy = 0.0;
    for (var i = after; i < after + 4; i++) {
      if (i >= 0 && i < from.map.barEnergy.length) {
        drumsEnergy += from.map.barEnergy[i] / 4;
      }
    }
    final drumsLeft =
        from.duration - srcEnd > 4 * from.barSec && drumsEnergy >= 0.35;
    if (close <= 0.12 &&
        from.hasDrums &&
        next.stats != null &&
        drumsLeft &&
        sec.bars >= 8 &&
        _activity(next, src0, src0 + 4 * nb) >= 0.5) {
      options[Move.drumsVoice] = sec.kind == SectionKind.verse ? 3 : 2;
    }
    // Not the same twice in a row; the rarer ones less after use.
    if (_used.isNotEmpty) options.remove(_used.last);
    for (final m in _used) {
      if (options.containsKey(m)) options[m] = options[m]! * 0.6;
    }
    if (options.isEmpty) return Move.echo;
    final total = options.values.fold<double>(0, (a, b) => a + b);
    var r = rnd.nextDouble() * total;
    for (final e in options.entries) {
      r -= e.value;
      if (r <= 0) return e.key;
    }
    return options.keys.first;
  }

  /// Does the hand-over from the clip playing to [sec] of song [to]
  /// (starting at [src0] of it); returns where the part's own clip starts.
  double _handOver(Move move, int to, SongSection sec, double src0) {
    final x = _last!;
    final from = songs[x.song], next = songs[to];
    final tX = x.outEnd;
    final beat = from.beatSec, bar = from.barSec;
    if (move != Move.cut) _used.add(move);
    switch (move) {
      case Move.cut:
        return tX;
      case Move.echo:
        _echoOut(x, beat);
        return tX;
      case Move.riser:
        // The last two bars thin out from the bass up, a noise rises, and
        // the last beat is silent but for the noise.
        final a = tX - 2 * bar;
        x.highPass = Env([(a, 20), (tX - beat, 900)]);
        x.gain = Env([
          (a, songGain[x.song]),
          (tX - beat - 0.02, songGain[x.song] * 1.1),
          (tX - beat, 0),
        ]);
        clips.add(
          Clip(
            song: -1,
            stem: Stem.noise,
            outStart: a,
            outEnd: tX,
            gain: Env([(a, 0), (tX - beat, 0.16), (tX - 0.01, 0.2), (tX, 0)]),
            highPass: Env([(a, 400), (tX, 7000)]),
          ),
        );
        return tX;
      case Move.stop:
        x.stopAt = tX - 2 * beat;
        return tX + beat / 2;
      case Move.blend:
        // Two bars of the next song before its part, at this tempo and
        // without its bass, coming up; this one goes on for a bar, its
        // bass gone, going down.
        final speed = 1 / tempoMatch(from, next).speed;
        final sungBefore = _sung(next, sec.startBar - 2, sec.startBar);
        clips.add(
          Clip(
            song: to,
            stem: sungBefore > 0.5 ? Stem.music : Stem.full,
            outStart: tX - 2 * bar,
            outEnd: tX,
            srcStart: src0 - 2 * bar * speed,
            speed: speed,
            gain: Env([
              (tX - 2 * bar, 0),
              (tX - bar, songGain[to] * 0.5),
              (tX, songGain[to] * 0.95),
            ]),
            highPass: Env.flat(250),
          ),
        );
        final srcEnd = x.srcStart + x.length * x.speed;
        if (srcEnd + bar < from.duration) {
          final after = _barAt(from, srcEnd);
          final sungAfter = _sung(from, after, after + 1);
          clips.add(
            Clip(
              song: x.song,
              stem: sungAfter > 0.5 ? Stem.music : Stem.full,
              outStart: tX,
              outEnd: tX + bar,
              srcStart: srcEnd,
              gain: Env([(tX, songGain[x.song]), (tX + bar, 0)]),
              highPass: Env([(tX, 150), (tX + bar, 600)]),
            ),
          );
        }
        return tX;
      case Move.acapella:
        _echoOut(x, beat);
        final nb = next.barSec;
        final before =
            _activity(next, src0 - 2 * nb, src0) >= 0.6 && src0 >= 2 * nb;
        if (before) {
          // Its voice from the two bars before the part, then the part.
          clips.add(
            Clip(
              song: to,
              stem: Stem.voice,
              outStart: tX,
              outEnd: tX + 2 * nb,
              srcStart: src0 - 2 * nb,
              gain: _flat(to),
            ),
          );
          _addBlock(to, 'A capela', tX, tX + 2 * nb, Move.acapella);
          _visual(to, tX, tX + 2 * nb, src0 - 2 * nb);
          _handBlock = true;
          return tX + 2 * nb;
        }
        // The part's own first two bars, voice alone.
        clips.add(
          Clip(
            song: to,
            stem: Stem.voice,
            outStart: tX,
            outEnd: tX + 2 * nb,
            srcStart: src0,
            gain: _flat(to),
          ),
        );
        _addBlock(to, 'A capela', tX, tX + 2 * nb, Move.acapella);
        _visual(to, tX, tX + 2 * nb, src0);
        _skipSrc = 2 * nb;
        _handBlock = true;
        return tX + 2 * nb;
      case Move.drumsVoice:
        // Everything but the drums stops; the next voice comes in over
        // them at this tempo; four bars later its own music takes over.
        final speed = 1 / tempoMatch(from, next).speed;
        final srcEnd = x.srcStart + x.length * x.speed;
        final len = 4 * bar;
        clips.add(
          Clip(
            song: x.song,
            stem: Stem.drums,
            outStart: tX,
            outEnd: tX + len,
            srcStart: srcEnd,
            gain: _flat(x.song),
          ),
        );
        clips.add(
          Clip(
            song: to,
            stem: Stem.voice,
            outStart: tX,
            outEnd: tX + len,
            srcStart: src0,
            speed: speed,
            gain: _flat(to),
            highPass: Env.flat(90),
          ),
        );
        _addBlock(to, 'Voz sobre batería', tX, tX + len, Move.drumsVoice);
        _visual(to, tX, tX + len, src0);
        _skipSrc = len * speed;
        _handBlock = true;
        return tX + len;
    }
  }

  void _echoOut(Clip x, double beat) {
    x.echoAt = x.outEnd - beat;
    x.echoDelay = beat * 0.75;
    x.echoTail = beat * 10;
    x.highPass = Env([(x.outEnd - beat, 20), (x.outEnd + beat * 6, 1200)]);
  }

  double _sung(FusionSong s, int a, int b) {
    final v = s.map.barVoice;
    var t = 0.0, n = 0;
    for (var i = max(0, a); i < min(v.length, b); i++) {
      t += v[i];
      n++;
    }
    return n == 0 ? 0 : t / n;
  }

  /// Share (0..1) of [from]..[to] of song [s] where its voice sings out
  /// (within 10 dB of its usual level).
  double _activity(FusionSong s, double from, double to) {
    final st = s.stats;
    if (st == null || to <= from) return 0;
    final a = max(0, (from / stemStepSec).floor());
    final b = min(st.voiceLevel.length, (to / stemStepSec).ceil());
    if (b <= a) return 0;
    final threshold = pow(10, (st.voiceDb - 10) / 20);
    var on = 0;
    for (var i = a; i < b; i++) {
      if (st.voiceLevel[i] >= threshold) on++;
    }
    return on / (b - a);
  }

  int _barAt(FusionSong s, double sec) =>
      ((sec - s.map.firstBar) / s.barSec).floor();

  /// The host's chorus: first half as it is, second half its music with
  /// the other song's chorus voice (at the host's tempo, in its key).
  /// False (nothing added) when the two do not fit.
  bool _mashup(
    _Chapter ch,
    SongSection sec,
    double start,
    double src0,
    double src1,
    Move move,
  ) {
    final h = songs[ch.song], g = songs[ch.mashupWith!];
    if (g.stats == null || h.stats == null) return false;
    final tm = tempoMatch(h, g);
    if ((tm.speed - 1).abs() > 0.1) return false;
    final shift = bestShift(h.rhythm.key, g.rhythm.key, maxShift: 2);
    final gKey =
        (g.rhythm.key % 12 + shift + 12) % 12 + (g.rhythm.key >= 12 ? 12 : 0);
    if (keyDistance(h.rhythm.key, gKey) > 1) return false;
    // The other's chorus whose voice sings most.
    final gp = _Picks(g);
    int? gc;
    var best = 0.0;
    for (final c in gp.choruses) {
      final v = g.map.sections[c].voice;
      if (v > best) {
        best = v;
        gc = c;
      }
    }
    if (gc == null || best < 0.5) return false;
    final half = (sec.bars ~/ 2 ~/ 4) * 4;
    if (half < 4) return false;
    final bar = h.barSec;
    final mid = start + half * bar - (src0 - h.map.barTime(sec.startBar));
    if (mid <= start + bar) return false;
    final end = start + (src1 - src0);
    // First half: as it is.
    final a = Clip(
      song: ch.song,
      stem: Stem.full,
      outStart: start,
      outEnd: mid,
      srcStart: src0,
      gain: _flat(ch.song),
    );
    final srcMid = src0 + (mid - start);
    final m = Clip(
      song: ch.song,
      stem: Stem.music,
      outStart: mid,
      outEnd: end,
      srcStart: srcMid,
      gain: _flat(ch.song),
    );
    // The voice sits where the host's own voice was.
    final voiceGain =
        songGain[ch.song] *
        pow(
          10,
          ((h.stats!.voiceDb - g.stats!.voiceDb) / 20).clamp(-0.6, 0.6),
        ).toDouble();
    final gStart = g.map.barTime(g.map.sections[gc].startBar);
    final v = Clip(
      song: ch.mashupWith!,
      stem: Stem.voice,
      outStart: mid,
      outEnd: end,
      srcStart: gStart,
      speed: 1 / tm.speed,
      semitones: shift,
      gain: Env.flat(voiceGain),
      highPass: Env.flat(100),
    );
    clips.addAll([a, m, v]);
    _addBlock(ch.song, sectionName(sec.kind), start, mid, move);
    blocks.add(
      FusionBlock(
        song: ch.song,
        label: 'Mashup',
        start: mid,
        end: end,
        mashup: true,
      ),
    );
    _visual(ch.song, start, end, src0);
    _last = m;
    _t = end;
    return true;
  }

  /// The end: the last song's own ending if it plays to the end, else an
  /// echo and a fade.
  void _ending() {
    final x = _last;
    if (x == null) return;
    final s = songs[x.song];
    final srcEnd = x.srcStart + x.length * x.speed;
    if (srcEnd < s.duration - 0.5) {
      _echoOut(x, s.beatSec);
      x.echoTail = s.barSec * 3;
    }
  }

  Arrangement finish(int seed) {
    var dur = 0.0;
    for (final c in clips) {
      dur = max(dur, c.end);
    }
    // The pictures cover the whole result.
    if (visuals.isNotEmpty && visuals.last.outEnd < dur) {
      final v = visuals.removeLast();
      visuals.add(VisualCut(v.song, v.outStart, dur, v.srcStart));
    }
    return Arrangement(
      clips: clips,
      blocks: blocks,
      visuals: visuals,
      duration: dur,
      songGain: songGain,
      seed: seed,
    );
  }
}
