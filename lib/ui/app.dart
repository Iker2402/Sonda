import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models/song.dart';
import 'compact_view.dart';
import 'home_screen.dart';
import 'splash_screen.dart';
import 'theme.dart';
import 'widgets/fusion_notice.dart';
import 'widgets/video_backdrop.dart';

/// The app's Navigator, for what lives above it (the fusion notice).
final appNavigator = GlobalKey<NavigatorState>();

/// For notices that come from no screen (an automatic Wi-Fi sync).
final appMessenger = GlobalKey<ScaffoldMessengerState>();

class MusicApp extends StatelessWidget {
  const MusicApp({super.key, this.showSplash = false});
  final bool showSplash;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([settings, player.currentSong, library]),
      builder: (context, _) {
        final song = player.currentSong.value;
        final dynamic = settings.dynamicTheme && song != null;
        final seed = dynamic ? Color(song.themeColor) : fallbackSeed;
        final style = dynamic
            ? (song.style ?? settings.defaultStyle)
            : SongStyle.vibrante;
        return MaterialApp(
          title: 'Sonda',
          navigatorKey: appNavigator,
          scaffoldMessengerKey: appMessenger,
          navigatorObservers: [coverWatcher],
          debugShowCheckedModeBanner: false,
          themeMode: settings.themeMode,
          themeAnimationDuration: const Duration(milliseconds: 600),
          themeAnimationCurve: Curves.easeOutCubic,
          theme: buildTheme(
            schemeFor(seed: seed, style: style, brightness: Brightness.light),
          ),
          darkTheme: buildTheme(
            schemeFor(seed: seed, style: style, brightness: Brightness.dark),
          ),
          builder: (context, child) => CompactGate(
            child: AppBackdrop(
              child: FusionNotice(
                navigatorKey: appNavigator,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ),
          home: showSplash
              ? const SplashGate(child: HomeScreen())
              : const HomeScreen(),
        );
      },
    );
  }
}
