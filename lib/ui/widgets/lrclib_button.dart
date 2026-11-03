import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../../services/lrclib.dart';

/// «Buscar letra en internet» for one song (LRCLIB).
class LrcLibButton extends StatefulWidget {
  const LrcLibButton({super.key, required this.song, this.onFound});
  final Song song;
  final VoidCallback? onFound;

  @override
  State<LrcLibButton> createState() => _LrcLibButtonState();
}

class _LrcLibButtonState extends State<LrcLibButton> {
  bool _busy = false;

  Future<void> _search() async {
    setState(() => _busy = true);
    final text = await LrcLib.find(widget.song);
    if (text != null) await library.saveLyrics(widget.song, text);
    if (!mounted) return;
    setState(() => _busy = false);
    if (text != null) {
      widget.onFound?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            text.contains(RegExp(r'\[\d{1,3}:\d{1,2}'))
                ? 'Letra sincronizada encontrada y guardada'
                : 'Letra encontrada y guardada (sin sincronizar)',
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No se ha encontrado. Revisa que el título y el artista estén '
            'bien escritos, o que haya internet.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: _busy ? null : _search,
      icon: _busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            )
          : const Icon(Icons.travel_explore_rounded),
      label: const Text('Buscar en internet'),
    );
  }
}

/// Ajustes: look up the lyrics of every song that has none, one by one.
class LrcLibAllTile extends StatefulWidget {
  const LrcLibAllTile({super.key});

  @override
  State<LrcLibAllTile> createState() => _LrcLibAllTileState();
}

class _LrcLibAllTileState extends State<LrcLibAllTile> {
  bool _running = false;
  bool _stop = false;
  int _done = 0, _total = 0, _found = 0;

  Future<void> _run() async {
    final missing = library.allSongs
        .where((s) => s.lyricsFile == null)
        .toList();
    setState(() {
      _running = true;
      _stop = false;
      _done = 0;
      _found = 0;
      _total = missing.length;
    });
    for (final s in missing) {
      if (_stop || !mounted) break;
      final text = await LrcLib.find(s);
      if (text != null && s.lyricsFile == null) {
        await library.saveLyrics(s, text);
        _found++;
      }
      _done++;
      if (mounted) setState(() {});
      // Gentle with a free service.
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    if (!mounted) return;
    setState(() => _running = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Letras encontradas: $_found de $_done')),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final missing = library.allSongs.where((s) => s.lyricsFile == null).length;
    if (_running) {
      return ListTile(
        leading: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2.5,
            value: _total == 0 ? null : _done / _total,
          ),
        ),
        title: Text('Buscando letras: $_done de $_total'),
        subtitle: Text('Encontradas: $_found'),
        trailing: TextButton(
          onPressed: () => setState(() => _stop = true),
          child: const Text('Parar'),
        ),
      );
    }
    return ListTile(
      leading: const Icon(Icons.travel_explore_rounded),
      title: const Text('Buscar letras en internet'),
      subtitle: Text(
        missing == 0
            ? 'Todas tus canciones tienen letra'
            : '$missing ${missing == 1 ? 'canción no tiene' : 'canciones no tienen'} letra. '
                  'Se buscan en LRCLIB (gratis y abierto), sincronizadas si las hay, '
                  'y se guardan para usarlas sin internet.',
      ),
      onTap: missing == 0 ? null : _run,
    );
  }
}
