import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../app_state.dart';
import '../../models/song.dart';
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

/// The video that is playing, behind the whole main screen: cropped to fill
/// (no black bars on a phone held upright), blurred and tinted with the
/// app's background colour so everything on top stays readable.
///
/// Only decodes while it can be seen: not in Ajustes, not under another
/// page, not with the app in the background, and not with "Fondo animado"
/// switched off.
class VideoBackdrop extends StatefulWidget {
  const VideoBackdrop({super.key, required this.active});

  /// False on screens that should stay plain (Ajustes).
  final bool active;

  @override
  State<VideoBackdrop> createState() => _VideoBackdropState();
}

class _VideoBackdropState extends State<VideoBackdrop>
    with WidgetsBindingObserver {
  // Android can start the app in the background (e.g. after a restart, to
  // offer "resume music"): no video until someone actually sees the app.
  bool _foreground =
      !Platform.isAndroid || _isVisible(WidgetsBinding.instance.lifecycleState);

  static bool _isVisible(AppLifecycleState? s) =>
      s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // "inactive" is a PC window without focus: it is still on screen.
    final fg = _isVisible(state);
    if (fg != _foreground) setState(() => _foreground = fg);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        settings,
        coverWatcher,
        player.currentSong,
      ]),
      builder: (context, _) {
        final current = player.currentSong.value;
        final video = current != null && current.isVideo ? current : null;
        final show =
            video != null &&
            widget.active &&
            _foreground &&
            !coverWatcher.covered &&
            settings.animatedBackground;
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 600),
          child: show
              ? _Picture(key: ValueKey(video.id), song: video)
              : const SizedBox.expand(key: ValueKey('sin-video')),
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
    return IgnorePointer(
      // The blur spreads past the edges; the clip keeps it (untinted) from
      // showing as a dark strip around the page.
      child: ClipRect(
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
      ),
    );
  }
}
