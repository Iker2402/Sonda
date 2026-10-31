import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'home_screen.dart';
import 'playlists_screen.dart';
import 'widgets/cover_art.dart';
import 'widgets/now_playing_video.dart';
import 'widgets/spectrum_bars.dart';
import 'widgets/song_tile.dart';

class HomeTab extends StatelessWidget {
  const HomeTab({super.key, required this.onGoToSongs});
  final VoidCallback onGoToSongs;

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 6) return 'Buenas noches';
    if (h < 13) return 'Buenos días';
    if (h < 21) return 'Buenas tardes';
    return 'Buenas noches';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([library, settings]),
      builder: (context, _) {
        if (library.count == 0) return const EmptyLibrary();
        final theme = Theme.of(context);
        final recent = library.recentlyPlayed;
        final favs = library.favorites;
        final newest = library.sorted(library.allSongs, null).take(12).toList();
        final scroll = CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _greeting,
                        style: theme.textTheme.headlineMedium,
                      ),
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
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _BigAction(
                        icon: Icons.shuffle_rounded,
                        label: 'Aleatorio',
                        onTap: () =>
                            player.playSongs(library.allSongs, shuffle: true),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _BigAction(
                        icon: Icons.favorite_rounded,
                        label: 'Favoritas',
                        tonal: true,
                        onTap: favs.isEmpty
                            ? () => ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Marca canciones con ♥ para tenerlas aquí',
                                  ),
                                ),
                              )
                            : () => player.playSongs(favs, shuffle: true),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (recent.isNotEmpty) ...[
              _header(context, 'Seguir escuchando'),
              _ContinueRow(songs: recent),
            ],
            if (favs.isNotEmpty) ...[
              _header(context, 'Tus favoritas'),
              SliverToBoxAdapter(child: _Carousel(songs: favs)),
            ],
            if (library.playlists.isNotEmpty) ...[
              _header(context, 'Tus listas'),
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 190,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: library.playlists.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 14),
                    itemBuilder: (context, i) => SizedBox(
                      width: 140,
                      child: PlaylistCard(playlist: library.playlists[i]),
                    ),
                  ),
                ),
              ),
            ],
            _header(
              context,
              'Añadidas recientemente',
              action: TextButton(
                onPressed: onGoToSongs,
                child: const Text('Ver todo'),
              ),
            ),
            SliverList.builder(
              itemCount: newest.length,
              itemBuilder: (context, i) => SongTile(
                song: newest[i],
                onTap: () => player.playSongs(newest, start: i),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ],
        );
        return Stack(
          children: [
            // The video that is playing, as a tinted and blurred backdrop.
            if (settings.animatedBackground)
              Positioned.fill(
                child: ValueListenableBuilder<Song?>(
                  valueListenable: player.currentSong,
                  builder: (context, current, _) {
                    final video = current != null && current.isVideo
                        ? current
                        : null;
                    return AnimatedSwitcher(
                      duration: const Duration(milliseconds: 700),
                      child: video == null
                          ? const SizedBox.shrink(key: ValueKey('sin-video'))
                          : _VideoBackdrop(
                              key: ValueKey(video.id),
                              song: video,
                            ),
                    );
                  },
                ),
              ),
            // Subtle real-spectrum bars behind the page while music plays.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: MediaQuery.sizeOf(context).height * 0.3,
              child: IgnorePointer(
                child: SpectrumBars(
                  color: theme.colorScheme.primary,
                  alpha: 0.10,
                  mirror: true,
                  gap: 0.5,
                ),
              ),
            ),
            scroll,
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context, String text, {Widget? action}) =>
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    text,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              ?action,
            ],
          ),
        ),
      );
}

class _BigAction extends StatelessWidget {
  const _BigAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.tonal = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool tonal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = tonal ? scheme.secondaryContainer : scheme.primary;
    final fg = tonal ? scheme.onSecondaryContainer : scheme.onPrimary;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          child: Row(
            children: [
              Icon(icon, color: fg),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Seguir escuchando" carousel.
class _ContinueRow extends StatelessWidget {
  const _ContinueRow({required this.songs});
  final List<Song> songs;

  @override
  Widget build(BuildContext context) =>
      SliverToBoxAdapter(child: _Carousel(songs: songs));
}

/// The playing video behind the whole page: cover-cropped to the centre
/// (no black bars on a phone), softly blurred and tinted with the app's
/// own purple so the content on top stays readable.
class _VideoBackdrop extends StatelessWidget {
  const _VideoBackdrop({super.key, required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = scheme.surface;
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(
              sigmaX: 9,
              sigmaY: 9,
              tileMode: TileMode.clamp,
            ),
            child: NowPlayingVideo(song: song, decorative: true),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tint.withValues(alpha: 0.8),
                  tint.withValues(alpha: 0.64),
                  tint.withValues(alpha: 0.68),
                  tint.withValues(alpha: 0.88),
                ],
                stops: const [0, 0.3, 0.7, 1],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Carousel extends StatelessWidget {
  const _Carousel({required this.songs});
  final List<Song> songs;

  @override
  Widget build(BuildContext context) {
    final list = SizedBox(
      height: 196,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: songs.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final s = songs[i];
          return SizedBox(
            width: 140,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => player.playSongs(songs, start: i),
              onLongPress: () => showSongActions(context, s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CoverArt(song: s, size: 140, radius: 16),
                  const SizedBox(height: 8),
                  Text(
                    s.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    s.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    return list;
  }
}

class EmptyLibrary extends StatelessWidget {
  const EmptyLibrary({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            children: [
              Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [
                      theme.colorScheme.primary,
                      theme.colorScheme.tertiary,
                    ],
                  ),
                ),
                child: Icon(
                  Icons.library_music_rounded,
                  size: 56,
                  color: theme.colorScheme.onPrimary,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'Tu biblioteca está vacía',
                style: theme.textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                isDesktop
                    ? 'Importa tus mp3 o mp4, o arrástralos directamente a esta ventana. Se copian a la carpeta de la app y funcionan sin internet.'
                    : 'Importa tus mp3 o mp4 descargados. Se copian a la carpeta de la app y funcionan sin internet.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 28),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 18,
                  ),
                ),
                onPressed: () => showImportOptions(context),
                icon: const Icon(Icons.add_rounded),
                label: const Text(
                  'Importar música',
                  style: TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
