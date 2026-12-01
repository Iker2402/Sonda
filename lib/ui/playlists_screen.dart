import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'group_screen.dart';
import 'playlist_import_screen.dart';
import 'stats_screen.dart';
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
                    IconButton(
                      tooltip: 'Traer listas de Spotify',
                      icon: const Icon(Icons.playlist_add_rounded),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const PlaylistImportScreen(),
                        ),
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
            const SliverToBoxAdapter(child: _SmartLists()),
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
        // The cover leaves room for the two lines below it, so a narrow
        // phone (or big letters) never pushes them out of the card.
        final below = 8 + MediaQuery.textScalerOf(context).scale(40);
        final side = c.maxHeight.isFinite
            ? min(c.maxWidth, c.maxHeight - below)
            : c.maxWidth;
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
              PlaylistCover(playlist: playlist, size: max(0, side)),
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
                                  tooltip: 'Mezclar',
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
                  // Drag the handle to move a song; by the visible songs'
                  // ids, so a missing file in the list cannot shift them.
                  onReorderItem: (a, b) {
                    final ids = songs.map((s) => s.id).toList();
                    final id = ids.removeAt(a);
                    ids.insert(b.clamp(0, ids.length), id);
                    library.setPlaylistOrder(playlist, ids);
                  },
                  itemBuilder: (context, i) {
                    final song = songs[i];
                    return Dismissible(
                      key: ValueKey(song.id),
                      // Swipe sideways to take it out of the list.
                      background: _SwipeRemove(alignment: Alignment.centerLeft),
                      secondaryBackground: _SwipeRemove(
                        alignment: Alignment.centerRight,
                      ),
                      onDismissed: (_) {
                        final at = playlist.songIds.indexOf(song.id);
                        library.removeFromPlaylist(playlist, song.id);
                        ScaffoldMessenger.of(context)
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            SnackBar(
                              content: Text(
                                '«${song.title}» quitada de la lista',
                              ),
                              action: SnackBarAction(
                                label: 'Deshacer',
                                onPressed: () => library.insertInPlaylist(
                                  playlist,
                                  song.id,
                                  at,
                                ),
                              ),
                            ),
                          );
                      },
                      child: SongTile(
                        song: song,
                        playlist: playlist,
                        onTap: () =>
                            player.playSongs(songs, start: i, loop: true),
                        trailing: ReorderableDragStartListener(
                          index: i,
                          child: const Padding(
                            padding: EdgeInsets.all(8),
                            child: Icon(Icons.drag_handle_rounded),
                          ),
                        ),
                      ),
                    );
                  },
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

/// Lists that make themselves from how you listen: they change on their own.
class _SmartLists extends StatelessWidget {
  const _SmartLists();

  static const _monthMs = 30 * 24 * 3600 * 1000;

  @override
  Widget build(BuildContext context) {
    final all = library.allSongs;
    if (all.isEmpty) return const SizedBox.shrink();
    final now = DateTime.now().millisecondsSinceEpoch;
    final played = all.where((s) => s.playCount > 0).toList()
      ..sort((a, b) {
        final c = b.playCount.compareTo(a.playCount);
        return c != 0 ? c : b.lastPlayedAt.compareTo(a.lastPlayedAt);
      });
    final never = all.where((s) => s.playCount == 0).toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    final month = all.where((s) => now - s.addedAt < _monthMs).toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    final forgotten =
        all
            .where((s) => s.playCount >= 3 && now - s.lastPlayedAt > _monthMs)
            .toList()
          ..sort((a, b) => b.playCount.compareTo(a.playCount));
    final items = [
      (
        Icons.local_fire_department_rounded,
        'Más escuchadas',
        played.take(50).toList(),
      ),
      (Icons.fiber_new_rounded, 'Añadidas este mes', month),
      (Icons.explore_outlined, 'Sin escuchar todavía', never),
      (
        Icons.history_rounded,
        'Hace tiempo que no suenan',
        forgotten.take(50).toList(),
      ),
    ].where((e) => e.$3.isNotEmpty).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text('Automáticas', style: theme.textTheme.titleMedium),
          ),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              ActionChip(
                avatar: const Icon(Icons.insights_rounded, size: 18),
                label: const Text('Tus estadísticas'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const StatsScreen()),
                ),
              ),
              for (final (icon, name, songs) in items)
                ActionChip(
                  avatar: Icon(icon, size: 18),
                  label: Text('$name · ${songs.length}'),
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => GroupScreen(
                        group: SongGroup(
                          name: name,
                          subtitle:
                              '${songs.length} ${songs.length == 1 ? 'canción' : 'canciones'} · '
                              'se actualiza sola',
                          songs: songs,
                        ),
                        icon: icon,
                        keepOrder: true,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (library.playlists.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 16),
              child: Text('Tus listas', style: theme.textTheme.titleMedium),
            ),
        ],
      ),
    );
  }
}

class _SwipeRemove extends StatelessWidget {
  const _SwipeRemove({required this.alignment});
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.errorContainer.withValues(alpha: 0.85),
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.playlist_remove_rounded, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Text(
            'Quitar de la lista',
            style: TextStyle(color: scheme.onErrorContainer),
          ),
        ],
      ),
    );
  }
}
