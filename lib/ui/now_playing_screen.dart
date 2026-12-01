import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/compact_window.dart';
import 'lyrics_view.dart';
import 'player_sheets.dart';
import 'song_editor.dart';
import 'video_screen.dart';
import 'theme.dart';
import 'widgets/cover_art.dart';
import 'widgets/living_cover.dart';
import 'widgets/music_aura.dart';
import 'widgets/spectrum_bars.dart';

class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  bool _showLyrics = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player.currentSong, settings, library]),
      builder: (context, _) {
        final song = player.currentSong.value;
        if (song == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && Navigator.canPop(context)) Navigator.pop(context);
          });
          return const Scaffold();
        }
        final brightness = Theme.of(context).brightness;
        final scheme = schemeFor(
          seed: Color(song.themeColor),
          style: song.style ?? settings.defaultStyle,
          brightness: brightness,
        );
        return AnimatedTheme(
          duration: const Duration(milliseconds: 600),
          data: buildTheme(scheme),
          child: Builder(builder: (context) => _buildScaffold(context, song)),
        );
      },
    );
  }

  Widget _buildScaffold(BuildContext context, Song song) {
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 900 && size.width > size.height * 1.2;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: GestureDetector(
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 400) Navigator.maybePop(context);
        },
        child: Stack(
          children: [
            Positioned.fill(child: MusicAura(song: song)),
            // Real spectrum of the song, subtle, behind everything.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: size.height * 0.42,
              child: IgnorePointer(
                child: SpectrumBars(
                  color: scheme.primary,
                  alpha: 0.16,
                  mirror: true,
                  gap: 0.45,
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  _TopBar(song: song),
                  Expanded(
                    child: wide
                        ? Row(
                            children: [
                              Expanded(
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 32,
                                        ),
                                        child: _coverOrLyrics(
                                          song,
                                          forceCover: true,
                                        ),
                                      ),
                                    ),
                                    _controlsBlock(song, wide: true),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    8,
                                    0,
                                    32,
                                    24,
                                  ),
                                  child: LyricsView(song: song),
                                ),
                              ),
                            ],
                          )
                        : Column(
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                  ),
                                  child: _coverOrLyrics(song),
                                ),
                              ),
                              _controlsBlock(song, wide: false),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controlsBlock(Song song, {required bool wide}) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
        child: Column(
          children: [
            _TitleRow(song: song),
            const SizedBox(height: 12),
            _SeekBar(song: song),
            const SizedBox(height: 4),
            const _Controls(),
            const SizedBox(height: 8),
            _BottomActions(
              song: song,
              lyricsOn: _showLyrics,
              showLyricsButton: !wide,
              onLyrics: () => setState(() => _showLyrics = !_showLyrics),
            ),
          ],
        ),
      ),
    );
  }

  Widget _coverOrLyrics(Song song, {bool forceCover = false}) {
    final showLyrics = _showLyrics && !forceCover;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: showLyrics
          ? LyricsView(key: const ValueKey('lyrics'), song: song)
          : LayoutBuilder(
              key: const ValueKey('cover'),
              builder: (context, c) {
                final side = min(c.maxWidth, c.maxHeight).clamp(120.0, 520.0);
                return Center(
                  child: GestureDetector(
                    onHorizontalDragEnd: (d) {
                      final v = d.primaryVelocity ?? 0;
                      if (v < -300) player.skipToNext();
                      if (v > 300) player.skipToPrevious();
                    },
                    onDoubleTap: () => library.toggleFavorite(song),
                    child: StreamBuilder<PlaybackState>(
                      stream: player.playbackState,
                      builder: (context, snap) {
                        final playing = snap.data?.playing ?? false;
                        return AnimatedScale(
                          scale: playing ? 1 : 0.88,
                          duration: const Duration(milliseconds: 400),
                          curve: Curves.easeOutBack,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 350),
                            child: DecoratedBox(
                              key: ValueKey('${song.id}-${song.coverFile}'),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(28),
                                boxShadow: [
                                  BoxShadow(
                                    color: Theme.of(context).colorScheme.primary
                                        .withValues(alpha: 0.35),
                                    blurRadius: 40,
                                    spreadRadius: 2,
                                    offset: const Offset(0, 16),
                                  ),
                                ],
                              ),
                              child: settings.livingCovers
                                  ? LivingCover(
                                      song: song,
                                      size: side,
                                      radius: 28,
                                    )
                                  : CoverArt(
                                      song: song,
                                      size: side,
                                      radius: 28,
                                    ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Cerrar',
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 32),
            onPressed: () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Column(
              children: [
                Text(
                  'REPRODUCIENDO',
                  style: Theme.of(context).textTheme.labelSmall
                      ?.copyWith(letterSpacing: 1.6),
                ),
                if (song.album.isNotEmpty)
                  Text(
                    song.album,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
              ],
            ),
          ),
          if (compactWindow != null) ...[
            IconButton(
              tooltip: 'Letra flotante',
              icon: const Icon(Icons.subtitles_outlined),
              onPressed: () => compactWindow!.enter(CompactMode.lyrics),
            ),
            IconButton(
              tooltip: 'Miniventana',
              icon: const Icon(Icons.picture_in_picture_alt_rounded),
              onPressed: () => compactWindow!.enter(CompactMode.mini),
            ),
          ],
          IconButton(
            tooltip: 'Editar canción',
            icon: const Icon(Icons.palette_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => SongEditor(song: song)),
            ),
          ),
        ],
      ),
    );
  }
}

class _TitleRow extends StatelessWidget {
  const _TitleRow({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: Text(
                  song.title,
                  key: ValueKey(song.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                song.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: song.favorite ? 'Quitar de favoritas' : 'Añadir a favoritas',
          iconSize: 28,
          icon: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
            child: Icon(
              song.favorite
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              key: ValueKey(song.favorite),
              color: song.favorite ? theme.colorScheme.primary : null,
            ),
          ),
          onPressed: () => library.toggleFavorite(song),
        ),
      ],
    );
  }
}

