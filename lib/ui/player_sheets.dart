import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../services/sound_service.dart';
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
                            content: Text(
                              'La música se parará en $m minutos. '
                              'Antes irá bajando poco a poco.',
                            ),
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
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Row(
                  children: [
                    TextButton.icon(
                      onPressed: songs.length > 1 ? player.mixQueue : null,
                      icon: const Icon(Icons.shuffle_rounded),
                      label: Text(
                        player.shuffleOn ? 'Mezclar otra vez' : 'Mezclar',
                      ),
                    ),
                    if (player.shuffleOn)
                      TextButton.icon(
                        onPressed: player.unmixQueue,
                        icon: const Icon(Icons.format_list_numbered_rounded),
                        label: const Text('Orden original'),
                      ),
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

Future<void> showSoundSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => ListenableBuilder(
        listenable: Listenable.merge([
          settings,
          player.currentSong,
          sound,
          library,
          ?outputs,
        ]),
        builder: (ctx, _) => SoundPanel(scrollController: scroll),
      ),
    ),
  );
}

/// Volume, automatic levelling and sound. Used by the player sheet and
/// by the settings screen.
class SoundPanel extends StatelessWidget {
  const SoundPanel({super.key, this.scrollController});
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final song = player.currentSong.value;
    final master = settings.masterVolume;
    final scheme = Theme.of(context).colorScheme;
    final hint = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final norm = player.normalizationDb(song);
    final gains = sound.gains;
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        const Text(
          'Sonido',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        if (outputs?.current case final out? when settings.soundByOutput)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Icon(outputIcon(out.kind), size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Ecualizador, Realce y 360° para: ${out.name}',
                    style: hint,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Text('Volumen general: ${(master * 100).round()} %'),
        Row(
          children: [
            IconButton(
              tooltip: 'Silenciar',
              icon: Icon(
                master == 0
                    ? Icons.volume_off_rounded
                    : Icons.volume_down_rounded,
              ),
              onPressed: () => player.setMasterVolume(master == 0 ? 0.7 : 0),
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
        ],
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: settings.normalizeVolume,
          onChanged: (v) => player.setNormalize(v),
          title: const Text('Volumen uniforme'),
          subtitle: Text(
            song == null || song.loudnessDb == null
                ? 'Nivela todas las canciones a la misma sonoridad (se mide al analizarlas).'
                : !settings.normalizeVolume
                ? 'Nivela todas las canciones a la misma sonoridad.'
                : norm.abs() < 0.05
                ? 'Esta canción ya está en el nivel de referencia.'
                : 'Esta canción se ${norm < 0 ? 'baja' : 'sube'} ${norm.abs().toStringAsFixed(1).replaceAll('.', ',')} dB.',
          ),
        ),
        const Divider(height: 24),
        ..._effects(context, song, hint),
        const Divider(height: 24),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Ecualizador',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            Switch(value: sound.enabled, onChanged: sound.setEnabled),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: -6,
          children: [
            for (final name in SoundService.presets.keys)
              ChoiceChip(
                label: Text(name),
                selected: sound.enabled && sound.preset == name,
                onSelected: (_) => sound.applyPreset(name),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Opacity(
          opacity: sound.enabled ? 1 : 0.45,
          child: SizedBox(
            height: 190,
            child: Row(
              children: [
                for (var i = 0; i < SoundService.bands.length; i++)
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          '${gains[i] >= 0 ? '+' : ''}${gains[i].round()}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        Expanded(
                          child: RotatedBox(
                            quarterTurns: -1,
                            child: Slider(
                              value: gains[i],
                              min: SoundService.minDb,
                              max: SoundService.maxDb,
                              divisions: 24,
                              onChanged: (v) => sound.setGain(i, v),
                            ),
                          ),
                        ),
                        Text(
                          SoundService.labels[i],
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        Text(
          'Graves a la izquierda, agudos a la derecha. Son los mismos filtros en '
          'el móvil y en el PC, y un limitador evita que el sonido sature.',
          style: hint,
        ),
      ],
    );
  }

  /// Sonido 360° and Realce.
  List<Widget> _effects(BuildContext context, Song? song, TextStyle hint) {
    final available = sound.effectsAvailable != false && !sound.effectsBlocked;
    final why = sound.effectsBlocked
        ? 'Se ha apagado porque una canción falló con él. Vuelve a funcionar al abrir Sonda de nuevo.'
        : Platform.isMacOS || Platform.isIOS
        ? 'De momento solo en Android y en el PC: en Mac e iPhone aún no.'
        : 'Este PC no tiene los filtros de sonido necesarios.';
    final cut = song?.cutoffHz;
    final String realceNote;
    if (song == null) {
      realceNote = '';
    } else if (cut == null) {
      realceNote = ' Esta canción aún se está analizando.';
    } else if (cut <= 0 || cut >= SoundService.fullBandHz) {
      realceNote = ' Esta canción no está recortada: no le hace falta.';
    } else {
      realceNote =
          ' Esta canción se corta a ${(cut / 1000).toStringAsFixed(1).replaceAll('.', ',')} kHz: '
          'el Realce rellena lo que falta por encima.';
    }
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.surround_sound_rounded),
        value: sound.spaceOn && available,
        onChanged: available ? sound.setSpace : null,
        title: const Text('Sonido 360°'),
        subtitle: Text(
          available
              ? 'El sonido sale de tu cabeza y te rodea: altavoces virtuales '
                    'delante, a los lados y detrás, en una sala, con medidas '
                    'reales de un oído (HRTF). Pensado para auriculares.'
              : why,
        ),
      ),
      if (sound.spaceOn && available)
        _AmountSlider(
          value: sound.spaceAmount,
          left: 'Cercano',
          right: 'Envolvente',
          onChanged: sound.setSpaceAmount,
        ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.auto_awesome_rounded),
        value: sound.realceOn && available,
        onChanged: available ? sound.setRealce : null,
        title: const Text('Realce'),
        subtitle: Text(
          available
              ? 'Devuelve los agudos que el archivo perdió al comprimirse '
                    '(el «aire» de voces y platillos), sin tocar lo que ya '
                    'estaba bien.$realceNote'
              : why,
        ),
      ),
      if (sound.realceOn && available)
        _AmountSlider(
          value: sound.realceAmount,
          left: 'Suave',
          right: 'Intenso',
          onChanged: sound.setRealceAmount,
        ),
    ];
  }
}

class _AmountSlider extends StatelessWidget {
  const _AmountSlider({
    required this.value,
    required this.left,
    required this.right,
    required this.onChanged,
  });

  final double value;
  final String left;
  final String right;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 12,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.only(left: 40),
      child: Row(
        children: [
          Text(left, style: style),
          Expanded(
            child: Slider(value: value, divisions: 20, onChanged: onChanged),
          ),
          Text(right, style: style),
        ],
      ),
    );
  }
}

/// The icon of an output (see AudioOutput.kind).
IconData outputIcon(String kind) => switch (kind) {
  'bluetooth' => Icons.bluetooth_audio_rounded,
  'cable' => Icons.headphones_rounded,
  'usb' => Icons.usb_rounded,
  'hdmi' => Icons.tv_rounded,
  'pc' => Icons.speaker_rounded,
  _ => Icons.smartphone_rounded,
};
