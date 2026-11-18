import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../services/backup_service.dart';
import '../services/compact_window.dart';
import '../services/downloads_watcher.dart';
import '../services/separation_service.dart';
import '../services/settings_service.dart';
import '../services/whisper_service.dart';
import 'player_sheets.dart';
import '../models/song.dart';
import 'home_screen.dart';
import 'sync_screen.dart';
import 'duplicates_screen.dart';
import 'error_details.dart';
import 'whats_new.dart';
import 'widgets/discord_tile.dart';
import 'widgets/lrclib_button.dart';
import 'widgets/online_tags_tile.dart';
import 'widgets/update_tiles.dart';
import '../services/power.dart';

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
            SwitchListTile(
              secondary: const Icon(Icons.align_vertical_center_rounded),
              value: settings.normalizeVolume,
              onChanged: player.setNormalize,
              title: const Text('Volumen uniforme'),
              subtitle: const Text(
                'Todas las canciones suenan igual de fuerte: baja las que están muy altas y sube las flojas (sin distorsionar).',
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.album_outlined),
              value: settings.normalizeAlbums,
              onChanged: settings.normalizeVolume
                  ? (v) {
                      settings.normalizeAlbums = v;
                      player.setNormalize(true);
                    }
                  : null,
              title: const Text('Respetar los álbumes'),
              subtitle: const Text(
                'Si escuchas un disco seguido, sus canciones mantienen las '
                'diferencias que les dio el artista: la balada sigue más '
                'suave que la canción fuerte de al lado.',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.equalizer_rounded),
              title: const Text('Ecualizador'),
              subtitle: Text(
                settings.eqEnabled
                    ? 'Activado: ${settings.eqPreset}'
                    : 'Desactivado',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showSoundSheet(context),
            ),
            ListTile(
              leading: const Icon(Icons.join_inner_rounded),
              title: const Text('Fundido entre canciones'),
              enabled: !sound.exclusive,
              subtitle: Text(
                sound.exclusive
                    ? 'No disponible con el modo exclusivo: las canciones se '
                          'enlazan sin ningún hueco'
                    : cf == 0
                    ? 'Desactivado: cada canción empieza justo donde acaba la '
                          'otra, sin silencios entre medias'
                    : 'El final de cada canción se mezcla '
                          '${cf.toStringAsFixed(0)} s con la siguiente, desde '
                          'donde acaba de verdad su música. Las de un mismo '
                          'álbum se enlazan sin fundido ni huecos.',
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
                onChanged: sound.exclusive
                    ? null
                    : (v) => settings.crossfadeSeconds = v,
              ),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.skip_next_outlined),
              title: const Text('Fundir también al saltar'),
              value: settings.crossfadeOnSkip,
              onChanged: cf == 0 || sound.exclusive
                  ? null
                  : (v) => settings.crossfadeOnSkip = v,
            ),
            if (outputs != null)
              SwitchListTile(
                secondary: const Icon(Icons.headphones_rounded),
                title: const Text('Sonido según por dónde suene'),
                subtitle: const Text(
                  'El altavoz, los auriculares, el Bluetooth del coche… cada '
                  'uno recuerda su ecualizador, Realce y 360°. La primera vez '
                  'empieza con lo que tenías',
                ),
                value: settings.soundByOutput,
                onChanged: (v) {
                  settings.soundByOutput = v;
                  if (v) outputs!.refresh();
                },
              ),
            if (Platform.isWindows)
              SwitchListTile(
                secondary: const Icon(Icons.speaker_outlined),
                title: const Text('Modo exclusivo'),
                subtitle: const Text(
                  'El sonido va directo a la tarjeta de sonido, sin pasar por '
                  'el mezclador de Windows: llega tal cual, sin cambios de '
                  'frecuencia ni efectos del sistema. Mientras suena Sonda, '
                  'las demás apps no se oyen y no hay fundido entre canciones.',
                ),
                value: settings.exclusiveAudio,
                onChanged: sound.setExclusive,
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
            if (Platform.isAndroid)
              SwitchListTile(
                secondary: const Icon(Icons.layers_outlined),
                title: const Text('Seguir sonando con otras apps'),
                subtitle: const Text(
                  'La música no se para cuando suena un vídeo de TikTok, '
                  'YouTube u otra app. Las llamadas sí la pausan.',
                ),
                value: settings.mixWithOthers,
                onChanged: (v) => settings.mixWithOthers = v,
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
              title: const Text('Fondos animados'),
              subtitle: const Text(
                'El del reproductor y el vídeo que suena detrás de los menús. '
                'Desactívalo para ahorrar aún más batería',
              ),
              value: settings.animatedBackground,
              onChanged: (v) => settings.animatedBackground = v,
            ),
            const _BackdropBlurTile(),
            SwitchListTile(
              secondary: const Icon(Icons.auto_awesome_motion_rounded),
              title: const Text('Portadas vivas'),
              subtitle: const Text(
                'En el reproductor, la portada flota y late con el ritmo, y '
                'los vídeos repiten sin sonido sus mejores 8 segundos. Gasta '
                'un poco más de batería.',
              ),
              value: settings.livingCovers,
              onChanged: (v) => settings.livingCovers = v,
            ),
            const _LiteModeTile(),
            if (Platform.isWindows)
              SwitchListTile(
                secondary: const Icon(Icons.graphic_eq_rounded),
                title: const Text('Icono animado en la barra de tareas'),
                subtitle: const Text(
                  'Las barras de la S siguen la música y se llena de morado '
                  'al cambiar de canción',
                ),
                value: settings.animatedTaskbarIcon,
                onChanged: (v) => settings.animatedTaskbarIcon = v,
              ),
            if (Platform.isWindows || Platform.isLinux || Platform.isMacOS)
              SwitchListTile(
                secondary: const Icon(Icons.close_fullscreen_rounded),
                title: const Text('Seguir sonando al cerrar la ventana'),
                subtitle: const Text(
                  'Sonda se queda en la bandeja junto al reloj mientras suena '
                  'música',
                ),
                value: settings.closeToTray,
                onChanged: (v) => settings.closeToTray = v,
              ),
            if (compactWindow != null)
              ListTile(
                leading: const Icon(Icons.picture_in_picture_alt_rounded),
                title: const Text('Miniventana y letra flotante'),
                subtitle: const Text(
                  'Siempre encima de las demás ventanas. También desde la '
                  'canción que suena y el icono junto al reloj',
                ),
                onTap: () => compactWindow!.enter(CompactMode.mini),
              ),
            const DiscordTiles(),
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
            if (DownloadsWatcher.supported)
              SwitchListTile(
                secondary: const Icon(Icons.download_rounded),
                title: Text(
                  Platform.isIOS
                      ? 'Avisar de música nueva en tu carpeta de Sonda'
                      : 'Avisar de música nueva en Descargas',
                ),
                subtitle: Text(
                  Platform.isIOS
                      ? 'Copia canciones o vídeos a Archivos › En mi iPhone › '
                            'Sonda (desde el PC con el cable, AirDrop u otras '
                            'apps) y Sonda te ofrece importarlos.'
                      : 'Al abrir Sonda busca canciones o vídeos descargados '
                            'que aún no estén en la biblioteca.',
                ),
                value: settings.watchDownloads,
                onChanged: (v) => settings.watchDownloads = v,
              ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(
                '${library.count} canciones · ${library.playlists.length} listas',
              ),
              subtitle: SelectableText(library.root.path),
            ),
            const OnlineTagsTiles(),
            ListTile(
              leading: const Icon(Icons.difference_rounded),
              title: const Text('Buscar canciones repetidas'),
              subtitle: const Text(
                'La misma canción guardada dos veces: te quedas con la mejor '
                'copia sin perder escuchas, favoritos ni listas.',
              ),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const DuplicatesScreen()),
              ),
            ),
            const _AnalysisTile(),
            const _Section('Letras'),
            const LrcLibAllTile(),
            if (WhisperService.supported) ...[
              const _Section('Letras automáticas (Whisper)'),
              const _WhisperTiles(),
            ],
            const _Section('Fusión: separar voz y música'),
            const _SeparationTiles(),
            const _Section('Copia y sincronización'),
            ListTile(
              leading: const Icon(Icons.sync_rounded),
              title: const Text('Sincronizar con otro dispositivo por Wi-Fi'),
              subtitle: const Text(
                'PC y móvil en la misma Wi-Fi: se copian las canciones, listas y favoritas que falten en cada uno.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SyncScreen()),
              ),
            ),
            const _BackupTiles(),
            const _Section('Acerca de'),
            FutureBuilder<String>(
              future: appVersion(),
              builder: (context, snap) => ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: Text('Sonda ${snap.data ?? ''}'),
                subtitle: const Text(
                  'Funciona 100% sin internet. Tu música se queda en tu dispositivo.',
                ),
              ),
            ),
            const UpdateTiles(),
            ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: const Text('Novedades'),
              subtitle: const Text('Qué ha cambiado en cada versión'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showWhatsNew(context),
            ),
            ListTile(
              leading: const Icon(Icons.favorite_outline_rounded),
              title: const Text('Créditos'),
              subtitle: const Text('Lo que Sonda usa por dentro'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showCredits(context),
            ),
            if (settings.playbackErrors.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: const Text('Errores de reproducción'),
                subtitle: Text(
                  '${settings.playbackErrors.length} guardados, con el detalle '
                  'técnico para copiarlo y enviarlo',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showPlaybackErrors(context),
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

class _BackupTiles extends StatelessWidget {
  const _BackupTiles();

  @override
  Widget build(BuildContext context) {
    final onPhone = Platform.isAndroid || Platform.isIOS;
    return ValueListenableBuilder<BackupProgress?>(
      valueListenable: backup.progress,
      builder: (context, prog, _) {
        if (prog != null) {
          return ListTile(
            leading: const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            title: Text(
              prog.total > 0
                  ? '${prog.label}: ${prog.done} de ${prog.total}'
                  : '${prog.label}…',
            ),
            subtitle: prog.total > 0
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(
                      value: prog.done / prog.total,
                    ),
                  )
                : null,
          );
        }
        return Column(
          children: [
            ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: const Text('Guardar copia de la biblioteca'),
              subtitle: Text(
                onPhone
                    ? 'Un zip con tu música, portadas, letras y listas. Se comparte para guardarlo en Archivos, Drive o enviarlo al PC.'
                    : 'Un zip con tu música, portadas, letras y listas, en la carpeta que elijas. Sirve para pasarla al móvil.',
              ),
              onTap: () => _export(context),
            ),
            ListTile(
              leading: const Icon(Icons.unarchive_outlined),
              title: const Text('Añadir desde una copia'),
              subtitle: const Text(
                'Elige un zip de Sonda: se añade lo que falte sin duplicar nada.',
              ),
              onTap: () => _restore(context),
            ),
          ],
        );
      },
    );
  }

  Future<void> _export(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final path = await backup.export();
      if (path == null) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            Platform.isAndroid || Platform.isIOS
                ? 'Copia creada'
                : 'Copia guardada en $path',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo crear la copia: $e')),
      );
    }
  }

  Future<void> _restore(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await backup.restore();
      if (r == null) return;
      final parts = <String>[
        if (r.added > 0) '${r.added} canciones añadidas',
        if (r.playlists > 0) '${r.playlists} listas nuevas',
        if (r.alreadyThere > 0) '${r.alreadyThere} ya estaban',
        if (r.failed > 0) '${r.failed} con errores',
      ];
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            parts.isEmpty ? 'La copia no tenía canciones' : parts.join(' · '),
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo leer la copia: $e')),
      );
    }
  }
}

