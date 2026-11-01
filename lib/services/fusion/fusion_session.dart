import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../models/song.dart';
import '../library_service.dart';
import '../pcm_decoder.dart';
import '../separation_service.dart';
import '../spectrum.dart';
import 'fusion_cover.dart';
import 'fusion_mixer.dart';
import 'fusion_plan.dart';
import 'fusion_render.dart';
import 'rhythm.dart';
import 'separation.dart';

/// One song ready to be fused: its sound decoded, its beat and key, its
/// spectrum (for the big moment), and, once split, its voice and its
/// music apart.
class FusionTrack {
  FusionTrack({
    required this.song,
    required this.pcmPath,
    required this.rate,
    required this.rhythm,
    required this.spectrum,
    required this.durationSec,
    required this.dropSec,
    this.stems,
  });

  final Song song;
  final String pcmPath;
  final int rate;
  final RhythmInfo rhythm;
  final SpectrumData? spectrum;
  final double durationSec;
  final double? dropSec;

  /// Its voice and its music, once split.
  SongStems? stems;
}

/// What the analysis isolate sends back.
class _Analysis {
  _Analysis(this.rhythm, this.spectrum, this.seconds, this.drop);
  final Map<String, dynamic> rhythm;
  final SpectrumData? spectrum;
  final double seconds;
  final double? drop;
}

/// Everything about making fusions while the fusion screen is open: the
/// decoded songs (kept in a folder of its own, deleted at the end), their
/// voice and music apart (kept a while by [SeparationService]), the
/// preview and the final file.
class FusionSession extends ChangeNotifier {
  FusionSession(LibraryService library, SeparationService separation)
    : this._(library, separation, DateTime.now().millisecondsSinceEpoch);

  FusionSession._(this.library, this.separation, int stamp)
    : dir = Directory(p.join(library.tempDir.path, 'fusion_$stamp')),
      _cancelSplit = p.join(library.tempDir.path, 'fusion_$stamp.parar');

  final LibraryService library;
  final SeparationService separation;
  final Directory dir;
  final String _cancelSplit;
  final Map<String, Future<FusionTrack>> _tracks = {};
  final Map<String, Future<SongStems?>> _splits = {};
  Future<void> _splitQueue = Future.value();

  /// Songs being split (id → 0..1), and those waiting their turn.
  final Map<String, double> splitting = {};
  final Set<String> splitWaiting = {};

  /// Songs whose split failed (id → message).
  final Map<String, String> splitErrors = {};
  var _previews = 0;
  var _disposed = false;
  var _cancelled = false;
  String? _rendering;

  /// Deletes what earlier sessions left behind (the app closed while the
  /// fusion screen was open).
  Future<void> cleanLeftovers() async {
    try {
      await for (final e in library.tempDir.list()) {
        final name = p.basename(e.path);
        if (!name.startsWith('fusion_') || e.path == dir.path) continue;
        if (e is Directory) {
          await e.delete(recursive: true);
        } else if (e is File && name.endsWith('.parar')) {
          // Another screen's mark may still be stopping its split.
          final age = DateTime.now().difference(await e.lastModified());
          if (age > const Duration(minutes: 15)) await e.delete();
        }
      }
    } catch (_) {}
  }

  /// Decodes and analyses [s] (once per session).
  Future<FusionTrack> track(Song s) {
    final known = _tracks[s.id];
    if (known != null) return known;
    final f = _prepare(s);
    _tracks[s.id] = f;
    // A failure is not remembered: the next try starts over.
    f.then(
      (_) {},
      onError: (Object _) {
        _tracks.remove(s.id);
      },
    );
    return f;
  }

  Future<FusionTrack> _prepare(Song s) async {
    await dir.create(recursive: true);
    final pcm = await PcmDecoder.decodeStereo(
      library.musicPath(s),
      p.join(dir.path, '${s.id}.pcm'),
    );
    final path = pcm.path, rate = pcm.sampleRate;
    final specPath = library.spectrumPath(s);
    final r = await _analyzeInIsolate(path, rate, specPath);
    final rhythm = RhythmInfo.fromJson(r.rhythm);
    if (rhythm == null) throw Exception('no se encontró el ritmo');
    return FusionTrack(
      song: s,
      pcmPath: path,
      rate: rate,
      rhythm: rhythm,
      spectrum: r.spectrum,
      durationSec: r.seconds,
      dropSec: r.drop,
      stems: separation.cachedStems(s, library.musicPath(s)),
    );
  }

