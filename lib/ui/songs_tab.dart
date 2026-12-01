import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/settings_service.dart';
import 'group_screen.dart';
import 'home_screen.dart';
import 'home_tab.dart';
import 'widgets/song_tile.dart';

enum _Filter { todas, favoritas, videos }

enum _View { canciones, artistas, albumes }

class SongsTab extends StatefulWidget {
  const SongsTab({super.key});

  @override
  State<SongsTab> createState() => _SongsTabState();
}

class _SongsTabState extends State<SongsTab> {
  final _search = TextEditingController();
  String _query = '';
  _Filter _filter = _Filter.todas;
  _View _view = _View.canciones;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Song> _songs() {
    var list = library.search(_query);
    switch (_filter) {
      case _Filter.favoritas:
        list = list.where((s) => s.favorite).toList();
      case _Filter.videos:
        list = list.where((s) => s.isVideo).toList();
      case _Filter.todas:
        break;
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([library, settings]),
      builder: (context, _) {
        if (library.count == 0) return const EmptyLibrary();
        final songs = _songs();
        final groups = switch (_view) {
          _View.canciones => const <SongGroup>[],
          _View.artistas => groupByArtist(songs),
          _View.albumes => groupByAlbum(songs),
        };
        final theme = Theme.of(context);
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Canciones',
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    PopupMenuButton<SortMode>(
                      tooltip: 'Ordenar',
                      icon: const Icon(Icons.sort_rounded),
                      initialValue: settings.sortMode,
                      onSelected: (m) => settings.sortMode = m,
                      itemBuilder: (_) => [
                        for (final m in SortMode.values)
                          PopupMenuItem(value: m, child: Text(m.label)),
                      ],
                    ),
                    IconButton.filledTonal(
                      tooltip: 'Importar música',
                      icon: const Icon(Icons.add_rounded),
                      onPressed: () => showImportOptions(context),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: TextField(
                  controller: _search,
                  onChanged: (v) {
                    library.loadLyricsIndex();
                    setState(() => _query = v);
                  },
                  decoration: InputDecoration(
                    hintText: 'Buscar: título, artista, álbum, año o letra',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _search.clear();
                              setState(() => _query = '');
                            },
                          ),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: SegmentedButton<_View>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: _View.canciones,
                      label: Text('Canciones'),
                      icon: Icon(Icons.music_note_rounded),
                    ),
                    ButtonSegment(
                      value: _View.artistas,
                      label: Text('Artistas'),
                      icon: Icon(Icons.person_rounded),
                    ),
                    ButtonSegment(
                      value: _View.albumes,
                      label: Text('Álbumes'),
                      icon: Icon(Icons.album_rounded),
                    ),
                  ],
                  selected: {_view},
                  onSelectionChanged: (v) => setState(() => _view = v.first),
                ),
              ),
            ),
            if (_view != _View.canciones)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
                  child: Text(
                    '${groups.length} ${_view == _View.artistas ? 'artistas' : 'álbumes'}',
                    style: theme.textTheme.labelLarge,
                  ),
                ),
              )
            else
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                  child: Row(
                    children: [
                      // On a narrow phone the chips scroll instead of
                      // overflowing.
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final f in _Filter.values) ...[
                                ChoiceChip(
                                  label: Text(switch (f) {
                                    _Filter.todas => 'Todas',
                                    _Filter.favoritas => 'Favoritas',
                                    _Filter.videos => 'Vídeos',
                                  }),
                                  selected: _filter == f,
                                  onSelected: (_) =>
                                      setState(() => _filter = f),
                                ),
                                const SizedBox(width: 8),
                              ],
                            ],
                          ),
                        ),
                      ),
                      Text(
                        '${songs.length}',
                        style: theme.textTheme.labelLarge,
                      ),
                    ],
                  ),
                ),
              ),
            if (_view != _View.canciones)
              SliverList.builder(
                itemCount: groups.length,
                itemBuilder: (context, i) => GroupTile(
                  group: groups[i],
                  icon: _view == _View.artistas
                      ? Icons.person_rounded
                      : Icons.album_rounded,
                ),
              )
            else if (songs.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () =>
                              player.playSongs(songs, shuffle: false),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('Reproducir'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: () =>
                              player.playSongs(songs, shuffle: true),
                          icon: const Icon(Icons.shuffle_rounded),
                          label: const Text('Mezclar'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (songs.isEmpty)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: Text('Sin resultados')),
              )
            else if (_view == _View.canciones)
              SliverList.builder(
                itemCount: songs.length,
                itemBuilder: (context, i) => SongTile(
                  song: songs[i],
                  onTap: () => player.playSongs(songs, start: i),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          ],
        );
      },
    );
  }
}
