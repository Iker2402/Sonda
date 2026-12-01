import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/song.dart';
import '../test_mode.dart';
import 'audio_quality.dart';
import 'media_processing.dart';
import 'metadata_cleaner.dart';

import 'pcm_decoder.dart';
import 'spectrum.dart';
import 'video_frames.dart';
import 'settings_service.dart';

class ImportProgress {
  const ImportProgress(this.done, this.total, this.current);
  final int done;
  final int total;
  final String current;
}

class ImportResult {
  ImportResult({this.added = 0, this.skipped = 0, this.failed = 0});
  int added;
  int skipped;
  int failed;
}

/// Owns the app's private music folder and the library index (library.json).
///
/// Layout (inside the app's support directory):
///   Biblioteca/musica/    imported audio & video files
///   Biblioteca/portadas/  square cover JPEGs
///   Biblioteca/letras/    .lrc / .txt lyrics
///   Biblioteca/library.json
class LibraryService extends ChangeNotifier {
  LibraryService(this.settings);
  final SettingsService settings;

  late Directory root;
  late Directory musicDir;
  late Directory coversDir;
  late Directory lyricsDir;
  late Directory spectrumDir;
  late Directory tempDir;
  File get _indexFile => File(p.join(root.path, 'library.json'));

  final Map<String, Song> _songs = {};
  final List<Playlist> playlists = [];

  /// What was deleted here (song ids, `k:` + the original file's key, and
  /// list ids), so the Wi-Fi sync never brings it back from the other
  /// device. Importing or restoring the same thing again clears it.
  final Set<String> deletedSongs = {};
  final Set<String> deletedPlaylists = {};
  static const _maxDeleted = 5000;

  bool isDeletedSong(Song s) =>
      deletedSongs.contains(s.id) ||
      (s.sourceKey != null && deletedSongs.contains('k:${s.sourceKey}'));

  void _forgetDeleted(Song s) {
    deletedSongs.remove(s.id);
    if (s.sourceKey != null) deletedSongs.remove('k:${s.sourceKey}');
  }

  static void _cap(Set<String> set) {
    if (set.length <= _maxDeleted) return;
    final keep = set.skip(set.length - _maxDeleted).toList();
    set
      ..clear()
      ..addAll(keep);
  }

  final ValueNotifier<ImportProgress?> importProgress = ValueNotifier(null);

  /// Called when a song is removed so the player can drop it from the queue.
  void Function(String songId)? onSongRemoved;

  Timer? _saveTimer;
  final _rand = Random();

  List<Song> get allSongs => _songs.values.toList(growable: false);
  int get count => _songs.length;
  Song? byId(String id) => _songs[id];

  String musicPath(Song s) => p.join(musicDir.path, s.fileName);
  String? coverPath(Song s) =>
      s.coverFile == null ? null : p.join(coversDir.path, s.coverFile);
  String? lyricsPath(Song s) =>
      s.lyricsFile == null ? null : p.join(lyricsDir.path, s.lyricsFile);
  String? spectrumPath(Song s) =>
      s.spectrumFile == null ? null : p.join(spectrumDir.path, s.spectrumFile);
  String? playlistCoverPath(Playlist pl) =>
      pl.coverFile == null ? null : p.join(coversDir.path, pl.coverFile);

  Future<void> load() async {
    final base = await getApplicationSupportDirectory();
    root = Directory(p.join(base.path, 'Biblioteca'));
    if (sondaTestMode) {
      // The automatic tester starts every run from an empty library of its
      // own, next to (never inside) the real one.
      root = Directory(p.join(base.path, 'Biblioteca-prueba'));
      if (await root.exists()) await root.delete(recursive: true);
    }
    musicDir = Directory(p.join(root.path, 'musica'));
    coversDir = Directory(p.join(root.path, 'portadas'));
    lyricsDir = Directory(p.join(root.path, 'letras'));
    spectrumDir = Directory(p.join(root.path, 'espectros'));
    tempDir = Directory(p.join(root.path, 'tmp'));
    for (final d in [musicDir, coversDir, lyricsDir, spectrumDir, tempDir]) {
      await d.create(recursive: true);
    }
    final f = _indexFile;
    if (await f.exists()) {
      try {
        // Parsed away from the screen's thread: a big library (and its
        // listening log) would otherwise freeze the start for a moment.
        final data = await _readIndexApart(f.path);
        for (final j in (data['songs'] as List? ?? const [])) {
          final s = Song.fromJson(j as Map<String, dynamic>);
          if (File(musicPath(s)).existsSync()) _songs[s.id] = s;
        }
        for (final j in (data['playlists'] as List? ?? const [])) {
          playlists.add(Playlist.fromJson(j as Map<String, dynamic>));
        }
        for (final j in (data['plays'] as List? ?? const [])) {
          final e = j as List;
          plays.add((id: e[0] as String, at: (e[1] as num).toInt()));
        }
        final deleted = data['deleted'] as Map<String, dynamic>? ?? const {};
        deletedSongs.addAll(
          (deleted['songs'] as List? ?? const []).cast<String>(),
        );
        deletedPlaylists.addAll(
          (deleted['playlists'] as List? ?? const []).cast<String>(),
        );
      } catch (e) {
        // Keep a copy of the broken file instead of silently losing it.
        await f.copy(
          '${f.path}.corrupt-${DateTime.now().millisecondsSinceEpoch}',
        );
      }
    }
    _cleanOldTags();
  }