  /// Splits [t] into voice and music (one song at a time; at once if kept
  /// from before). Null if the screen closed meanwhile.
  Future<SongStems?> split(FusionTrack t) {
    if (t.stems != null) return Future.value(t.stems);
    final id = t.song.id;
    final known = _splits[id];
    if (known != null) return known;
    splitErrors.remove(id);
    splitWaiting.add(id);
    notifyListeners();
    final f = _splitQueue.then((_) => _split(t));
    _splitQueue = f.then((_) {}, onError: (Object _) {});
    _splits[id] = f;
    f.then(
      (_) => _splits.remove(id),
      onError: (Object e) {
        _splits.remove(id);
        splitErrors[id] = 'No se pudo separar la voz de la música';
        _notify();
      },
    );
    return f;
  }

  Future<SongStems?> _split(FusionTrack t) async {
    final id = t.song.id;
    splitWaiting.remove(id);
    if (_disposed) return null;
    // Kept from before, or split meanwhile by another screen.
    final kept = separation.cachedStems(t.song, library.musicPath(t.song));
    if (kept != null) {
      t.stems = kept;
      _notify();
      return kept;
    }
    splitting[id] = 0;
    _notify();
    // The split reports once per half minute of song, which on a phone
    // with the good model can be minutes apart: between reports the
    // progress moves on at the pace of the last chunk, never reaching the
    // next report.
    var reported = 0.0, step = 0.0;
    var since = DateTime.now();
    Duration? chunkTime;
    final ticker = Timer.periodic(const Duration(milliseconds: 700), (_) {
      final per = chunkTime;
      if (per == null || step <= 0) return;
      final frac =
          DateTime.now().difference(since).inMilliseconds /
          max(1, per.inMilliseconds);
      splitting[id] = reported + step * min(0.9, frac);
      _notify();
    });
    try {
      final stems = await separation.split(
        t.song,
        mediaPath: library.musicPath(t.song),
        pcmPath: t.pcmPath,
        rate: t.rate,
        cancelMark: _cancelSplit,
        onProgress: (d) {
          final now = DateTime.now();
          if (step == 0) step = d;
          chunkTime = now.difference(since);
          since = now;
          reported = d;
          splitting[id] = d;
          _notify();
        },
      );
      if (stems != null) t.stems = stems;
      return stems;
    } finally {
      ticker.cancel();
      splitting.remove(id);
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// The plan for the music of [a] and the voice of [b] (both split).
  FusionPlan plan(
    FusionTrack a,
    FusionTrack b, {
    int shiftBars = 0,
    double balance = 0.5,
  }) => planFusion(
    a: a.rhythm,
    b: b.rhythm,
    durA: a.stems?.stats.seconds ?? a.durationSec,
    durB: b.stems?.stats.seconds ?? b.durationSec,
    dropA: a.dropSec,
    dropB: b.dropSec,
    musicDb: a.stems?.stats.musicDb,
    voice: b.stems?.stats,
    shiftBars: shiftBars,
    balance: balance,
  );

  /// About half a minute around the moment both songs meet, as a WAV.
  Future<String> preview(FusionTrack a, FusionTrack b, FusionPlan plan) async {
    await dir.create(recursive: true);
    final from = max(0.0, plan.focusSec - 10);
    final length = min(30.0, plan.durationSec - from);
    final out = p.join(dir.path, 'escucha_${_previews++}.wav');
    await mixFusionToWav(
      pcmA: a.stems!.musicPath,
      rateA: separationRate,
      pcmB: b.stems!.voicePath,
      rateB: separationRate,
      plan: plan,
      outPath: out,
      from: from,
      length: length,
    );
    return out;
  }

  /// Writes the whole fusion and adds it to the library as a new song.
  /// [onProgress] gets 0..1 and what is being done.
  Future<({Song song, String level})> save(
    FusionTrack a,
    FusionTrack b,
    FusionPlan plan, {
    void Function(double done, String what)? onProgress,
  }) async {
    await dir.create(recursive: true);
    _cancelled = false;
    final visualA = _visual(a.song);
    final visualB = _visual(b.song);
    // Mac and iPhone: only the sound (their libmpv cannot encode video).
    final hasVideo =
        !Platform.isMacOS &&
        !Platform.isIOS &&
        (visualA.isVideo || visualB.isVideo);
    final mixShare = hasVideo ? 0.3 : 0.6;

    onProgress?.call(0, 'Mezclando el sonido');
    final wav = p.join(dir.path, 'fusion.wav');
    await mixFusionToWav(
      pcmA: a.stems!.musicPath,
      rateA: separationRate,
      pcmB: b.stems!.voicePath,
      rateB: separationRate,
      plan: plan,
      outPath: wav,
      onProgress: (d) => onProgress?.call(d * mixShare, 'Mezclando el sonido'),
    );
    if (_disposed || _cancelled) throw const FusionCancelled();

    const step = 0.2;
    final weights = videoMix(
      plan,
      a: a.spectrum,
      b: b.spectrum,
      voice: b.stems?.stats,
      stepSec: step,
    );
    final what = hasVideo ? 'Mezclando los vídeos' : 'Guardando';
    onProgress?.call(mixShare, what);
    final out = p.join(dir.path, hasVideo ? 'fusion.mp4' : 'fusion.m4a');
    _rendering = out;
    FusionRenderResult result;
    try {
      result = await renderFusionFile(
        FusionRenderJob(
          wavPath: wav,
          outPath: out,
          a: visualA,
          b: visualB,
          plan: plan,
          weights: weights,
          stepSec: step,
        ),
        onProgress: (d) =>
            onProgress?.call(mixShare + d * (0.97 - mixShare), what),
      );
    } catch (e) {
      if (_disposed || _cancelled) {
        for (final f in [wav, out, '$out.cancelar']) {
          _deleteQuietly(f);
        }
        throw const FusionCancelled();
      }
      // A phone whose encoders all failed (and Mac and iPhone, whose
      // libmpv has none) still gets its fusion, as the mixed WAV (bigger,
      // same sound).
      if (!Platform.isAndroid && !Platform.isMacOS && !Platform.isIOS) {
        rethrow;
      }
      _deleteQuietly(out);
      result = (path: wav, level: 'audio');
    } finally {
      _rendering = null;
    }
    if (_disposed || _cancelled) {
      _deleteQuietly(result.path);
      throw const FusionCancelled();
    }
    if (result.path != wav) _deleteQuietly(wav);

    onProgress?.call(0.98, 'Añadiendo a tu música');
    final coverA = library.coverPath(a.song);
    final coverB = library.coverPath(b.song);
    final cover = await _coverInIsolate(coverA, coverB);
    final song = await library.addFusion(
      file: result.path,
      title: fusionTitle(a.song, b.song),
      artist: fusionArtist(a.song, b.song),
      durationMs: (plan.durationSec * 1000).round(),
      description: fusionDescription(a, b, plan),
      cover: cover,
      genre: a.song.genre ?? b.song.genre,
    );
    onProgress?.call(1, 'Lista');
    return (song: song, level: result.level);
  }

  FusionVisual _visual(Song s) {
    if (s.isVideo) return FusionVisual(video: library.musicPath(s));
    final cover = library.coverPath(s);
    if (cover != null && File(cover).existsSync()) {
      return FusionVisual(image: cover);
    }
    return const FusionVisual();
  }

  /// Stops a save in progress (it ends with [FusionCancelled]).
  Future<void> cancel() async {
    _cancelled = true;
    await cancelFusionRender(outPath: _rendering);
  }

  /// Stops any split, deletes the decoded songs and anything half
  /// written.
  @override
  Future<void> dispose() async {
    _disposed = true;
    super.dispose();
    final splitsRunning = splitting.isNotEmpty || _splits.isNotEmpty;
    if (splitsRunning) {
      try {
        File(_cancelSplit).writeAsStringSync('');
      } catch (_) {}
    }
    if (_rendering != null) await cancelFusionRender(outPath: _rendering);
    // The split running stops at the end of its chunk; then its mark can
    // go.
    try {
      await _splitQueue.timeout(const Duration(minutes: 2));
    } catch (_) {}
    _deleteQuietly(_cancelSplit);
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  static void _deleteQuietly(String path) {
    try {
      File(path).deleteSync();
    } catch (_) {}
  }
}

/// The fusion screen was closed while saving.
class FusionCancelled implements Exception {
  const FusionCancelled();
}

/// "Voice song × music song": the voice is what people recognise first.
String fusionTitle(Song music, Song voice) => '${voice.title} × ${music.title}';

String fusionArtist(Song music, Song voice) {
  if (music.artist == voice.artist) return voice.artist;
  if (voice.artist == LibraryService.unknownArtist) return music.artist;
  if (music.artist == LibraryService.unknownArtist) return voice.artist;
  return '${voice.artist} × ${music.artist}';
}

/// What was done, in words, for the song's description.
String fusionDescription(FusionTrack a, FusionTrack b, FusionPlan plan) {
  String who(Song s) => s.artist == LibraryService.unknownArtist
      ? '«${s.title}»'
      : '«${s.title}» (${s.artist})';
  final lines = <String>[
    'Fusión hecha con Sonda: la voz de ${who(b.song)} sobre la música de '
        '${who(a.song)}.',
    '${plan.bpm.round()} BPM, ${a.rhythm.keyName}.',
  ];
  final pct = ((plan.speedB - 1) * 100).round();
  final changes = <String>[
    if (pct != 0) '${pct > 0 ? 'acelerada' : 'frenada'} un ${pct.abs()} %',
    if (plan.semitonesB != 0)
      '${plan.semitonesB > 0 ? 'subida' : 'bajada'} '
          '${plan.semitonesB.abs()} semitono${plan.semitonesB.abs() == 1 ? '' : 's'}',
  ];
  if (changes.isNotEmpty) {
    lines.add('La voz va ${changes.join(' y ')}.');
  }
  return lines.join(' ');
}

// Isolate jobs live in functions of their own: a closure takes the
// variables of the whole function it is written in, and the UI's callbacks
// cannot go to another isolate.

Future<_Analysis> _analyzeInIsolate(String path, int rate, String? specPath) =>
    Isolate.run(() => _analyze(path, rate, specPath));

Future<Uint8List?> _coverInIsolate(String? a, String? b) => Isolate.run(() {
  Uint8List? read(String? path) {
    if (path == null) return null;
    final f = File(path);
    return f.existsSync() ? f.readAsBytesSync() : null;
  }

  return fusionCoverBytes(read(a), read(b));
});

/// In the analysis isolate: the beat and key from a mono copy at about
/// 11 kHz, and the spectrum (the song's own file, or made here).
Future<_Analysis> _analyze(String pcmPath, int rate, String? specPath) async {
  final pcm = StereoPcm.read(pcmPath, rate);
  final frames = pcm.frames;
  final factor = max(1, (pcm.rate / 11025).round());
  final n = frames ~/ factor;
  final mono = Float32List(n);
  final d = pcm.data;
  for (var i = 0; i < n; i++) {
    var acc = 0;
    final base = i * factor * 2;
    for (var k = 0; k < factor * 2; k++) {
      acc += d[base + k];
    }
    mono[i] = acc / (factor * 2 * 32768);
  }
  final rhythm = analyzeRhythm(mono, pcm.rate ~/ factor);

  SpectrumData? spectrum;
  if (specPath != null) spectrum = await SpectrumData.load(specPath);
  if (spectrum == null) {
    // Not analysed yet: a spectrum from a mono copy at half the rate.
    final half = frames ~/ 2;
    final m = Int16List(half);
    for (var i = 0; i < half; i++) {
      final o = i * 4;
      m[i] = ((d[o] + d[o + 1] + d[o + 2] + d[o + 3]) >> 2);
    }
    spectrum = analyzePcm(m, sampleRate: pcm.rate ~/ 2);
  }
  final drop = spectrum.findDrop();
  return _Analysis(
    rhythm.toJson(),
    spectrum,
    frames / pcm.rate,
    drop == null ? null : drop.inMilliseconds / 1000,
  );
}
