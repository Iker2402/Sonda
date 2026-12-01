import 'services/audio_handler.dart';
import 'services/backup_service.dart';
import 'services/compact_window.dart';
import 'services/desktop_integration.dart';
import 'services/discord_presence.dart';
import 'services/downloads_watcher.dart';
import 'services/fusion/fusion_jobs.dart';
import 'services/sound_service.dart';
import 'services/library_service.dart';
import 'services/output_profiles.dart';
import 'services/separation_service.dart';
import 'services/settings_service.dart';
import 'services/sync_service.dart';
import 'services/whisper_service.dart';

/// App-wide singletons, created once in main().
late final SettingsService settings;
late final LibraryService library;
late final SoundService sound;
late final BackupService backup;
late final DownloadsWatcher downloads;
late final SyncService sync;
late final WhisperService whisper;
late final SeparationService separation;

/// Fusions being made, also while the rest of the app is used.
late final FusionJobs fusionJobs;
late final MusicHandler player;

/// Only set on Windows/Linux/macOS.
late final DesktopIntegration desktop;

/// The mini player and the floating lyrics (Windows and Linux only).
CompactWindow? compactWindow;

/// "Escuchando …" in Discord (Windows and Linux only).
DiscordPresence? discordPresence;

/// The sound that each output keeps (Android and Linux).
OutputProfiles? outputs;
