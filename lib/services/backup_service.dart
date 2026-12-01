import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/song.dart';
import 'library_service.dart';

class BackupProgress {
  const BackupProgress(this.done, this.total, this.label);
  final int done;

  /// 0 when unknown.
  final int total;
  final String label;
}

class RestoreSummary {
  RestoreSummary({
    this.added = 0,
    this.alreadyThere = 0,
    this.failed = 0,
    this.playlists = 0,
  });
  int added;
  int alreadyThere;
  int failed;
  int playlists;
}

/// Export the whole library as one zip and bring a zip back in (merge).
///
/// The zip mirrors the library folder: `library.json` plus `musica/`,
/// `portadas/`, `letras/` and `espectros/`. Media files are stored without
/// compression (they are already compressed) so it is fast and the zip can
/// be opened with any tool.
class BackupService {
  BackupService(this.library);

  final LibraryService library;

  /// Non-null while an export or import is running.
  final ValueNotifier<BackupProgress?> progress = ValueNotifier(null);

  bool get busy => progress.value != null;

  static const _folders = ['musica', 'portadas', 'letras', 'espectros'];

  static String get suggestedName {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Sonda-copia-${n.year}-${two(n.month)}-${two(n.day)}.zip';
  }

  // ------------------------------------------------------------- export

