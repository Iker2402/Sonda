import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/song.dart';
import 'library_service.dart';
import 'pcm_decoder.dart';
import 'settings_service.dart';

class WhisperModel {
  const WhisperModel(this.id, this.file, this.sizeMb, this.description);
  final String id;
  final String file;
  final int sizeMb;
  final String description;

  Uri get url => Uri.parse(
    'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$file',
  );
}

/// Automatic lyrics on PC with whisper.cpp (`whisper-cli`, shipped next to
/// the app). The model is downloaded once, then everything is offline.
///
/// Flow: decode the song to a 16 kHz mono WAV with libmpv, run whisper-cli
/// with `-olrc`, save the .lrc as the song's lyrics.
class WhisperService extends ChangeNotifier {
  WhisperService(this.library, this.settings);

  final LibraryService library;
  final SettingsService settings;

  static bool get supported => Platform.isWindows || Platform.isLinux;

  static const models = [
    WhisperModel('base', 'ggml-base.bin', 148, 'Rápido, calidad normal'),
    WhisperModel('small', 'ggml-small.bin', 488, 'Mejor calidad, más lento'),
  ];

  WhisperModel get model =>
      models.where((m) => m.id == settings.whisperModel).firstOrNull ??
      models.last;

  Directory get modelsDir =>
      Directory(p.join(library.root.parent.path, 'whisper'));

  File modelFile(WhisperModel m) => File(p.join(modelsDir.path, m.file));
  bool modelInstalled(WhisperModel m) => modelFile(m).existsSync();
  bool get ready => binaryPath != null && modelInstalled(model);

