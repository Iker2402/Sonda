import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:media_kit/media_kit.dart' show NativePlayer;

import 'app_state.dart';
import 'services/fusion/fusion_jobs.dart';
import 'services/home_widget.dart';
import 'services/audio_handler.dart';
import 'services/backup_service.dart';
import 'services/compact_window.dart';
import 'services/crash_report.dart';
import 'services/desktop_integration.dart';
import 'services/discord_presence.dart';
import 'services/downloads_watcher.dart';
import 'services/sound_service.dart';
import 'services/library_service.dart';
import 'services/mpv_tuning.dart';
import 'services/online_tags.dart';
import 'services/output_profiles.dart';
import 'services/power.dart';
import 'services/settings_service.dart';
import 'services/sync_service.dart';
import 'services/separation_service.dart';
import 'services/whisper_service.dart';
import 'test_mode.dart';
import 'ui/app.dart';
import 'ui/widgets/entrance.dart';
import 'ui/widgets/sonda_logo.dart';
import 'ui/widgets/update_tiles.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isAndroid) {
    // just_audio has no native Windows backend; media_kit (libmpv) provides
    // one. Mac and iPhone use it too, so the equalizer, the analysis and
    // the Fusión work there the same way as on PC.
    JustAudioMediaKit.ensureInitialized(
      windows: true,
      linux: true,
      macOS: true,
      iOS: true,
    );
    JustAudioMediaKit.title = 'Sonda';
    // The next song (queued for a gapless change) is opened in advance.
    JustAudioMediaKit.prefetchPlaylist = true;
    // No pitch control: Sonda never uses it, and with it every speed
    // change (also the one when a player starts) set libmpv's filter to
    // scaletempo, which replaced Sonda's sound chain (equalizer, Realce,
    // 360°, the boost of quiet songs) and faded every song in for 12 ms.
    JustAudioMediaKit.pitch = false;
  }

  await DesktopIntegration.prepare();
  settings = SettingsService();
  await settings.load();
  if (CompactWindow.supported) compactWindow = CompactWindow(settings);
  await Power.instance.init(settings);
  library = LibraryService(settings);
  await library.load();
  sound = SoundService(settings);
  backup = BackupService(library);
  downloads = DownloadsWatcher(library, settings);
  sync = SyncService(library, backup, settings);
  whisper = WhisperService(library, settings);
  separation = SeparationService(library, settings);
  fusionJobs = FusionJobs(library, separation);
  // Desktop: every libmpv player gets the sound chain (equalizer, Realce,
  // 360°). Android: the chain inside the players gets its settings.
  JustAudioMediaKit.onPlayerCreated = (p) {
    unawaited(tuneMpv(p));
    sound.attachMpv(p);
    if (sondaTestMode) {
      final np = p.platform;
      if (np is NativePlayer) unawaited(np.setProperty('ao', 'null'));
    }
  };
  unawaited(sound.init());
  // Each output (speaker, headphones, Bluetooth, the car) keeps its sound.
  final outputSource = sondaTestMode ? null : OutputSource.forPlatform();
  if (outputSource != null) {
    outputs = OutputProfiles(settings, sound, outputSource);
    unawaited(outputs!.start());
  }

  player = await AudioService.init(
    builder: () => MusicHandler(library, settings, sound),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.iker.sonda.playback',
      androidNotificationChannelName: 'Reproducción',
      androidNotificationChannelDescription:
          'Controles de la música en reproducción',
      androidNotificationIcon: 'drawable/ic_stat_music',
      androidStopForegroundOnPause: true,
      preloadArtwork: true,
      // Android Auto: search (also by voice), and lists rather than icons.
      androidBrowsableRootExtras: {
        'android.media.browse.SEARCH_SUPPORTED': true,
        'android.media.browse.CONTENT_STYLE_BROWSABLE_HINT': 1,
        'android.media.browse.CONTENT_STYLE_PLAYABLE_HINT': 1,
      },
    ),
  );
  // Never keep the app from opening because the last song will not load.
  await player.restoreSession().timeout(
    const Duration(seconds: 4),
    onTimeout: () {},
  );
  // The logo letter is rendered once and shared by the rail and the icon
  // (not awaited: the logo simply shows its outline until it is ready).
  unawaited(SondaGlyph.ensure());
  // Analyse songs imported before this version (one at a time, in background).
  _whenVisible(const Duration(seconds: 8), library.scheduleAnalysis);
  _whenVisible(const Duration(seconds: 5), library.scheduleVideoCovers);
  // Album, year, genre and cover from MusicBrainz for the songs that lack
  // them (only with internet; on the phone, only on wifi).
  void onlineTags() => unawaited(OnlineTags.runByItself(library, settings));
  library.onSongsAdded = onlineTags;
  _whenVisible(const Duration(seconds: 20), onlineTags);
  // Wi-Fi sync by itself with the paired devices: always on the PC; on the
  // phone only while Sonda is on screen.
  if (!sondaTestMode) {
    sync.onAutoNews = (text) =>
        appMessenger.currentState?.showSnackBar(SnackBar(content: Text(text)));
    void autoSync() {
      final s = WidgetsBinding.instance.lifecycleState;
      unawaited(
        sync.setAutoWanted(
          !Platform.isAndroid ||
              s == AppLifecycleState.resumed ||
              s == AppLifecycleState.inactive,
        ),
      );
    }

    AppLifecycleListener(onStateChange: (_) => autoSync());
    _whenVisible(const Duration(seconds: 6), autoSync);
  }
  // Android: why Sonda closed by itself last time, if it did.
  if (!sondaTestMode) {
    _whenVisible(
      const Duration(seconds: 3),
      () => unawaited(CrashReport.tellIfClosed(settings, appMessenger)),
    );
  }
  // A new version in GitHub (only with the key set in Ajustes).
  if (!sondaTestMode) {
    _whenVisible(
      const Duration(seconds: 30),
      () => unawaited(updateState.checkByItself()),
    );
  }

  final splash = settings.splashEnabled && !sondaTestMode;
  runApp(MusicApp(showSplash: splash));
  if (!splash) {
    // No splash: the entrance animations start with the first frame.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => appRevealed.value = true,
    );
  }

  if (DownloadsWatcher.supported && !sondaTestMode) {
    _whenVisible(Duration.zero, downloads.init);
  }
  // Android: the home screen widget follows what is playing.
  if (HomeWidgetSync.supported) HomeWidgetSync(player, library).start();
  if (DesktopIntegration.supported) {
    desktop = DesktopIntegration(player, settings, compact: compactWindow);
    await desktop.init();
  }
  if (DiscordPresence.supported && !sondaTestMode) {
    discordPresence = DiscordPresence(player, settings)..start();
  }

  // PC: "Abrir con…" / dragging files onto the .exe imports them.
  if ((Platform.isWindows || Platform.isLinux) && args.isNotEmpty) {
    final result = await library.importPaths(args);
    final first = library.sorted(library.allSongs).firstOrNull;
    if (result.added > 0 && first != null) await player.playSongs([first]);
  }
}

/// Runs [job] after [delay], once the app is really on screen. Android can
/// start Sonda in the background (for example after the phone restarts, to
/// offer "resume music"); then the work waits until the user opens it,
/// instead of decoding songs and videos nobody asked for.
void _whenVisible(Duration delay, void Function() job) {
  Future<void>.delayed(delay, () {
    final s = WidgetsBinding.instance.lifecycleState;
    if (!Platform.isAndroid ||
        s == AppLifecycleState.resumed ||
        s == AppLifecycleState.inactive) {
      job();
      return;
    }
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(
      onResume: () {
        listener.dispose();
        job();
      },
    );
  });
}
