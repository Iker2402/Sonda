import 'services/audio_handler.dart';
import 'services/backup_service.dart';
import 'services/desktop_integration.dart';
import 'services/equalizer_service.dart';
import 'services/library_service.dart';
import 'services/settings_service.dart';

/// App-wide singletons, created once in main().
late final SettingsService settings;
late final LibraryService library;
late final EqualizerService equalizer;
late final BackupService backup;
late final MusicHandler player;

/// Only set on Windows/Linux/macOS.
late final DesktopIntegration desktop;