/// How the background analysis (spectrum + loudness) is going.
class _AnalysisTile extends StatelessWidget {
  const _AnalysisTile();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: library.analysing,
      builder: (context, currentId, _) {
        final total = library.count;
        final pending = library.pendingAnalysis;
        final done = total - pending;
        if (currentId == null && pending == 0) {
          return const ListTile(
            leading: Icon(Icons.check_circle_outline_rounded),
            title: Text('Todas las canciones analizadas'),
            subtitle: Text(
              'Espectro y sonoridad listos para el volumen uniforme y las barras.',
            ),
          );
        }
        final current = currentId == null ? null : library.byId(currentId);
        return ListTile(
          leading: const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          title: Text('Analizando canciones: $done de $total'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                current == null
                    ? 'Se hace en segundo plano al importar; no hace falta esperar.'
                    : 'Ahora: ${current.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: total == 0 ? 0 : done / total),
            ],
          ),
        );
      },
    );
  }
}

/// PC only: model download and "transcribe everything".
class _WhisperTiles extends StatelessWidget {
  const _WhisperTiles();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([whisper, settings]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final model = whisper.model;
        final installed = whisper.modelInstalled(model);
        final missing = library.allSongs
            .where((s) => s.lyricsFile == null)
            .length;
        return Column(
          children: [
            if (whisper.binaryPath == null)
              const ListTile(
                leading: Icon(Icons.info_outline_rounded),
                title: Text('Whisper no viene en esta versión'),
                subtitle: Text(
                  'El instalador de Windows lo incluye; aquí no se ha encontrado whisper-cli.',
                ),
              ),
            ListTile(
              leading: const Icon(Icons.model_training_rounded),
              title: const Text('Modelo'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in WhisperService.models)
                      ChoiceChip(
                        label: Text(
                          '${m.id} · ${m.sizeMb} MB${whisper.modelInstalled(m) ? ' ✓' : ''}',
                        ),
                        tooltip: m.description,
                        selected: settings.whisperModel == m.id,
                        onSelected: (_) => settings.whisperModel = m.id,
                      ),
                  ],
                ),
              ),
            ),
            if (whisper.downloadingId != null)
              ListTile(
                leading: const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                title: Text(
                  'Descargando «${whisper.downloadingId}»: ${((whisper.downloadProgress ?? 0) * 100).round()} %',
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(
                    value: whisper.downloadProgress,
                  ),
                ),
                trailing: TextButton(
                  onPressed: whisper.cancelDownload,
                  child: const Text('Cancelar'),
                ),
              )
            else if (installed)
              ListTile(
                leading: const Icon(Icons.check_circle_outline_rounded),
                title: Text('Modelo «${model.id}» instalado'),
                subtitle: Text(model.description),
                trailing: TextButton(
                  onPressed: whisper.working
                      ? null
                      : () => whisper.deleteModel(model),
                  child: const Text('Eliminar'),
                ),
              )
            else
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text(
                  'Descargar el modelo «${model.id}» (${model.sizeMb} MB)',
                ),
                subtitle: Text(
                  whisper.downloadError ??
                      '${model.description}. Solo se descarga una vez; después todo funciona sin internet.',
                  style: whisper.downloadError != null
                      ? TextStyle(color: theme.colorScheme.error)
                      : null,
                ),
                onTap: () => whisper.downloadModel(model),
              ),
            if (whisper.working)
              ListTile(
                leading: const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                title: Text(
                  'Transcribiendo: ${library.byId(whisper.currentSongId!)?.title ?? ''}'
                  '${whisper.queue.isEmpty ? '' : ' (${whisper.queue.length} en cola)'}',
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(
                    value: whisper.transcribeProgress,
                  ),
                ),
                trailing: TextButton(
                  onPressed: whisper.cancel,
                  child: const Text('Parar'),
                ),
              )
            else
              ListTile(
                leading: const Icon(Icons.lyrics_outlined),
                title: const Text(
                  'Escribir la letra de todas las canciones sin letra',
                ),
                subtitle: Text(
                  missing == 0
                      ? 'Todas tus canciones tienen letra'
                      : '$missing ${missing == 1 ? 'canción' : 'canciones'} sin letra. Se hacen una a una en segundo plano.',
                ),
                enabled: whisper.ready && missing > 0,
                onTap: whisper.transcribeAllMissing,
              ),
          ],
        );
      },
    );
  }
}