class _SeekBar extends StatefulWidget {
  const _SeekBar({required this.song});
  final Song song;

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium;
    return StreamBuilder<Duration>(
      stream: player.positionTicker,
      initialData: player.position,
      builder: (context, snap) {
        final dur = player.duration ?? widget.song.duration;
        final total = max(1, dur.inMilliseconds).toDouble();
        final pos = (snap.data ?? Duration.zero).inMilliseconds
            .toDouble()
            .clamp(0.0, total);
        final value = _drag ?? pos;
        return Column(
          children: [
            SizedBox(
              height: 28,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: _drag != null ? 8 : 4,
                  thumbShape: RoundSliderThumbShape(
                    enabledThumbRadius: _drag != null ? 10 : 7,
                  ),
                  showValueIndicator: ShowValueIndicator.onDrag,
                  valueIndicatorTextStyle: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: Slider(
                  value: value.clamp(0.0, total),
                  max: total,
                  label: formatDuration(Duration(milliseconds: value.round())),
                  onChangeStart: (v) => setState(() => _drag = v),
                  onChanged: (v) => setState(() => _drag = v),
                  onChangeEnd: (v) {
                    player.seek(Duration(milliseconds: v.round()));
                    setState(() => _drag = null);
                  },
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  formatDuration(Duration(milliseconds: value.round())),
                  style: style,
                ),
                const Spacer(),
                Text(
                  '-${formatDuration(Duration(milliseconds: (total - value).round()))}',
                  style: style,
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<PlaybackState>(
      stream: player.playbackState,
      builder: (context, snap) {
        final s = snap.data;
        final playing = s?.playing ?? false;
        final shuffle = s?.shuffleMode == AudioServiceShuffleMode.all;
        final repeat = s?.repeatMode ?? AudioServiceRepeatMode.none;
        final loading =
            s?.processingState == AudioProcessingState.loading ||
            s?.processingState == AudioProcessingState.buffering;
        final row = Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: shuffle ? 'Mezclar otra vez' : 'Mezclar',
              icon: Icon(
                Icons.shuffle_rounded,
                color: shuffle ? scheme.primary : scheme.onSurfaceVariant,
              ),
              onPressed: player.mixQueue,
            ),
            IconButton(
              tooltip: 'Anterior',
              iconSize: 40,
              icon: const Icon(Icons.skip_previous_rounded),
              onPressed: player.skipToPrevious,
            ),
            SizedBox(
              width: 78,
              height: 78,
              child: Material(
                color: scheme.primary,
                shape: const CircleBorder(),
                elevation: 6,
                shadowColor: scheme.primary.withValues(alpha: 0.6),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: player.togglePlay,
                  child: Center(
                    child: loading && !playing
                        ? SizedBox(
                            width: 30,
                            height: 30,
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              color: scheme.onPrimary,
                            ),
                          )
                        : AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            transitionBuilder: (c, a) =>
                                ScaleTransition(scale: a, child: c),
                            child: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              key: ValueKey(playing),
                              size: 44,
                              color: scheme.onPrimary,
                            ),
                          ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Siguiente',
              iconSize: 40,
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: player.skipToNext,
            ),
            IconButton(
              tooltip: switch (repeat) {
                AudioServiceRepeatMode.one => 'Repetir una',
                AudioServiceRepeatMode.none => 'Sin repetir',
                _ => 'Repetir todo',
              },
              icon: Icon(
                repeat == AudioServiceRepeatMode.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                color: repeat == AudioServiceRepeatMode.none
                    ? scheme.onSurfaceVariant
                    : scheme.primary,
              ),
              onPressed: player.cycleRepeat,
            ),
          ],
        );
        // A narrow phone (or a bigger display size) gets the same buttons
        // a little smaller instead of cut off.
        return LayoutBuilder(
          builder: (context, c) {
            const need = 300.0;
            if (c.maxWidth >= need) return row;
            return FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(width: need, child: row),
            );
          },
        );
      },
    );
  }
}

class _BottomActions extends StatelessWidget {
  const _BottomActions({
    required this.song,
    required this.lyricsOn,
    required this.onLyrics,
    required this.showLyricsButton,
  });
  final Song song;
  final bool lyricsOn;
  final bool showLyricsButton;
  final VoidCallback onLyrics;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final buttons = <Widget>[
      if (showLyricsButton)
        IconButton(
          tooltip: 'Letra',
          icon: Icon(
            Icons.lyrics_outlined,
            color: lyricsOn ? scheme.primary : null,
          ),
          isSelected: lyricsOn,
          onPressed: onLyrics,
        ),
      ValueListenableBuilder(
        valueListenable: player.sleepTick,
        builder: (context, _, _) {
          final active = player.sleepAt != null || player.sleepAtEndOfSong;
          return IconButton(
            tooltip: 'Temporizador',
            icon: Icon(
              Icons.bedtime_outlined,
              color: active ? scheme.primary : null,
            ),
            onPressed: () => showSleepTimerSheet(context),
          );
        },
      ),
      IconButton(
        tooltip: 'Sonido: volumen y ecualizador',
        icon: const Icon(Icons.volume_up_rounded),
        onPressed: () => showSoundSheet(context),
      ),
      if (song.isVideo)
        IconButton(
          tooltip: 'Ver vídeo',
          icon: const Icon(Icons.movie_outlined),
          onPressed: () => openVideo(context, song),
        ),
      IconButton(
        tooltip: 'Fundido y velocidad',
        icon: const Icon(Icons.tune_rounded),
        onPressed: () => showMixSheet(context),
      ),
      IconButton(
        tooltip: 'Cola',
        icon: const Icon(Icons.queue_music_rounded),
        onPressed: () => showQueueSheet(context),
      ),
    ];
    final row = Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: buttons,
    );
    // A narrow phone with a video song (one button more) gets them a
    // little smaller instead of cut off.
    return LayoutBuilder(
      builder: (context, c) {
        final need = buttons.length * 48.0;
        if (c.maxWidth >= need) return row;
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(width: need, child: row),
        );
      },
    );
  }
}
