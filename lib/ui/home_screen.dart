import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../services/downloads_watcher.dart';
import '../services/library_service.dart';
import 'error_details.dart';
import 'home_tab.dart';
import 'playlists_screen.dart';
import 'settings_screen.dart';
import 'songs_tab.dart';
import 'whats_new.dart';
import 'widgets/mini_player.dart';
import 'widgets/sonda_logo.dart';
import 'widgets/video_backdrop.dart';

bool get isDesktop =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;
  bool _dragging = false;

  static const _destinations = [
    (Icons.home_outlined, Icons.home_rounded, 'Inicio'),
    (Icons.music_note_outlined, Icons.music_note_rounded, 'Canciones'),
    (Icons.queue_music_outlined, Icons.queue_music_rounded, 'Listas'),
    (Icons.tune_outlined, Icons.tune_rounded, 'Ajustes'),
  ];

  @override
  void initState() {
    super.initState();
    player.lastError.addListener(_showError);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowWhatsNew(context);
    });
  }

  @override
  void dispose() {
    player.lastError.removeListener(_showError);
    super.dispose();
  }

  KeyEventResult _handleKey(KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.mediaPlayPause) {
      player.togglePlay();
    } else if (k == LogicalKeyboardKey.arrowRight) {
      player.seek(player.position + const Duration(seconds: 5));
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      final p = player.position - const Duration(seconds: 5);
      player.seek(p < Duration.zero ? Duration.zero : p);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      player.setMasterVolume((settings.masterVolume + 0.05).clamp(0.0, 1.0));
    } else if (k == LogicalKeyboardKey.arrowDown) {
      player.setMasterVolume((settings.masterVolume - 0.05).clamp(0.0, 1.0));
    } else if (k == LogicalKeyboardKey.keyN ||
        k == LogicalKeyboardKey.mediaTrackNext) {
      player.skipToNext();
    } else if (k == LogicalKeyboardKey.keyP ||
        k == LogicalKeyboardKey.mediaTrackPrevious) {
      player.skipToPrevious();
    } else if (k == LogicalKeyboardKey.keyM) {
      player.setMasterVolume(settings.masterVolume == 0 ? 0.7 : 0);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _showError() {
    final msg = player.lastError.value;
    if (msg == null || !mounted) return;
    final detail = player.lastErrorDetail.value;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        // With an action Flutter keeps the bar until it is tapped; this one
        // goes away by itself after a few seconds.
        persist: false,
        duration: const Duration(seconds: 6),
        action: detail == null
            ? null
            : SnackBarAction(
                label: 'Detalles',
                onPressed: () => showPlaybackErrors(context, only: detail),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final pages = [
      HomeTab(onGoToSongs: () => setState(() => _tab = 1)),
      const SongsTab(),
      const PlaylistsScreen(),
      const SettingsScreen(),
    ];
    final body = Column(
      children: [
        const _DownloadsBanner(),
        const _ImportBanner(),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOut,
            child: KeyedSubtree(key: ValueKey(_tab), child: pages[_tab]),
          ),
        ),
        const MiniPlayer(),
      ],
    );

    final scheme = Theme.of(context).colorScheme;
    Widget scaffold = Scaffold(
      // The background (plain colour + playing video) is painted below.
      backgroundColor: Colors.transparent,
      body: SafeArea(
        bottom: false,
        child: wide
            ? Row(
                children: [
                  NavigationRail(
                    backgroundColor: Colors.transparent,
                    // Wide enough for "Canciones" without cutting it.
                    minWidth: 88,
                    selectedIndex: _tab,
                    onDestinationSelected: (i) => setState(() => _tab = i),
                    labelType: NavigationRailLabelType.all,
                    groupAlignment: -0.85,
                    leading: const Padding(
                      padding: EdgeInsets.only(bottom: 12, top: 6),
                      child: SondaLogo(size: 46),
                    ),
                    destinations: [
                      for (final d in _destinations)
                        NavigationRailDestination(
                          icon: Icon(d.$1),
                          selectedIcon: Icon(d.$2),
                          label: Text(d.$3),
                        ),
                    ],
                  ),
                  VerticalDivider(
                    width: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                  Expanded(child: body),
                ],
              )
            : body,
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              backgroundColor: scheme.surfaceContainer.withValues(alpha: 0.9),
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              destinations: [
                for (final d in _destinations)
                  NavigationDestination(
                    icon: Icon(d.$1),
                    selectedIcon: Icon(d.$2),
                    label: d.$3,
                  ),
              ],
            ),
    );

    // Plain background, then the playing video (except in Ajustes).
    scaffold = Stack(
      children: [
        Positioned.fill(child: ColoredBox(color: scheme.surface)),
        Positioned.fill(child: VideoBackdrop(active: _tab != 3)),
        scaffold,
      ],
    );

    if (isDesktop) {
      // PC: keyboard shortcuts (space, arrows, N/P, M) unless typing in a field.
      scaffold = Focus(
        autofocus: true,
        onKeyEvent: (_, e) => _handleKey(e),
        child: scaffold,
      );
      // PC: drag songs or folders from the file explorer onto the window.
      scaffold = DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (details) async {
          setState(() => _dragging = false);
          final paths = details.files.map((f) => f.path).toList();
          await runImport(context, library.importPaths(paths));
        },
        child: Stack(
          children: [
            scaffold,
            if (_dragging)
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    color: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.18),
                    alignment: Alignment.center,
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.file_download_rounded,
                              size: 56,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Suelta para importar',
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return scaffold;
  }
}

class _ImportBanner extends StatelessWidget {
  const _ImportBanner();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ImportProgress?>(
      valueListenable: library.importProgress,
      builder: (context, prog, _) {
        if (prog == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        return Material(
          color: scheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Importando ${prog.done + 1} de ${prog.total}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                Text(
                  prog.current,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: prog.total == 0 ? null : prog.done / prog.total,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Runs an import and shows a short summary.
Future<void> runImport(BuildContext context, Future<ImportResult?> job) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await job;
    if (r == null) return;
    final parts = <String>[
      if (r.added > 0) '${r.added} añadida${r.added == 1 ? '' : 's'}',
      if (r.skipped > 0) '${r.skipped} ya estaba${r.skipped == 1 ? '' : 'n'}',
      if (r.failed > 0) '${r.failed} con error',
    ];
    messenger.showSnackBar(
      SnackBar(
        content: Text(parts.isEmpty ? 'Nada que importar' : parts.join(' · ')),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('No se pudo importar: $e')));
  }
}

/// Bottom sheet with the import options.
Future<void> showImportOptions(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.audio_file_rounded),
            title: const Text('Elegir canciones'),
            subtitle: const Text('mp3, m4a, flac, wav, ogg, mp4…'),
            onTap: () {
              Navigator.pop(ctx);
              runImport(context, library.pickAndImport());
            },
          ),
          if (isDesktop)
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: const Text('Importar una carpeta entera'),
              subtitle: const Text(
                'También puedes arrastrar archivos a la ventana',
              ),
              onTap: () {
                Navigator.pop(ctx);
                runImport(context, library.pickFolderAndImport());
              },
            ),
        ],
      ),
    ),
  );
}

