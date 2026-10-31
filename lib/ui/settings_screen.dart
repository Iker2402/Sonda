import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'home_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([settings, library]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final cf = settings.crossfadeSeconds;
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Text('Ajustes', style: theme.textTheme.headlineMedium),
            ),
            const _Section('Reproducción'),
            ListTile(
              leading: const Icon(Icons.volume_up_rounded),
              title: const Text('Volumen general'),
              subtitle: Text(
                '${(settings.masterVolume * 100).round()} %. Cada canción tiene además su propio volumen en el reproductor.',
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Slider(
                value: settings.masterVolume,
                max: 1,
                divisions: 20,
                label: '${(settings.masterVolume * 100).round()} %',
                onChanged: player.setMasterVolume,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.join_inner_rounded),
              title: const Text('Fundido entre canciones'),
              subtitle: Text(
                cf == 0
                    ? 'Desactivado: una canción empieza al acabar la otra'
                    : 'El final de cada canción se mezcla ${cf.toStringAsFixed(0)} s con la siguiente',
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Slider(
                value: cf,
                min: 0,
                max: 12,
                divisions: 12,
                label: cf == 0 ? 'Off' : '${cf.toStringAsFixed(0)} s',
                onChanged: (v) => settings.crossfadeSeconds = v,
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.skip_next_outlined),
              title: const Text('Fundir también al saltar'),
              value: settings.crossfadeOnSkip,
              onChanged: cf == 0 ? null : (v) => settings.crossfadeOnSkip = v,
            ),
            if (Platform.isAndroid)
              SwitchListTile(
                secondary: const Icon(Icons.graphic_eq_rounded),
                title: const Text('Saltar silencios'),
                subtitle: const Text(
                  'Recorta los silencios largos de las canciones',
                ),
                value: settings.skipSilence,
                onChanged: (v) => settings.skipSilence = v,
              ),
            const _Section('Apariencia'),
            SwitchListTile(
              secondary: const Icon(Icons.animation_rounded),
              title: const Text('Logo animado al abrir'),
              subtitle: const Text('Las notas forman la S de Sonda (3 s)'),
              value: settings.splashEnabled,
              onChanged: (v) => settings.splashEnabled = v,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.music_note_outlined),
              title: const Text('Con un trocito de una canción tuya'),
              value: settings.splashSound,
              onChanged: settings.splashEnabled
                  ? (v) => settings.splashSound = v
                  : null,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.palette_outlined),
              title: const Text('Colores según la canción'),
              subtitle: const Text(
                'Toda la app cambia de color con lo que suena',
              ),
              value: settings.dynamicTheme,
              onChanged: (v) => settings.dynamicTheme = v,
            ),
            SwitchListTile(
              secondary: const Icon(Icons.blur_on_rounded),
              title: const Text('Fondo animado en el reproductor'),
              subtitle: const Text('Desactívalo para ahorrar aún más batería'),
              value: settings.animatedBackground,
              onChanged: (v) => settings.animatedBackground = v,
            ),
            ListTile(
              leading: const Icon(Icons.style_outlined),
              title: const Text('Estilo visual por defecto'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in SongStyle.values)
                      ChoiceChip(
                        label: Text(s.label),
                        selected: settings.defaultStyle == s,
                        onSelected: (_) => settings.defaultStyle = s,
                      ),
                  ],
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.dark_mode_outlined),
              title: const Text('Tema'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SegmentedButton<ThemeMode>(
                  segments: const [
                    ButtonSegment(value: ThemeMode.dark, label: Text('Oscuro')),
                    ButtonSegment(value: ThemeMode.light, label: Text('Claro')),
                    ButtonSegment(
                      value: ThemeMode.system,
                      label: Text('Sistema'),
                    ),
                  ],
                  selected: {settings.themeMode},
                  onSelectionChanged: (s) => settings.themeMode = s.first,
                ),
              ),
            ),
            const _Section('Biblioteca'),
            ListTile(
              leading: const Icon(Icons.add_circle_outline_rounded),
              title: const Text('Importar música'),
              onTap: () => showImportOptions(context),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(
                '${library.count} canciones · ${library.playlists.length} listas',
              ),
              subtitle: SelectableText(library.root.path),
            ),
            const _Section('Acerca de'),
            const ListTile(
              leading: Icon(Icons.info_outline_rounded),
              title: Text('Sonda'),
              subtitle: Text(
                'Funciona 100% sin internet. Tu música se queda en tu dispositivo.',
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
    child: Text(
      text.toUpperCase(),
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        letterSpacing: 1.4,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}
