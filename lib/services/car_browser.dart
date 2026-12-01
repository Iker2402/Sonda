import 'package:audio_service/audio_service.dart';

import '../models/song.dart';
import 'library_service.dart';

/// What to play for something chosen in the car.
class CarPlay {
  const CarPlay(this.songs, {this.start = 0, this.shuffle = false});
  final List<Song> songs;
  final int start;
  final bool shuffle;
}

/// The menus of Sonda in Android Auto (and anything else that browses a
/// music app: the car's own screen, a watch, the assistant): tabs for
/// Inicio, Listas, Artistas and Álbumes, and the voice search.
///
/// Ids: folders are plain words or `pl:` / `ar:` / `al:` + their key; a
/// song is `c:<folder>/<song id>`, so it plays with the rest of its folder
/// after it, as when it is tapped in the app.
class CarBrowser {
  CarBrowser(this.library, {this.coverUri = defaultCoverUri});

  final LibraryService library;

  /// The address the car uses to show a cover (a file of the app is out of
  /// its reach; Android serves them through SondaArtProvider).
  final Uri Function(String coverFile) coverUri;

  static Uri defaultCoverUri(String coverFile) =>
      Uri.parse('content://com.iker.sonda.portadas/$coverFile');

  /// The most songs a folder shows: the car scrolls slowly, and the voice
  /// or «Mezclar todo» reach the rest.
  static const maxItems = 400;

  static const _grid = {'android.media.browse.CONTENT_STYLE_BROWSABLE_HINT': 2};

  List<MediaItem> children(String parent, {Song? current}) {
    switch (parent) {
      case AudioService.browsableRootId:
        return [
          _folder('inicio', 'Inicio'),
          _folder('listas', 'Listas'),
          _folder('artistas', 'Artistas'),
          _folder('albumes', 'Álbumes', extras: _grid),
        ];
      case AudioService.recentRootId:
        // What the car offers to resume when it starts.
        return [if (current != null) _song(current, 'todas')];
      case 'inicio':
        final favs = library.favorites;
        return [
          MediaItem(
            id: 'mezclar',
            title: 'Mezclar todo',
            playable: true,
            displaySubtitle: '${library.count} canciones',
          ),
          if (favs.isNotEmpty)
            _folder('fav', 'Favoritas', subtitle: '${favs.length} canciones'),
          _folder('nuevas', 'Añadidas hace poco'),
          _folder('top', 'Más escuchadas'),
          _folder('todas', 'Todas las canciones'),
        ];
      case 'listas':
        return [
          for (final pl in library.playlists)
            _folder(
              'pl:${pl.id}',
              pl.name,
              subtitle: '${library.songsOf(pl).length} canciones',
              art: _playlistCover(pl),
            ),
        ];
      case 'artistas':
        return [
          for (final e in _groups((s) => s.artist).entries)
            _folder(
              'ar:${e.key}',
              e.key,
              subtitle: '${e.value.length} canciones',
              art: _firstCover(e.value),
            ),
        ];
      case 'albumes':
        return [
          for (final e in _groups((s) => s.album).entries)
            _folder(
              'al:${e.key}',
              e.key,
              subtitle: e.value.first.artist,
              art: _firstCover(e.value),
            ),
        ];
    }
    final songs = _folderSongs(parent);
    if (songs == null) return const [];
    return [for (final s in songs.take(maxItems)) _song(s, parent)];
  }

  MediaItem? item(String id) {
    final (folder, songId) = _split(id);
    if (songId != null) {
      final s = library.byId(songId);
      return s == null ? null : _song(s, folder);
    }
    if (id == 'mezclar') return MediaItem(id: id, title: 'Mezclar todo');
    return null;
  }

  /// What a tap plays.
  CarPlay? toPlay(String id) {
    if (id == 'mezclar') {
      final all = library.allSongs;
      return all.isEmpty ? null : CarPlay(all, shuffle: true);
    }
    final (folder, songId) = _split(id);
    final songs = _folderSongs(folder);
    if (songs == null || songs.isEmpty) return null;
    if (songId == null) return CarPlay(songs);
    final i = songs.indexWhere((s) => s.id == songId);
    if (i >= 0) return CarPlay(songs, start: i);
    final s = library.byId(songId);
    return s == null ? null : CarPlay([s]);
  }

