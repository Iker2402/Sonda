import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../app_state.dart';
import '../models/song.dart';
import '../services/compact_window.dart';
import '../utils/lrc.dart';
import 'widgets/cover_art.dart';

/// Shows the mini player or the floating lyrics instead of the app while
/// the window is small. The app stays alive underneath, as it was.
class CompactGate extends StatelessWidget {
  const CompactGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cw = compactWindow;
    if (cw == null) return child;
    return ListenableBuilder(
      listenable: cw,
      builder: (context, _) {
        final mode = cw.mode;
        return Stack(
          children: [
            // Always here, so nothing of the app is lost meanwhile.
            Positioned.fill(
              child: Visibility(
                visible: mode == null,
                maintainState: true,
                child: child,
              ),
            ),
            if (mode == CompactMode.mini)
              const Positioned.fill(child: _MiniWindow()),
            if (mode == CompactMode.lyrics)
              const Positioned.fill(child: _LyricsWindow()),
          ],
        );
      },
    );
  }
}

/// Drag anywhere to move the small window (it has no title bar).
class _Drag extends StatelessWidget {
  const _Drag({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      child: child,
    );
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton({
    required this.icon,
    required this.onPressed,
    this.color,
    this.size = 18,
  });
  final IconData icon;
  final VoidCallback onPressed;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: size),
      color: color,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: size + 14, height: size + 14),
      onPressed: onPressed,
    );
  }
}

// ---- Mini player ------------------------------------------------------

class _MiniWindow extends StatelessWidget {
  const _MiniWindow();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      child: _Drag(
        child: ValueListenableBuilder<Song?>(
          valueListenable: player.currentSong,
          builder: (context, song, _) {
            final dim = scheme.onSurfaceVariant;
            return Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 6, 8),
              child: Row(
                children: [
                  if (song != null)
                    CoverArt(song: song, size: 112, radius: 12)
                  else
                    Container(
                      width: 112,
                      height: 112,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.music_note_rounded,
                        size: 44,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  song?.title ?? 'Nada sonando',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ),
                            _SmallButton(
                              icon: Icons.lyrics_outlined,
                              color: dim,
                              onPressed: () =>
                                  compactWindow?.enter(CompactMode.lyrics),
                            ),
                            _SmallButton(
                              icon: Icons.open_in_full_rounded,
                              color: dim,
                              onPressed: () => compactWindow?.exit(),
                            ),
                          ],
                        ),
                        Text(
                          song?.artist ?? 'Sonda',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: dim),
                        ),
                        const Spacer(),
                        const _Controls(),
                        const SizedBox(height: 6),
                        const Padding(
                          padding: EdgeInsets.only(right: 6),
                          child: _Progress(height: 3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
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
      builder: (context, snap) {
        final playing = snap.data?.playing ?? false;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _SmallButton(
              icon: Icons.skip_previous_rounded,
              size: 26,
              onPressed: player.skipToPrevious,
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              icon: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 28,
              ),
              style: IconButton.styleFrom(
                backgroundColor: scheme.primary,
                foregroundColor: scheme.onPrimary,
                minimumSize: const Size(44, 44),
                padding: EdgeInsets.zero,
              ),
              onPressed: player.togglePlay,
            ),
            const SizedBox(width: 6),
            _SmallButton(
              icon: Icons.skip_next_rounded,
              size: 26,
              onPressed: player.skipToNext,
            ),
          ],
        );
      },
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.height, this.color, this.track});
  final double height;
  final Color? color;
  final Color? track;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<Duration>(
      stream: player.positionTicker,
      initialData: player.position,
      builder: (context, snap) {
        final total =
            player.duration ??
            player.currentSong.value?.duration ??
            Duration.zero;
        final pos = snap.data ?? Duration.zero;
        final v = total.inMilliseconds <= 0
            ? 0.0
            : (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(height),
          child: LinearProgressIndicator(
            value: v,
            minHeight: height,
            color: color ?? scheme.primary,
            backgroundColor: track ?? scheme.onSurface.withValues(alpha: 0.12),
          ),
        );
      },
    );
  }
}

