import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/settings_service.dart';
import 'home_screen.dart';
import 'home_tab.dart';
import 'widgets/song_tile.dart';

enum _Filter { todas, favoritas, videos }

class SongsTab extends StatefulWidget {
  const SongsTab({super.key});

  @override
  State<SongsTab> createState() => _SongsTabState();
}

class _SongsTabState extends State<SongsTab> {
  final _search = TextEditingController();
  String _query = '';
  _Filter _filter = _Filter.todas;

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
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Buscar por título, artista o álbum',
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
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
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
                        onSelected: (_) => setState(() => _filter = f),
                      ),
                      const SizedBox(width: 8),
                    ],
                    const Spacer(),
                    Text('${songs.length}', style: theme.textTheme.labelLarge),
                  ],
                ),
              ),
            ),
            if (songs.isNotEmpty)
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
                          label: const Text('Aleatorio'),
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
            else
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
