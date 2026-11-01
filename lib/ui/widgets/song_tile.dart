import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../fusion_screen.dart';
import '../song_editor.dart';
import '../video_screen.dart';
import '../theme.dart';
import 'cover_art.dart';

class SongTile extends StatelessWidget {
  const SongTile({
    super.key,
    required this.song,
    required this.onTap,
    this.trailing,
    this.playlist,
  });

  final Song song;
  final VoidCallback onTap;
  final Widget? trailing;
  final Playlist? playlist;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentSong,
      builder: (context, current, _) {
        final isCurrent = current?.id == song.id;
        return ListTile(
          onTap: onTap,
          onLongPress: () => showSongActions(context, song, playlist: playlist),
          leading: Stack(
            children: [
              CoverArt(song: song, size: 50, radius: 12),
              if (isCurrent)
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.graphic_eq_rounded,
                      color: scheme.primary,
                    ),
                  ),
                ),
            ],
          ),
          title: Text(
            song.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: isCurrent ? scheme.primary : null,
            ),
          ),
          subtitle: Text(
            [
              song.artist,
              if (song.durationMs > 0) formatDuration(song.duration),
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing:
              trailing ??
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (song.isVideo)
                    IconButton(
                      tooltip: 'Ver vídeo',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.movie_outlined,
                        size: 20,
                        color: scheme.onSurfaceVariant,
                      ),
                      onPressed: () => openVideo(context, song),
                    ),
                  if (song.favorite)
                    Icon(
                      Icons.favorite_rounded,
                      size: 16,
                      color: scheme.primary,
                    ),
                  IconButton(
                    tooltip: 'Opciones',
                    icon: const Icon(Icons.more_vert_rounded),
                    onPressed: () =>
                        showSongActions(context, song, playlist: playlist),
                  ),
                ],
              ),
        );
      },
    );
  }
}

Future<void> showSongActions(
  BuildContext context,
  Song song, {
  Playlist? playlist,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      void close() => Navigator.pop(ctx);
      void toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
      );
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: CoverArt(song: song, size: 56, radius: 12),
                title: Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Divider(height: 8),
              if (song.isVideo)
                ListTile(
                  leading: const Icon(Icons.movie_outlined),
                  title: const Text('Ver vídeo'),
                  onTap: () {
                    close();
                    openVideo(context, song);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.queue_play_next_rounded),
                title: const Text('Reproducir a continuación'),
                onTap: () {
                  close();
                  player.playNext(song);
                  toast('Sonará a continuación');
                },
              ),
              ListTile(
                leading: const Icon(Icons.playlist_add_rounded),
                title: const Text('Añadir a la cola'),
                onTap: () {
                  close();
                  player.addToQueue(song);
                  toast('Añadida a la cola');
                },
              ),
              ListTile(
                leading: const Icon(Icons.auto_awesome_rounded),
                title: const Text('Fusionar con otra canción'),
                onTap: () {
                  close();
                  openFusion(context, base: song);
                },
              ),
              ListTile(
                leading: const Icon(Icons.library_add_rounded),
                title: const Text('Añadir a una lista'),
                onTap: () {
                  close();
                  showAddToPlaylist(context, [song.id]);
                },
              ),
              ListTile(
                leading: Icon(
                  song.favorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                ),
                title: Text(
                  song.favorite ? 'Quitar de favoritas' : 'Añadir a favoritas',
                ),
                onTap: () {
                  close();
                  library.toggleFavorite(song);
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('Editar portada, datos, estilo y letra'),
                onTap: () {
                  close();
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => SongEditor(song: song)),
                  );
                },
              ),
              if (playlist != null)
                ListTile(
                  leading: const Icon(Icons.playlist_remove_rounded),
                  title: const Text('Quitar de esta lista'),
                  onTap: () {
                    close();
                    library.removeFromPlaylist(playlist, song.id);
                  },
                ),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: Theme.of(ctx).colorScheme.error,
                ),
                title: Text(
                  'Eliminar de la app',
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
                onTap: () async {
                  close();
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (d) => AlertDialog(
                      title: const Text('¿Eliminar canción?'),
                      content: Text(
                        '"${song.title}" se borrará de la carpeta de la app. El archivo original que importaste no se toca.',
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
                  if (ok == true) await library.delete(song);
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> showAddToPlaylist(BuildContext context, List<String> songIds) {
  return showModalBottomSheet(
    context: context,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Añadir a una lista',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ),
          ListTile(
            leading: const CircleAvatar(child: Icon(Icons.add_rounded)),
            title: const Text('Nueva lista'),
            onTap: () async {
              Navigator.pop(ctx);
              final name = await askText(
                context,
                title: 'Nueva lista',
                hint: 'Nombre de la lista',
              );
              if (name != null) {
                library.createPlaylist(name, songIds);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Lista "$name" creada')),
                  );
                }
              }
            },
          ),
          for (final pl in library.playlists)
            ListTile(
              leading: const CircleAvatar(
                child: Icon(Icons.queue_music_rounded),
              ),
              title: Text(pl.name),
              subtitle: Text('${pl.songIds.length} canciones'),
              onTap: () {
                Navigator.pop(ctx);
                library.addToPlaylist(pl, songIds);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Añadida a "${pl.name}"')),
                );
              },
            ),
        ],
      ),
    ),
  );
}

Future<String?> askText(
  BuildContext context, {
  required String title,
  String? hint,
  String? initial,
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) =>
            Navigator.pop(d, v.trim().isEmpty ? null : v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(d),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () {
            final v = controller.text.trim();
            Navigator.pop(d, v.isEmpty ? null : v);
          },
          child: const Text('Aceptar'),
        ),
      ],
    ),
  );
}
