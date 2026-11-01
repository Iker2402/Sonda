import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../models/song.dart';
import '../library_service.dart';
import '../pcm_decoder.dart';
import '../separation_service.dart';
import 'fusion_arrange.dart';
import 'fusion_cover.dart';
import 'fusion_engine.dart';
import 'fusion_render.dart';
import 'rhythm.dart';
import 'structure.dart';

/// One song ready to be fused: its sound decoded, its beat and key, how
/// loud it is, and, once split and analysed, its voice, music and drums
/// apart and the map of its parts.
class FusionTrack {
  FusionTrack({
    required this.song,
    required this.pcmPath,
    required this.rate,
    required this.rhythm,
    required this.durationSec,
    required this.loudDb,
    this.stems,
  });

  final Song song;
  final String pcmPath;
  final int rate;
  final RhythmInfo rhythm;
  final double durationSec;

  /// dBFS RMS of its loud parts.
  final double loudDb;

  /// Its parts, once split (and analysed: see [ready]).
  SongStems? stems;

  bool get ready => stems?.analysed ?? false;
  SongMap? get map => stems?.map;
}

/// What the analysis isolate sends back.
class _Analysis {
  _Analysis(this.rhythm, this.seconds, this.loud);
  final Map<String, dynamic> rhythm;
  final double seconds;
  final double loud;
}