  static const unknownArtist = 'Artista desconocido';

  /// Once (v1.7.0): songs imported before get the same clean-up as new ones
  /// ("(Official Video)", VEVO channels, "Artista - Título" in the title,
  /// year 0...).
  void _cleanOldTags() {
    if (settings.tagsCleanedVersion >= 1) return;
    var changed = false;
    for (final s in _songs.values) {
      final c = cleanTags(
        title: s.title,
        artist: s.artist == unknownArtist ? null : s.artist,
        album: s.album,
        year: s.year,
        fileName: '',
      );
      final artist = c.artist ?? unknownArtist;
      if (c.title != s.title ||
          artist != s.artist ||
          (c.album ?? '') != s.album ||
          c.year != s.year) {
        s
          ..title = c.title
          ..artist = artist
          ..album = c.album ?? ''
          ..year = c.year;
        changed = true;
      }
    }
    settings.tagsCleanedVersion = 1;
    if (changed) _scheduleSave();
  }

  // ---------------------------------------------------------------- queries

  List<Song> sorted(Iterable<Song> songs, [SortMode? mode]) {
    final list = songs.toList();
    int byText(String a, String b) =>
        a.toLowerCase().compareTo(b.toLowerCase());
    switch (mode ?? settings.sortMode) {
      case SortMode.recientes:
        list.sort((a, b) => b.addedAt.compareTo(a.addedAt));
      case SortMode.titulo:
        list.sort((a, b) => byText(a.title, b.title));
      case SortMode.artista:
        list.sort((a, b) {
          final c = byText(a.artist, b.artist);
          return c != 0 ? c : byText(a.title, b.title);
        });
      case SortMode.masEscuchadas:
        list.sort((a, b) => b.playCount.compareTo(a.playCount));
    }
    return list;
  }

  /// Songs matching [query] in the title, artist, album, genre, year or,
  /// from 3 letters on, the lyrics (see [loadLyricsIndex]).
  List<Song> search(String query) {
    final q = _normalize(query);
    final all = sorted(_songs.values);
    if (q.isEmpty) return all;
    final inLyrics = q.length >= 3;
    return all
        .where(
          (s) =>
              _normalize(s.title).contains(q) ||
              _normalize(s.artist).contains(q) ||
              _normalize(s.album).contains(q) ||
              (s.genre != null && _normalize(s.genre!).contains(q)) ||
              (s.year != null && '${s.year}' == q.trim()) ||
              (inLyrics && (_lyricsIndex[s.id]?.contains(q) ?? false)),
        )
        .toList();
  }

  /// Lyrics of every song, normalised and without LRC time tags, for the
  /// search. Read once from disk, in the background, the first time the
  /// search is used.
  final Map<String, String> _lyricsIndex = {};
  bool _lyricsIndexed = false;

  static final _lrcTag = RegExp(r'\[[^\]]*\]');

  Future<void> loadLyricsIndex() async {
    if (_lyricsIndexed) return;
    _lyricsIndexed = true;
    for (final s in _songs.values.toList()) {
      if (s.lyricsFile == null) continue;
      try {
        final text = await readLyrics(s);
        if (text != null) _indexLyrics(s, text);
      } catch (_) {}
    }
    notifyListeners();
  }

  void _indexLyrics(Song s, String text) {
    _lyricsIndex[s.id] = _normalize(
      text.replaceAll(_lrcTag, ' ').replaceAll(RegExp(r'\s+'), ' '),
    );
  }

  List<Song> get favorites => sorted(_songs.values.where((s) => s.favorite));

  List<Song> get recentlyPlayed {
    final l = _songs.values.where((s) => s.lastPlayedAt > 0).toList()
      ..sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
    return l.take(30).toList();
  }

  List<Song> songsOf(Playlist pl) =>
      pl.songIds.map((id) => _songs[id]).whereType<Song>().toList();