  /// Results of a search typed or said in the car.
  List<MediaItem> search(String query) => [
    for (final s in library.search(query).take(maxItems)) _song(s, 'q:$query'),
  ];

  /// «Pon … en Sonda»: an artist, a list or an album by its name; else the
  /// songs that match; nothing said, everything mixed.
  CarPlay? fromVoice(String query) {
    final q = _norm(query);
    if (q.isEmpty) return toPlay('mezclar');
    for (final pl in library.playlists) {
      if (_norm(pl.name) == q) {
        final songs = library.songsOf(pl);
        if (songs.isNotEmpty) return CarPlay(songs);
      }
    }
    for (final key in const ['ar:', 'al:']) {
      final groups = _groups((s) => key == 'ar:' ? s.artist : s.album);
      for (final e in groups.entries) {
        if (_norm(e.key) == q) return CarPlay(e.value);
      }
    }
    final found = library.search(query);
    return found.isEmpty ? null : CarPlay(found);
  }

  // ---------------------------------------------------------------------

  /// The songs of a folder, in the order the app shows them.
  List<Song>? _folderSongs(String folder) {
    if (folder == 'fav') return library.favorites;
    if (folder == 'todas') return library.sorted(library.allSongs);
    if (folder == 'nuevas') {
      final l = library.allSongs.toList()
        ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
      return l.take(100).toList();
    }
    if (folder == 'top') {
      final l = library.allSongs.where((s) => s.playCount > 0).toList()
        ..sort((a, b) => b.playCount.compareTo(a.playCount));
      return l.take(100).toList();
    }
    if (folder.startsWith('pl:')) {
      final id = folder.substring(3);
      for (final pl in library.playlists) {
        if (pl.id == id) return library.songsOf(pl);
      }
      return null;
    }
    if (folder.startsWith('ar:')) {
      return _groups((s) => s.artist)[folder.substring(3)];
    }
    if (folder.startsWith('al:')) {
      final songs = _groups((s) => s.album)[folder.substring(3)];
      return songs;
    }
    if (folder.startsWith('q:')) return library.search(folder.substring(2));
    return null;
  }

  /// Songs by [key] (artist or album), names in alphabetical order. An
  /// album keeps its songs in the order they were added (usually the disc's).
  Map<String, List<Song>> _groups(String Function(Song) key) {
    final map = <String, List<Song>>{};
    for (final s in library.allSongs) {
      final k = key(s).trim();
      if (k.isEmpty) continue;
      (map[k] ??= []).add(s);
    }
    final names = map.keys.toList()
      ..sort((a, b) => _norm(a).compareTo(_norm(b)));
    return {
      for (final n in names)
        n: map[n]!..sort((a, b) => a.addedAt.compareTo(b.addedAt)),
    };
  }

  (String, String?) _split(String id) {
    if (!id.startsWith('c:')) return (id, null);
    final slash = id.lastIndexOf('/');
    if (slash < 2) return (id, null);
    return (id.substring(2, slash), id.substring(slash + 1));
  }

  MediaItem _folder(
    String id,
    String title, {
    String? subtitle,
    Uri? art,
    Map<String, dynamic>? extras,
  }) => MediaItem(
    id: id,
    title: title,
    displaySubtitle: subtitle,
    artUri: art,
    playable: false,
    extras: extras,
  );

  MediaItem _song(Song s, String folder) => MediaItem(
    id: 'c:$folder/${s.id}',
    title: s.title,
    artist: s.artist,
    album: s.album.isEmpty ? null : s.album,
    duration: s.duration.inMilliseconds > 0 ? s.duration : null,
    artUri: s.coverFile == null ? null : coverUri(s.coverFile!),
    playable: true,
  );

  Uri? _firstCover(List<Song> songs) {
    for (final s in songs) {
      if (s.coverFile != null) return coverUri(s.coverFile!);
    }
    return null;
  }

  Uri? _playlistCover(Playlist pl) => pl.coverFile != null
      ? coverUri(pl.coverFile!)
      : _firstCover(library.songsOf(pl));

  static String _norm(String s) {
    const from = 'áàäâéèëêíìïîóòöôúùüûñç';
    const to = 'aaaaeeeeiiiioooouuuunc';
    final b = StringBuffer();
    for (final ch in s.toLowerCase().trim().split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString().replaceAll(RegExp(r'\s+'), ' ');
  }
}
