import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/song.dart';
import 'fusion/separation.dart';
import 'library_service.dart';
import 'settings_service.dart';

/// A model that splits songs into voice and music.
class SeparationModel {
  const SeparationModel({
    required this.id,
    required this.label,
    required this.description,
    required this.sizeMb,
    required this.url,
    this.spleeter = false,
  });

  final String id;
  final String label;
  final String description;

  /// Download size.
  final int sizeMb;
  final String url;

  /// Spleeter comes as a .tar.bz2 with two models; UVR as one .onnx.
  final bool spleeter;
}

/// The two parts of a song, on disk (16-bit stereo raw at 44.1 kHz).
class SongStems {
  SongStems({
    required this.voicePath,
    required this.musicPath,
    required this.stats,
  });
  final String voicePath, musicPath;
  final StemStats stats;
}

/// The voice/music separation models (downloaded once), and the parts of
/// the songs already split (kept a while, so making another fusion with
/// the same songs is instant).
class SeparationService extends ChangeNotifier {
  SeparationService(this.library, this.settings);

  final LibraryService library;
  final SettingsService settings;

  static const _base =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/'
      'source-separation-models';

  static const _rapida = SeparationModel(
    id: 'rapida',
    label: 'Rápida',
    description:
        'Spleeter. Unos segundos por canción en el PC y menos de un minuto '
        'en el móvil; a la voz se le puede colar algo de batería',
    sizeMb: 34,
    url: '$_base/sherpa-onnx-spleeter-2stems-fp16.tar.bz2',
    spleeter: true,
  );

  static const _calidad = SeparationModel(
    id: 'calidad',
    label: 'Alta calidad',
    description:
        'UVR MDX-Net. Voz más limpia, pero muchísimo más lenta (varios '
        'minutos por canción) y necesita 1,5 GB de memoria libre',
    sizeMb: 64,
    url: '$_base/UVR-MDX-NET-Voc_FT.onnx',
  );

  /// The good model needs more memory and time than a phone can give.
  static List<SeparationModel> get models =>
      Platform.isAndroid || Platform.isIOS
      ? const [_rapida]
      : const [_rapida, _calidad];

  SeparationModel get model =>
      models.where((m) => m.id == settings.separationModel).firstOrNull ??
      _rapida;

  bool? _available;

  /// Whether this device can split songs at all (the library is not there
  /// on 32-bit phones).
  bool get available => _available ??= separationAvailable();

  Directory get modelsDir =>
      Directory(p.join(library.root.parent.path, 'separacion'));

  Directory _modelDir(SeparationModel m) =>
      Directory(p.join(modelsDir.path, m.id));

  /// The model's files, if it is installed.
  SeparatorFiles? files(SeparationModel m) {
    final d = _modelDir(m).path;
    if (m.spleeter) {
      final v = File(p.join(d, 'vocals.onnx'));
      final a = File(p.join(d, 'accompaniment.onnx'));
      if (!v.existsSync() || !a.existsSync()) return null;
      return SeparatorFiles.spleeter(vocals: v.path, music: a.path);
    }
    final f = File(p.join(d, p.basename(Uri.parse(m.url).path)));
    return f.existsSync() ? SeparatorFiles.uvr(f.path) : null;
  }

  bool installed(SeparationModel m) => files(m) != null;
  bool get ready => available && installed(model);

  // ------------------------------------------------------------ download

  /// 0..1 while a model downloads, null otherwise.
  double? downloadProgress;
  String? downloadingId;

  /// "Preparando el modelo…" while a downloaded archive is unpacked.
  bool unpacking = false;
  String? downloadError;
  HttpClient? _client;

