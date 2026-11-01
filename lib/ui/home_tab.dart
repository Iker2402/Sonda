import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'fusion_screen.dart';
import 'home_screen.dart';
import 'playlists_screen.dart';
import 'widgets/cover_art.dart';
import 'widgets/entrance.dart';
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
      listenable: library,
      builder: (context, _) {
        if (library.count == 0) return const EmptyLibrary();
        final theme = Theme.of(context);
        final recent = library.recentlyPlayed;
        final favs = library.favorites;
        final newest = library.sorted(library.allSongs, null).take(12).toList();
        final scroll = CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Entrance(
                index: 0,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 22, 12, 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(child: _Greeting(greeting: _greeting)),
                      IconButton.filledTonal(
                        tooltip: 'Importar música',
                        icon: const Icon(Icons.add_rounded),
                        onPressed: () => showImportOptions(context),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Entrance(
                index: 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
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
                              ? () => ScaffoldMessenger.of(context)
                                    .showSnackBar(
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
            ),
            if (library.count >= 2)
              SliverToBoxAdapter(
                child: Entrance(
                  index: 2,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                    child: _FusionCard(onTap: () => openFusion(context)),
                  ),
                ),
              ),
            if (recent.isNotEmpty) ...[
              _header(context, 'Seguir escuchando', index: 2),
              SliverToBoxAdapter(
                child: Entrance(index: 3, child: _Carousel(songs: recent)),
              ),
            ],
            if (favs.isNotEmpty) ...[
              _header(context, 'Tus favoritas', index: 4),
              SliverToBoxAdapter(
                child: Entrance(index: 5, child: _Carousel(songs: favs)),
              ),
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
              index: 6,
              action: TextButton(
                onPressed: onGoToSongs,
                child: const Text('Ver todo'),
              ),
            ),
            SliverList.builder(
              itemCount: newest.length,
              itemBuilder: (context, i) => Entrance(
                index: 7 + i,
                child: SongTile(
                  song: newest[i],
                  onTap: () => player.playSongs(newest, start: i),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ],
        );
        return Stack(
          children: [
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

  Widget _header(
    BuildContext context,
    String text, {
    Widget? action,
    int index = 2,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return SliverToBoxAdapter(
      child: Entrance(
        index: index,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 8, 10),
          child: Row(
            children: [
              // A short accent line in the song's colours.
              Container(
                width: 4,
                height: 20,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [scheme.primary, scheme.tertiary],
                  ),
                ),
              ),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    text,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
              ),
              ?action,
            ],
          ),
        ),
      ),
    );
  }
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
    final fg = tonal ? scheme.onSurface : scheme.onPrimary;
    final radius = BorderRadius.circular(22);
    final decoration = tonal
        ? BoxDecoration(
            borderRadius: radius,
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
          )
        : BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary,
                Color.lerp(scheme.primary, scheme.tertiary, 0.55)!,
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.primary.withValues(alpha: 0.35),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          );
    return DecoratedBox(
      decoration: decoration,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (tonal ? scheme.primary : Colors.white).withValues(
                      alpha: tonal ? 0.18 : 0.22,
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 19,
                    color: tonal ? scheme.primary : fg,
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.w800,
                      fontSize: 15.5,
                      letterSpacing: 0.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The way into "Fusión": two covers sliding into each other.
class _FusionCard extends StatelessWidget {
  const _FusionCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Two songs with covers, to show what it does.
    final withCovers = library.allSongs
        .where((s) => s.coverFile != null)
        .take(2)
        .toList();
    final radius = BorderRadius.circular(22);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            scheme.tertiary.withValues(alpha: 0.28),
            scheme.primary.withValues(alpha: 0.12),
          ],
        ),
        border: Border.all(color: scheme.tertiary.withValues(alpha: 0.35)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Row(
              children: [
                SizedBox(
                  width: 64,
                  height: 46,
                  child: Stack(
                    children: [
                      for (var i = 0; i < 2; i++)
                        Positioned(
                          left: i * 20.0,
                          top: i * 4.0,
                          child: Transform.rotate(
                            angle: i == 0 ? -0.12 : 0.12,
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Colors.black38,
                                    blurRadius: 8,
                                    offset: Offset(0, 3),
                                  ),
                                ],
                              ),
                              child: i < withCovers.length
                                  ? CoverArt(
                                      song: withCovers[i],
                                      size: 40,
                                      radius: 10,
                                    )
                                  : Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(10),
                                        color:
                                            (i == 0
                                                    ? scheme.primary
                                                    : scheme.tertiary)
                                                .withValues(alpha: 0.6),
                                      ),
                                      child: const Icon(
                                        Icons.music_note_rounded,
                                        color: Colors.white,
                                        size: 20,
                                      ),
                                    ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Fusión',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'La música de una canción con la voz de otra',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.auto_awesome_rounded, color: scheme.tertiary),
                const SizedBox(width: 6),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Today's date in small capitals over a big greeting in the song's
/// colours.
class _Greeting extends StatelessWidget {
  const _Greeting({required this.greeting});
  final String greeting;

  static const _days = [
    'lunes',
    'martes',
    'miércoles',
    'jueves',
    'viernes',
    'sábado',
    'domingo',
  ];
  static const _months = [
    'enero',
    'febrero',
    'marzo',
    'abril',
    'mayo',
    'junio',
    'julio',
    'agosto',
    'septiembre',
    'octubre',
    'noviembre',
    'diciembre',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final now = DateTime.now();
    final date =
        '${_days[now.weekday - 1]}, ${now.day} de ${_months[now.month - 1]}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          date.toUpperCase(),
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.primary,
            letterSpacing: 1.8,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => LinearGradient(
            colors: [scheme.onSurface, scheme.primary, scheme.tertiary],
            stops: const [0, 0.65, 1],
          ).createShader(r),
          child: Text(
            greeting,
            style: theme.textTheme.headlineLarge?.copyWith(
              fontWeight: FontWeight.w900,
              letterSpacing: -0.8,
              height: 1.05,
            ),
          ),
        ),
      ],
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
