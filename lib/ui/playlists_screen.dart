import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'widgets/cover_art.dart';
import 'widgets/song_tile.dart';

class PlaylistsScreen extends StatelessWidget {
  const PlaylistsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final theme = Theme.of(context);
        final lists = library.playlists;
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Listas',
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    IconButton.filledTonal(
                      tooltip: 'Nueva lista',
                      icon: const Icon(Icons.add_rounded),
                      onPressed: () async {
                        final name = await askText(
                          context,
                          title: 'Nueva lista',
                          hint: 'Nombre de la lista',
                        );
                        if (name != null) library.createPlaylist(name);
                      },
                    ),
                  ],
                ),
              ),
            ),
            if (lists.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.queue_music_rounded,
                          size: 64,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Crea tu primera lista con el botón +',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 16),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 200,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.78,
                  ),
                  itemCount: lists.length,
                  itemBuilder: (context, i) => PlaylistCard(playlist: lists[i]),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ],
        );
      },
    );
  }
}

class PlaylistCover extends StatelessWidget {
  const PlaylistCover({
    super.key,
    required this.playlist,
    required this.size,
    this.radius = 16,
  });
  final Playlist playlist;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final custom = library.playlistCoverPath(playlist);
    if (custom != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.file(
          File(custom),
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
        ),
      );
    }
    final songs = library.songsOf(playlist).take(4).toList();
    if (songs.length < 4) {
      return CoverArt(song: songs.firstOrNull, size: size, radius: radius);
    }
    final half = size / 2;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: Wrap(
          children: [
            for (final s in songs) CoverArt(song: s, size: half, radius: 0),
          ],
        ),
      ),
    );
  }
}

class PlaylistCard extends StatelessWidget {
  const PlaylistCard({super.key, required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        return InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => PlaylistDetail(playlist: playlist),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PlaylistCover(playlist: playlist, size: c.maxWidth),
              const SizedBox(height: 8),
              Text(
                playlist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(
                '${playlist.songIds.length} canciones',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class PlaylistDetail extends StatelessWidget {
  const PlaylistDetail({super.key, required this.playlist});
  final Playlist playlist;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final songs = library.songsOf(playlist);
        final theme = Theme.of(context);
        return Scaffold(
          appBar: AppBar(
            actions: [
              PopupMenuButton<String>(
                onSelected: (v) async {
                  switch (v) {
                    case 'rename':
                      final name = await askText(
                        context,
                        title: 'Renombrar lista',
                        initial: playlist.name,
                      );
                      if (name != null) library.renamePlaylist(playlist, name);
                    case 'cover':
                      await library.pickPlaylistCover(playlist);
                    case 'delete':
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (d) => AlertDialog(
                          title: const Text('¿Eliminar lista?'),
                          content: const Text(
                            'Las canciones siguen en tu biblioteca.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(d, false),
                              child: const Text('Cancelar'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(d, true),
                              child: const Text('Eliminar'),
                            ),
                          ],
                        ),
                      );
                      if (ok == true) {
                        library.deletePlaylist(playlist);
                        if (context.mounted) Navigator.pop(context);
                      }
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('Renombrar')),
                  PopupMenuItem(value: 'cover', child: Text('Cambiar portada')),
                  PopupMenuItem(value: 'delete', child: Text('Eliminar lista')),
                ],
              ),
            ],
          ),
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Row(
                    children: [
                      PlaylistCover(playlist: playlist, size: 120),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              playlist.name,
                              style: theme.textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${songs.length} canciones',
                              style: theme.textTheme.bodyMedium,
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
                                          loop: true,
                                        ),
                                  icon: const Icon(Icons.play_arrow_rounded),
                                ),
                                const SizedBox(width: 8),
                                IconButton.filledTonal(
                                  tooltip: 'Aleatorio',
                                  onPressed: songs.isEmpty
                                      ? null
                                      : () => player.playSongs(
                                          songs,
                                          shuffle: true,
                                          loop: true,
                                        ),
                                  icon: const Icon(Icons.shuffle_rounded),
                                ),
                                const SizedBox(width: 8),
                                IconButton.outlined(
                                  tooltip: 'Añadir canciones',
                                  onPressed: () => _addSongs(context),
                                  icon: const Icon(Icons.add_rounded),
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
              if (songs.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _addSongs(context),
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Añadir canciones'),
                    ),
                  ),
                )
              else
                SliverReorderableList(
                  itemCount: songs.length,
                  onReorderItem: (a, b) =>
                      library.reorderPlaylist(playlist, a, b),
                  itemBuilder: (context, i) => SongTile(
                    key: ValueKey(songs[i].id),
                    song: songs[i],
                    playlist: playlist,
                    onTap: () => player.playSongs(songs, start: i, loop: true),
                    trailing: ReorderableDragStartListener(
                      index: i,
                      child: const Padding(
                        padding: EdgeInsets.all(8),
                        child: Icon(Icons.drag_handle_rounded),
                      ),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
        );
      },
    );
  }

  Future<void> _addSongs(BuildContext context) async {
    final selected = <String>{};
    final all = library
        .sorted(library.allSongs)
        .where((s) => !playlist.songIds.contains(s.id))
        .toList();
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.8,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Añadir (${selected.length})',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    FilledButton(
                      onPressed: selected.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, selected),
                      child: const Text('Añadir'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: all.isEmpty
                    ? const Center(child: Text('Ya están todas tus canciones'))
                    : ListView.builder(
                        itemCount: all.length,
                        itemBuilder: (ctx, i) {
                          final s = all[i];
                          return CheckboxListTile(
                            value: selected.contains(s.id),
                            onChanged: (v) => setState(
                              () => v == true
                                  ? selected.add(s.id)
                                  : selected.remove(s.id),
                            ),
                            secondary: CoverArt(song: s, size: 44),
                            title: Text(
                              s.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              s.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    if (result != null && result.isNotEmpty) {
      library.addToPlaylist(
        playlist,
        all.where((s) => result.contains(s.id)).map((s) => s.id),
      );
    }
  }
}