  static String _normalize(String s) {
    const from = 'áàäâéèëêíìïîóòöôúùüûñç';
    const to = 'aaaaeeeeiiiioooouuuunc';
    final lower = s.toLowerCase();
    final b = StringBuffer();
    for (final ch in lower.split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString().trim();
  }

  // ---------------------------------------------------------------- import

  static const importExtensions = [
    'mp3',
    'm4a',
    'aac',
    'flac',
    'wav',
    'ogg',
    'opus',
    'mp4',
    'm4v',
    'mov',
    'mkv',
    'webm',
  ];

  /// Opens the system picker and imports the chosen files.
  Future<ImportResult?> pickAndImport() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Elige canciones para importar',
      type: FileType.custom,
      allowedExtensions: importExtensions,
    );
    if (files.isEmpty) return null;
    return importFiles(files.map(_PickedSource.new).toList());
  }

  /// Desktop: import every supported file in a folder (recursively).
  Future<ImportResult?> pickFolderAndImport() async {
    final dir = await FilePicker.getDirectoryPath(
      dialogTitle: 'Elige una carpeta con música',
    );
    if (dir == null) return null;
    return importPaths(await _scanFolder(dir));
  }

  Future<List<String>> _scanFolder(String dir) async {
    final out = <String>[];
    await for (final e in Directory(
      dir,
    ).list(recursive: true, followLinks: false)) {
      if (e is File &&
          importExtensions.contains(
            p.extension(e.path).replaceFirst('.', '').toLowerCase(),
          )) {
        out.add(e.path);
      }
    }
    return out;
  }

  /// Import local paths (folder import, drag & drop).
  Future<ImportResult> importPaths(List<String> paths) async {
    final expanded = <String>[];
    for (final path in paths) {
      if (await FileSystemEntity.isDirectory(path)) {
        expanded.addAll(await _scanFolder(path));
      } else if (importExtensions.contains(
        p.extension(path).replaceFirst('.', '').toLowerCase(),
      )) {
        expanded.add(path);
      }
    }
    return importFiles(expanded.map(_PathSource.new).toList());
  }

  Future<ImportResult> importFiles(List<ImportSource> sources) async {
    final result = ImportResult();
    final existingKeys = _songs.values
        .map((s) => s.sourceKey)
        .whereType<String>()
        .toSet();
    for (var i = 0; i < sources.length; i++) {
      final src = sources[i];
      importProgress.value = ImportProgress(i, sources.length, src.name);
      try {
        final size = await src.length();
        final key = '${src.name.toLowerCase()}|$size';
        if (existingKeys.contains(key)) {
          result.skipped++;
          continue;
        }
        final song = await _importOne(src, key);
        existingKeys.add(key);
        _songs[song.id] = song;
        _forgetDeleted(song);
        result.added++;
        // Refresh the list every few songs so big imports feel alive.
        if (result.added % 5 == 0) notifyListeners();
      } catch (e) {
        debugPrint('Import failed for ${src.name}: $e');
        result.failed++;
      }
    }
    importProgress.value = null;
    _scheduleSave();
    notifyListeners();
    scheduleAnalysis();
    if (result.added > 0) onSongsAdded?.call();
    return result;
  }

  // ---------------------------------------------------------------- spectrum

  bool _analysing = false;

  /// Song ids currently being analysed (UI can show a small badge).
  final ValueNotifier<String?> analysing = ValueNotifier(null);

  bool _needsAnalysis(Song s) =>
      (s.spectrumFile == null || s.loudnessDb == null || s.cutoffHz == null) &&
      !_analysisFailed.contains(s.id);

  /// Songs still waiting to be analysed (spectrum + loudness).
  int get pendingAnalysis => _songs.values.where(_needsAnalysis).length;

  /// Analyses, one at a time in the background, every song that still has
  /// no spectrum file or loudness. Cheap to call repeatedly.
  void scheduleAnalysis() {
    if (_analysing) return;
    _analysing = true;
    Future<void>(() async {
      try {
        while (true) {
          final next = _songs.values.where(_needsAnalysis).firstOrNull;
          if (next == null) break;
          analysing.value = next.id;
          try {
            await analyzeSong(next);
          } catch (e) {
            debugPrint('Spectrum analysis failed for ${next.title}: $e');
            _analysisFailed.add(next.id);
          }
        }
      } finally {
        analysing.value = null;
        _analysing = false;
      }
    });
  }

  final Set<String> _analysisFailed = {};

  /// Spectrum and loudness (for the visuals and "volumen uniforme") and
  /// the real quality of the file. Only what is still missing is done.
  Future<void> analyzeSong(Song s) async {
    if (s.spectrumFile == null || s.loudnessDb == null) {
      await _analyzeSpectrum(s);
    }
    if (s.cutoffHz == null) await _checkQuality(s);
  }

  /// "Calidad real": decodes ~24 s from the middle at the file's own rate
  /// and finds where its top end was cut (see detectCutoff).
  Future<void> _checkQuality(Song s) async {
    final pcm = p.join(tempDir.path, '${s.id}.q.pcm');
    try {
      final dur = s.durationMs;
      final len = dur > 0 ? min(24000, dur) : 24000;
      final start = dur > len ? ((dur - len) * 0.4).round() : 0;
      final res = await PcmDecoder.decodeSegment(
        musicPath(s),
        pcm,
        startMs: start,
        durationMs: len,
      );
      final path = res.path;
      final rate = res.sampleRate;
      final cut = await Isolate.run(() => detectCutoffInFile(path, rate));
      s.cutoffHz = cut ?? 0;
      s.bitrateKbps = declaredKbps(File(musicPath(s)), s.durationMs);
      _scheduleSave();
      onSpectrumReady?.call(s);
      notifyListeners();
    } finally {
      _deleteQuietly(pcm);
    }
  }

  /// Decodes the song to PCM and stores its spectrum next to the library.
  Future<void> _analyzeSpectrum(Song s) async {
    final pcm = p.join(tempDir.path, '${s.id}.pcm');
    final out = '${s.id}.spec';
    try {
      final res = await PcmDecoder.decode(musicPath(s), pcm);
      final loudness = await analyzePcmFile(
        pcmPath: res.path,
        sampleRate: res.sampleRate,
        outPath: p.join(spectrumDir.path, out),
      );
      s.spectrumFile = out;
      s.loudnessDb = loudness ?? SpectrumData.silentDb;
      _scheduleSave();
      onSpectrumReady?.call(s);
      notifyListeners();
    } finally {
      _deleteQuietly(pcm);
    }
  }

  /// Called when a song's spectrum becomes available (player refreshes).
  void Function(Song song)? onSpectrumReady;

  Future<Song> _importOne(ImportSource src, String key) async {
    final id = _newId();
    final ext = p.extension(src.name).toLowerCase();
    final fileName = '$id$ext';
    final dest = File(p.join(musicDir.path, fileName));
    try {
      await src.copyTo(dest);
      final original = p.basenameWithoutExtension(src.name);
      final meta = await processMediaFile(
        mediaPath: dest.path,
        coversDir: coversDir.path,
        id: id,
        originalName: original,
      );
      final song = Song(
        id: id,
        title: meta.title ?? original,
        artist: meta.artist ?? unknownArtist,
        album: meta.album ?? '',
        fileName: fileName,
        durationMs: meta.durationMs ?? 0,
        coverFile: meta.coverFile,
        seedColor: meta.seedColor,
        addedAt: DateTime.now().millisecondsSinceEpoch,
        sourceKey: key,
        year: meta.year,
        genre: meta.genre,
      )..description = meta.description;
      // Videos without artwork: the best frame becomes the cover.
      if (song.coverFile == null && song.isVideo) {
        final cover = await _coverFromVideo(id, dest.path, song.durationMs);
        if (cover != null) {
          song.coverFile = cover.fileName;
          song.seedColor = cover.seedColor;
        }
      }
      // Lyrics: embedded tag, or a .lrc/.txt next to the original file.
      String? lyrics = meta.lyrics;
      final siblingBase = src.localPathWithoutExtension;
      if (siblingBase != null) {
        for (final e in ['.lrc', '.txt']) {
          final f = File('$siblingBase$e');
          if (await f.exists()) {
            lyrics = await _readText(f);
            break;
          }
        }
      }
      if (lyrics != null && lyrics.trim().isNotEmpty) {
        final isLrc = RegExp(r'\[\d{1,3}:\d{1,2}').hasMatch(lyrics);
        final lf = '$id${isLrc ? '.lrc' : '.txt'}';
        await File(p.join(lyricsDir.path, lf)).writeAsString(lyrics);
        song.lyricsFile = lf;
      }
      return song;
    } catch (e) {
      if (await dest.exists()) await dest.delete();
      rethrow;
    }
  }

  static Future<String> _readText(File f) async {
    final bytes = await f.readAsBytes();
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return latin1.decode(bytes);
    }
  }

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_rand.nextInt(1 << 20).toRadixString(36)}';

  /// The cover of a video: the frame that looks most like a cover (see
  /// [VideoFrames.coverCandidates]).
  Future<CoverResult?> _coverFromVideo(
    String id,
    String path,
    int durationMs,
  ) async {
    final frames = await VideoFrames.coverCandidates(path, durationMs);
    if (frames.isEmpty) return null;
    try {
      return await coverFromVideoFrames(
        frames: frames,
        coversDir: coversDir.path,
        id: id,
      );
    } catch (e) {
      debugPrint('cover from video: $e');
      return null;
    }
  }

  /// Replaces the cover of a video with its best frame.
  Future<bool> coverFromVideo(Song s) async {
    if (!s.isVideo) return false;
    final res = await _coverFromVideo(s.id, musicPath(s), s.durationMs);
    if (res == null) return false;
    final old = coverPath(s);
    s.coverFile = res.fileName;
    s.seedColor = res.seedColor;
    update(s);
    if (old != null) _deleteQuietly(old);
    return true;
  }

  /// Makes [frame] (a JPEG grabbed from the video) the cover of [s], cut
  /// to a square the same way as the automatic covers.
  Future<bool> coverFromFrame(Song s, Uint8List frame) async {
    CoverResult? res;
    try {
      res = await coverFromVideoFrames(
        frames: [frame],
        coversDir: coversDir.path,
        id: s.id,
      );
    } catch (e) {
      debugPrint('cover from frame: $e');
    }
    if (res == null) return false;
    final old = coverPath(s);
    s.coverFile = res.fileName;
    s.seedColor = res.seedColor;
    update(s);
    if (old != null) _deleteQuietly(old);
    onCoverChanged?.call(s);
    return true;
  }

  bool _videoCoversRunning = false;

  /// Gives a cover to the videos imported before covers came from frames.
  /// Each video is tried once (remembered in the settings).
  Future<void> scheduleVideoCovers() async {
    if (_videoCoversRunning) return;
    _videoCoversRunning = true;
    try {
      final tried = settings.videoCoverTried.toSet();
      final pending = _songs.values
          .where(
            (s) => s.isVideo && s.coverFile == null && !tried.contains(s.id),
          )
          .toList();
      for (final s in pending) {
        tried.add(s.id);
        settings.videoCoverTried = tried.toList();
        await coverFromVideo(s);
        onCoverChanged?.call(s);
      }
      await _recutCovers();
    } finally {
      _videoCoversRunning = false;
    }
  }

  /// Covers made automatically before v1.7 were cut from the middle, with
  /// the black bands of videos and thumbnails included. They are made
  /// again, once, with the smart square: from the picture inside the file
  /// when there is one (only if it is not square), or from the video's
  /// frames. Covers the user chose are left alone.
  Future<void> _recutCovers() async {
    final done = settings.coversRecut.toSet();
    if (done.contains('done')) return;
    final tried = settings.videoCoverTried.toSet();
    final pending = _songs.values
        .where((s) => !done.contains(s.id) && _isAutomaticCover(s, tried))
        .toList();
    for (final s in pending) {
      done.add(s.id);
      settings.coversRecut = done.toList();
      if (!_songs.containsKey(s.id)) continue;
      try {
        final res = await recutEmbeddedCover(
          mediaPath: musicPath(s),
          coversDir: coversDir.path,
          id: s.id,
        );
        if (res.cover != null) {
          _replaceCover(s, res.cover!);
        } else if (!res.hasPicture && s.isVideo) {
          await coverFromVideo(s);
          onCoverChanged?.call(s);
        }
      } catch (e) {
        debugPrint('recut cover ${s.id}: $e');
      }
    }
    settings.coversRecut = ['done'];
  }

  /// Made by Sonda when the song came in (its file name carries the time it
  /// was written, within two minutes of the import), or from the video
  /// frames for songs imported before that existed.
  static bool _isAutomaticCover(Song s, Set<String> videoCoverTried) {
    final f = s.coverFile;
    if (f == null) return false;
    if (videoCoverTried.contains(s.id)) return true;
    final m = RegExp(r'_(\d{12,})\.jpg$').firstMatch(f);
    final at = m == null ? null : int.tryParse(m.group(1)!);
    return at != null && (at - s.addedAt).abs() < 120000;
  }

  void _replaceCover(Song s, CoverResult res) {
    final old = coverPath(s);
    s.coverFile = res.fileName;
    s.seedColor = res.seedColor;
    update(s);
    if (old != null) _deleteQuietly(old);
    onCoverChanged?.call(s);
  }

  /// Lets the player refresh the notification artwork after a new cover.
  void Function(Song song)? onCoverChanged;

  /// After an import (MusicBrainz fills in what the new songs lack).
  VoidCallback? onSongsAdded;

  // ---------------------------------------------------------------- edits

  void update(Song s) {
    _songs[s.id] = s;
    _scheduleSave();
    notifyListeners();
  }

  /// Adds a song whose files are already in place (restored from a copy).
  void addRestored(Song s) {
    _songs[s.id] = s;
    _forgetDeleted(s);
    _scheduleSave();
    notifyListeners();
    if (_needsAnalysis(s)) scheduleAnalysis();
  }

  /// Adds a fusion made in the app: moves [file] into the music folder and
  /// makes it a song of its own (album "Fusiones").
  Future<Song> addFusion({
    required String file,
    required String title,
    required String artist,
    required int durationMs,
    String? description,
    Uint8List? cover,
    String? genre,
  }) async {
    final id = _newId();
    final fileName = '$id${p.extension(file).toLowerCase()}';
    final dest = p.join(musicDir.path, fileName);
    try {
      await File(file).rename(dest);
    } catch (_) {
      // Another drive: copy instead.
      await File(file).copy(dest);
      _deleteQuietly(file);
    }
    final now = DateTime.now();
    final song = Song(
      id: id,
      title: title,
      artist: artist,
      album: 'Fusiones',
      fileName: fileName,
      durationMs: durationMs,
      addedAt: now.millisecondsSinceEpoch,
      sourceKey: 'fusion|$id',
      year: now.year,
      genre: genre,
    )..description = description;
    _songs[id] = song;
    if (cover != null) await setCoverFromBytes(song, cover);
    _scheduleSave();
    notifyListeners();
    scheduleAnalysis();
    return song;
  }

  /// Adds a playlist that keeps its original id (restored from a copy).
  /// Gives [pl] the name and songs that the Wi-Fi sync agreed on (only
  /// the songs that are here), with the date of that version.
  void applyPlaylist(
    Playlist pl, {
    required String name,
    required List<String> ids,
    required int updatedAt,
  }) {
    final kept = ids.where(_songs.containsKey).toSet().toList();
    if (pl.name == name &&
        pl.updatedAt == updatedAt &&
        listEquals(pl.songIds, kept)) {
      return;
    }
    pl
      ..name = name
      ..updatedAt = updatedAt;
    pl.songIds
      ..clear()
      ..addAll(kept);
    _scheduleSave();
    notifyListeners();
  }

  void restorePlaylist(Playlist pl) {
    playlists.add(pl);
    deletedPlaylists.remove(pl.id);
    _scheduleSave();
    notifyListeners();
  }

  void toggleFavorite(Song s) {
    s.favorite = !s.favorite;
    s.favoriteAt = DateTime.now().millisecondsSinceEpoch;
    update(s);
  }

  /// Every play with its time (seconds since 1970), for the statistics.
  /// Kept for a bit over a year.
  final List<({String id, int at})> plays = [];
  static const _maxPlays = 20000;

  void markPlayed(Song s) {
    s.playCount++;
    s.lastPlayedAt = DateTime.now().millisecondsSinceEpoch;
    final now = s.lastPlayedAt ~/ 1000;
    plays.add((id: s.id, at: now));
    final oldest = now - 400 * 24 * 3600;
    if (plays.length > _maxPlays || plays.first.at < oldest) {
      plays.removeWhere((e) => e.at < oldest);
      if (plays.length > _maxPlays) {
        plays.removeRange(0, plays.length - _maxPlays);
      }
    }
    _scheduleSave();
    // No notify: avoids rebuilding lists on every track change.
  }

  void setDuration(Song s, Duration d) {
    if (s.durationMs == d.inMilliseconds) return;
    s.durationMs = d.inMilliseconds;
    _scheduleSave();
  }

  Future<bool> setCoverFromBytes(Song s, Uint8List bytes) async {
    final res = await processCoverImage(
      bytes: bytes,
      coversDir: coversDir.path,
      id: s.id,
    );
    if (res == null) return false;
    final old = coverPath(s);
    s.coverFile = res.fileName;
    s.seedColor = res.seedColor;
    update(s);
    if (old != null) _deleteQuietly(old);
    return true;
  }

  /// Reads the file's tags again and fills in title, artist, album, year,
  /// genre and (if the song has none) the cover. Returns what changed.
  Future<String> rereadTags(Song s) async {
    final meta = await processMediaFile(
      mediaPath: musicPath(s),
      coversDir: coversDir.path,
      id: s.id,
      // Without tags, what the song is called now stays.
      originalName: s.artist == unknownArtist
          ? s.title
          : '${s.artist} - ${s.title}',
    );
    final changed = <String>[];
    if (meta.title != null && meta.title != s.title) {
      s.title = meta.title!;
      changed.add('título');
    }
    if (meta.artist != null && meta.artist != s.artist) {
      s.artist = meta.artist!;
      changed.add('artista');
    }
    if (meta.album != null && meta.album != s.album) {
      s.album = meta.album!;
      changed.add('álbum');
    }
    if (meta.year != null && meta.year != s.year) {
      s.year = meta.year;
      changed.add('año');
    }
    if (meta.genre != null && meta.genre != s.genre) {
      s.genre = meta.genre;
      changed.add('género');
    }
    if (meta.description != null && meta.description != s.description) {
      s.description = meta.description;
      changed.add('descripción');
    }
    if (meta.coverFile != null) {
      if (s.coverFile == null) {
        s.coverFile = meta.coverFile;
        s.seedColor = meta.seedColor;
        changed.add('portada');
      } else {
        _deleteQuietly(p.join(coversDir.path, meta.coverFile!));
      }
    }
    if (meta.lyrics != null && s.lyricsFile == null) {
      await saveLyrics(s, meta.lyrics!);
      changed.add('letra');
    }
    update(s);
    return changed.isEmpty
        ? 'El archivo no tiene más datos que los que ya hay'
        : 'Actualizado: ${changed.join(', ')}';
  }

  Future<bool> pickCover(Song s) async {
    final f = await FilePicker.pickFile(
      dialogTitle: 'Elige una imagen de portada',
      type: FileType.image,
    );
    if (f == null) return false;
    return setCoverFromBytes(s, await f.readAsBytes());
  }

  void removeCover(Song s) {
    final old = coverPath(s);
    s.coverFile = null;
    s.seedColor = null;
    update(s);
    if (old != null) _deleteQuietly(old);
  }

  Future<String?> readLyrics(Song s) async {
    final path = lyricsPath(s);
    if (path == null) return null;
    final f = File(path);
    if (!await f.exists()) return null;
    return _readText(f);
  }

  Future<void> saveLyrics(Song s, String text) async {
    final old = lyricsPath(s);
    if (text.trim().isEmpty) {
      s.lyricsFile = null;
      update(s);
      if (old != null) _deleteQuietly(old);
      return;
    }
    final isLrc = RegExp(r'\[\d{1,3}:\d{1,2}').hasMatch(text);
    final name = '${s.id}${isLrc ? '.lrc' : '.txt'}';
    await File(p.join(lyricsDir.path, name)).writeAsString(text);
    if (_lyricsIndexed) _indexLyrics(s, text);
    if (old != null && p.basename(old) != name) _deleteQuietly(old);
    s.lyricsFile = name;
    update(s);
  }

  Future<bool> pickLyrics(Song s) async {
    final f = await FilePicker.pickFile(
      dialogTitle: 'Elige un archivo de letra (.lrc o .txt)',
      type: FileType.custom,
      allowedExtensions: ['lrc', 'txt'],
    );
    if (f == null) return false;
    final bytes = await f.readAsBytes();
    String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      text = latin1.decode(bytes);
    }
    await saveLyrics(s, text);
    return true;
  }

  Future<void> delete(Song s) async {
    _songs.remove(s.id);
    deletedSongs.add(s.id);
    if (s.sourceKey != null) deletedSongs.add('k:${s.sourceKey}');
    _cap(deletedSongs);
    for (final pl in playlists) {
      pl.songIds.remove(s.id);
    }
    onSongRemoved?.call(s.id);
    _scheduleSave();
    notifyListeners();
    for (final path in [
      musicPath(s),
      coverPath(s),
      lyricsPath(s),
      spectrumPath(s),
    ]) {
      if (path != null) _deleteQuietly(path);
    }
  }

  /// Leaves only [keep] of a song kept several times: it takes the plays,
  /// the favourite, the lyrics, the cover and the data it lacks from the
  /// [others], and their place in every playlist. Then the others go.
  Future<void> mergeDuplicates(Song keep, List<Song> others) async {
    for (final o in others) {
      if (o.id == keep.id || !_songs.containsKey(o.id)) continue;
      if (o.favorite && !keep.favorite) {
        keep.favorite = true;
        keep.favoriteAt = max(keep.favoriteAt, o.favoriteAt);
      }
      keep.playCount += o.playCount;
      keep.lastPlayedAt = max(keep.lastPlayedAt, o.lastPlayedAt);
      if (keep.album.trim().isEmpty && o.album.trim().isNotEmpty) {
        keep.album = o.album;
      }
      if (keep.artist == unknownArtist && o.artist != unknownArtist) {
        keep.artist = o.artist;
      }
      keep.year ??= o.year;
      if ((keep.genre ?? '').trim().isEmpty) keep.genre = o.genre;
      if ((keep.description ?? '').trim().isEmpty) {
        keep.description = o.description;
      }
      if (keep.lyricsFile == null && o.lyricsFile != null) {
        final text = await readLyrics(o);
        if (text != null && text.trim().isNotEmpty) {
          await saveLyrics(keep, text);
        }
      }
      final cover = coverPath(o);
      if (keep.coverFile == null && cover != null) {
        try {
          await setCoverFromBytes(keep, await File(cover).readAsBytes());
        } catch (_) {}
      }
      for (final pl in playlists) {
        if (pl.songIds.contains(o.id)) pl.touch();
        for (var i = 0; i < pl.songIds.length; i++) {
          if (pl.songIds[i] != o.id) continue;
          if (pl.songIds.contains(keep.id)) {
            pl.songIds.removeAt(i--);
          } else {
            pl.songIds[i] = keep.id;
          }
        }
      }
      for (var i = 0; i < plays.length; i++) {
        if (plays[i].id == o.id) plays[i] = (id: keep.id, at: plays[i].at);
      }
      await delete(o);
    }
    update(keep);
  }

  // ---------------------------------------------------------------- playlists

  Playlist createPlaylist(String name, [List<String> songIds = const []]) {
    final pl = Playlist(
      id: _newId(),
      name: name.trim().isEmpty ? 'Nueva lista' : name.trim(),
      songIds: [...songIds],
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    playlists.add(pl);
    _scheduleSave();
    notifyListeners();
    return pl;
  }

  void renamePlaylist(Playlist pl, String name) {
    pl.name = name.trim().isEmpty ? pl.name : name.trim();
    pl.touch();
    _scheduleSave();
    notifyListeners();
  }

  void deletePlaylist(Playlist pl) {
    playlists.remove(pl);
    deletedPlaylists.add(pl.id);
    _cap(deletedPlaylists);
    final c = playlistCoverPath(pl);
    if (c != null) _deleteQuietly(c);
    _scheduleSave();
    notifyListeners();
  }

  void addToPlaylist(Playlist pl, Iterable<String> ids) {
    for (final id in ids) {
      if (!pl.songIds.contains(id)) pl.songIds.add(id);
    }
    pl.touch();
    _scheduleSave();
    notifyListeners();
  }

  void removeFromPlaylist(Playlist pl, String id) {
    pl.songIds.remove(id);
    pl.touch();
    _scheduleSave();
    notifyListeners();
  }

  /// Puts the songs of [pl] in the order of [ids] (the ones shown); ids
  /// of songs no longer in the library keep their place at the end.
  void setPlaylistOrder(Playlist pl, List<String> ids) {
    final rest = pl.songIds.where((id) => !ids.contains(id)).toList();
    pl.songIds
      ..clear()
      ..addAll(ids)
      ..addAll(rest);
    pl.touch();
    _scheduleSave();
    notifyListeners();
  }

  /// Puts [id] back in [pl] at [index] (undo of a removal).
  void insertInPlaylist(Playlist pl, String id, int index) {
    if (pl.songIds.contains(id)) return;
    pl.songIds.insert(index.clamp(0, pl.songIds.length), id);
    pl.touch();
    _scheduleSave();
    notifyListeners();
  }

  void reorderPlaylist(Playlist pl, int oldIndex, int newIndex) {
    final id = pl.songIds.removeAt(oldIndex);
    pl.songIds.insert(newIndex, id);
    pl.touch();
    _scheduleSave();
    notifyListeners();
  }

  Future<bool> pickPlaylistCover(Playlist pl) async {
    final f = await FilePicker.pickFile(
      dialogTitle: 'Portada de la lista',
      type: FileType.image,
    );
    if (f == null) return false;
    final res = await processCoverImage(
      bytes: await f.readAsBytes(),
      coversDir: coversDir.path,
      id: 'pl_${pl.id}',
    );
    if (res == null) return false;
    final old = playlistCoverPath(pl);
    pl.coverFile = res.fileName;
    if (old != null) _deleteQuietly(old);
    _scheduleSave();
    notifyListeners();
    return true;
  }

  // ---------------------------------------------------------------- persistence

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), saveNow);
  }

  /// The save in progress, so two never write the same file at once.
  Future<void> _saving = Future.value();

  Future<void> saveNow() {
    _saveTimer?.cancel();
    // Only the snapshot is taken here; turning it into text and writing it
    // happen in another thread, so the screen never stutters on a save.
    final snapshot = {
      'version': 1,
      'songs': [for (final s in _songs.values) s.toJson()],
      'playlists': [for (final pl in playlists) pl.toJson()],
      'plays': [
        for (final e in plays) [e.id, e.at],
      ],
      if (deletedSongs.isNotEmpty || deletedPlaylists.isNotEmpty)
        'deleted': {
          'songs': deletedSongs.toList(),
          'playlists': deletedPlaylists.toList(),
        },
    };
    final path = _indexFile.path;
    final next = _saving
        .catchError((_) {})
        .then((_) => _writeIndexApart(path, snapshot));
    _saving = next;
    return next;
  }

  void _deleteQuietly(String path) {
    File(path).delete().catchError((_) => File(path));
  }
}