/// New music in Downloads (Android) or in Sonda's folder (iPhone), or the
/// one-time question to look there.
class _DownloadsBanner extends StatelessWidget {
  const _DownloadsBanner();

  @override
  Widget build(BuildContext context) {
    if (!DownloadsWatcher.supported) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        Widget banner(
          IconData icon,
          String title,
          String body,
          List<Widget> actions,
        ) {
          return Material(
            color: scheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 20, color: scheme.onSecondaryContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: scheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 28, top: 2),
                    child: Text(
                      body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: actions,
                  ),
                ],
              ),
            ),
          );
        }

        if (downloads.needsPermission) {
          if (downloads.permanentlyDenied) {
            return banner(
              Icons.download_rounded,
              'Sin permiso para ver Descargas',
              'Dale permiso a Sonda para leer tu música en los ajustes del sistema, o deja de vigilar la carpeta.',
              [
                TextButton(
                  onPressed: downloads.turnOff,
                  child: const Text('No vigilar'),
                ),
                FilledButton.tonal(
                  onPressed: downloads.openSystemSettings,
                  child: const Text('Abrir ajustes'),
                ),
              ],
            );
          }
          return banner(
            Icons.download_rounded,
            '¿Buscar música nueva en Descargas?',
            'Cuando descargues una canción o un vídeo, Sonda te avisará aquí para importarlo.',
            [
              TextButton(
                onPressed: downloads.turnOff,
                child: const Text('Ahora no'),
              ),
              FilledButton.tonal(
                onPressed: () => downloads.scan(request: true),
                child: const Text('Sí'),
              ),
            ],
          );
        }
        final found = downloads.found;
        if (found.isEmpty) return const SizedBox.shrink();
        final n = found.length;
        return banner(
          Icons.download_done_rounded,
          n == 1
              ? 'Hay un archivo nuevo en ${DownloadsWatcher.placeName}'
              : 'Hay $n archivos nuevos en ${DownloadsWatcher.placeName}',
          found.take(3).map((e) => e.name).join(' · '),
          [
            TextButton(
              onPressed: downloads.importing ? null : downloads.ignoreAll,
              child: const Text('Ignorar'),
            ),
            FilledButton.tonalIcon(
              onPressed: downloads.importing
                  ? null
                  : () => downloads.importAll(),
              icon: downloads.importing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.add_rounded),
              label: Text(n == 1 ? 'Importar' : 'Importar todo'),
            ),
          ],
        );
      },
    );
  }
}
