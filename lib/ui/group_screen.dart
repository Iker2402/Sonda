import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'widgets/cover_art.dart';
import 'widgets/song_tile.dart';

/// Songs that share an artist or an album.
class SongGroup {
  const SongGroup({
    required this.name,
    required this.subtitle,
    required this.songs,
  });
  final String name;
  final String subtitle;
  final List<Song> songs;
}

String _key(String s) => s.trim().toLowerCase();

/// Groups [songs] by artist, keeping the order they come in inside each
/// group. Groups are sorted by name.
List<SongGroup> groupByArtist(List<Song> songs) {
  final map = <String, List<Song>>{};
  for (final s in songs) {
    final artist = s.artist.trim().isEmpty ? 'Artista desconocido' : s.artist;
    map.putIfAbsent(_key(artist), () => []).add(s);
  }
  final groups = map.values.map((list) {
    final albums = list
        .map((s) => _key(s.album))
        .where((a) => a.isNotEmpty)
        .toSet()
        .length;
    return SongGroup(
      name: list.first.artist.trim().isEmpty
          ? 'Artista desconocido'
          : list.first.artist.trim(),
      subtitle: [
        '${list.length} ${list.length == 1 ? 'canción' : 'canciones'}',
        if (albums > 0) '$albums ${albums == 1 ? 'álbum' : 'álbumes'}',
      ].join(' · '),
      songs: list,
    );
  }).toList();
  groups.sort((a, b) => _key(a.name).compareTo(_key(b.name)));
  return groups;
}

/// Groups [songs] by album (same album name and artist).
List<SongGroup> groupByAlbum(List<Song> songs) {
  final map = <String, List<Song>>{};
  for (final s in songs) {
    final album = s.album.trim().isEmpty ? 'Sin álbum' : s.album;
    final k = s.album.trim().isEmpty ? '|' : '${_key(album)}|${_key(s.artist)}';
    map.putIfAbsent(k, () => []).add(s);
  }
  final groups = map.values.map((list) {
    final first = list.first;
    final album = first.album.trim().isEmpty ? 'Sin álbum' : first.album.trim();
    final artists = list.map((s) => _key(s.artist)).toSet().length;
    return SongGroup(
      name: album,
      subtitle: [
        if (first.album.trim().isNotEmpty)
          artists == 1 ? first.artist : 'Varios artistas',
        '${list.length} ${list.length == 1 ? 'canción' : 'canciones'}',
      ].join(' · '),
      songs: list,
    );
  }).toList();
  groups.sort((a, b) {
    if (a.name == 'Sin álbum') return 1;
    if (b.name == 'Sin álbum') return -1;
    return _key(a.name).compareTo(_key(b.name));
  });
  return groups;
}

class GroupTile extends StatelessWidget {
  const GroupTile({super.key, required this.group, required this.icon});
  final SongGroup group;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: _Mosaic(songs: group.songs, size: 48),
      title: Text(group.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        group.subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => GroupScreen(group: group, icon: icon),
        ),
      ),
    );
  }
}

/// Up to four covers in a square, like a playlist.
class _Mosaic extends StatelessWidget {
  const _Mosaic({required this.songs, required this.size});
  final List<Song> songs;
  final double size;

  @override
  Widget build(BuildContext context) {
    final covers = songs.where((s) => s.coverFile != null).take(4).toList();
    if (covers.length < 4) {
      return CoverArt(song: covers.firstOrNull ?? songs.first, size: size);
    }
    final half = size / 2;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.2),
      child: SizedBox(
        width: size,
        height: size,
        child: Wrap(
          children: [
            for (final s in covers) CoverArt(song: s, size: half, radius: 0),
          ],
        ),
      ),
    );
  }
}

class GroupScreen extends StatelessWidget {
  const GroupScreen({
    super.key,
    required this.group,
    required this.icon,
    this.keepOrder = false,
  });
  final SongGroup group;
  final IconData icon;

  /// Keep the group's own order (the automatic lists) instead of the
  /// library's sort.
  final bool keepOrder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        // Follow edits and deletions while the screen is open.
        final alive = group.songs
            .map((s) => library.byId(s.id))
            .whereType<Song>()
            .toList();
        final songs = keepOrder ? alive : library.sorted(alive);
        final theme = Theme.of(context);
        return Scaffold(
          appBar: AppBar(),
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Row(
                    children: [
                      _Mosaic(
                        songs: songs.isEmpty ? group.songs : songs,
                        size: 120,
                      ),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  icon,
                                  size: 18,
                                  color: theme.colorScheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    group.subtitle,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              group.name,
                              style: theme.textTheme.headlineSmall,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                IconButton.filled(
                                  iconSize: 30,
                                  tooltip: 'Reproducir',
                                  onPressed: songs.isEmpty
                                      ? null
                                      : () => player.playSongs(
                                          songs,
                                          shuffle: false,
                                        ),
                                  icon: const Icon(Icons.play_arrow_rounded),
                                ),
                                const SizedBox(width: 8),
                                IconButton.filledTonal(
                                  tooltip: 'Mezclar',
                                  onPressed: songs.isEmpty
                                      ? null
                                      : () => player.playSongs(
                                          songs,
                                          shuffle: true,
                                        ),
                                  icon: const Icon(Icons.shuffle_rounded),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SliverList.builder(
                itemCount: songs.length,
                itemBuilder: (context, i) => SongTile(
                  song: songs[i],
                  onTap: () => player.playSongs(songs, start: i),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 12)),
            ],
          ),
        );
      },
    );
  }
}
