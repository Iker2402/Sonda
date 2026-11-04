import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../models/song.dart';
import 'duplicates.dart';
import 'song_match.dart';

/// A song as another app lists it.
class ImportedTrack {
  const ImportedTrack(this.title, this.artist, [this.album = '']);
  final String title;
  final String artist;
  final String album;

  @override
  String toString() => artist.isEmpty ? title : '$artist - $title';
}

class ImportedPlaylist {
  ImportedPlaylist(this.name, this.tracks);
  final String name;
  final List<ImportedTrack> tracks;
}

/// Playlists from a file another app gave: Spotify's own data download
/// (the .zip, or Playlist1.json / YourLibrary.json inside it) or a CSV from
/// Exportify, TuneMyMusic, Soundiiz and the like. Spotify sends that data
/// by email when asked in its privacy settings.
Future<List<ImportedPlaylist>> readPlaylistFile(String path) async {
  final bytes = await File(path).readAsBytes();
  return readPlaylistBytes(p.basename(path), bytes);
}

List<ImportedPlaylist> readPlaylistBytes(String name, Uint8List bytes) {
  final ext = p.extension(name).toLowerCase();
  if (ext == '.zip') {
    final out = <ImportedPlaylist>[];
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = archive.where((f) => f.isFile).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    for (final f in files) {
      final base = p.basename(f.name);
      final lower = base.toLowerCase();
      if (lower.startsWith('playlist') && lower.endsWith('.json') ||
          lower == 'yourlibrary.json' ||
          lower.endsWith('.csv')) {
        out.addAll(readPlaylistBytes(base, f.content));
      }
    }
    return out;
  }
  final text = _decode(bytes);
  if (ext == '.json') return parseSpotifyJson(text);
  return parsePlaylistCsv(text, fallbackName: p.basenameWithoutExtension(name));
}

String _decode(Uint8List bytes) {
  var b = bytes;
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    b = b.sublist(3);
  }
  try {
    return utf8.decode(b);
  } catch (_) {
    return latin1.decode(b);
  }
}

