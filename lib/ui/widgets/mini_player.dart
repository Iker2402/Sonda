import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../now_playing_screen.dart';
import 'cover_art.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentSong,
      builder: (context, song, _) {
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: song == null
              ? const SizedBox.shrink()
              : _MiniPlayerBar(song: song),
        );
      },
    );
  }
}

class _MiniPlayerBar extends StatelessWidget {
  const _MiniPlayerBar({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
      child: GestureDetector(
        onTap: () => openNowPlaying(context),
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < -200) openNowPlaying(context);
        },
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v < -300) player.skipToNext();
          if (v > 300) player.skipToPrevious();
        },
        child: Material(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          elevation: 3,
          shadowColor: scheme.shadow.withValues(alpha: 0.4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 4, 6),
                child: Row(
                  children: [
                    CoverArt(
                      song: song,
                      size: 46,
                      radius: 10,
                      heroTag: 'cover-mini',
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                          Text(
                            song.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: scheme.onPrimaryContainer.withValues(
                                alpha: 0.75,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    StreamBuilder<PlaybackState>(
                      stream: player.playbackState,
                      builder: (context, snap) {
                        final playing = snap.data?.playing ?? false;
                        return IconButton(
                          iconSize: 32,
                          color: scheme.onPrimaryContainer,
                          tooltip: playing ? 'Pausa' : 'Reproducir',
                          icon: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            child: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              key: ValueKey(playing),
                            ),
                          ),
                          onPressed: player.togglePlay,
                        );
                      },
                    ),
                    IconButton(
                      color: scheme.onPrimaryContainer,
                      tooltip: 'Siguiente',
                      icon: const Icon(Icons.skip_next_rounded),
                      onPressed: player.skipToNext,
                    ),
                  ],
                ),
              ),
              StreamBuilder<Duration>(
                stream: player.positionTicker,
                initialData: player.position,
                builder: (context, snap) {
                  final pos = snap.data ?? Duration.zero;
                  final dur = player.duration ?? song.duration;
                  final v = dur.inMilliseconds <= 0
                      ? 0.0
                      : (pos.inMilliseconds / dur.inMilliseconds).clamp(
                          0.0,
                          1.0,
                        );
                  return LinearProgressIndicator(
                    value: v,
                    minHeight: 3,
                    backgroundColor: scheme.onPrimaryContainer.withValues(
                      alpha: 0.1,
                    ),
                    color: scheme.primary,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

void openNowPlaying(BuildContext context) {
  Navigator.of(context).push(
    PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 380),
      reverseTransitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (_, _, _) => const NowPlayingScreen(),
      transitionsBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    ),
  );
}
