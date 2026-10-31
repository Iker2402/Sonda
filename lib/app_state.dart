import 'services/audio_handler.dart';
import 'services/library_service.dart';
import 'services/settings_service.dart';

/// App-wide singletons, created once in main().
late final SettingsService settings;
late final LibraryService library;
late final MusicHandler player;
