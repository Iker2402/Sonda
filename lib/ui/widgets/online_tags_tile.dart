import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../services/online_tags.dart';

/// Ajustes › Biblioteca: MusicBrainz, by itself and all at once.
class OnlineTagsTiles extends StatefulWidget {
  const OnlineTagsTiles({super.key});

  @override
  State<OnlineTagsTiles> createState() => _OnlineTagsTilesState();
}

class _OnlineTagsTilesState extends State<OnlineTagsTiles> {
  bool _running = false;
  bool _stop = false;
  int _done = 0, _total = 0, _completed = 0;

  Future<void> _runAll() async {
    final pending = library.allSongs.where(OnlineTags.needs).toList();
    setState(() {
      _running = true;
      _stop = false;
      _done = 0;
      _completed = 0;
      _total = pending.length;
    });
    String? error;
    for (final s in pending) {
      if (_stop || !mounted) break;
      try {
        final changed = await OnlineTags.complete(library, s);
        if (changed.isNotEmpty) _completed++;
      } on IOException {
        error = 'Sin conexión a internet: se ha parado.';
        break;
      } on TimeoutException {
        error = 'MusicBrainz no responde: se ha parado. Prueba en un rato.';
        break;
      } catch (_) {}
      _done++;
      if (mounted) setState(() {});
    }
    if (!mounted) return;
    setState(() => _running = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error ?? 'Completadas $_completed de $_done canciones'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library, settings, OnlineTags.progress]),
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.travel_explore_rounded),
          title: const Text('Completar datos con internet'),
          subtitle: Text(
            OnlineTags.progress.value ??
                'Álbum, año, género y portada de MusicBrainz (gratis y '
                    'abierto) para las canciones a las que les faltan. Solo '
                    'rellena lo vacío. Se hace solo cuando hay internet'
                    '${Platform.isAndroid ? ' por wifi' : ''}.',
          ),
          value: settings.autoOnlineTags,
          onChanged: (v) {
            settings.autoOnlineTags = v;
            if (v) unawaited(OnlineTags.runByItself(library, settings));
          },
        ),
        _allTile(context),
      ],
    ),
  );

  Widget _allTile(BuildContext context) {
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
        title: Text('Completando: $_done de $_total'),
        subtitle: Text('Con datos nuevos: $_completed'),
        trailing: TextButton(
          onPressed: () => setState(() => _stop = true),
          child: const Text('Parar'),
        ),
      );
    }
    final missing = library.allSongs.where(OnlineTags.needs).length;
    return ListTile(
      leading: const Icon(Icons.library_add_check_rounded),
      title: const Text('Completar ahora todas'),
      subtitle: Text(
        missing == 0
            ? 'A ninguna le falta nada'
            : '$missing ${missing == 1 ? 'canción tiene' : 'canciones tienen'} '
                  'algo vacío. Tarda un segundo por canción.',
      ),
      onTap: missing == 0 || OnlineTags.progress.value != null ? null : _runAll,
    );
  }
}
