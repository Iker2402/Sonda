import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../utils/lrc.dart';
import 'lyrics_editor.dart';
import 'theme.dart';
import 'widgets/cover_art.dart';
import 'widgets/spectrum_bars.dart';
import 'widgets/video_backdrop.dart';

/// Full-screen lyrics: one big line at a time, the next ones waiting below.
/// The screen stays on while it is open.
Future<void> openKaraoke(BuildContext context) => Navigator.of(context).push(
  PageRouteBuilder(
    settings: fullScreenRoute,
    fullscreenDialog: true,
    transitionDuration: const Duration(milliseconds: 350),
    pageBuilder: (_, a, _) =>
        FadeTransition(opacity: a, child: const KaraokeScreen()),
  ),
);

class KaraokeScreen extends StatefulWidget {
  const KaraokeScreen({super.key});

  @override
  State<KaraokeScreen> createState() => _KaraokeScreenState();
}

class _KaraokeScreenState extends State<KaraokeScreen> {
  Lyrics? _lyrics;
  String? _loadedFor;
  bool _loading = true;
  int _current = -1;
  Duration _pos = Duration.zero;
  StreamSubscription<Duration>? _posSub;

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable().catchError((_) {});
    player.currentSong.addListener(_songChanged);
    _posSub = player.positionTicker.listen(_onPosition);
    _songChanged();
  }

  @override
  void dispose() {
    WakelockPlus.disable().catchError((_) {});
    player.currentSong.removeListener(_songChanged);
    _posSub?.cancel();
    super.dispose();
  }

  void _songChanged() {
    final song = player.currentSong.value;
    if (song == null) {
      if (mounted && Navigator.canPop(context)) Navigator.pop(context);
      return;
    }
    final key = '${song.id}|${song.lyricsFile}';
    if (key == _loadedFor) return;
    _loadedFor = key;
    _load(song, key);
  }

  Future<void> _load(Song song, String key) async {
    setState(() {
      _loading = true;
      _current = -1;
    });
    final text = await library.readLyrics(song);
    if (!mounted || _loadedFor != key) return;
    final lyrics = text == null ? null : Lyrics.parse(text);
    setState(() {
      _lyrics = (lyrics == null || lyrics.isEmpty) ? null : lyrics;
      _loading = false;
    });
    _onPosition(_pos);
  }

  void _onPosition(Duration pos) {
    _pos = pos;
    final l = _lyrics;
    if (l == null || !l.synced || !mounted) return;
    final idx = l.indexAt(pos + const Duration(milliseconds: 250));
    if (idx != _current) setState(() => _current = idx);
    // The progress bar under the line re-renders on its own.
    _barTick.value++;
  }

  final ValueNotifier<int> _barTick = ValueNotifier(0);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([player.currentSong, settings, library]),
      builder: (context, _) {
        final song = player.currentSong.value;
        if (song == null) return const Scaffold();
        final scheme = schemeFor(
          seed: Color(song.themeColor),
          style: song.style ?? settings.defaultStyle,
          brightness: Brightness.dark,
        );
        return AnimatedTheme(
          duration: const Duration(milliseconds: 600),
          data: buildTheme(scheme),
          child: Builder(builder: (context) => _scaffold(context, song)),
        );
      },
    );
  }

  Widget _scaffold(BuildContext context, Song song) {
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    return Scaffold(
      backgroundColor: scheme.surface,
      body: GestureDetector(
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 400) Navigator.maybePop(context);
        },
        child: Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.alphaBlend(
                        scheme.primary.withValues(alpha: 0.22),
                        scheme.surface,
                      ),
                      scheme.surface,
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: size.height * 0.5,
              child: IgnorePointer(
                child: SpectrumBars(
                  color: scheme.primary,
                  alpha: 0.2,
                  gap: 0.5,
                  bandCount: 32,
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  _TopBar(song: song),
                  Expanded(child: _body(context)),
                  const _Controls(),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final l = _lyrics;
    if (l == null) return _NoLyrics(song: player.currentSong.value!);
    if (!l.synced) return _PlainLyrics(lyrics: l);
    return _SyncedLines(
      lyrics: l,
      current: _current,
      tick: _barTick,
      position: () => _pos,
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Cerrar',
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
            onPressed: () => Navigator.maybePop(context),
          ),
          const SizedBox(width: 4),
          CoverArt(song: song, size: 40, radius: 8),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.mic_rounded, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            'Karaoke',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
    );
  }
}