/// Everything about making fusions while the fusion screen is open: the
/// decoded songs (kept in a folder of its own, deleted at the end), their
/// parts and maps (kept a while by [SeparationService]), the result heard
/// first and the final file.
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

  /// Songs being split or analysed (id → 0..1), what is being done to
  /// each, and those waiting their turn.
  final Map<String, double> splitting = {};
  final Map<String, String> splitStage = {};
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
    final r = await _analyzeInIsolate(path, rate);
    final rhythm = RhythmInfo.fromJson(r.rhythm);
    if (rhythm == null) throw Exception('no se encontró el ritmo');
    return FusionTrack(
      song: s,
      pcmPath: path,
      rate: rate,
      rhythm: rhythm,
      durationSec: r.seconds,
      loudDb: r.loud,
      stems: separation.cachedStems(s, library.musicPath(s)),
    );
  }

  /// Splits [t] into voice and music and finds its drums and parts (one
  /// song at a time; at once if kept from before). Null if the screen
  /// closed meanwhile.
  Future<SongStems?> split(FusionTrack t) {
    if (t.ready) return Future.value(t.stems);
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
    final kept =
        t.stems ?? separation.cachedStems(t.song, library.musicPath(t.song));
    if (kept != null) {
      t.stems = kept;
      if (kept.analysed) {
        _notify();
        return kept;
      }
      return _analyse(t, kept);
    }
    splitting[id] = 0;
    splitStage[id] = 'Separando la voz y la música';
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
      if (stems == null) return null;
      t.stems = stems;
      ticker.cancel();
      return await _analyse(t, stems);
    } finally {
      ticker.cancel();
      splitting.remove(id);
      splitStage.remove(id);
      _notify();
    }
  }

  /// The drums and the map of parts of [t], once split.
  Future<SongStems?> _analyse(FusionTrack t, SongStems stems) async {
    final id = t.song.id;
    splitting[id] = 0;
    splitStage[id] = 'Buscando estrofas y estribillos';
    _notify();
    try {
      final done = await separation.analyse(
        t.song,
        stems,
        mediaPath: library.musicPath(t.song),
        rhythm: t.rhythm,
        cancelMark: _cancelSplit,
        onProgress: (d) {
          splitting[id] = d;
          _notify();
        },
      );
      if (done != null) t.stems = done;
      return done;
    } finally {
      splitting.remove(id);
      splitStage.remove(id);
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// The plan: whole parts of [a] and [b] taking turns (both analysed).
  Arrangement arrange(
    FusionTrack a,
    FusionTrack b, {
    FusionLength length = FusionLength.normal,
    double balance = 0.5,
    int seed = 0,
  }) => arrangeFusion(
    [_song(a), _song(b)],
    length: length,
    balance: balance,
    seed: seed,
  );

  FusionSong _song(FusionTrack t) => FusionSong(
    map: t.map!,
    rhythm: t.rhythm,
    duration: t.stems!.stats.seconds,
    loudDb: t.loudDb,
    stats: t.stems!.stats,
    hasDrums: t.stems!.drumsPath != null,
  );

  List<SongSources> _sources(FusionTrack a, FusionTrack b) => [
    for (final t in [a, b])
      SongSources(
        full: t.pcmPath,
        fullRate: t.rate,
        voice: t.stems!.voicePath,
        music: t.stems!.musicPath,
        drums: t.stems!.drumsPath,
      ),
  ];

  /// The last result heard, kept for saving.
  Arrangement? _heard;
  String? _heardPath;

  /// The whole result as a WAV, to hear before saving. [onProgress] gets
  /// 0..1.
  Future<String> preview(
    FusionTrack a,
    FusionTrack b,
    Arrangement arr, {
    void Function(double done)? onProgress,
  }) async {
    if (identical(arr, _heard) && _heardPath != null) {
      if (File(_heardPath!).existsSync()) return _heardPath!;
    }
    await dir.create(recursive: true);
    final out = p.join(dir.path, 'escucha_${_previews++}.wav');
    await renderArrangementToWav(
      arr: arr,
      sources: _sources(a, b),
      outPath: out,
      onProgress: onProgress,
    );
    // Only the last one is kept.
    final old = _heardPath;
    if (old != null) _deleteQuietly(old);
    _heard = arr;
    _heardPath = out;
    return out;
  }

  /// Writes the whole fusion and adds it to the library as a new song.
  /// [onProgress] gets 0..1 and what is being done.
  Future<({Song song, String level})> save(
    FusionTrack a,
    FusionTrack b,
    Arrangement arr, {
    void Function(double done, String what)? onProgress,
  }) async {
    await dir.create(recursive: true);
    _cancelled = false;
    final visuals = [_visual(a.song), _visual(b.song)];
    // Mac and iPhone: only the sound (their libmpv cannot encode video).
    final hasVideo =
        !Platform.isMacOS && !Platform.isIOS && visuals.any((v) => v.isVideo);
    final mixShare = hasVideo ? 0.3 : 0.6;

    onProgress?.call(0, 'Mezclando el sonido');
    final String wav;
    if (identical(arr, _heard) &&
        _heardPath != null &&
        File(_heardPath!).existsSync()) {
      // Already made to be heard: the same file.
      wav = p.join(dir.path, 'fusion.wav');
      await File(_heardPath!).copy(wav);
    } else {
      wav = p.join(dir.path, 'fusion.wav');
      await renderArrangementToWav(
        arr: arr,
        sources: _sources(a, b),
        outPath: wav,
        onProgress: (d) =>
            onProgress?.call(d * mixShare, 'Mezclando el sonido'),
      );
    }
    if (_disposed || _cancelled) throw const FusionCancelled();

    final what = hasVideo ? 'Montando el vídeo' : 'Guardando';
    onProgress?.call(mixShare, what);
    final out = p.join(dir.path, hasVideo ? 'fusion.mp4' : 'fusion.m4a');
    _rendering = out;
    FusionRenderResult result;
    try {
      result = await renderFusionFile(
        FusionRenderJob(
          wavPath: wav,
          outPath: out,
          visuals: visuals,
          cuts: arr.visuals,
          durationSec: arr.duration,
          workDir: dir.path,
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
      durationMs: (arr.duration * 1000).round(),
      description: fusionDescription(a.song, b.song, arr),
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

/// "Song 1 × Song 2".
String fusionTitle(Song a, Song b) => '${a.title} × ${b.title}';

String fusionArtist(Song a, Song b) {
  if (a.artist == b.artist) return a.artist;
  if (b.artist == LibraryService.unknownArtist) return a.artist;
  if (a.artist == LibraryService.unknownArtist) return b.artist;
  return '${a.artist} × ${b.artist}';
}

/// What was done, in words, for the song's description: its parts in
/// order and how each came in.
String fusionDescription(Song a, Song b, Arrangement arr) {
  String who(Song s) => s.artist == LibraryService.unknownArtist
      ? '«${s.title}»'
      : '«${s.title}» (${s.artist})';
  final names = [a.title, b.title];
  final parts = <String>[];
  for (final blk in arr.blocks) {
    final how = blk.move == null
        ? ''
        : '${moveName(blk.move!).toLowerCase()} → ';
    final what = blk.mashup
        ? 'mashup: la música de «${names[blk.song]}» con la voz de '
              '«${names[1 - blk.song]}»'
        : '${blk.label.toLowerCase()} de «${names[blk.song]}»';
    parts.add('$how$what');
  }
  return 'Fusión hecha con Sonda con ${who(a)} y ${who(b)}: '
      '${parts.join(', ')}.';
}

// Isolate jobs live in functions of their own: a closure takes the
// variables of the whole function it is written in, and the UI's callbacks
// cannot go to another isolate.

Future<_Analysis> _analyzeInIsolate(String path, int rate) =>
    Isolate.run(() => _analyze(path, rate));

Future<Uint8List?> _coverInIsolate(String? a, String? b) => Isolate.run(() {
  Uint8List? read(String? path) {
    if (path == null) return null;
    final f = File(path);
    return f.existsSync() ? f.readAsBytesSync() : null;
  }

  return fusionCoverBytes(read(a), read(b));
});

/// In the analysis isolate: the beat and key from a mono copy at about
/// 11 kHz, and how loud the song is where it is loud (the louder half of
/// its 0.4 s windows).
_Analysis _analyze(String pcmPath, int rate) {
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
  final win = max(1, (0.4 * pcm.rate / factor).round());
  final levels = <double>[];
  for (var i = 0; i + win <= n; i += win) {
    var e = 0.0;
    for (var j = i; j < i + win; j++) {
      e += mono[j] * mono[j];
    }
    levels.add(e / win);
  }
  levels.sort();
  final loud = levels.isEmpty
      ? 1e-6
      : levels.sublist(levels.length ~/ 2).reduce((x, y) => x + y) /
            (levels.length - levels.length ~/ 2);
  return _Analysis(
    rhythm.toJson(),
    frames / pcm.rate,
    10 * log(loud + 1e-12) / ln10,
  );
}