// Top-level so the closures sent to the other isolate carry only these
// arguments (a closure inside a method may drag `this` along, which cannot
// be sent).

/// Reads library.json in another isolate (see [LibraryService.load]).
Future<Map<String, dynamic>> _readIndexApart(String path) =>
    Isolate.run(() async {
      final text = await File(path).readAsString();
      return jsonDecode(text) as Map<String, dynamic>;
    });

/// Writes library.json in another isolate (see [LibraryService.saveNow]):
/// to a temp file first and then renamed, so a crash never leaves a
/// half-written index.
Future<void> _writeIndexApart(String path, Map<String, Object> data) =>
    Isolate.run(() async {
      final tmp = File('$path.tmp');
      await tmp.writeAsString(jsonEncode(data), flush: true);
      await tmp.rename(path);
    });

// ------------------------------------------------------------------ sources

abstract class ImportSource {
  String get name;
  Future<int> length();
  Future<void> copyTo(File dest);
  String? get localPathWithoutExtension;
}

class _PickedSource implements ImportSource {
  _PickedSource(this.file);
  final PlatformFile file;
  @override
  String get name => file.name;
  @override
  Future<int> length() async => file.lengthSync() ?? await file.length() ?? 0;
  @override
  Future<void> copyTo(File dest) async {
    final path = file.path;
    if (path != null && await File(path).exists()) {
      await File(path).copy(dest.path);
      return;
    }
    final sink = dest.openWrite();
    try {
      await sink.addStream(file.readAsByteStream());
    } finally {
      await sink.close();
    }
  }

  @override
  String? get localPathWithoutExtension {
    final path = file.path;
    if (path == null) return null;
    return p.withoutExtension(path);
  }
}

class _PathSource implements ImportSource {
  _PathSource(this.path);
  final String path;
  @override
  String get name => p.basename(path);
  @override
  Future<int> length() => File(path).length();
  @override
  Future<void> copyTo(File dest) => File(path).copy(dest.path);
  @override
  String? get localPathWithoutExtension => p.withoutExtension(path);
}