/// Spotify's data download: «Playlist1.json» (every list) and
/// «YourLibrary.json» (the songs you liked).
List<ImportedPlaylist> parseSpotifyJson(String text) {
  final json = jsonDecode(text);
  if (json is! Map<String, dynamic>) return const [];
  final out = <ImportedPlaylist>[];
  for (final pl
      in ((json['playlists'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()) {
    final tracks = <ImportedTrack>[];
    for (final item
        in ((pl['items'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()) {
      final t = item['track'];
      if (t is Map<String, dynamic>) {
        final title = (t['trackName'] as String? ?? '').trim();
        if (title.isEmpty) continue;
        tracks.add(
          ImportedTrack(
            title,
            (t['artistName'] as String? ?? '').trim(),
            (t['albumName'] as String? ?? '').trim(),
          ),
        );
        continue;
      }
      // A file of your own you added to Spotify: «spotify:local:A:B:T:secs».
      final local = item['localTrack'];
      final uri = local is Map<String, dynamic>
          ? local['uri'] as String?
          : null;
      if (uri != null && uri.startsWith('spotify:local:')) {
        final parts = uri
            .substring('spotify:local:'.length)
            .split(':')
            .map((s) => Uri.decodeQueryComponent(s))
            .toList();
        if (parts.length >= 3 && parts[2].trim().isNotEmpty) {
          tracks.add(ImportedTrack(parts[2].trim(), parts[0].trim(), parts[1]));
        }
      }
    }
    final name = (pl['name'] as String? ?? '').trim();
    if (tracks.isNotEmpty) {
      out.add(
        ImportedPlaylist(name.isEmpty ? 'Lista de Spotify' : name, tracks),
      );
    }
  }
  final liked = <ImportedTrack>[];
  for (final t
      in ((json['tracks'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()) {
    final title = (t['track'] as String? ?? '').trim();
    if (title.isEmpty) continue;
    liked.add(
      ImportedTrack(
        title,
        (t['artist'] as String? ?? '').trim(),
        (t['album'] as String? ?? '').trim(),
      ),
    );
  }
  if (liked.isNotEmpty) {
    out.add(ImportedPlaylist('Me gusta de Spotify', liked));
  }
  return out;
}

/// A table of songs: one row per song, with columns for the title and the
/// artist (and maybe the album and the playlist). Without a playlist
/// column the whole file is one list, named after the file.
List<ImportedPlaylist> parsePlaylistCsv(
  String text, {
  required String fallbackName,
}) {
  final rows = parseCsv(text);
  if (rows.length < 2) return const [];
  final header = rows.first.map((h) => plainLower(h).trim()).toList();
  int find(bool Function(String h) test) {
    for (var i = 0; i < header.length; i++) {
      final h = header[i];
      if (h.contains('uri') || h.endsWith(' id') || h == 'id') continue;
      if (test(h)) return i;
    }
    return -1;
  }

  const titleNames = {
    'track name', 'track', 'title', 'song', 'song name', 'name', //
    'track title', 'nombre', 'cancion', 'titulo', 'tema',
  };
  var title = find((h) => h == 'track name');
  if (title < 0) title = find(titleNames.contains);
  final artist = find((h) => h.contains('artist'));
  final album = find((h) => h.contains('album') && !h.contains('artist'));
  final playlist = find((h) => h.contains('playlist') || h == 'lista');
  if (title < 0) return const [];

  String cell(List<String> row, int i) =>
      i >= 0 && i < row.length ? row[i].trim() : '';
  final byName = <String, List<ImportedTrack>>{};
  for (final row in rows.skip(1)) {
    final t = cell(row, title);
    if (t.isEmpty) continue;
    final list = playlist < 0 ? fallbackName : cell(row, playlist);
    (byName[list.isEmpty ? fallbackName : list] ??= []).add(
      ImportedTrack(t, cell(row, artist), cell(row, album)),
    );
  }
  return [for (final e in byName.entries) ImportedPlaylist(e.key, e.value)];
}

/// Comma or semicolon separated values, with "quoted" cells that may hold
/// separators, doubled quotes and line breaks.
List<List<String>> parseCsv(String text) {
  final firstLine = text.split('\n').first;
  final sep =
      ';'.allMatches(firstLine).length > ','.allMatches(firstLine).length
      ? ';'
      : firstLine.contains('\t') && !firstLine.contains(',')
      ? '\t'
      : ',';
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == sep) {
      row.add(cell.toString());
      cell.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(cell.toString());
      cell.clear();
      if (row.any((v) => v.isNotEmpty)) rows.add(row);
      row = <String>[];
    } else {
      cell.write(c);
    }
  }
  row.add(cell.toString());
  if (row.any((v) => v.isNotEmpty)) rows.add(row);
  return rows;
}

/// For each track, the song of the library that is the same one, or null.
/// The same title and an artist in common; if the library has it under an
/// unknown artist, the title alone (when only one song has it).
List<Song?> matchTracks(
  List<ImportedTrack> tracks,
  Iterable<Song> songs, {
  required String unknownArtist,
}) {
  final byTitle = <String, List<Song>>{};
  for (final s in songs) {
    (byTitle[titleKey(s.title)] ??= []).add(s);
  }
  // Also by the title alone, for "Title - Live" in Spotify and "Title" here
  // when there is nothing closer.
  final byCore = <String, List<Song>>{};
  for (final e in byTitle.entries) {
    final core = e.key.split(' · ').first;
    (byCore[core] ??= []).addAll(e.value);
  }
  Song? pick(List<Song>? candidates, ImportedTrack t) {
    if (candidates == null || candidates.isEmpty) return null;
    final want = artistKeys(t.artist);
    final sameArtist = candidates.where(
      (s) =>
          s.artist != unknownArtist &&
          artistKeys(s.artist).intersection(want).isNotEmpty,
    );
    if (sameArtist.isNotEmpty) {
      // The same album if there is, then the best copy.
      final album = titleKey(t.album);
      final best = bestFirst(sameArtist.toList());
      return best
              .where((s) => album.isNotEmpty && titleKey(s.album) == album)
              .firstOrNull ??
          best.first;
    }
    final unknown = candidates.where((s) => s.artist == unknownArtist);
    return unknown.length == 1 ? unknown.first : null;
  }

  return [
    for (final t in tracks)
      pick(byTitle[titleKey(t.title)], t) ??
          pick(byCore[titleKey(t.title).split(' · ').first], t),
  ];
}
