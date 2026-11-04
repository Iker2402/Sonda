import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/audio_quality.dart';
import '../services/duplicates.dart';
import '../services/library_service.dart';
import 'theme.dart';
import 'widgets/cover_art.dart';

/// The same song kept more than once: choose the copy that stays, and the
/// others give it their plays, favourite, lyrics and place in the lists.
class DuplicatesScreen extends StatefulWidget {
  const DuplicatesScreen({super.key});

  @override
  State<DuplicatesScreen> createState() => _DuplicatesScreenState();
}

class _DuplicatesScreenState extends State<DuplicatesScreen> {
  late List<DuplicateGroup> _groups;

  /// The copy chosen in each group (by group key).
  final Map<String, String> _chosen = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _find();
  }

  void _find() {
    _groups = findDuplicates(
      library.allSongs,
      unknownArtist: LibraryService.unknownArtist,
      ignored: settings.ignoredDuplicates.toSet(),
    );
  }

  Song _keepOf(DuplicateGroup g) =>
      g.songs.where((s) => s.id == _chosen[g.key]).firstOrNull ?? g.best;

  Future<void> _merge(List<DuplicateGroup> groups) async {
    setState(() => _busy = true);
    var removed = 0;
    for (final g in groups) {
      final keep = _keepOf(g);
      final others = g.songs.where((s) => s.id != keep.id).toList();
      await library.mergeDuplicates(keep, others);
      removed += others.length;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _find();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          removed == 1
              ? 'Hecho: 1 copia menos'
              : 'Hecho: $removed copias menos',
        ),
      ),
    );
  }

  void _notSame(DuplicateGroup g) {
    settings.ignoredDuplicates = [...settings.ignoredDuplicates, g.key];
    setState(_find);
  }

  Future<void> _mergeAll() async {
    final copies = _groups.fold<int>(0, (a, g) => a + g.songs.length - 1);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Juntar todas?'),
        content: Text(
          'De cada canción se queda la copia elegida (la recomendada si no '
          'has tocado nada) y se borran las otras $copies. Sus escuchas, '
          'favoritos, letras y listas pasan a la que se queda.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Juntar'),
          ),
        ],
      ),
    );
    if (ok == true) await _merge(_groups);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Canciones repetidas')),
      body: _groups.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 56,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'No hay canciones repetidas',
                      style: theme.textTheme.titleMedium,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              children: [
                Text(
                  'Elige la copia que se queda. Las otras se borran, y sus '
                  'escuchas, favoritos, letras y su sitio en tus listas pasan '
                  'a la que se queda.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _mergeAll,
                  icon: const Icon(Icons.merge_rounded),
                  label: Text(
                    _groups.length == 1
                        ? 'Juntar la repetida'
                        : 'Juntar las ${_groups.length} repetidas',
                  ),
                ),
                const SizedBox(height: 16),
                for (final g in _groups) _group(context, g),
              ],
            ),
    );
  }

  Widget _group(BuildContext context, DuplicateGroup g) {
    final theme = Theme.of(context);
    final keep = _keepOf(g);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                '${g.best.title} · ${g.best.artist}',
                style: theme.textTheme.titleSmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            RadioGroup<String>(
              groupValue: keep.id,
              onChanged: (id) {
                if (id != null) setState(() => _chosen[g.key] = id);
              },
              child: Column(
                children: [
                  for (final s in g.songs)
                    RadioListTile<String>(
                      value: s.id,
                      secondary: CoverArt(song: s, size: 44, radius: 8),
                      title: Text(
                        s == g.best ? '${s.title}  · recomendada' : s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_details(s)),
                    ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _notSame(g),
                  child: const Text('No son la misma'),
                ),
                const SizedBox(width: 4),
                FilledButton.tonal(
                  onPressed: _busy ? null : () => _merge([g]),
                  child: const Text('Juntar'),
                ),
                const SizedBox(width: 8),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _details(Song s) {
    final parts = <String>[
      s.extensionLabel,
      if (s.durationMs > 0) formatDuration(s.duration),
    ];
    final q = describeQuality(s);
    if (q != null) {
      parts.add(q.title.replaceFirst('Calidad real: ', 'calidad '));
    }
    if (s.playCount > 0) {
      parts.add(s.playCount == 1 ? '1 escucha' : '${s.playCount} escuchas');
    }
    final lists = library.playlists.where((p) => p.songIds.contains(s.id));
    if (lists.isNotEmpty) {
      parts.add(lists.length == 1 ? 'en 1 lista' : 'en ${lists.length} listas');
    }
    if (s.favorite) parts.add('favorita');
    if (s.album.trim().isNotEmpty) parts.add(s.album.trim());
    return parts.join(' · ');
  }
}