// ---- Floating lyrics --------------------------------------------------

class _LyricsWindow extends StatefulWidget {
  const _LyricsWindow();

  @override
  State<_LyricsWindow> createState() => _LyricsWindowState();
}

class _LyricsWindowState extends State<_LyricsWindow> {
  Song? _song;
  Lyrics? _lyrics;
  int _index = -1;
  bool _hover = false;
  StreamSubscription<Duration>? _posSub;

  @override
  void initState() {
    super.initState();
    player.currentSong.addListener(_onSong);
    _posSub = player.positionTicker.listen(_onPosition);
    _song = player.currentSong.value;
    unawaited(_read(_song));
  }

  @override
  void dispose() {
    player.currentSong.removeListener(_onSong);
    _posSub?.cancel();
    super.dispose();
  }

  void _onSong() {
    final song = player.currentSong.value;
    if (song == _song) return;
    setState(() {
      _song = song;
      _lyrics = null;
      _index = -1;
    });
    unawaited(_read(song));
  }

  Future<void> _read(Song? song) async {
    if (song == null) return;
    final text = await library.readLyrics(song);
    if (!mounted || _song != song) return;
    final l = text == null ? null : Lyrics.parse(text);
    setState(() => _lyrics = (l == null || l.isEmpty) ? null : l);
    _onPosition(player.position);
  }

  void _onPosition(Duration pos) {
    final l = _lyrics;
    if (l == null || !l.synced || !mounted) return;
    // Same small lead as the lyrics screen.
    final i = l.indexAt(pos + const Duration(milliseconds: 250));
    if (i != _index) setState(() => _index = i);
  }

  /// The line now and the next one.
  (String, String) _lines() {
    final song = _song;
    if (song == null) return ('Sonda', 'Nada sonando');
    final l = _lyrics;
    if (l == null) return (song.title, '${song.artist} · sin letra');
    if (!l.synced) {
      return (song.title, '${song.artist} · la letra no lleva tiempos');
    }
    String line(int i) {
      if (i < 0 || i >= l.lines.length) return '';
      final t = l.lines[i].text.trim();
      return t.isEmpty ? '♪' : t;
    }

    if (_index < 0) return ('♪  ${song.title}', line(0));
    return (line(_index), line(_index + 1));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = HSLColor.fromColor(scheme.primary)
        .withLightness(0.74)
        .toColor();
    const background = Color(0xFF111015);
    final (now, next) = _lines();
    return Material(
      color: background,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: _Drag(
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(56, 12, 56, 14),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        transitionBuilder: (c, a) => FadeTransition(
                          opacity: a,
                          child: SlideTransition(
                            position: Tween(
                              begin: const Offset(0, 0.25),
                              end: Offset.zero,
                            ).animate(a),
                            child: c,
                          ),
                        ),
                        child: Text(
                          now,
                          key: ValueKey('$_index|$now'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: accent,
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            height: 1.2,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        next,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0x99FFFFFF),
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _Progress(
                  height: 2,
                  color: accent,
                  track: const Color(0x22FFFFFF),
                ),
              ),
              Positioned(
                top: 4,
                right: 4,
                child: AnimatedOpacity(
                  opacity: _hover ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Row(
                    children: [
                      _SmallButton(
                        icon: Icons.picture_in_picture_alt_rounded,
                        color: Colors.white70,
                        onPressed: () => compactWindow?.enter(CompactMode.mini),
                      ),
                      _SmallButton(
                        icon: Icons.open_in_full_rounded,
                        color: Colors.white70,
                        onPressed: () => compactWindow?.exit(),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                top: 0,
                bottom: 0,
                left: 8,
                child: Center(
                  child: AnimatedOpacity(
                    opacity: _hover ? 1 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: StreamBuilder<PlaybackState>(
                      stream: player.playbackState,
                      builder: (context, snap) => _SmallButton(
                        icon: (snap.data?.playing ?? false)
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white70,
                        size: 24,
                        onPressed: player.togglePlay,
                      ),
                    ),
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