  /// Creates the zip. On PC the user picks the folder; on the phone the zip
  /// goes through the share sheet (Archivos, Drive, Bluetooth...). Returns
  /// the path written, or null when cancelled.
  Future<String?> export() async {
    if (busy) return null;
    String outPath;
    if (Platform.isAndroid || Platform.isIOS) {
      final dir = Directory(
        p.join((await getTemporaryDirectory()).path, 'copias'),
      );
      await dir.create(recursive: true);
      // Only the newest copy is kept in the cache.
      for (final f in dir.listSync()) {
        f.delete(recursive: true).catchError((_) => f);
      }
      outPath = p.join(dir.path, suggestedName);
    } else {
      final dir = await FilePicker.getDirectoryPath(
        dialogTitle: 'Carpeta donde guardar la copia de Sonda',
      );
      if (dir == null) return null;
      outPath = p.join(dir, suggestedName);
    }
    await exportTo(outPath);
    if (Platform.isAndroid || Platform.isIOS) {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(outPath, mimeType: 'application/zip')],
          subject: 'Copia de Sonda',
          text: 'Copia de seguridad de la música de Sonda',
        ),
      );
    }
    return outPath;
  }

  /// Writes the zip of the whole library to [outPath].
  Future<void> exportTo(String outPath) async {
    await library.saveNow();
    final files = <String>['library.json'];
    for (final folder in _folders) {
      final d = Directory(p.join(library.root.path, folder));
      if (!d.existsSync()) continue;
      for (final e in d.listSync()) {
        if (e is File) files.add('$folder/${p.basename(e.path)}');
      }
    }

    progress.value = BackupProgress(0, files.length, 'Preparando');
    final port = ReceivePort();
    final sub = port.listen((msg) {
      if (msg is int) {
        progress.value = BackupProgress(msg, files.length, 'Comprimiendo');
      }
    });
    try {
      await _runZip(library.root.path, outPath, files, port.sendPort);
    } catch (e) {
      File(outPath).delete().catchError((_) => File(outPath));
      rethrow;
    } finally {
      await sub.cancel();
      port.close();
      progress.value = null;
    }
  }

  // Static on purpose: a closure made inside an instance method can drag
  // `this` (and its timers) into the isolate message, which is not allowed.
  static Future<void> _runZip(
    String root,
    String outPath,
    List<String> files,
    SendPort port,
  ) => Isolate.run(() => _zipWork(root, outPath, files, port));

  static Future<void> _zipWork(
    String root,
    String outPath,
    List<String> files,
    SendPort port,
  ) async {
    final enc = ZipFileEncoder();
    enc.create(outPath);
    var done = 0;
    for (final rel in files) {
      final f = File(p.join(root, rel));
      if (!f.existsSync()) continue;
      final entry = ArchiveFile.stream(rel, InputFileStream(f.path));
      entry.lastModTime = f.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
      // Media and spectra are already compressed: just store them.
      if (!rel.endsWith('.json') && !rel.startsWith('letras/')) {
        entry.compression = CompressionType.none;
      }
      enc.addArchiveFile(entry);
      done++;
      if (done % 3 == 0 || done == files.length) port.send(done);
    }
    await enc.close();
  }

  // ------------------------------------------------------------- import

  /// Lets the user pick a zip and merges it into the library. Songs that
  /// are already here (same id or same original file) are left alone.
  Future<RestoreSummary?> restore() async {
    if (busy) return null;
    final picked = await FilePicker.pickFiles(
      dialogTitle: 'Elige la copia de Sonda (.zip)',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final zipPath = picked.firstOrNull?.path;
    if (zipPath == null) return null;
    return restoreFromZip(zipPath);
  }

  Future<RestoreSummary> restoreFromZip(String zipPath) async {
    final tmp = Directory(
      p.join(
        library.tempDir.path,
        'copia-${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
    await tmp.create(recursive: true);
    progress.value = const BackupProgress(0, 0, 'Descomprimiendo');
    final port = ReceivePort();
    final sub = port.listen((msg) {
      if (msg is List && msg.length == 2) {
        progress.value = BackupProgress(
          msg[0] as int,
          msg[1] as int,
          'Descomprimiendo',
        );
      }
    });
    try {
      await _runUnzip(zipPath, tmp.path, port.sendPort);
      progress.value = const BackupProgress(0, 0, 'Añadiendo a la biblioteca');
      return await _merge(tmp);
    } finally {
      await sub.cancel();
      port.close();
      progress.value = null;
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  }

  static Future<void> _runUnzip(String zipPath, String outDir, SendPort port) =>
      Isolate.run(() => _unzipWork(zipPath, outDir, port));

  static Future<void> _unzipWork(
    String zipPath,
    String outDir,
    SendPort port,
  ) async {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeStream(input);
      final entries = archive.where((e) => e.isFile).toList();
      var done = 0;
      for (final entry in entries) {
        final name = entry.name.replaceAll('\\', '/');
        final parts = name.split('/').where((s) => s.isNotEmpty).toList();
        // Only our own layout; nothing outside the folder.
        if (parts.isEmpty || parts.any((s) => s == '..')) continue;
        if (parts.length == 1 && parts.first != 'library.json') continue;
        if (parts.length == 2 && !_folders.contains(parts.first)) continue;
        if (parts.length > 2) continue;
        final target = File(p.joinAll([outDir, ...parts]));
        await target.parent.create(recursive: true);
        final out = OutputFileStream(target.path);
        try {
          entry.writeContent(out);
        } finally {
          await out.close();
        }
        done++;
        if (done % 3 == 0 || done == entries.length) {
          port.send([done, entries.length]);
        }
      }
      await archive.clear();
    } finally {
      await input.close();
    }
  }

  Future<RestoreSummary> _merge(Directory tmp) async {
    final summary = RestoreSummary();
    final index = File(p.join(tmp.path, 'library.json'));
    if (!await index.exists()) {
      throw const FormatException(
        'Este zip no es una copia de Sonda (falta library.json).',
      );
    }
    final data = jsonDecode(await index.readAsString()) as Map<String, dynamic>;
    for (final j in (data['songs'] as List? ?? const [])) {
      Song song;
      try {
        song = Song.fromJson(j as Map<String, dynamic>);
      } catch (_) {
        summary.failed++;
        continue;
      }
      switch (await mergeSongFrom(song, tmp)) {
        case MergeOutcome.added:
          summary.added++;
        case MergeOutcome.alreadyThere:
          summary.alreadyThere++;
        case MergeOutcome.failed:
          summary.failed++;
      }
    }
    for (final j in (data['playlists'] as List? ?? const [])) {
      Playlist pl;
      try {
        pl = Playlist.fromJson(j as Map<String, dynamic>);
      } catch (_) {
        continue;
      }
      if (await mergePlaylistFrom(pl, tmp)) summary.playlists++;
    }
    await library.saveNow();
    return summary;
  }

  /// Moves a file from `staged/<folder>/<name>` into the library folder.
  /// Returns the name when the library now has it, null otherwise.
  Future<String?> _take(
    Directory staged,
    String folder,
    String? name,
    Directory dest,
  ) async {
    if (name == null) return null;
    final target = File(p.join(dest.path, name));
    if (await target.exists()) return name;
    final src = File(p.join(staged.path, folder, name));
    if (!await src.exists()) return null;
    await src.rename(target.path);
    return name;
  }

  /// Brings [song] into the library, taking its files from the matching
  /// folders under [staged] (musica/, portadas/, letras/, espectros/).
  /// A song already here (same id, or same original file) is not
  /// duplicated: it only gains what it lacked (lyrics, cover) and takes
  /// the favourite if it was chosen later there (see [Song.favoriteWins]).
  Future<MergeOutcome> mergeSongFrom(Song song, Directory staged) async {
    final existing =
        library.byId(song.id) ??
        (song.sourceKey == null
            ? null
            : library.allSongs
                  .where((s) => s.sourceKey == song.sourceKey)
                  .firstOrNull);
    if (existing != null) {
      var changed = false;
      if (Song.favoriteWins(song, existing)) {
        existing
          ..favorite = song.favorite
          ..favoriteAt = song.favoriteAt;
        changed = true;
      }
      if (existing.lyricsFile == null && song.lyricsFile != null) {
        final name = await _take(
          staged,
          'letras',
          song.lyricsFile,
          library.lyricsDir,
        );
        if (name != null && existing.id == song.id) {
          existing.lyricsFile = name;
          changed = true;
        } else if (name != null) {
          // Different id: keep the file under this song's id.
          final renamed = '${existing.id}${p.extension(name)}';
          await File(p.join(library.lyricsDir.path, name))
              .rename(p.join(library.lyricsDir.path, renamed));
          existing.lyricsFile = renamed;
          changed = true;
        }
      }
      if (existing.coverFile == null &&
          song.coverFile != null &&
          existing.id == song.id) {
        existing.coverFile = await _take(
          staged,
          'portadas',
          song.coverFile,
          library.coversDir,
        );
        changed = changed || existing.coverFile != null;
      }
      if (changed) library.update(existing);
      return MergeOutcome.alreadyThere;
    }
    final media = File(p.join(staged.path, 'musica', song.fileName));
    if (!await media.exists()) return MergeOutcome.failed;
    try {
      await media.rename(library.musicPath(song));
      song.coverFile = await _take(
        staged,
        'portadas',
        song.coverFile,
        library.coversDir,
      );
      song.lyricsFile = await _take(
        staged,
        'letras',
        song.lyricsFile,
        library.lyricsDir,
      );
      song.spectrumFile = await _take(
        staged,
        'espectros',
        song.spectrumFile,
        library.spectrumDir,
      );
      if (song.spectrumFile == null) song.loudnessDb = null;
      library.addRestored(song);
      return MergeOutcome.added;
    } catch (e) {
      debugPrint('merge ${song.title}: $e');
      return MergeOutcome.failed;
    }
  }

  /// Adds [pl] or completes the one with the same id. Only songs that exist
  /// here are kept. Returns true when a new playlist was created.
  Future<bool> mergePlaylistFrom(Playlist pl, Directory staged) async {
    final ids = pl.songIds.where((id) => library.byId(id) != null).toList();
    final existing = library.playlists.where((x) => x.id == pl.id).firstOrNull;
    if (existing != null) {
      final missing = ids.where((id) => !existing.songIds.contains(id));
      if (missing.isNotEmpty) library.addToPlaylist(existing, missing);
      return false;
    }
    final cover = await _take(
      staged,
      'portadas',
      pl.coverFile,
      library.coversDir,
    );
    library.restorePlaylist(
      Playlist(
        id: pl.id,
        name: pl.name,
        songIds: ids,
        coverFile: cover,
        updatedAt: pl.updatedAt,
      ),
    );
    return true;
  }
}

enum MergeOutcome { added, alreadyThere, failed }
