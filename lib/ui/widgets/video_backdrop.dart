import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
import '../../services/power.dart';
import 'music_aura.dart';
import 'now_playing_video.dart';

/// Knows whether a full page (Now Playing, an editor...) covers the main
/// screen, so the background video can stop decoding while nobody sees it.
class CoverWatcher extends NavigatorObserver with ChangeNotifier {
  final List<Route<dynamic>> _covering = [];

  bool get covered => _covering.isNotEmpty;

  bool _counts(Route<dynamic> r) => r is PageRoute && r.opaque && !r.isFirst;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && _counts(route)) {
      _covering.add(route);
      notifyListeners();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _forget(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _forget(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _forget(oldRoute);
    if (newRoute != null && _counts(newRoute)) {
      _covering.add(newRoute);
      notifyListeners();
    }
  }

  void _forget(Route<dynamic> route) {
    if (_covering.remove(route)) notifyListeners();
  }
}

final coverWatcher = CoverWatcher();

/// Behind the whole main screen, what is playing:
///  - a video: the video itself, cropped to fill (no black bars on a phone
///    held upright), blurred and tinted with the app's background colour so
///    everything on top stays readable;
///  - any other song: colour lights that follow the music ([MusicAura]).
///
/// Nothing moves while it cannot be seen: not in Ajustes, not under another
/// page, not with the app in the background or minimised. With "Fondos
/// animados" switched off the colours stay still and the video is not
/// decoded; light mode leaves the plain background.
class VideoBackdrop extends StatelessWidget {
  const VideoBackdrop({super.key, required this.active});

  /// False on screens that should stay plain (Ajustes).
  final bool active;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        settings,
        coverWatcher,
        player.currentSong,
        Power.instance,
      ]),
      builder: (context, _) {
        final current = player.currentSong.value;
        final power = Power.instance;
        final seen = active && power.visible && !coverWatcher.covered;
        final video =
            current != null &&
            current.isVideo &&
            seen &&
            !power.lite &&
            settings.animatedBackground;
        final Widget child;
        // Light mode: the plain background (a picture behind the whole
        // window costs every frame on PCs without a graphics card).
        if (current == null || !seen || (power.lite && !video)) {
          child = const SizedBox.expand(key: ValueKey('nada'));
        } else if (video) {
          child = _Picture(key: ValueKey(current.id), song: current);
        } else {
          // One key for every song, so the colours flow from one song to
          // the next instead of starting again.
          child = MusicAura(
            key: const ValueKey('aura'),
            song: current,
            strength: 0.8,
          );
        }
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 600),
          child: child,
        );
      },
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({super.key, required this.song});
  final Song song;

  @override
  Widget build(BuildContext context) {
    final tint = Theme.of(context).colorScheme.surface;
    final blur = settings.backdropBlur;
    return IgnorePointer(
      // The blur spreads past the edges; the clip keeps it (untinted) from
      // showing as a dark strip around the page.
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Ajustes > Difuminado del vídeo de fondo (0 = nítido). The
            // filter stays in the tree (only disabled) so the video is not
            // reloaded when the slider passes through 0.
            ImageFiltered(
              enabled: blur > 0,
              imageFilter: ui.ImageFilter.blur(
                sigmaX: blur > 0 ? blur : 0.01,
                sigmaY: blur > 0 ? blur : 0.01,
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
      ),
    );
  }
}