/// The model that splits voice and music for the fusion, and the songs
/// already split (kept so another fusion with them is instant).
class _SeparationTiles extends StatefulWidget {
  const _SeparationTiles();

  @override
  State<_SeparationTiles> createState() => _SeparationTilesState();
}

class _SeparationTilesState extends State<_SeparationTiles> {
  int? _cacheBytes;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    final b = await separation.cacheBytes();
    if (mounted) setState(() => _cacheBytes = b);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([separation, settings]),
      builder: (context, _) {
        final theme = Theme.of(context);
        if (!separation.available) {
          return const ListTile(
            leading: Icon(Icons.info_outline_rounded),
            title: Text('No disponible en este dispositivo'),
            subtitle: Text(
              'Separar la voz de la música necesita un móvil de 64 bits o el PC.',
            ),
          );
        }
        final model = separation.model;
        final installed = separation.installed(model);
        final mb = _cacheBytes == null
            ? null
            : (_cacheBytes! / (1024 * 1024)).round();
        return Column(
          children: [
            ListTile(
              leading: const Icon(Icons.graphic_eq_rounded),
              title: const Text('Separador'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (SeparationService.models.length > 1)
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final m in SeparationService.models)
                            ChoiceChip(
                              label: Text(
                                '${m.label} · ${m.sizeMb} MB'
                                '${separation.installed(m) ? ' ✓' : ''}',
                              ),
                              selected: model.id == m.id,
                              onSelected: separation.downloadingId != null
                                  ? null
                                  : (_) => settings.separationModel = m.id,
                            ),
                        ],
                      ),
                    const SizedBox(height: 6),
                    Text('${model.description}.'),
                  ],
                ),
              ),
            ),
            if (separation.downloadingId != null)
              ListTile(
                leading: const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                title: Text(
                  separation.unpacking
                      ? 'Preparando el modelo…'
                      : 'Descargando: ${((separation.downloadProgress ?? 0) * 100).round()} %',
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(
                    value: separation.unpacking
                        ? null
                        : separation.downloadProgress,
                  ),
                ),
                trailing: TextButton(
                  onPressed: separation.unpacking
                      ? null
                      : separation.cancelDownload,
                  child: const Text('Cancelar'),
                ),
              )
            else if (installed)
              ListTile(
                leading: const Icon(Icons.check_circle_outline_rounded),
                title: Text('«${model.label}» instalado'),
                trailing: TextButton(
                  onPressed: () => separation.deleteModel(model),
                  child: const Text('Eliminar'),
                ),
              )
            else
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text('Descargar «${model.label}» (${model.sizeMb} MB)'),
                subtitle: Text(
                  separation.downloadError ?? 'Solo se descarga una vez; después todo funciona sin internet.',
                  style: separation.downloadError != null
                      ? TextStyle(color: theme.colorScheme.error)
                      : null,
                ),
                onTap: () => separation.download(model),
              ),
            if (separation.gpuAvailable && model.demucs)
              SwitchListTile(
                secondary: const Icon(Icons.memory_rounded),
                title: const Text('Usar la tarjeta gráfica'),
                subtitle: const Text(
                  'Demucs suele ir mucho más rápido. Si la tarjeta no puede, lo hace el procesador como siempre.',
                ),
                value: settings.separationGpu,
                onChanged: (v) => settings.separationGpu = v,
              ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: const Text('Borrar las canciones ya separadas'),
              subtitle: Text(
                mb == null
                    ? 'Se guardan un tiempo para que otra fusión con ellas sea al momento.'
                    : mb == 0
                    ? 'No hay ninguna guardada.'
                    : 'Ocupan $mb MB. Se guardan un tiempo para que otra fusión con ellas sea al momento.',
              ),
              enabled: (mb ?? 1) > 0,
              onTap: () async {
                await separation.trimCache(everything: true);
                await _measure();
              },
            ),
          ],
        );
      },
    );
  }
}