  /// `whisper-cli` next to the executable (whisper/ folder), or on PATH.
  String? get binaryPath {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final name = Platform.isWindows ? 'whisper-cli.exe' : 'whisper-cli';
    for (final candidate in [
      p.join(exeDir, 'whisper', name),
      p.join(exeDir, name),
      if (Platform.environment['SONDA_WHISPER'] != null)
        Platform.environment['SONDA_WHISPER']!,
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  // ------------------------------------------------------------ download

  /// 0..1 while a model downloads, null otherwise.
  double? downloadProgress;
  String? downloadingId;
  String? downloadError;
  HttpClient? _downloadClient;

  Future<void> downloadModel(WhisperModel m) async {
    if (downloadingId != null) return;
    downloadingId = m.id;
    downloadProgress = 0;
    downloadError = null;
    notifyListeners();
    final target = modelFile(m);
    final tmp = File('${target.path}.part');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    _downloadClient = client;
    try {
      await modelsDir.create(recursive: true);
      var uri = m.url;
      HttpClientResponse resp;
      // Hugging Face answers with a redirect to the CDN.
      for (var hop = 0; ; hop++) {
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        resp = await req.close();
        if (resp.isRedirect && hop < 5) {
          final loc = resp.headers.value(HttpHeaders.locationHeader);
          await resp.drain<void>();
          if (loc == null) throw Exception('redirección sin destino');
          uri = uri.resolve(loc);
          continue;
        }
        break;
      }
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        throw Exception('respuesta ${resp.statusCode}');
      }
      final total = resp.contentLength > 0
          ? resp.contentLength
          : m.sizeMb * 1024 * 1024;
      var got = 0;
      final sink = tmp.openWrite();
      try {
        await for (final chunk in resp) {
          sink.add(chunk);
          got += chunk.length;
          final f = (got / total).clamp(0.0, 1.0);
          if (f - (downloadProgress ?? 0) >= 0.005) {
            downloadProgress = f;
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
      if (got < 1024 * 1024) throw Exception('descarga incompleta');
      await tmp.rename(target.path);
    } catch (e) {
      downloadError = 'No se pudo descargar el modelo: $e';
      try {
        await tmp.delete();
      } catch (_) {}
    } finally {
      client.close(force: true);
      _downloadClient = null;
      downloadingId = null;
      downloadProgress = null;
      notifyListeners();
    }
  }

  void cancelDownload() => _downloadClient?.close(force: true);

  Future<void> deleteModel(WhisperModel m) async {
    try {
      await modelFile(m).delete();
    } catch (_) {}
    notifyListeners();
  }

  // ------------------------------------------------------------ transcribe

  /// Song being transcribed right now (id), and how far it is (0..1).
  String? currentSongId;
  double transcribeProgress = 0;
  String stage = '';
  Process? _process;
  bool _cancelled = false;

  /// Songs waiting their turn (ids), for "transcribe everything".
  final List<String> queue = [];
  bool get working => currentSongId != null;

  /// Transcribes one song and stores the lyrics. Returns the LRC text.
  Future<String?> transcribe(Song song, {String language = 'auto'}) async {
    if (working) {
      if (!queue.contains(song.id)) queue.add(song.id);
      notifyListeners();
      return null;
    }
    return _run(song, language);
  }

  /// Queues every song that has no lyrics yet.
  Future<void> transcribeAllMissing() async {
    final missing = library
        .sorted(library.allSongs)
        .where((s) => s.lyricsFile == null)
        .map((s) => s.id)
        .where((id) => !queue.contains(id) && id != currentSongId);
    queue.addAll(missing);
    notifyListeners();
    if (!working) _drain();
  }

  void cancel() {
    _cancelled = true;
    queue.clear();
    _process?.kill();
    notifyListeners();
  }

  Future<void> _drain() async {
    while (queue.isNotEmpty && !_cancelled) {
      final id = queue.removeAt(0);
      final song = library.byId(id);
      if (song == null || song.lyricsFile != null) continue;
      try {
        await _run(song, 'auto', fromQueue: true);
      } catch (e) {
        debugPrint('whisper ${song.title}: $e');
      }
    }
    _cancelled = false;
    notifyListeners();
  }

  Future<String?> _run(
    Song song,
    String language, {
    bool fromQueue = false,
  }) async {
    final bin = binaryPath;
    if (bin == null) throw Exception('Esta versión no incluye Whisper');
    if (!modelInstalled(model)) {
      throw Exception('Primero descarga el modelo en Ajustes');
    }
    _cancelled = false;
    currentSongId = song.id;
    transcribeProgress = 0;
    stage = 'Preparando el audio';
    notifyListeners();
    final work = Directory(p.join(library.tempDir.path, 'whisper-${song.id}'));
    try {
      await work.create(recursive: true);
      final wav = p.join(work.path, 'audio.wav');
      await PcmDecoder.decodeWav(library.musicPath(song), wav, rate: 16000);
      if (_cancelled) return null;
      stage = 'Transcribiendo';
      transcribeProgress = 0.02;
      notifyListeners();
      final outBase = p.join(work.path, 'out');
      final threads = (Platform.numberOfProcessors - 1).clamp(1, 8);
      final process = await Process.start(bin, [
        '-m',
        modelFile(model).path,
        '-f',
        wav,
        '-l',
        language,
        '-t',
        '$threads',
        '-olrc',
        '-of',
        outBase,
        '-pp',
        '-np',
      ]);
      _process = process;
      final progressRe = RegExp(r'progress\s*=\s*(\d+)%');
      void onLine(String line) {
        final m = progressRe.firstMatch(line);
        if (m != null) {
          transcribeProgress = (int.parse(m.group(1)!) / 100).clamp(0.02, 0.99);
          notifyListeners();
        }
      }

      final errLines = <String>[];
      final sub1 = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((l) {
            onLine(l);
            if (errLines.length < 40) errLines.add(l);
          });
      final sub2 = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(onLine);
      final exit = await process.exitCode;
      await sub1.cancel();
      await sub2.cancel();
      _process = null;
      if (_cancelled) return null;
      final lrc = File('$outBase.lrc');
      if (exit != 0 || !await lrc.exists()) {
        throw Exception(
          'whisper-cli falló ($exit): ${errLines.reversed.take(3).join(' / ')}',
        );
      }
      final text = cleanLrc(await lrc.readAsString());
      if (text.trim().isEmpty) {
        throw Exception('No se detectó voz en la canción');
      }
      await library.saveLyrics(song, text);
      transcribeProgress = 1;
      notifyListeners();
      return text;
    } finally {
      _process = null;
      currentSongId = null;
      stage = '';
      try {
        await work.delete(recursive: true);
      } catch (_) {}
      notifyListeners();
      if (!fromQueue && queue.isNotEmpty && !_cancelled) _drain();
    }
  }

  /// Drops whisper's header tags and markers like [Música] / (música).
  @visibleForTesting
  static String cleanLrc(String lrc) {
    final out = <String>[];
    for (final raw in lrc.split('\n')) {
      final line = raw.trimRight();
      if (line.isEmpty) continue;
      if (RegExp(r'^\[[a-zA-Z]+:').hasMatch(line)) continue;
      final m = RegExp(r'^(\[\d{1,3}:\d{2}(?:\.\d{1,3})?\])\s*(.*)$')
          .firstMatch(line);
      if (m == null) continue;
      var text = m.group(2)!.trim();
      text = text.replaceAll(RegExp(r'^[\[\(][^\]\)]*[\]\)]$'), '');
      out.add('${m.group(1)}$text');
    }
    return out.join('\n');
  }
}
