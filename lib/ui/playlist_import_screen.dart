import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/library_service.dart';
import '../services/playlist_import.dart';

/// Your Spotify playlists (or any app's, as a CSV), made again with the
/// songs you have in Sonda. It says which ones are missing.
class PlaylistImportScreen extends StatefulWidget {
  const PlaylistImportScreen({super.key});

  @override
  State<PlaylistImportScreen> createState() => _PlaylistImportScreenState();
}

class _Found {
  _Found(this.playlist, this.matches);
  final ImportedPlaylist playlist;
  final List<Song?> matches;
  bool chosen = true;

  List<Song> get songs => matches.whereType<Song>().toSet().toList();
  List<ImportedTrack> get missing => [
    for (final (i, t) in playlist.tracks.indexed)
      if (matches[i] == null) t,
  ];
}

class _PlaylistImportScreenState extends State<PlaylistImportScreen> {
  List<_Found>? _found;
  bool _busy = false;

  Future<void> _pick() async {
    final messenger = ScaffoldMessenger.of(context);
    final f = await FilePicker.pickFile(
      dialogTitle: 'Elige el archivo de tus listas',
      // Android's file chooser does not know every extension: it shows all
      // and the file is checked here.
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : ['zip', 'json', 'csv'],
    );
    if (f == null) return;
    setState(() => _busy = true);
    List<ImportedPlaylist> lists;
    try {
      lists = readPlaylistBytes(f.name, await f.readAsBytes());
    } catch (_) {
      lists = const [];
    }
    final songs = library.allSongs;
    final found = [
      for (final pl in lists)
        _Found(
          pl,
          matchTracks(
            pl.tracks,
            songs,
            unknownArtist: LibraryService.unknownArtist,
          ),
        ),
    ];
    if (!mounted) return;
    setState(() {
      _busy = false;
      _found = found;
    });
    if (lists.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'No se han encontrado listas en ese archivo. Elige el .zip de '
            'Spotify, su Playlist1.json o un .csv.',
          ),
        ),
      );
    }
  }

  void _create() {
    final messenger = ScaffoldMessenger.of(context);
    var made = 0, added = 0;
    for (final f in _found!) {
      if (!f.chosen || f.songs.isEmpty) continue;
      final ids = f.songs.map((s) => s.id).toList();
      final existing = library.playlists
          .where((p) => p.name.toLowerCase() == f.playlist.name.toLowerCase())
          .firstOrNull;
      if (existing != null) {
        final before = existing.songIds.length;
        library.addToPlaylist(existing, ids);
        added += existing.songIds.length - before;
      } else {
        library.createPlaylist(f.playlist.name, ids);
        made++;
      }
    }
    Navigator.pop(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          [
            if (made > 0) made == 1 ? '1 lista creada' : '$made listas creadas',
            if (added > 0)
              '$added ${added == 1 ? 'canción añadida' : 'canciones añadidas'} '
                  'a listas que ya tenías',
            if (made == 0 && added == 0) 'No había nada nuevo que añadir',
          ].join(' y '),
        ),
      ),
    );
  }

  Future<void> _copyMissing() async {
    final lines = <String>{};
    for (final f in _found!) {
      if (f.chosen) lines.addAll(f.missing.map((t) => t.toString()));
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copiadas ${lines.length} canciones que te faltan'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Scaffold(
      appBar: AppBar(title: const Text('Traer listas de Spotify')),
      body: _busy
          ? const Center(child: CircularProgressIndicator())
          : found == null || found.isEmpty
          ? _intro(context)
          : _results(context, found),
    );
  }

  Widget _intro(BuildContext context) {
    final theme = Theme.of(context);
    Widget step(String n, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 12,
            child: Text(n, style: const TextStyle(fontSize: 12)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        Text(
          'Sonda crea tus listas con las canciones que ya tienes y te dice '
          'cuáles te faltan.',
          style: theme.textTheme.bodyLarge,
        ),
        const SizedBox(height: 20),
        Text('Con los datos de Spotify', style: theme.textTheme.titleMedium),
        const SizedBox(height: 10),
        step(
          '1',
          'En spotify.com, entra en tu cuenta › Privacidad de la cuenta.',
        ),
        step('2', 'Pide «Descargar tus datos» › «Datos de la cuenta».'),
        step(
          '3',
          'En unos días te llega un correo con un .zip. Elígelo aquí tal cual '
              '(o su Playlist1.json).',
        ),
        const SizedBox(height: 12),
        Text('Al momento, con un .csv', style: theme.textTheme.titleMedium),
        const SizedBox(height: 10),
        Text(
          'Exportify (exportify.net) o TuneMyMusic descargan tus listas en '
          'un .csv en un minuto. También vale el de otras apps de música.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _pick,
          icon: const Icon(Icons.file_open_rounded),
          label: const Text('Elegir archivo'),
        ),
      ],
    );
  }

  Widget _results(BuildContext context, List<_Found> found) {
    final theme = Theme.of(context);
    final chosen = found.where((f) => f.chosen && f.songs.isNotEmpty).length;
    final missing = found
        .where((f) => f.chosen)
        .fold<int>(0, (a, f) => a + f.missing.length);
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 16),
            children: [for (final f in found) _playlistTile(context, f)],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                if (missing > 0)
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _copyMissing,
                      icon: const Icon(Icons.copy_rounded),
                      label: Text('Copiar las $missing que faltan'),
                    ),
                  ),
                if (missing > 0) const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: chosen == 0 ? null : _create,
                    icon: const Icon(Icons.playlist_add_check_rounded),
                    label: Text(
                      chosen == 1 ? 'Crear 1 lista' : 'Crear $chosen listas',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (found.every((f) => f.songs.isEmpty))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text(
              'Ninguna de estas canciones está todavía en Sonda.',
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }

  Widget _playlistTile(BuildContext context, _Found f) {
    final theme = Theme.of(context);
    final total = f.playlist.tracks.length;
    final have = total - f.missing.length;
    final missing = f.missing;
    return ExpansionTile(
      leading: Checkbox(
        value: f.chosen && f.songs.isNotEmpty,
        onChanged: f.songs.isEmpty
            ? null
            : (v) => setState(() => f.chosen = v ?? false),
      ),
      title: Text(f.playlist.name),
      subtitle: Text(
        have == total
            ? 'Las $total están en Sonda'
            : '$have de $total están en Sonda',
      ),
      children: [
        if (missing.isEmpty)
          const ListTile(dense: true, title: Text('No falta ninguna'))
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Te faltan:', style: theme.textTheme.labelLarge),
            ),
          ),
          for (final t in missing.take(200))
            ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              leading: const Icon(Icons.music_off_rounded, size: 18),
              title: Text(t.title),
              subtitle: t.artist.isEmpty ? null : Text(t.artist),
            ),
          if (missing.length > 200)
            ListTile(dense: true, title: Text('y ${missing.length - 200} más')),
        ],
      ],
    );
  }
}
