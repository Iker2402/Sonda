import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'widgets/cover_art.dart';

Future<void> showSleepTimerSheet(BuildContext context) {
  const options = [5, 10, 15, 30, 45, 60, 90];
  return showModalBottomSheet(
    context: context,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Temporizador de apagado',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            if (player.sleepAt != null || player.sleepAtEndOfSong)
              ListTile(
                leading: const Icon(Icons.timer_off_outlined),
                title: const Text('Desactivar temporizador'),
                subtitle: player.sleepAt != null
                    ? Text(
                        'Se para a las ${TimeOfDay.fromDateTime(player.sleepAt!).format(ctx)}',
                      )
                    : const Text('Se para al terminar la canción'),
                onTap: () {
                  player.setSleepTimer(null);
                  Navigator.pop(ctx);
                },
              ),
            ListTile(
              leading: const Icon(Icons.music_off_outlined),
              title: const Text('Al terminar esta canción'),
              onTap: () {
                player.setSleepTimer(null, endOfSong: true);
                Navigator.pop(ctx);
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in options)
                    ActionChip(
                      label: Text(
                        m < 60
                            ? '$m min'
                            : '${m ~/ 60} h${m % 60 == 0 ? '' : ' ${m % 60} min'}',
                      ),
                      onPressed: () {
                        player.setSleepTimer(Duration(minutes: m));
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('La música se parará en $m minutos'),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> showMixSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: settings,
      builder: (ctx, _) {
        final cf = settings.crossfadeSeconds;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: StatefulBuilder(
              builder: (ctx, setLocal) {
                final speed = player.speed;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Mezcla',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      cf == 0
                          ? 'Fundido entre canciones: desactivado'
                          : 'Fundido entre canciones: ${cf.toStringAsFixed(0)} s',
                    ),
                    Slider(
                      value: cf,
                      min: 0,
                      max: 12,
                      divisions: 12,
                      label: cf == 0 ? 'Off' : '${cf.toStringAsFixed(0)} s',
                      onChanged: (v) => settings.crossfadeSeconds = v,
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Fundir también al saltar'),
                      subtitle: const Text(
                        'Al pulsar "siguiente" la canción se mezcla en vez de cortar',
                      ),
                      value: settings.crossfadeOnSkip,
                      onChanged: cf == 0
                          ? null
                          : (v) => settings.crossfadeOnSkip = v,
                    ),
                    const SizedBox(height: 8),
                    Text('Velocidad: ${speed.toStringAsFixed(2)}x'),
                    Slider(
                      value: speed,
                      min: 0.5,
                      max: 2.0,
                      divisions: 30,
                      label: '${speed.toStringAsFixed(2)}x',
                      onChanged: (v) async {
                        await player.setSpeed(v);
                        setLocal(() {});
                      },
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () async {
                          await player.setSpeed(1);
                          setLocal(() {});
                        },
                        child: const Text('Velocidad normal'),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    ),
  );
}

Future<void> showQueueSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.sizeOf(ctx).height * 0.75,
      child: ValueListenableBuilder<List<Song>>(
        valueListenable: player.queueSongs,
        builder: (ctx, songs, _) {
          final current = player.currentIndex;
          final scheme = Theme.of(ctx).colorScheme;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Cola de reproducción',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text('${songs.length} canciones'),
                  ],
                ),
              ),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: songs.length,
                  onReorderItem: player.moveQueueItem,
                  itemBuilder: (ctx, i) {
                    final s = songs[i];
                    final isCurrent = i == current;
                    final tile = ListTile(
                      key: ValueKey('q-$i-${s.id}'),
                      tileColor: isCurrent
                          ? scheme.primaryContainer.withValues(alpha: 0.5)
                          : null,
                      leading: CoverArt(song: s, size: 44),
                      title: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: isCurrent ? scheme.primary : null,
                        ),
                      ),
                      subtitle: Text(
                        s.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => player.skipToQueueItem(i),
                      trailing: ReorderableDragStartListener(
                        index: i,
                        child: const Icon(Icons.drag_handle_rounded),
                      ),
                    );
                    if (isCurrent) return tile;
                    return Dismissible(
                      key: ValueKey('d-$i-${s.id}'),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        color: scheme.errorContainer,
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        child: Icon(
                          Icons.delete_outline_rounded,
                          color: scheme.onErrorContainer,
                        ),
                      ),
                      onDismissed: (_) => player.removeFromQueueAt(i),
                      child: tile,
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> showVolumeSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([settings, player.currentSong]),
      builder: (ctx, _) {
        final song = player.currentSong.value;
        final master = settings.masterVolume;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Volumen',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                Text('General: ${(master * 100).round()} %'),
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Silenciar',
                      icon: Icon(
                        master == 0
                            ? Icons.volume_off_rounded
                            : Icons.volume_down_rounded,
                      ),
                      onPressed: () =>
                          player.setMasterVolume(master == 0 ? 0.7 : 0),
                    ),
                    Expanded(
                      child: Slider(
                        value: master,
                        max: 1,
                        divisions: 50,
                        label: '${(master * 100).round()} %',
                        onChanged: player.setMasterVolume,
                      ),
                    ),
                    const Icon(Icons.volume_up_rounded),
                  ],
                ),
                if (song != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '"${song.title}": ${(song.gain * 100).round()} %',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Row(
                    children: [
                      const SizedBox(width: 48),
                      Expanded(
                        child: Slider(
                          value: song.gain,
                          max: 1,
                          divisions: 20,
                          label: '${(song.gain * 100).round()} %',
                          onChanged: (v) => player.setSongGain(song, v),
                        ),
                      ),
                      TextButton(
                        onPressed: song.gain == 1
                            ? null
                            : () => player.setSongGain(song, 1),
                        child: const Text('100 %'),
                      ),
                    ],
                  ),
                  Text(
                    'El volumen de cada canción se guarda. Baja el de las que suenan demasiado fuerte.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}