/// Light mode: automatic (by the device's memory), always or never.
class _LiteModeTile extends StatelessWidget {
  const _LiteModeTile();

  @override
  // A const child of the settings list is not rebuilt with it, so it
  // listens to the settings itself.
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([settings, Power.instance]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final power = Power.instance;
    final mode = settings.liteMode;
    final auto = power.lowEnd
        ? 'En automático está activado: este equipo tiene poca memoria'
        : 'En automático solo se activa en equipos con poca memoria';
    final device = power.deviceSummary.isEmpty
        ? ''
        : ' (${power.deviceSummary})';
    return ListTile(
      leading: const Icon(Icons.eco_outlined),
      title: const Text('Modo ligero'),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Quita el vídeo de fondo y casi todas las animaciones para que '
              'gaste y caliente lo mínimo. $auto$device.',
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'auto', label: Text('Automático')),
                ButtonSegment(value: 'on', label: Text('Siempre')),
                ButtonSegment(value: 'off', label: Text('Nunca')),
              ],
              selected: {mode},
              onSelectionChanged: (v) => settings.liteMode = v.first,
            ),
          ],
        ),
      ),
    );
  }
}

void _showCredits(BuildContext context) {
  Widget item(String title, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(text),
      ],
    ),
  );
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Créditos'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            item(
              'Sonido 360°',
              'Medidas de cómo oye una cabeza real: MIT KEMAR, de Bill Gardner '
                  'y Keith Martin (MIT Media Lab, 1994).',
            ),
            item(
              'Motor de audio y vídeo en PC',
              'mpv y FFmpeg, software libre (GPL y LGPL).',
            ),
            item(
              'Motor de audio y vídeo en Android',
              'ExoPlayer (AndroidX Media3), de Google, con licencia Apache 2.0.',
            ),
            item('Letras automáticas', 'whisper.cpp (licencia MIT).'),
            item('Hecho con', 'Flutter.'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    ),
  );
}

