import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../now_playing_screen.dart';
import 'cover_art.dart';
import 'video_backdrop.dart';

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
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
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
              _ScrubBar(song: song),
            ],
          ),
        ),
      ),
    );
  }
}

/// Thin progress line that you can also grab and drag to seek, like a video.
class _ScrubBar extends StatefulWidget {
  const _ScrubBar({required this.song});
  final Song song;

  @override
  State<_ScrubBar> createState() => _ScrubBarState();
}

class _ScrubBarState extends State<_ScrubBar> {
  double? _dragFraction;

  Duration get _total {
    final d = player.duration ?? widget.song.duration;
    return d.inMilliseconds <= 0 ? const Duration(seconds: 1) : d;
  }

  void _update(Offset local, double width) {
    setState(() => _dragFraction = (local.dx / width).clamp(0.0, 1.0));
  }

  void _commit() {
    final f = _dragFraction;
    if (f == null) return;
    player.seek(_total * f);
    setState(() => _dragFraction = null);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, c) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) => _update(d.localPosition, c.maxWidth),
        onHorizontalDragUpdate: (d) => _update(d.localPosition, c.maxWidth),
        onHorizontalDragEnd: (_) => _commit(),
        onHorizontalDragCancel: () => setState(() => _dragFraction = null),
        onTapDown: (d) => _update(d.localPosition, c.maxWidth),
        onTapUp: (_) => _commit(),
        child: StreamBuilder<Duration>(
          stream: player.positionTicker,
          initialData: player.position,
          builder: (context, snap) {
            final pos = snap.data ?? Duration.zero;
            final v =
                _dragFraction ??
                (pos.inMilliseconds / _total.inMilliseconds).clamp(0.0, 1.0);
            final dragging = _dragFraction != null;
            return SizedBox(
              height: 14,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  height: dragging ? 6 : 3,
                  child: Stack(
                    children: [
                      Container(
                        color: scheme.onPrimaryContainer.withValues(
                          alpha: 0.12,
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: v,
                        child: Container(color: scheme.primary),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

void openNowPlaying(BuildContext context) {
  Navigator.of(context).push(
    PageRouteBuilder(
      settings: fullScreenRoute,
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