class _SyncedLines extends StatelessWidget {
  const _SyncedLines({
    required this.lyrics,
    required this.current,
    required this.tick,
    required this.position,
  });
  final Lyrics lyrics;
  final int current;
  final ValueNotifier<int> tick;
  final Duration Function() position;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lines = lyrics.lines;
    final width = MediaQuery.sizeOf(context).width;
    final big = width >= 700 ? 44.0 : 32.0;
    final small = width >= 700 ? 26.0 : 20.0;

    Widget line(int i, double size, double alpha, {bool bold = false}) {
      if (i < 0 || i >= lines.length) return SizedBox(height: size * 1.4);
      final text = lines[i].text.isEmpty ? '♪' : lines[i].text;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => player.seek(lines[i].time),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 24),
          child: Text(
            text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: size,
              height: 1.2,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              color: scheme.onSurface.withValues(alpha: alpha),
              shadows: bold
                  ? [
                      Shadow(
                        color: scheme.primary.withValues(alpha: 0.5),
                        blurRadius: 24,
                      ),
                    ]
                  : null,
            ),
          ),
        ),
      );
    }

    final waiting = current < 0;
    return Center(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 320),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.12),
              end: Offset.zero,
            ).animate(a),
            child: child,
          ),
        ),
        child: Column(
          key: ValueKey(current),
          mainAxisSize: MainAxisSize.min,
          children: [
            line(current - 1, small, 0.35),
            const SizedBox(height: 8),
            if (waiting)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Icon(
                  Icons.more_horiz_rounded,
                  size: big,
                  color: scheme.onSurface.withValues(alpha: 0.6),
                ),
              )
            else
              line(current, big, 1, bold: true),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: _LineProgress(
                lyrics: lyrics,
                current: current,
                tick: tick,
                position: position,
              ),
            ),
            const SizedBox(height: 8),
            line(current + 1, small, 0.55),
            line(current + 2, small, 0.3),
          ],
        ),
      ),
    );
  }
}

/// Thin bar that fills while the current line is sung.
class _LineProgress extends StatelessWidget {
  const _LineProgress({
    required this.lyrics,
    required this.current,
    required this.tick,
    required this.position,
  });
  final Lyrics lyrics;
  final int current;
  final ValueNotifier<int> tick;
  final Duration Function() position;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder(
      valueListenable: tick,
      builder: (context, _, _) {
        double f = 0;
        if (current >= 0) {
          final start = lyrics.lines[current].time;
          final end = current + 1 < lyrics.lines.length
              ? lyrics.lines[current + 1].time
              : start + const Duration(seconds: 5);
          final span = (end - start).inMilliseconds;
          if (span > 0) {
            f = ((position() - start).inMilliseconds / span).clamp(0.0, 1.0);
          }
        }
        return SizedBox(
          height: 3,
          width: double.infinity,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: ColoredBox(
              color: scheme.onSurface.withValues(alpha: 0.12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: AnimatedFractionallySizedBox(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.linear,
                  widthFactor: f,
                  heightFactor: 1,
                  child: ColoredBox(color: scheme.primary),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PlainLyrics extends StatelessWidget {
  const _PlainLyrics({required this.lyrics});
  final Lyrics lyrics;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
          child: Text(
            'Esta letra no está sincronizada: se muestra entera. Sincronízala desde «Editar letra» para que avance sola.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 48),
            child: Text(
              lyrics.lines.map((l) => l.text).join('\n'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 24,
                height: 1.45,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _NoLyrics extends StatelessWidget {
  const _NoLyrics({required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              'Esta canción no tiene letra',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => LyricsEditor(song: song)),
              ),
              icon: const Icon(Icons.edit_rounded),
              label: const Text('Añadir letra'),
            ),
          ],
        ),
      ),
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
      initialData: player.playbackState.value,
      builder: (context, snap) {
        final playing = snap.data?.playing ?? false;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              iconSize: 36,
              icon: const Icon(Icons.skip_previous_rounded),
              onPressed: player.skipToPrevious,
            ),
            const SizedBox(width: 16),
            FilledButton(
              style: FilledButton.styleFrom(
                shape: const CircleBorder(),
                padding: const EdgeInsets.all(14),
                backgroundColor: scheme.primary,
              ),
              onPressed: playing ? player.pause : player.play,
              child: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 36,
                color: scheme.onPrimary,
              ),
            ),
            const SizedBox(width: 16),
            IconButton(
              iconSize: 36,
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: player.skipToNext,
            ),
          ],
        );
      },
    );
  }
}