/// How blurred the video behind the menus is, from sharp (0) to very soft.
class _BackdropBlurTile extends StatelessWidget {
  const _BackdropBlurTile();

  @override
  // A const child of the settings list is not rebuilt with it, so it
  // listens to the settings itself.
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([settings, Power.instance]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final blur = settings.backdropBlur;
    const def = SettingsService.defaultBackdropBlur;
    final enabled = settings.animatedBackground;
    final changed = (blur - def).abs() > 0.01;
    final percent = (blur / SettingsService.maxBackdropBlur * 100).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          enabled: enabled,
          leading: const Icon(Icons.lens_blur_rounded),
          title: const Text('Difuminado del vídeo de fondo'),
          subtitle: Text(
            blur == 0
                ? 'Sin difuminar: el vídeo se ve nítido'
                : changed
                ? 'Difuminado al $percent %'
                : 'Difuminado al $percent % (el de siempre)',
          ),
          trailing: TextButton(
            onPressed: enabled && changed
                ? () => settings.backdropBlur = def
                : null,
            child: const Text('Restablecer'),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Slider(
            value: blur,
            min: 0,
            max: SettingsService.maxBackdropBlur,
            divisions: 30,
            label: blur == 0 ? 'Nítido' : '$percent %',
            onChanged: enabled ? (v) => settings.backdropBlur = v : null,
          ),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.high_quality_outlined),
          title: const Text('Vídeo de fondo en alta resolución'),
          subtitle: Text(
            settings.backdropHighRes
                ? 'Con todo detalle, también sin difuminar. Gasta más '
                      'batería y tarjeta gráfica.'
                : 'Desactivado se dibuja a menor resolución: con el '
                      'difuminado se ve igual y gasta mucho menos. Actívalo '
                      'si lo quieres nítido.',
          ),
          value: settings.backdropHighRes,
          onChanged: enabled ? (v) => settings.backdropHighRes = v : null,
        ),
      ],
    );
  }
}
