import 'dart:io';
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

  /// Only the screens that paint their own full background (reproductor,
  /// karaoke, vídeo) hide the backdrop; every other page is transparent
  /// and shows it.
  bool _counts(Route<dynamic> r) =>
      r is PageRoute && r.opaque && r.settings.name == fullScreenRoute.name;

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

/// Settings for the routes of screens with their own full background, so
/// the shared backdrop below stops (and stops decoding) while they show.
const fullScreenRoute = RouteSettings(name: 'pantalla-completa');

/// The whole app's background, below the navigator: plain colour, then the
/// playing video or the colour lights. Pages are transparent and show it,
/// so there is one video for all of them and it never restarts when a page
/// opens or closes.
class AppBackdrop extends StatelessWidget {
  const AppBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Positioned.fill(child: ColoredBox(color: scheme.surface)),
        const Positioned.fill(child: VideoBackdrop(active: true)),
        child,
      ],
    );
  }
}

/// Behind the whole main screen, what is playing:
///  - a video: the video itself, cropped to fill (no black bars on a phone
///    held upright), blurred and tinted with the app's background colour so
///    everything on top stays readable;
///  - any other song: colour lights that follow the music ([MusicAura]).
///
/// Nothing moves while it cannot be seen: not under a full-screen page, not with the app in the background or minimised. With "Fondos
/// animados" switched off the colours stay still and the video is not
/// decoded; light mode leaves the plain background.
class VideoBackdrop extends StatelessWidget {
  const VideoBackdrop({super.key, required this.active});

  /// False to keep the plain background.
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

  /// How much smaller the background video is drawn without «alta
  /// resolución».
  static const _lowResFactor = 3.0;

  @override
  Widget build(BuildContext context) {
    final tint = Theme.of(context).colorScheme.surface;
    final highRes = settings.backdropHighRes;
    // Ajustes > Vídeo de fondo en alta resolución. Off, on PC the video and
    // its blur are drawn at a third of the window's size and then
    // stretched: under the blur it looks the same, for about a ninth of the
    // work. The phone (1.22.2) draws it as in 1.18, the way known to work
    // on real phones: its chip already scales the video for free.
    final small = !highRes && !Platform.isAndroid && !Platform.isIOS;
    final k = small ? _lowResFactor : 1.0;
    final blur = settings.backdropBlur / k;
    // Ajustes > Difuminado del vídeo de fondo (0 = nítido). The filter
    // stays in the tree (only disabled) so the video is not reloaded when
    // the slider passes through 0.
    final filtered = ImageFiltered(
      enabled: blur > 0,
      imageFilter: ui.ImageFilter.blur(
        sigmaX: blur > 0 ? blur : 0.01,
        sigmaY: blur > 0 ? blur : 0.01,
        tileMode: TileMode.clamp,
      ),
      child: NowPlayingVideo(song: song, decorative: true, lowRes: small),
    );
    // (1.22.1) The small picture is its own variable: the builder below
    // runs later, and reading `picture` there gave it itself as its child,
    // an endless loop that left the background without its video.
    final Widget picture = !small
        ? filtered
        : LayoutBuilder(
            builder: (context, box) => Transform.scale(
              scale: k,
              alignment: Alignment.topLeft,
              // With a filter quality the small picture is drawn first and
              // then enlarged as an image (instead of drawing it large).
              filterQuality: FilterQuality.medium,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: box.maxWidth / k,
                  height: box.maxHeight / k,
                  child: filtered,
                ),
              ),
            ),
          );
    return IgnorePointer(
      // The blur spreads past the edges; the clip keeps it (untinted) from
      // showing as a dark strip around the page.
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            picture,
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