  Future<bool> download(SeparationModel m) async {
    if (downloadingId != null) return false;
    downloadingId = m.id;
    downloadProgress = 0;
    downloadError = null;
    notifyListeners();
    final dir = _modelDir(m);
    final tmp = File(p.join(modelsDir.path, '${m.id}.part'));
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    _client = client;
    try {
      await dir.create(recursive: true);
      var uri = Uri.parse(m.url);
      HttpClientResponse resp;
      // GitHub answers with a redirect to where the file is.
      for (var hop = 0; ; hop++) {
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        resp = await req.close();
        if (resp.isRedirect && hop < 6) {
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
      if (m.spleeter) {
        unpacking = true;
        notifyListeners();
        await _unpackSpleeter(tmp.path, dir.path);
        await tmp.delete();
      } else {
        await tmp.rename(p.join(dir.path, p.basename(Uri.parse(m.url).path)));
      }
      if (!installed(m)) throw Exception('el modelo no está completo');
      return true;
    } catch (e) {
      downloadError = 'No se pudo descargar el modelo: $e';
      try {
        await tmp.delete();
      } catch (_) {}
      return false;
    } finally {
      client.close(force: true);
      _client = null;
      downloadingId = null;
      downloadProgress = null;
      unpacking = false;
      notifyListeners();
    }
  }

  void cancelDownload() => _client?.close(force: true);

  Future<void> deleteModel(SeparationModel m) async {
    try {
      await _modelDir(m).delete(recursive: true);
    } catch (_) {}
    notifyListeners();
  }

  // ------------------------------------------------------------- stems

  /// Parts of songs already split, newest first when cleaning.
  Directory get stemsDir =>
      Directory(p.join(library.tempDir.path, 'separadas'));

  /// What the kept parts may take: they are big (about 85 MB for a
  /// four-minute song).
  int get _cacheLimit =>
      (Platform.isAndroid || Platform.isIOS ? 450 : 1600) * 1024 * 1024;

  Directory _stemDir(Song s, SeparationModel m) =>
      Directory(p.join(stemsDir.path, '${s.id}_${m.id}'));

  /// The parts of [s] split with the current model, if kept from before
  /// (and the song's file has not changed since).
  SongStems? cachedStems(Song s, String mediaPath) {
    final d = _stemDir(s, model);
    final meta = File(p.join(d.path, 'datos.json'));
    final voice = p.join(d.path, 'voz.raw');
    final music = p.join(d.path, 'musica.raw');
    try {
      if (!meta.existsSync() ||
          !File(voice).existsSync() ||
          !File(music).existsSync()) {
        return null;
      }
      final j = jsonDecode(meta.readAsStringSync()) as Map<String, dynamic>;
      if (j['source'] != _signature(mediaPath)) return null;
      final stats = StemStats.fromJson(
        (j['stats'] as Map).cast<String, dynamic>(),
      );
      if (File(voice).lengthSync() < stats.frames * 4) return null;
      // Used now: the last to be cleaned.
      meta.setLastModifiedSync(DateTime.now());
      return SongStems(voicePath: voice, musicPath: music, stats: stats);
    } catch (_) {
      return null;
    }
  }

  /// Splits [s] (decoded in [pcmPath] at [rate]) into voice and music
  /// with the current model and keeps the parts. Null if cancelled (a
  /// file [cancelMark] appeared).
  Future<SongStems?> split(
    Song s, {
    required String mediaPath,
    required String pcmPath,
    required int rate,
    String? cancelMark,
    void Function(double done)? onProgress,
  }) async {
    final m = model;
    final f = files(m);
    if (f == null) throw StateError('modelo no instalado');
    final d = _stemDir(s, m);
    // The same song being split already (a screen closed and opened
    // again): wait for it rather than write the same files twice.
    final running = _running[d.path];
    if (running != null) {
      final r = await running.then((v) => v, onError: (Object _) => null);
      if (r != null) return r;
      if (cancelMark != null && File(cancelMark).existsSync()) return null;
    }
    final job = _split(d, f, mediaPath, pcmPath, rate, cancelMark, onProgress);
    _running[d.path] = job;
    try {
      return await job;
    } finally {
      if (identical(_running[d.path], job)) _running.remove(d.path);
    }
  }

  final Map<String, Future<SongStems?>> _running = {};

  Future<SongStems?> _split(
    Directory d,
    SeparatorFiles f,
    String mediaPath,
    String pcmPath,
    int rate,
    String? cancelMark,
    void Function(double done)? onProgress,
  ) async {
    await d.create(recursive: true);
    final voice = p.join(d.path, 'voz.raw');
    final music = p.join(d.path, 'musica.raw');
    final meta = File(p.join(d.path, 'datos.json'));
    if (meta.existsSync()) meta.deleteSync();
    final stats = await separateSong(
      pcmPath: pcmPath,
      rate: rate,
      model: f,
      voicePath: voice,
      musicPath: music,
      cancelMark: cancelMark,
      onProgress: onProgress,
    );
    if (stats == null) {
      try {
        await d.delete(recursive: true);
      } catch (_) {}
      return null;
    }
    await meta.writeAsString(
      jsonEncode({'source': _signature(mediaPath), 'stats': stats.toJson()}),
    );
    unawaited(trimCache(keep: {d.path}));
    notifyListeners();
    return SongStems(voicePath: voice, musicPath: music, stats: stats);
  }

  String _signature(String path) {
    final st = File(path).statSync();
    return '${st.size}:${st.modified.millisecondsSinceEpoch}';
  }

  /// Total size of the kept parts, in bytes.
  Future<int> cacheBytes() async {
    var total = 0;
    try {
      if (!await stemsDir.exists()) return 0;
      await for (final e in stemsDir.list(recursive: true)) {
        if (e is File) total += await e.length();
      }
    } catch (_) {}
    return total;
  }

  /// Deletes the oldest kept parts until they fit (all of them with
  /// [everything]), except the folders in [keep].
  Future<void> trimCache({
    Set<String> keep = const {},
    bool everything = false,
  }) async {
    try {
      if (!await stemsDir.exists()) return;
      final entries = <(Directory, DateTime, int)>[];
      await for (final e in stemsDir.list()) {
        if (e is! Directory) continue;
        var size = 0;
        var when = DateTime.fromMillisecondsSinceEpoch(0);
        await for (final f in e.list()) {
          if (f is! File) continue;
          final st = await f.stat();
          size += st.size;
          if (p.basename(f.path) == 'datos.json') when = st.modified;
        }
        entries.add((e, when, size));
      }
      entries.sort((a, b) => b.$2.compareTo(a.$2));
      var total = 0;
      for (final (dir, _, size) in entries) {
        total += size;
        if (keep.contains(dir.path)) continue;
        if (everything || total > _cacheLimit) {
          total -= size;
          await dir.delete(recursive: true);
        }
      }
    } catch (_) {}
    notifyListeners();
  }
}

/// Unpacks the Spleeter archive (two .onnx inside a folder) in a
/// background isolate, as vocals.onnx and accompaniment.onnx.
Future<void> _unpackSpleeter(String archive, String dir) =>
    Isolate.run(() => _unpack(archive, dir));

void _unpack(String archivePath, String dir) {
  final tar = BZip2Decoder().decodeBytes(File(archivePath).readAsBytesSync());
  final files = TarDecoder().decodeBytes(tar);
  for (final f in files.files) {
    if (!f.isFile) continue;
    final name = p.basename(f.name);
    final String? target = name.startsWith('vocals') && name.endsWith('.onnx')
        ? 'vocals.onnx'
        : name.startsWith('accompaniment') && name.endsWith('.onnx')
        ? 'accompaniment.onnx'
        : null;
    if (target == null) continue;
    final out = File(p.join(dir, '$target.part'));
    out.writeAsBytesSync(f.content);
    out.renameSync(p.join(dir, target));
  }
}
